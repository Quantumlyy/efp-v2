// SPDX-License-Identifier: MIT
pragma solidity ^0.8.23;

/**
 * @title EFPEdgeFlagsV201
 * @notice Concept V201 — "stateful-lite" edge mapping. The cheapest meaningful stateful V2:
 *         one packed edge word per directed pair plus per-account counters. Point queries
 *         (`isFollowing`, `isMutual`, `isBlocked`, counts, `followedAt`) are native onchain
 *         state; follower *enumeration* is intentionally left to indexers via events.
 *
 * @dev Storage per follow: one edge slot and two counter slots — no adjacency arrays anywhere,
 *      which is what keeps writes close to v1's append-only cost. The edge slot packs both the
 *      relationship flags (bits 0..15) and the current follow stint's start timestamp
 *      (bits 16..79), so "since when does A follow B" is onchain at zero extra storage.
 *
 *      Counts come in two flavors, packed into one slot per account per direction:
 *      - **raw**: every FOLLOW edge, regardless of other flags.
 *      - **effective**: v1's Followers/Following definitions — FOLLOW edges whose flags carry
 *        neither "block" nor "mute" ("List Records with this tag are not included in Followers
 *        count, even if the List Record has other tags"). v1 enforces this rule in indexers;
 *        here it is contract state.
 *
 *      The most important consumer primitive is `relation(a, b)`: both directions of a pair
 *      packed into one word, designed for "can A interact with B" checks by other contracts.
 */
contract EFPEdgeFlagsV201 {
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
    /// @dev Stricter than v1, where "top8" is an unbounded tag and UIs show the 8 most recent;
    ///      the source chat proposes a hard onchain bound instead.
    uint256 public constant MAX_TOP8 = 8;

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

    /**
     * @notice Sets or clears FLAG_BLOCK on `msg.sender -> target`. Idempotent. Raw counts keep
     *         the underlying edge; effective counts apply the v1 exclusion rule.
     */
    function setBlocked(address target, bool blocked) external {
        _setFlag(msg.sender, target, FLAG_BLOCK, blocked);
    }

    /// @notice Sets or clears FLAG_MUTE on `msg.sender -> target`. Idempotent; same count rule.
    function setMuted(address target, bool muted) external {
        _setFlag(msg.sender, target, FLAG_MUTE, muted);
    }

    /// @notice Sets or clears FLAG_TOP8 on `msg.sender -> target`, bounded by {MAX_TOP8}.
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

    /// @return The relationship flags for `from -> to` (timestamp bits masked out).
    function edgeFlags(address from, address to) public view returns (uint256) {
        return _edges[from][to] & FLAGS_MASK;
    }

    /**
     * @notice Start timestamp of the *current* follow stint of `from -> to`; 0 when not
     *         following. Unfollow clears it, refollow restamps it — "how long has A followed B"
     *         is `block.timestamp - followedAt(a, b)`.
     */
    function followedAt(address from, address to) external view returns (uint256) {
        return _edges[from][to] >> FOLLOWED_AT_SHIFT;
    }

    /// @return True when `from`'s FOLLOW flag points at `to` (raw, ignores block/mute).
    function isFollowing(address from, address to) public view returns (bool) {
        return _edges[from][to] & FLAG_FOLLOW != 0;
    }

    /// @return True when both directions of the pair carry the FOLLOW flag.
    function isMutual(address a, address b) external view returns (bool) {
        return isFollowing(a, b) && isFollowing(b, a);
    }

    /// @return True when `from` has blocked `to`.
    function isBlocked(address from, address to) external view returns (bool) {
        return _edges[from][to] & FLAG_BLOCK != 0;
    }

    /// @return True when `from` has muted `to`.
    function isMuted(address from, address to) external view returns (bool) {
        return _edges[from][to] & FLAG_MUTE != 0;
    }

    /// @return True when `from` flags `to` as top8.
    function isTop8(address from, address to) external view returns (bool) {
        return _edges[from][to] & FLAG_TOP8 != 0;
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
     * @dev This is the single most useful primitive for consuming contracts: one call answers
     *      follow/block/mute in both directions.
     */
    function relation(address a, address b) external view returns (uint256) {
        return edgeFlags(a, b) | (edgeFlags(b, a) << 128);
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
        uint256 flags = edgeFlags(from, to);
        require(flags & FLAG_FOLLOW == 0, "EFPEdgeFlagsV201: already following");
        // Same slot carries flags + the new stint timestamp: no extra storage for `followedAt`.
        _edges[from][to] = (flags | FLAG_FOLLOW) | (uint256(uint64(block.timestamp)) << FOLLOWED_AT_SHIFT);

        unchecked {
            _followingCounts[from].raw++;
            _followerCounts[to].raw++;
            // Pre-existing block/mute flags keep the new edge out of the effective counts
            // (matches v1: such records never count toward Followers/Following).
            if (flags & EXCLUSION_FLAGS == 0) {
                _followingCounts[from].effective++;
                _followerCounts[to].effective++;
            }
        }
        emit Follow(from, to);
    }

    function _unfollow(address from, address to) internal {
        uint256 flags = edgeFlags(from, to);
        require(flags & FLAG_FOLLOW != 0, "EFPEdgeFlagsV201: not following");
        // Dropping the timestamp bits ends the stint; remaining flags survive.
        _edges[from][to] = flags & ~FLAG_FOLLOW;

        unchecked {
            _followingCounts[from].raw--;
            _followerCounts[to].raw--;
            if (flags & EXCLUSION_FLAGS == 0) {
                _followingCounts[from].effective--;
                _followerCounts[to].effective--;
            }
        }
        emit Unfollow(from, to);
    }

    /// @dev Flips one flag and repairs the effective counters on FOLLOW-visibility transitions.
    function _setFlag(address from, address to, uint256 flag, bool enabled) internal {
        _checkTarget(from, to);
        uint256 word = _edges[from][to];
        uint256 flags = word & FLAGS_MASK;
        uint256 newFlags = enabled ? flags | flag : flags & ~flag;
        if (newFlags == flags) {
            // Idempotent no-op: never double-adjust the effective counters.
            emit EdgeFlagsUpdated(from, to, flags);
            return;
        }

        bool wasEffective = flags & FLAG_FOLLOW != 0 && flags & EXCLUSION_FLAGS == 0;
        bool nowEffective = newFlags & FLAG_FOLLOW != 0 && newFlags & EXCLUSION_FLAGS == 0;
        _edges[from][to] = newFlags | (word & ~FLAGS_MASK); // stint timestamp preserved

        unchecked {
            if (wasEffective && !nowEffective) {
                _followingCounts[from].effective--;
                _followerCounts[to].effective--;
            } else if (!wasEffective && nowEffective) {
                _followingCounts[from].effective++;
                _followerCounts[to].effective++;
            }
        }
        emit EdgeFlagsUpdated(from, to, newFlags);
    }

    function _checkTarget(address from, address to) internal pure {
        require(to != address(0), "EFPEdgeFlagsV201: zero target");
        require(to != from, "EFPEdgeFlagsV201: self edge");
    }
}
