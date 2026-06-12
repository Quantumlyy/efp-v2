// SPDX-License-Identifier: MIT
pragma solidity ^0.8.23;

import {IEFPGraphResolverV207} from "./IEFPGraphResolverV207.sol";

/**
 * @title EFPCanonicalResolverV207
 * @notice The protocol-operated default resolver for V207: a stateful dual-adjacency graph that
 *         answers {IEFPGraphResolverV207} reads with canonical truth. Only the registry that
 *         deployed it may record writes, so the canonical graph cannot fragment.
 *
 * @dev Storage model is the V202 dual-array shape (edge record + outbound/inbound arrays with
 *      swap-and-pop removal). Consumers who must not be fooled by an account's custom resolver
 *      read this contract directly instead of the registry's routed views.
 */
contract EFPCanonicalResolverV207 is IEFPGraphResolverV207 {
    /// @notice Registry allowed to record writes into the canonical graph.
    address public immutable registry;

    /// @dev Packed into a single storage slot.
    struct Edge {
        bool active;
        uint32 outIndex; // position of `to` in _following[from]
        uint32 inIndex; // position of `from` in _followers[to]
        uint64 followedAt; // stint start; spare struct bits, still one slot
    }

    mapping(address from => mapping(address to => Edge)) private _edges;
    mapping(address account => address[]) private _following;
    mapping(address account => address[]) private _followers;

    constructor(address registry_) {
        registry = registry_;
    }

    modifier onlyRegistry() {
        require(msg.sender == registry, "EFPCanonicalResolverV207: not registry");
        _;
    }

    /// @notice Records `from -> to` in the canonical graph. Registry-only.
    function recordFollow(address from, address to) external onlyRegistry {
        require(to != address(0), "EFPCanonicalResolverV207: zero target");
        require(to != from, "EFPCanonicalResolverV207: self edge");
        require(!_edges[from][to].active, "EFPCanonicalResolverV207: already following");

        uint32 outIndex = uint32(_following[from].length);
        uint32 inIndex = uint32(_followers[to].length);
        _following[from].push(to);
        _followers[to].push(from);
        _edges[from][to] =
            Edge({active: true, outIndex: outIndex, inIndex: inIndex, followedAt: uint64(block.timestamp)});
    }

    /// @notice Removes `from -> to` from the canonical graph. Registry-only.
    function recordUnfollow(address from, address to) external onlyRegistry {
        Edge memory edge = _edges[from][to];
        require(edge.active, "EFPCanonicalResolverV207: not following");

        _removeOutbound(from, edge.outIndex);
        _removeInbound(to, edge.inIndex);
        delete _edges[from][to];
    }

    /// @return Start timestamp of the current `from -> to` follow stint (0 when not following).
    /// @dev Canonical-resolver extra beyond {IEFPGraphResolverV207}.
    function followedAt(address from, address to) external view returns (uint256) {
        return _edges[from][to].followedAt;
    }

    /// @inheritdoc IEFPGraphResolverV207
    function isFollowing(address from, address to) external view override returns (bool) {
        return _edges[from][to].active;
    }

    /// @inheritdoc IEFPGraphResolverV207
    function followerCount(address target) external view override returns (uint256) {
        return _followers[target].length;
    }

    /// @inheritdoc IEFPGraphResolverV207
    function followingCount(address account) external view override returns (uint256) {
        return _following[account].length;
    }

    /// @inheritdoc IEFPGraphResolverV207
    function followerAt(address target, uint256 index) external view override returns (address) {
        return _followers[target][index];
    }

    /// @inheritdoc IEFPGraphResolverV207
    function followingAt(address account, uint256 index) external view override returns (address) {
        return _following[account][index];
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
}
