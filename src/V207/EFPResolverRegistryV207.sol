// SPDX-License-Identifier: MIT
pragma solidity ^0.8.23;

import {EFPCanonicalResolverV207} from "./EFPCanonicalResolverV207.sol";
import {IEFPGraphResolverV207} from "./IEFPGraphResolverV207.sol";

/**
 * @title EFPResolverRegistryV207
 * @notice Concept V207 — ENS-style registry/resolver split for social-graph state. The registry
 *         is the stable address apps integrate: it accepts writes (forwarding them into the
 *         canonical resolver it deployed) and routes reads through each account's chosen
 *         resolver, defaulting to the canonical one.
 *
 * @dev Routing rule: queries are answered by the resolver of the account the query is *about* —
 *      outbound claims (`isFollowing(from, to)`, `followingCount(from)`) route via `from`'s
 *      resolver; inbound queries (`followerCount(target)`) via `target`'s resolver.
 *
 *      This split buys interface stability and per-account extensibility (custom, zk, bridged
 *      resolvers), not gas: every write pays an extra call hop into the canonical resolver, and
 *      routed reads pay a registry lookup + external call. Custom resolvers can lie about their
 *      own account's view — consumers needing canonical truth read {canonicalResolver} directly.
 */
contract EFPResolverRegistryV207 {
    /// @notice Protocol-operated source of truth; deployed and exclusively written by this registry.
    EFPCanonicalResolverV207 public immutable canonicalResolver;

    /// @notice Per-account resolver override; address(0) means "use the canonical resolver".
    mapping(address account => address) public resolverOf;

    /// @notice Canonical follow event (the registry is the single write entry point).
    event Follow(address indexed follower, address indexed target);

    /// @notice Canonical unfollow event.
    event Unfollow(address indexed follower, address indexed target);

    /// @notice Emitted when an account changes its read resolver.
    event ResolverSet(address indexed account, address resolver);

    constructor() {
        canonicalResolver = new EFPCanonicalResolverV207(address(this));
    }

    /// @notice Sets `msg.sender`'s read resolver; address(0) resets to the canonical resolver.
    function setResolver(address resolver) external {
        resolverOf[msg.sender] = resolver;
        emit ResolverSet(msg.sender, resolver);
    }

    /// @return The resolver answering reads about `account`.
    function resolverFor(address account) public view returns (IEFPGraphResolverV207) {
        address resolver = resolverOf[account];
        return
            resolver == address(0) ? IEFPGraphResolverV207(address(canonicalResolver)) : IEFPGraphResolverV207(resolver);
    }

    /// @notice Records `msg.sender -> target` in the canonical resolver.
    function follow(address target) external {
        canonicalResolver.recordFollow(msg.sender, target);
        emit Follow(msg.sender, target);
    }

    /// @notice Removes `msg.sender -> target` from the canonical resolver.
    function unfollow(address target) external {
        canonicalResolver.recordUnfollow(msg.sender, target);
        emit Unfollow(msg.sender, target);
    }

    /// @notice Follows every entry of `targets` in one transaction.
    function batchFollow(address[] calldata targets) external {
        uint256 len = targets.length;
        for (uint256 i = 0; i < len; i++) {
            canonicalResolver.recordFollow(msg.sender, targets[i]);
            emit Follow(msg.sender, targets[i]);
        }
    }

    /// @notice Unfollows every entry of `targets` in one transaction.
    function batchUnfollow(address[] calldata targets) external {
        uint256 len = targets.length;
        for (uint256 i = 0; i < len; i++) {
            canonicalResolver.recordUnfollow(msg.sender, targets[i]);
            emit Unfollow(msg.sender, targets[i]);
        }
    }

    /// @return `from`'s outbound claim about `to`, answered by `from`'s resolver.
    function isFollowing(address from, address to) external view returns (bool) {
        return resolverFor(from).isFollowing(from, to);
    }

    /// @return Follower count of `target`, answered by `target`'s resolver.
    function followerCount(address target) external view returns (uint256) {
        return resolverFor(target).followerCount(target);
    }

    /// @return Following count of `account`, answered by `account`'s resolver.
    function followingCount(address account) external view returns (uint256) {
        return resolverFor(account).followingCount(account);
    }

    /// @return Follower of `target` at `index`, answered by `target`'s resolver.
    function followerAt(address target, uint256 index) external view returns (address) {
        return resolverFor(target).followerAt(target, index);
    }

    /// @return Account `account` follows at `index`, answered by `account`'s resolver.
    function followingAt(address account, uint256 index) external view returns (address) {
        return resolverFor(account).followingAt(account, index);
    }
}
