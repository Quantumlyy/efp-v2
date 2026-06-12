// SPDX-License-Identifier: MIT
pragma solidity ^0.8.23;

/**
 * @title EFPCompressedGraphV203
 * @notice Concept V203 — canonical graph with compressed vertex ids. Same dual-adjacency model as
 *         V202, but addresses are interned to sequential `uint64` ids first, so adjacency arrays
 *         store packed ids (4 per storage slot) instead of raw 20-byte addresses. The chat's pick
 *         for "Ambition B": the cheapest credible fully-enumerable onchain graph.
 *
 * @dev First touch of an account costs one-time id assignment (`idOf` + `addressOf` + counter);
 *      every follow after that writes the edge slot plus *packed* array elements — pushes 2..4 of
 *      each group of four ids land in an already-nonzero slot, which is what pulls marginal cost
 *      under the raw-address design. Ids are never reclaimed, so `addressOf` translation stays
 *      stable for indexers and the id space (2^64) is effectively inexhaustible.
 *
 *      The vertex indirection also future-proofs identity: v1 list records already anticipate
 *      non-address records (ENS names, NFTs, DIDs), and an id registry can intern those later
 *      without changing the adjacency machinery.
 */
contract EFPCompressedGraphV203 {
    /// @dev Packed into a single storage slot.
    struct Edge {
        bool active;
        uint32 outIndex; // position of `toId` in _followingIds[fromId]
        uint32 inIndex; // position of `fromId` in _followerIds[toId]
        uint64 followedAt; // stint start; spare struct bits, still one slot
    }

    /// @notice Compact vertex id for an account; 0 means "never seen".
    mapping(address account => uint64) public idOf;

    /// @notice Reverse translation for ids handed out by this contract.
    mapping(uint64 id => address) public addressOf;

    uint64 private _nextId = 1;

    mapping(uint64 fromId => mapping(uint64 toId => Edge)) private _edges;
    mapping(uint64 id => uint64[]) private _followingIds;
    mapping(uint64 id => uint64[]) private _followerIds;

    /// @notice Emitted once per account on first interaction.
    event VertexRegistered(address indexed account, uint64 indexed id);

    /// @notice Canonical follow event.
    event Follow(address indexed follower, address indexed target);

    /// @notice Canonical unfollow event.
    event Unfollow(address indexed follower, address indexed target);

    /// @notice Creates the `msg.sender -> target` edge, interning both vertices if needed.
    function follow(address target) external {
        _follow(msg.sender, target);
    }

    /// @notice Removes the `msg.sender -> target` edge from both packed adjacency arrays.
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

    /// @return Number of vertex ids handed out so far.
    function totalVertices() external view returns (uint64) {
        return _nextId - 1;
    }

    /// @return True when the `from -> to` edge is active (false if either side is unregistered).
    function isFollowing(address from, address to) external view returns (bool) {
        uint64 fromId = idOf[from];
        uint64 toId = idOf[to];
        if (fromId == 0 || toId == 0) {
            return false;
        }
        return _edges[fromId][toId].active;
    }

    /// @return Start timestamp of the current `from -> to` follow stint (0 when not following).
    function followedAt(address from, address to) external view returns (uint256) {
        uint64 fromId = idOf[from];
        uint64 toId = idOf[to];
        if (fromId == 0 || toId == 0) {
            return 0;
        }
        return _edges[fromId][toId].followedAt;
    }

    /// @return Number of accounts `account` follows.
    function followingCount(address account) external view returns (uint256) {
        return _followingIds[idOf[account]].length;
    }

    /// @return Number of accounts following `account`.
    function followerCount(address account) external view returns (uint256) {
        return _followerIds[idOf[account]].length;
    }

    /// @return Outbound adjacency entry at `index`, translated back to an address.
    function followingAt(address account, uint256 index) external view returns (address) {
        return addressOf[_followingIds[idOf[account]][index]];
    }

    /// @return Inbound adjacency entry at `index`, translated back to an address.
    function followerAt(address account, uint256 index) external view returns (address) {
        return addressOf[_followerIds[idOf[account]][index]];
    }

    /**
     * @notice Bounded page of `account`'s followers starting at `cursor`, as addresses.
     * @return page Slice `[cursor, cursor + limit)` clamped to the array end.
     * @return nextCursor Cursor for the next page, or 0 when the array is exhausted.
     */
    function followersPage(address account, uint256 cursor, uint256 limit)
        external
        view
        returns (address[] memory page, uint256 nextCursor)
    {
        return _page(_followerIds[idOf[account]], cursor, limit);
    }

    /// @notice Bounded page of accounts `account` follows; same semantics as {followersPage}.
    function followingPage(address account, uint256 cursor, uint256 limit)
        external
        view
        returns (address[] memory page, uint256 nextCursor)
    {
        return _page(_followingIds[idOf[account]], cursor, limit);
    }

    /// @dev Interns `account`, assigning the next sequential id on first touch.
    function _vertexId(address account) internal returns (uint64 id) {
        id = idOf[account];
        if (id == 0) {
            id = _nextId;
            unchecked {
                _nextId = id + 1;
            }
            idOf[account] = id;
            addressOf[id] = account;
            emit VertexRegistered(account, id);
        }
    }

    function _follow(address from, address to) internal {
        require(to != address(0), "EFPCompressedGraphV203: zero target");
        require(to != from, "EFPCompressedGraphV203: self edge");

        uint64 fromId = _vertexId(from);
        uint64 toId = _vertexId(to);
        require(!_edges[fromId][toId].active, "EFPCompressedGraphV203: already following");

        uint32 outIndex = uint32(_followingIds[fromId].length);
        uint32 inIndex = uint32(_followerIds[toId].length);
        _followingIds[fromId].push(toId);
        _followerIds[toId].push(fromId);
        _edges[fromId][toId] =
            Edge({active: true, outIndex: outIndex, inIndex: inIndex, followedAt: uint64(block.timestamp)});

        emit Follow(from, to);
    }

    function _unfollow(address from, address to) internal {
        uint64 fromId = idOf[from];
        uint64 toId = idOf[to];
        Edge memory edge = _edges[fromId][toId];
        require(fromId != 0 && toId != 0 && edge.active, "EFPCompressedGraphV203: not following");

        _removeOutbound(fromId, edge.outIndex);
        _removeInbound(toId, edge.inIndex);
        delete _edges[fromId][toId];

        emit Unfollow(from, to);
    }

    /// @dev Swap-and-pop on `_followingIds[fromId]`, repairing the moved edge's `outIndex`.
    function _removeOutbound(uint64 fromId, uint32 index) internal {
        uint64[] storage list = _followingIds[fromId];
        uint256 lastIndex = list.length - 1;
        if (index != lastIndex) {
            uint64 movedId = list[lastIndex];
            list[index] = movedId;
            _edges[fromId][movedId].outIndex = index;
        }
        list.pop();
    }

    /// @dev Swap-and-pop on `_followerIds[toId]`, repairing the moved edge's `inIndex`.
    function _removeInbound(uint64 toId, uint32 index) internal {
        uint64[] storage list = _followerIds[toId];
        uint256 lastIndex = list.length - 1;
        if (index != lastIndex) {
            uint64 movedId = list[lastIndex];
            list[index] = movedId;
            _edges[movedId][toId].inIndex = index;
        }
        list.pop();
    }

    function _page(uint64[] storage list, uint256 cursor, uint256 limit)
        internal
        view
        returns (address[] memory page, uint256 nextCursor)
    {
        require(limit != 0, "EFPCompressedGraphV203: zero limit"); // limit 0 would loop the cursor protocol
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
            page[i - cursor] = addressOf[list[i]];
        }
        nextCursor = end == length ? 0 : end;
    }
}
