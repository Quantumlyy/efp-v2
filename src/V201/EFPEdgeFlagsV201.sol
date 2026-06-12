// SPDX-License-Identifier: MIT
pragma solidity ^0.8.23;

/**
 * @title EFPEdgeFlagsV201
 * @notice Concept V201 — "stateful-lite" edge mapping. The cheapest meaningful stateful V2:
 *         one packed flags word per directed pair plus per-account counters. Point queries
 *         (`isFollowing`, `isMutual`, `isBlocked`, counts) are native onchain state; follower
 *         *enumeration* is intentionally left to indexers via the `Follow`/`Unfollow` events.
 *
 * @dev Storage per follow: one flags slot (`edgeFlags[from][to]`) and two counter slots — no
 *      adjacency arrays anywhere, which is what keeps writes close to v1's append-only cost.
 *      Block/mute/top8 live in the same flags word, so adding them to an existing edge is a
 *      single warm SSTORE. Raw counts deliberately ignore block/mute (effective semantics are
 *      derived per-pair by callers), so flag changes never need to touch counters.
 *
 *      The most important consumer primitive is `relation(a, b)`: both directions of a pair
 *      packed into one word, designed for "can A interact with B" checks by other contracts.
 */
contract EFPEdgeFlagsV201 {
    uint256 public constant FLAG_FOLLOW = 1 << 0;
    uint256 public constant FLAG_BLOCK = 1 << 1;
    uint256 public constant FLAG_MUTE = 1 << 2;
    uint256 public constant FLAG_TOP8 = 1 << 3;

    /// @notice Maximum number of accounts an actor may flag as top8 at once.
    uint256 public constant MAX_TOP8 = 8;

    /// @notice Packed relationship flags for the directed pair `from -> to`.
    mapping(address from => mapping(address to => uint256)) public edgeFlags;

    /// @notice Number of accounts whose FOLLOW flag points at `account` (raw, ignores blocks).
    mapping(address account => uint256) public followerCount;

    /// @notice Number of accounts `account`'s FOLLOW flag points at (raw, ignores blocks).
    mapping(address account => uint256) public followingCount;

    /// @notice Number of FLAG_TOP8 edges currently set by `account`.
    mapping(address account => uint256) public top8Count;

    /// @notice Canonical follow event; indexers reconstruct enumeration from these.
    event Follow(address indexed follower, address indexed target);

    /// @notice Canonical unfollow event; indexers reconstruct enumeration from these.
    event Unfollow(address indexed follower, address indexed target);

    /// @notice Emitted on block/mute/top8 changes with the resulting full flags word.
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
     * @notice Sets or clears FLAG_BLOCK on `msg.sender -> target`. Idempotent; raw follower
     *         counts are unaffected (consumers derive effective visibility per-pair).
     */
    function setBlocked(address target, bool blocked) external {
        _setFlag(msg.sender, target, FLAG_BLOCK, blocked);
    }

    /// @notice Sets or clears FLAG_MUTE on `msg.sender -> target`. Idempotent.
    function setMuted(address target, bool muted) external {
        _setFlag(msg.sender, target, FLAG_MUTE, muted);
    }

    /// @notice Sets or clears FLAG_TOP8 on `msg.sender -> target`, bounded by {MAX_TOP8}.
    function setTop8(address target, bool enabled) external {
        uint256 flags = edgeFlags[msg.sender][target];
        bool current = flags & FLAG_TOP8 != 0;
        if (enabled && !current) {
            require(top8Count[msg.sender] < MAX_TOP8, "EFPEdgeFlagsV201: top8 full");
            top8Count[msg.sender]++;
        } else if (!enabled && current) {
            top8Count[msg.sender]--;
        }
        _setFlag(msg.sender, target, FLAG_TOP8, enabled);
    }

    /// @return True when `from`'s FOLLOW flag points at `to`.
    function isFollowing(address from, address to) public view returns (bool) {
        return edgeFlags[from][to] & FLAG_FOLLOW != 0;
    }

    /// @return True when both directions of the pair carry the FOLLOW flag.
    function isMutual(address a, address b) external view returns (bool) {
        return isFollowing(a, b) && isFollowing(b, a);
    }

    /// @return True when `from` has blocked `to`.
    function isBlocked(address from, address to) external view returns (bool) {
        return edgeFlags[from][to] & FLAG_BLOCK != 0;
    }

    /// @return True when `from` has muted `to`.
    function isMuted(address from, address to) external view returns (bool) {
        return edgeFlags[from][to] & FLAG_MUTE != 0;
    }

    /// @return True when `from` flags `to` as top8.
    function isTop8(address from, address to) external view returns (bool) {
        return edgeFlags[from][to] & FLAG_TOP8 != 0;
    }

    /**
     * @notice Both directions of a pair in one word: bits 0..127 are `a -> b` flags,
     *         bits 128..255 are `b -> a` flags.
     * @dev This is the single most useful primitive for consuming contracts: one call answers
     *      follow/block/mute in both directions.
     */
    function relation(address a, address b) external view returns (uint256) {
        return edgeFlags[a][b] | (edgeFlags[b][a] << 128);
    }

    /// @notice Tuple variant of {relation} for readability in consumers and tests.
    function relationDetailed(address a, address b)
        external
        view
        returns (bool aFollowsB, bool bFollowsA, bool aBlocksB, bool bBlocksA, bool aMutesB, bool bMutesA)
    {
        uint256 ab = edgeFlags[a][b];
        uint256 ba = edgeFlags[b][a];
        aFollowsB = ab & FLAG_FOLLOW != 0;
        bFollowsA = ba & FLAG_FOLLOW != 0;
        aBlocksB = ab & FLAG_BLOCK != 0;
        bBlocksA = ba & FLAG_BLOCK != 0;
        aMutesB = ab & FLAG_MUTE != 0;
        bMutesA = ba & FLAG_MUTE != 0;
    }

    function _follow(address from, address to) internal {
        _checkTarget(from, to);
        uint256 flags = edgeFlags[from][to];
        require(flags & FLAG_FOLLOW == 0, "EFPEdgeFlagsV201: already following");
        edgeFlags[from][to] = flags | FLAG_FOLLOW;
        unchecked {
            followingCount[from]++;
            followerCount[to]++;
        }
        emit Follow(from, to);
    }

    function _unfollow(address from, address to) internal {
        uint256 flags = edgeFlags[from][to];
        require(flags & FLAG_FOLLOW != 0, "EFPEdgeFlagsV201: not following");
        edgeFlags[from][to] = flags & ~FLAG_FOLLOW;
        unchecked {
            followingCount[from]--;
            followerCount[to]--;
        }
        emit Unfollow(from, to);
    }

    function _setFlag(address from, address to, uint256 flag, bool enabled) internal {
        _checkTarget(from, to);
        uint256 flags = edgeFlags[from][to];
        flags = enabled ? flags | flag : flags & ~flag;
        edgeFlags[from][to] = flags;
        emit EdgeFlagsUpdated(from, to, flags);
    }

    function _checkTarget(address from, address to) internal pure {
        require(to != address(0), "EFPEdgeFlagsV201: zero target");
        require(to != from, "EFPEdgeFlagsV201: self edge");
    }
}
