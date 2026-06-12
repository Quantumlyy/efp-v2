// SPDX-License-Identifier: MIT
pragma solidity ^0.8.23;

/**
 * @title EFPEdgeRegistryV202
 * @notice Concept V202 — canonical directed-edge registry with dual adjacency arrays. Every
 *         follow atomically writes the edge state object, the follower's outbound array and the
 *         target's inbound array, making forward *and* reverse enumeration first-class onchain
 *         state. This is the simplest architecture satisfying "fully onchain and queryable".
 *
 * @dev Storage written per new follow (all cold, raw addresses):
 *
 *      ```
 *      edges[from][to]        = Edge{...}   // 1 slot (packed)
 *      _following[from].push(to)            // element slot + length slot
 *      _followers[to].push(from)            // element slot + length slot
 *      ```
 *
 *      Unfollow uses swap-and-pop on both arrays and repairs the moved entries' indexes stored in
 *      their `Edge` records, so removal cost does not grow with array size. The price is that
 *      array order is NOT chronologically stable under churn — pagination during heavy unfollow
 *      activity can skip or repeat entries (V208 trades this off the other way).
 */
contract EFPEdgeRegistryV202 {
    /// @dev Packed into a single storage slot.
    struct Edge {
        bool active;
        uint32 outIndex; // position of `to` in _following[from]
        uint32 inIndex; // position of `from` in _followers[to]
        uint64 followedAt; // timestamp of the follow that created this edge (refreshed on refollow)
    }

    mapping(address from => mapping(address to => Edge)) private _edges;
    mapping(address account => address[]) private _following;
    mapping(address account => address[]) private _followers;

    /// @notice Canonical follow event.
    event Follow(address indexed follower, address indexed target);

    /// @notice Canonical unfollow event.
    event Unfollow(address indexed follower, address indexed target);

    /// @notice Creates the `msg.sender -> target` edge and updates both adjacency arrays.
    function follow(address target) external {
        _follow(msg.sender, target);
    }

    /// @notice Removes the `msg.sender -> target` edge from both adjacency arrays.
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

    /// @notice Returns the full edge state object for `from -> to` (zeroes when no edge exists).
    function edgeState(address from, address to)
        external
        view
        returns (bool active, uint32 outIndex, uint32 inIndex, uint64 followedAt)
    {
        Edge storage edge = _edges[from][to];
        return (edge.active, edge.outIndex, edge.inIndex, edge.followedAt);
    }

    /// @return Start timestamp of the current `from -> to` follow stint (0 when not following).
    function followedAt(address from, address to) external view returns (uint256) {
        return _edges[from][to].followedAt;
    }

    /// @return Number of accounts `account` follows.
    function followingCount(address account) public view returns (uint256) {
        return _following[account].length;
    }

    /// @return Number of accounts following `account`.
    function followerCount(address account) public view returns (uint256) {
        return _followers[account].length;
    }

    /// @return Outbound adjacency entry at `index` (order unstable under churn).
    function followingAt(address account, uint256 index) external view returns (address) {
        return _following[account][index];
    }

    /// @return Inbound adjacency entry at `index` (order unstable under churn).
    function followerAt(address account, uint256 index) external view returns (address) {
        return _followers[account][index];
    }

    /**
     * @notice Bounded page of `account`'s followers starting at `cursor`.
     * @return page Slice `[cursor, cursor + limit)` clamped to the array end.
     * @return nextCursor Cursor for the next page, or 0 when the array is exhausted.
     */
    function followersPage(address account, uint256 cursor, uint256 limit)
        external
        view
        returns (address[] memory page, uint256 nextCursor)
    {
        return _page(_followers[account], cursor, limit);
    }

    /// @notice Bounded page of accounts `account` follows; same semantics as {followersPage}.
    function followingPage(address account, uint256 cursor, uint256 limit)
        external
        view
        returns (address[] memory page, uint256 nextCursor)
    {
        return _page(_following[account], cursor, limit);
    }

    function _follow(address from, address to) internal {
        require(to != address(0), "EFPEdgeRegistryV202: zero target");
        require(to != from, "EFPEdgeRegistryV202: self edge");
        require(!_edges[from][to].active, "EFPEdgeRegistryV202: already following");

        uint32 outIndex = uint32(_following[from].length);
        uint32 inIndex = uint32(_followers[to].length);
        _following[from].push(to);
        _followers[to].push(from);
        _edges[from][to] =
            Edge({active: true, outIndex: outIndex, inIndex: inIndex, followedAt: uint64(block.timestamp)});

        emit Follow(from, to);
    }

    function _unfollow(address from, address to) internal {
        Edge memory edge = _edges[from][to];
        require(edge.active, "EFPEdgeRegistryV202: not following");

        _removeOutbound(from, edge.outIndex);
        _removeInbound(to, edge.inIndex);
        delete _edges[from][to];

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

    /// @dev Swap-and-pop on `_followers[to]`, repairing the moved edge's `inIndex`.
    function _removeInbound(address to, uint32 index) internal {
        address[] storage list = _followers[to];
        uint256 lastIndex = list.length - 1;
        if (index != lastIndex) {
            address moved = list[lastIndex];
            list[index] = moved;
            _edges[moved][to].inIndex = index;
        }
        list.pop();
    }

    function _page(address[] storage list, uint256 cursor, uint256 limit)
        internal
        view
        returns (address[] memory page, uint256 nextCursor)
    {
        require(limit != 0, "EFPEdgeRegistryV202: zero limit"); // limit 0 would loop the cursor protocol
        uint256 length = list.length;
        if (cursor >= length) {
            return (new address[](0), 0);
        }
        uint256 end = cursor + limit;
        if (end > length) {
            end = length;
        }
        page = new address[](end - cursor);
        for (uint256 i = cursor; i < end; i++) {
            page[i - cursor] = list[i];
        }
        nextCursor = end == length ? 0 : end;
    }
}
