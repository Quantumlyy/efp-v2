// SPDX-License-Identifier: MIT
pragma solidity ^0.8.23;

import {EFPInboundShardV204} from "./EFPInboundShardV204.sol";

/**
 * @title EFPShardedGraphV204
 * @notice Concept V204 — target-sharded inbound stores. The registry is the single write entry
 *         point: it keeps each follower's outbound state locally and routes the inverse
 *         (follower-of-target) write to a deterministic shard contract chosen by the target's
 *         address. Both writes happen in the same transaction, so the graph cannot fragment.
 *
 * @dev Sharding is a *scaling/organization* play, not a gas play: each write pays the same dual
 *      storage as V202 plus an external call into the shard (cold account access + CALL). What it
 *      buys: hot targets do not bloat one monolithic mapping path, shards can later use different
 *      storage strategies, and a resolver-style registry could migrate a hot target to a
 *      specialized high-capacity shard.
 *
 *      This concept uses a fixed `SHARD_COUNT` deployed in the constructor with modulo routing.
 *      A production design could deploy per-target shards lazily with CREATE2 clones instead —
 *      same architecture, different deployment economics.
 */
contract EFPShardedGraphV204 {
    /// @notice Number of inbound shards; routing is `uint160(target) % SHARD_COUNT`.
    uint256 public constant SHARD_COUNT = 8;

    /// @dev Packed into a single storage slot; the inbound index lives in the shard.
    struct Edge {
        bool active;
        uint32 outIndex; // position of `to` in _following[from]
        uint64 followedAt; // stint start; spare struct bits, still one slot
    }

    EFPInboundShardV204[] private _shards;

    mapping(address from => mapping(address to => Edge)) private _edges;
    mapping(address account => address[]) private _following;

    /// @notice Canonical follow event (emitted on the registry — one stream for indexers).
    event Follow(address indexed follower, address indexed target);

    /// @notice Canonical unfollow event.
    event Unfollow(address indexed follower, address indexed target);

    constructor() {
        for (uint256 i = 0; i < SHARD_COUNT; i++) {
            _shards.push(new EFPInboundShardV204(address(this)));
        }
    }

    /// @return Shard index `target` routes to.
    function shardIndexOf(address target) public view returns (uint256) {
        return uint256(uint160(target)) % SHARD_COUNT;
    }

    /// @return The shard contract holding `target`'s inbound state.
    function shardFor(address target) public view returns (EFPInboundShardV204) {
        return _shards[shardIndexOf(target)];
    }

    /// @return Address of the shard at `index` (deployment introspection for tests/indexers).
    function shardAt(uint256 index) external view returns (address) {
        return address(_shards[index]);
    }

    /// @notice Creates the `msg.sender -> target` edge and routes the inverse write to a shard.
    function follow(address target) external {
        _follow(msg.sender, target);
    }

    /// @notice Removes the `msg.sender -> target` edge from registry and shard state.
    function unfollow(address target) external {
        _unfollow(msg.sender, target);
    }

    /// @notice Follows every entry of `targets` in one transaction.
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

    /// @return True when the `from -> to` edge is active.
    function isFollowing(address from, address to) external view returns (bool) {
        return _edges[from][to].active;
    }

    /// @return Start timestamp of the current `from -> to` follow stint (0 when not following).
    function followedAt(address from, address to) external view returns (uint256) {
        return _edges[from][to].followedAt;
    }

    /// @return Number of accounts `account` follows (registry-local state).
    function followingCount(address account) external view returns (uint256) {
        return _following[account].length;
    }

    /// @return Outbound adjacency entry at `index` (order unstable under churn).
    function followingAt(address account, uint256 index) external view returns (address) {
        return _following[account][index];
    }

    /// @return Number of followers of `target` (routed to `target`'s shard).
    function followerCount(address target) external view returns (uint256) {
        return shardFor(target).followerCount(target);
    }

    /// @return Follower of `target` at `index` (routed to `target`'s shard).
    function followerAt(address target, uint256 index) external view returns (address) {
        return shardFor(target).followerAt(target, index);
    }

    /**
     * @notice Bounded page of `target`'s followers, routed to `target`'s shard.
     * @return page Slice `[cursor, cursor + limit)` clamped to the set end.
     * @return nextCursor Cursor for the next page, or 0 when exhausted.
     */
    function followersPage(address target, uint256 cursor, uint256 limit)
        external
        view
        returns (address[] memory page, uint256 nextCursor)
    {
        return shardFor(target).followersPage(target, cursor, limit);
    }

    function _follow(address from, address to) internal {
        require(to != address(0), "EFPShardedGraphV204: zero target");
        require(to != from, "EFPShardedGraphV204: self edge");
        require(!_edges[from][to].active, "EFPShardedGraphV204: already following");

        uint32 outIndex = uint32(_following[from].length);
        _following[from].push(to);
        _edges[from][to] = Edge({active: true, outIndex: outIndex, followedAt: uint64(block.timestamp)});
        shardFor(to).addFollower(to, from);

        emit Follow(from, to);
    }

    function _unfollow(address from, address to) internal {
        Edge memory edge = _edges[from][to];
        require(edge.active, "EFPShardedGraphV204: not following");

        _removeOutbound(from, edge.outIndex);
        delete _edges[from][to];
        shardFor(to).removeFollower(to, from);

        emit Unfollow(from, to);
    }

    /// @dev Swap-and-pop on `_following[from]`, repairing the moved edge's `outIndex`.
    function _removeOutbound(address from, uint32 index) internal {
        address[] storage list = _following[from];
        uint256 lastIndex = list.length - 1;
        if (index != lastIndex) {
            address moved = list[lastIndex];
            list[index] = moved;
            _edges[from][moved].outIndex = index;
        }
        list.pop();
    }
}
