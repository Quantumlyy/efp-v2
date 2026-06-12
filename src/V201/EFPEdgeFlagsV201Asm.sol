// SPDX-License-Identifier: MIT
pragma solidity ^0.8.23;

/**
 * @title EFPEdgeFlagsV201Asm
 * @notice Assembly-optimized twin of {EFPEdgeFlagsV201}. Same ABI, same events, same revert
 *         strings, same storage layout — a drop-in replacement whose only difference is the
 *         write-path codegen. Exists to answer "would hand-written assembly buy V201 anything?"
 *         with measured numbers rather than folklore; see the V201 README for the verdict.
 *
 * @dev Three optimizations, all on the hot write paths:
 *      1. The nested `_edges[from][to]` slot is derived with one keccak chain and reused for
 *         the read and the write (Solidity re-derives it per access — 4 hashes per follow).
 *      2. `raw` and `effective` live in one packed Counts slot, so both tallies move with a
 *         single fused SLOAD/add/SSTORE (`1 | 1 << 128`) instead of two masked read-modify-write
 *         rounds against the same slot.
 *      3. Events are emitted with direct LOG3 over scratch space.
 *
 *      Revert strings intentionally reuse the `EFPEdgeFlagsV201:` prefix so returndata is
 *      byte-identical to the reference — the differential fuzz suite
 *      (test/fuzz/EFPEdgeFlagsV201Differential.t.sol) relies on that to compare the two
 *      implementations call-for-call, including failure cases.
 *
 *      One knowingly accepted divergence: the reference bumps the two packed uint128 tallies as
 *      separate unchecked fields, so each wraps within its own 128 bits; the fused add here
 *      would carry from `raw` into `effective` at 2^128 follows. Unreachable (the address space
 *      is 2^160 and each edge costs ≥21k gas), accepted for the fused-update win.
 *
 *      All assembly blocks are memory-safe: only the 0x00..0x3f scratch words are touched.
 */
contract EFPEdgeFlagsV201Asm {
    uint256 public constant FLAG_FOLLOW = 1 << 0;
    uint256 public constant FLAG_BLOCK = 1 << 1;
    uint256 public constant FLAG_MUTE = 1 << 2;
    uint256 public constant FLAG_TOP8 = 1 << 3;

    /// @dev Flags that exclude a FOLLOW edge from the effective (v1-definition) counts.
    uint256 private constant EXCLUSION_FLAGS = FLAG_BLOCK | FLAG_MUTE;

    /// @dev Edge-word layout: bits 0..15 hold flags, bits 16..79 hold the stint timestamp.
    uint256 private constant FLAGS_MASK = 0xFFFF;
    uint256 private constant FOLLOWED_AT_SHIFT = 16;

    /// @notice Maximum number of accounts an actor may flag as top8 at once.
    uint256 public constant MAX_TOP8 = 8;

    /// @dev Counts-slot deltas: raw tally in bits 0..127, effective tally in bits 128..255.
    uint256 private constant DELTA_RAW = 1;
    uint256 private constant DELTA_RAW_AND_EFFECTIVE = (1 << 128) | 1;
    uint256 private constant DELTA_EFFECTIVE = 1 << 128;

    /// @dev Event topics for direct LOG3 emission (assembly cannot read keccak-derived
    ///      constants, so these are loaded into stack locals at the emit sites).
    bytes32 private constant FOLLOW_TOPIC = keccak256("Follow(address,address)");
    bytes32 private constant UNFOLLOW_TOPIC = keccak256("Unfollow(address,address)");
    bytes32 private constant FLAGS_UPDATED_TOPIC = keccak256("EdgeFlagsUpdated(address,address,uint256)");

    /// @dev Raw and effective tallies packed into a single storage slot.
    struct Counts {
        uint128 raw;
        uint128 effective;
    }

    /// @dev Packed edge words; read through {edgeFlags} / {followedAt}.
    mapping(address from => mapping(address to => uint256)) private _edges;

    mapping(address account => Counts) private _followerCounts;
    mapping(address account => Counts) private _followingCounts;

    /// @notice Number of FLAG_TOP8 edges currently set by `account`.
    mapping(address account => uint256) public top8Count;

    /// @notice Canonical follow event; indexers reconstruct enumeration from these.
    event Follow(address indexed follower, address indexed target);

    /// @notice Canonical unfollow event.
    event Unfollow(address indexed follower, address indexed target);

    /// @notice Emitted on block/mute/top8 changes with the resulting flags (timestamp excluded).
    event EdgeFlagsUpdated(address indexed from, address indexed to, uint256 flags);

    /// @notice Sets the FOLLOW flag on `msg.sender -> target` and bumps both counters.
    function follow(address target) external {
        _follow(msg.sender, target);
    }

    /// @notice Clears the FOLLOW flag on `msg.sender -> target`; other flags are untouched.
    function unfollow(address target) external {
        _unfollow(msg.sender, target);
    }

    /// @notice Follows every entry of `targets` in one transaction (marginal-cost batching).
    function batchFollow(address[] calldata targets) external {
        uint256 len = targets.length;
        for (uint256 i = 0; i < len; i++) {
            _follow(msg.sender, targets[i]);
        }
    }

    /// @notice Unfollows every entry of `targets` in one transaction.
    function batchUnfollow(address[] calldata targets) external {
        uint256 len = targets.length;
        for (uint256 i = 0; i < len; i++) {
            _unfollow(msg.sender, targets[i]);
        }
    }

    /// @notice Sets or clears FLAG_BLOCK on `msg.sender -> target`. Idempotent.
    function setBlocked(address target, bool blocked) external {
        _setFlag(msg.sender, target, FLAG_BLOCK, blocked);
    }

    /// @notice Sets or clears FLAG_MUTE on `msg.sender -> target`. Idempotent.
    function setMuted(address target, bool muted) external {
        _setFlag(msg.sender, target, FLAG_MUTE, muted);
    }

    /// @notice Sets or clears FLAG_TOP8 on `msg.sender -> target`, bounded by {MAX_TOP8}.
    /// @dev Mirrors the reference's statement order exactly — the top8-capacity check runs
    ///      before the target check, so corner-case revert reasons stay identical.
    function setTop8(address target, bool enabled) external {
        uint256 flags = edgeFlags(msg.sender, target);
        bool current = flags & FLAG_TOP8 != 0;
        if (enabled && !current) {
            require(top8Count[msg.sender] < MAX_TOP8, "EFPEdgeFlagsV201: top8 full");
            top8Count[msg.sender]++;
        } else if (!enabled && current) {
            top8Count[msg.sender]--;
        }
        _setFlag(msg.sender, target, FLAG_TOP8, enabled);
    }

    /// @return flags The relationship flags for `from -> to` (timestamp bits masked out).
    function edgeFlags(address from, address to) public view returns (uint256 flags) {
        bytes32 slot = _edgeSlot(from, to);
        assembly ("memory-safe") {
            flags := and(sload(slot), FLAGS_MASK)
        }
    }

    /// @notice Start timestamp of the *current* follow stint of `from -> to`; 0 when not following.
    function followedAt(address from, address to) external view returns (uint256 stint) {
        bytes32 slot = _edgeSlot(from, to);
        assembly ("memory-safe") {
            stint := shr(FOLLOWED_AT_SHIFT, sload(slot))
        }
    }

    /// @return True when `from`'s FOLLOW flag points at `to` (raw, ignores block/mute).
    function isFollowing(address from, address to) public view returns (bool) {
        return edgeFlags(from, to) & FLAG_FOLLOW != 0;
    }

    /// @return True when both directions of the pair carry the FOLLOW flag.
    function isMutual(address a, address b) external view returns (bool) {
        return isFollowing(a, b) && isFollowing(b, a);
    }

    /// @return True when `from` has blocked `to`.
    function isBlocked(address from, address to) external view returns (bool) {
        return edgeFlags(from, to) & FLAG_BLOCK != 0;
    }

    /// @return True when `from` has muted `to`.
    function isMuted(address from, address to) external view returns (bool) {
        return edgeFlags(from, to) & FLAG_MUTE != 0;
    }

    /// @return True when `from` flags `to` as top8.
    function isTop8(address from, address to) external view returns (bool) {
        return edgeFlags(from, to) & FLAG_TOP8 != 0;
    }

    /// @return Raw follower tally of `account` (every FOLLOW edge, block/mute included).
    function followerCount(address account) external view returns (uint256) {
        return _followerCounts[account].raw;
    }

    /// @return Raw following tally of `account`.
    function followingCount(address account) external view returns (uint256) {
        return _followingCounts[account].raw;
    }

    /// @notice v1 "Followers": FOLLOW edges pointing at `account` excluding block/mute edges.
    function effectiveFollowerCount(address account) external view returns (uint256) {
        return _followerCounts[account].effective;
    }

    /// @notice v1 "Following": accounts `account` follows excluding block/mute edges.
    function effectiveFollowingCount(address account) external view returns (uint256) {
        return _followingCounts[account].effective;
    }

    /**
     * @notice Both directions of a pair in one word: bits 0..127 are `a -> b` flags,
     *         bits 128..255 are `b -> a` flags (timestamps excluded).
     */
    function relation(address a, address b) external view returns (uint256 packed) {
        bytes32 slotAb = _edgeSlot(a, b);
        bytes32 slotBa = _edgeSlot(b, a);
        assembly ("memory-safe") {
            packed := or(and(sload(slotAb), FLAGS_MASK), shl(128, and(sload(slotBa), FLAGS_MASK)))
        }
    }

    /// @notice Tuple variant of {relation} for readability in consumers and tests.
    function relationDetailed(address a, address b)
        external
        view
        returns (bool aFollowsB, bool bFollowsA, bool aBlocksB, bool bBlocksA, bool aMutesB, bool bMutesA)
    {
        uint256 ab = edgeFlags(a, b);
        uint256 ba = edgeFlags(b, a);
        aFollowsB = ab & FLAG_FOLLOW != 0;
        bFollowsA = ba & FLAG_FOLLOW != 0;
        aBlocksB = ab & FLAG_BLOCK != 0;
        bBlocksA = ba & FLAG_BLOCK != 0;
        aMutesB = ab & FLAG_MUTE != 0;
        bMutesA = ba & FLAG_MUTE != 0;
    }

    function _follow(address from, address to) internal {
        _checkTarget(from, to);
        bytes32 slot = _edgeSlot(from, to);
        uint256 flags;
        assembly ("memory-safe") {
            flags := and(sload(slot), FLAGS_MASK)
        }
        require(flags & FLAG_FOLLOW == 0, "EFPEdgeFlagsV201: already following");

        assembly ("memory-safe") {
            // Same slot carries flags + the new stint timestamp, exactly like the reference.
            sstore(slot, or(or(flags, FLAG_FOLLOW), shl(FOLLOWED_AT_SHIFT, and(timestamp(), 0xFFFFFFFFFFFFFFFF))))
        }
        _adjustCounts(from, to, flags & EXCLUSION_FLAGS == 0 ? DELTA_RAW_AND_EFFECTIVE : DELTA_RAW, false);

        bytes32 topic = FOLLOW_TOPIC;
        assembly ("memory-safe") {
            log3(
                0x00,
                0x00,
                topic,
                and(from, 0xffffffffffffffffffffffffffffffffffffffff),
                and(to, 0xffffffffffffffffffffffffffffffffffffffff)
            )
        }
    }

    function _unfollow(address from, address to) internal {
        bytes32 slot = _edgeSlot(from, to);
        uint256 flags;
        assembly ("memory-safe") {
            flags := and(sload(slot), FLAGS_MASK)
        }
        require(flags & FLAG_FOLLOW != 0, "EFPEdgeFlagsV201: not following");

        uint256 newFlags = flags & ~FLAG_FOLLOW;
        assembly ("memory-safe") {
            // Dropping the timestamp bits ends the stint; remaining flags survive.
            sstore(slot, newFlags)
        }
        _adjustCounts(from, to, flags & EXCLUSION_FLAGS == 0 ? DELTA_RAW_AND_EFFECTIVE : DELTA_RAW, true);

        bytes32 topic = UNFOLLOW_TOPIC;
        assembly ("memory-safe") {
            log3(
                0x00,
                0x00,
                topic,
                and(from, 0xffffffffffffffffffffffffffffffffffffffff),
                and(to, 0xffffffffffffffffffffffffffffffffffffffff)
            )
        }
    }

    /// @dev Flips one flag and repairs the effective counters on FOLLOW-visibility transitions.
    function _setFlag(address from, address to, uint256 flag, bool enabled) internal {
        _checkTarget(from, to);
        bytes32 slot = _edgeSlot(from, to);
        uint256 word;
        assembly ("memory-safe") {
            word := sload(slot)
        }
        uint256 flags = word & FLAGS_MASK;
        uint256 newFlags = enabled ? flags | flag : flags & ~flag;
        if (newFlags == flags) {
            // Idempotent no-op: never double-adjust the effective counters.
            _emitFlagsUpdated(from, to, flags);
            return;
        }

        bool wasEffective = flags & FLAG_FOLLOW != 0 && flags & EXCLUSION_FLAGS == 0;
        bool nowEffective = newFlags & FLAG_FOLLOW != 0 && newFlags & EXCLUSION_FLAGS == 0;
        assembly ("memory-safe") {
            // Stint timestamp preserved.
            sstore(slot, or(newFlags, and(word, not(FLAGS_MASK))))
        }
        if (wasEffective != nowEffective) {
            _adjustCounts(from, to, DELTA_EFFECTIVE, wasEffective);
        }
        _emitFlagsUpdated(from, to, newFlags);
    }

    /// @dev One keccak chain for the nested edge mapping: keccak(to . keccak(from . base)).
    ///      Solidity derives this on every `_edges[from][to]` touch; callers here derive it
    ///      once and thread the slot through read, write, and event.
    function _edgeSlot(address from, address to) private view returns (bytes32 slot) {
        assembly ("memory-safe") {
            mstore(0x00, and(from, 0xffffffffffffffffffffffffffffffffffffffff))
            mstore(0x20, _edges.slot)
            mstore(0x20, keccak256(0x00, 0x40))
            mstore(0x00, and(to, 0xffffffffffffffffffffffffffffffffffffffff))
            slot := keccak256(0x00, 0x40)
        }
    }

    /// @dev Applies `delta` to `from`'s following slot and `to`'s follower slot in one fused
    ///      add/sub per packed Counts word. Unchecked like the reference's counter blocks.
    function _adjustCounts(address from, address to, uint256 delta, bool subtract) private {
        assembly ("memory-safe") {
            mstore(0x00, and(from, 0xffffffffffffffffffffffffffffffffffffffff))
            mstore(0x20, _followingCounts.slot)
            let slot := keccak256(0x00, 0x40)
            switch subtract
            case 0 { sstore(slot, add(sload(slot), delta)) }
            default { sstore(slot, sub(sload(slot), delta)) }

            mstore(0x00, and(to, 0xffffffffffffffffffffffffffffffffffffffff))
            mstore(0x20, _followerCounts.slot)
            slot := keccak256(0x00, 0x40)
            switch subtract
            case 0 { sstore(slot, add(sload(slot), delta)) }
            default { sstore(slot, sub(sload(slot), delta)) }
        }
    }

    function _emitFlagsUpdated(address from, address to, uint256 flags) private {
        bytes32 topic = FLAGS_UPDATED_TOPIC;
        assembly ("memory-safe") {
            mstore(0x00, flags)
            log3(
                0x00,
                0x20,
                topic,
                and(from, 0xffffffffffffffffffffffffffffffffffffffff),
                and(to, 0xffffffffffffffffffffffffffffffffffffffff)
            )
        }
    }

    function _checkTarget(address from, address to) internal pure {
        require(to != address(0), "EFPEdgeFlagsV201: zero target");
        require(to != from, "EFPEdgeFlagsV201: self edge");
    }
}
