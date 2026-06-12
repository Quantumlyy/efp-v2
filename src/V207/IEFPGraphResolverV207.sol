// SPDX-License-Identifier: MIT
pragma solidity ^0.8.23;

/**
 * @title IEFPGraphResolverV207
 * @notice Stable contract-facing read ABI for V207 graph resolvers. Consumers code against this
 *         interface; the registry decides which resolver answers for which account.
 *
 * @dev Mirrors the ENS registry/resolver split: the interface is the durable surface, storage
 *      strategies behind it can evolve (canonical graph, sharded resolver, zk/private resolver,
 *      bridged L2 resolver, ...). Synchronous onchain composability requires the resolver to be
 *      stateful on the same chain — CCIP-read style resolvers cannot answer contract calls.
 */
interface IEFPGraphResolverV207 {
    /// @return True when `from` follows `to` according to this resolver.
    function isFollowing(address from, address to) external view returns (bool);

    /// @return Number of followers this resolver reports for `target`.
    function followerCount(address target) external view returns (uint256);

    /// @return Number of accounts this resolver reports `account` as following.
    function followingCount(address account) external view returns (uint256);

    /// @return Follower of `target` at `index`.
    function followerAt(address target, uint256 index) external view returns (address);

    /// @return Account `account` follows at `index`.
    function followingAt(address account, uint256 index) external view returns (address);
}
