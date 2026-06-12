// SPDX-License-Identifier: MIT
pragma solidity ^0.8.23;

/**
 * @title EFPGraphKernelV206
 * @notice Concept V206 — a generic directed-relationship graph kernel. EFP "follow" stops being
 *         the protocol and becomes one namespace inside a broader primitive:
 *         `edge = (namespace, fromVertex, toVertex, data)`. Block/mute/top8 stop being string
 *         tags with special counting rules and become first-class namespaces.
 *
 * @dev Vertices are `bytes32` so the kernel is not married to addresses forever (ENS nodes, NFTs,
 *      DIDs can be interned later); writers are authorized as their own address-vertex.
 *
 *      The chat's key cost insight is encoded in the promoted/unpromoted split:
 *      - **Promoted namespaces** (FOLLOW, BLOCK, MUTE, TOP8) maintain dual adjacency indexes —
 *        full graph-registry write cost, native enumeration.
 *      - **Unpromoted namespaces** (any other bytes32) store only the edge payload — cheap point
 *        queries + events, no enumeration. Arbitrary app relationships never blow up storage.
 *
 *      `setEdge` is an upsert (payload updates don't reindex); the `follow` sugar adds the strict
 *      duplicate check the other concept variants share. A production kernel would meter or
 *      govern namespace promotion; here the promoted set is fixed at compile time.
 */
contract EFPGraphKernelV206 {
    bytes32 public constant NS_FOLLOW = keccak256("FOLLOW");
    bytes32 public constant NS_BLOCK = keccak256("BLOCK");
    bytes32 public constant NS_MUTE = keccak256("MUTE");
    bytes32 public constant NS_TOP8 = keccak256("TOP8");

    /// @notice Edge payload for `namespace, from, to`; 0 means "no edge".
    mapping(bytes32 namespace => mapping(bytes32 from => mapping(bytes32 to => uint256))) public edgeData;

    // Adjacency indexes, maintained for promoted namespaces only.
    mapping(bytes32 namespace => mapping(bytes32 vertex => bytes32[])) private _outEdges;
    mapping(bytes32 namespace => mapping(bytes32 vertex => bytes32[])) private _inEdges;
    mapping(bytes32 namespace => mapping(bytes32 from => mapping(bytes32 to => uint256))) private _outIndexPlus1;
    mapping(bytes32 namespace => mapping(bytes32 from => mapping(bytes32 to => uint256))) private _inIndexPlus1;

    /// @notice Canonical edge-write event; `EdgeSet` with NS_FOLLOW *is* the follow event.
    event EdgeSet(bytes32 indexed namespace, bytes32 indexed from, bytes32 indexed to, uint256 data);

    /// @notice Canonical edge-removal event.
    event EdgeCleared(bytes32 indexed namespace, bytes32 indexed from, bytes32 indexed to);

    /// @return True for the compile-time set of namespaces that maintain adjacency indexes.
    function isPromoted(bytes32 namespace) public pure returns (bool) {
        return namespace == NS_FOLLOW || namespace == NS_BLOCK || namespace == NS_MUTE || namespace == NS_TOP8;
    }

    /// @return The vertex encoding of an address.
    function addressVertex(address account) public pure returns (bytes32) {
        return bytes32(uint256(uint160(account)));
    }

    /// @return The address encoded by an address-vertex.
    function vertexAddress(bytes32 vertex) public pure returns (address) {
        require(uint256(vertex) <= type(uint160).max, "EFPGraphKernelV206: not an address vertex");
        return address(uint160(uint256(vertex)));
    }

    /**
     * @notice Upserts the edge `(namespace, msg.sender's vertex, to)` with payload `data`.
     * @dev New edges in promoted namespaces are appended to both adjacency indexes; payload
     *      updates on existing edges touch only the data slot.
     */
    function setEdge(bytes32 namespace, bytes32 to, uint256 data) external {
        _setEdge(namespace, addressVertex(msg.sender), to, data);
    }

    /// @notice Clears the edge `(namespace, msg.sender's vertex, to)`.
    function clearEdge(bytes32 namespace, bytes32 to) external {
        _clearEdge(namespace, addressVertex(msg.sender), to);
    }

    /// @notice Strict follow sugar over NS_FOLLOW. The payload is the follow timestamp, which
    ///         doubles as the stint marker (nonzero == edge exists) at no extra storage cost.
    function follow(address target) external {
        _followStrict(msg.sender, target);
    }

    /// @notice Clears the NS_FOLLOW edge to `target`.
    function unfollow(address target) external {
        _clearEdge(NS_FOLLOW, addressVertex(msg.sender), addressVertex(target));
    }

    /// @notice Follows every entry of `targets` in one transaction.
    function batchFollow(address[] calldata targets) external {
        uint256 len = targets.length;
        for (uint256 i = 0; i < len; i++) {
            _followStrict(msg.sender, targets[i]);
        }
    }

    /// @notice Unfollows every entry of `targets` in one transaction.
    function batchUnfollow(address[] calldata targets) external {
        bytes32 from = addressVertex(msg.sender);
        uint256 len = targets.length;
        for (uint256 i = 0; i < len; i++) {
            _clearEdge(NS_FOLLOW, from, addressVertex(targets[i]));
        }
    }

    /// @return True when the edge `(namespace, from, to)` exists (payload nonzero).
    function hasEdge(bytes32 namespace, bytes32 from, bytes32 to) public view returns (bool) {
        return edgeData[namespace][from][to] != 0;
    }

    /// @return Outbound edge count of `vertex` in `namespace` (0 for unpromoted namespaces).
    function outDegree(bytes32 namespace, bytes32 vertex) public view returns (uint256) {
        return _outEdges[namespace][vertex].length;
    }

    /// @return Inbound edge count of `vertex` in `namespace` (0 for unpromoted namespaces).
    function inDegree(bytes32 namespace, bytes32 vertex) public view returns (uint256) {
        return _inEdges[namespace][vertex].length;
    }

    /// @return Target vertex of `vertex`'s outbound edge at `index` (order unstable under churn).
    function outEdgeAt(bytes32 namespace, bytes32 vertex, uint256 index) public view returns (bytes32) {
        return _outEdges[namespace][vertex][index];
    }

    /// @return Source vertex of `vertex`'s inbound edge at `index` (order unstable under churn).
    function inEdgeAt(bytes32 namespace, bytes32 vertex, uint256 index) public view returns (bytes32) {
        return _inEdges[namespace][vertex][index];
    }

    /// @return True when `from` follows `to` (NS_FOLLOW point query).
    function isFollowing(address from, address to) external view returns (bool) {
        return hasEdge(NS_FOLLOW, addressVertex(from), addressVertex(to));
    }

    /// @return Start timestamp of the current `from -> to` follow stint (the FOLLOW payload;
    ///         0 when not following).
    /// @dev SELF-ASSERTED: `setEdge` is a generic upsert into the same slot, so an account can
    ///      write any nonzero payload over its own outgoing edges. Treat this as account-claimed
    ///      data; V201/V202 stamp timestamps protocol-side for consumers that need trust.
    function followedAt(address from, address to) external view returns (uint256) {
        return edgeData[NS_FOLLOW][addressVertex(from)][addressVertex(to)];
    }

    /// @return Number of accounts `account` follows.
    function followingCount(address account) external view returns (uint256) {
        return outDegree(NS_FOLLOW, addressVertex(account));
    }

    /// @return Number of accounts following `account`.
    function followerCount(address account) external view returns (uint256) {
        return inDegree(NS_FOLLOW, addressVertex(account));
    }

    /// @return Account `account` follows at `index`, translated to an address.
    function followingAt(address account, uint256 index) external view returns (address) {
        return vertexAddress(outEdgeAt(NS_FOLLOW, addressVertex(account), index));
    }

    /// @return Follower of `account` at `index`, translated to an address.
    function followerAt(address account, uint256 index) external view returns (address) {
        return vertexAddress(inEdgeAt(NS_FOLLOW, addressVertex(account), index));
    }

    /// @dev Sugar-level strictness: the kernel upserts, but follows must not double-count.
    function _followStrict(address from, address target) internal {
        bytes32 fromVertex = addressVertex(from);
        bytes32 toVertex = addressVertex(target);
        require(edgeData[NS_FOLLOW][fromVertex][toVertex] == 0, "EFPGraphKernelV206: already following");
        _setEdge(NS_FOLLOW, fromVertex, toVertex, block.timestamp);
    }

    function _setEdge(bytes32 namespace, bytes32 from, bytes32 to, uint256 data) internal {
        require(data != 0, "EFPGraphKernelV206: zero data");
        require(to != bytes32(0), "EFPGraphKernelV206: zero vertex");
        require(to != from, "EFPGraphKernelV206: self edge");

        if (edgeData[namespace][from][to] == 0 && isPromoted(namespace)) {
            _outEdges[namespace][from].push(to);
            _outIndexPlus1[namespace][from][to] = _outEdges[namespace][from].length;
            _inEdges[namespace][to].push(from);
            _inIndexPlus1[namespace][to][from] = _inEdges[namespace][to].length;
        }
        edgeData[namespace][from][to] = data;

        emit EdgeSet(namespace, from, to, data);
    }

    function _clearEdge(bytes32 namespace, bytes32 from, bytes32 to) internal {
        require(edgeData[namespace][from][to] != 0, "EFPGraphKernelV206: no edge");

        if (isPromoted(namespace)) {
            _removeOutbound(namespace, from, to);
            _removeInbound(namespace, from, to);
        }
        delete edgeData[namespace][from][to];

        emit EdgeCleared(namespace, from, to);
    }

    /// @dev Swap-and-pop on the outbound index, repairing the moved entry's position record.
    function _removeOutbound(bytes32 namespace, bytes32 from, bytes32 to) internal {
        bytes32[] storage list = _outEdges[namespace][from];
        uint256 indexPlus1 = _outIndexPlus1[namespace][from][to];
        uint256 index = indexPlus1 - 1;
        uint256 lastIndex = list.length - 1;
        if (index != lastIndex) {
            bytes32 moved = list[lastIndex];
            list[index] = moved;
            _outIndexPlus1[namespace][from][moved] = indexPlus1;
        }
        list.pop();
        delete _outIndexPlus1[namespace][from][to];
    }

    /// @dev Swap-and-pop on the inbound index, repairing the moved entry's position record.
    function _removeInbound(bytes32 namespace, bytes32 from, bytes32 to) internal {
        bytes32[] storage list = _inEdges[namespace][to];
        uint256 indexPlus1 = _inIndexPlus1[namespace][to][from];
        uint256 index = indexPlus1 - 1;
        uint256 lastIndex = list.length - 1;
        if (index != lastIndex) {
            bytes32 moved = list[lastIndex];
            list[index] = moved;
            _inIndexPlus1[namespace][to][moved] = indexPlus1;
        }
        list.pop();
        delete _inIndexPlus1[namespace][to][from];
    }
}
