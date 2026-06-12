// SPDX-License-Identifier: MIT
pragma solidity ^0.8.23;

/**
 * @title EFPInboundShardV204
 * @notice Inbound (follower) store for one shard of the V204 sharded graph. Holds the
 *         target-indexed follower sets for every target that routes to this shard; only the
 *         registry that deployed it may write.
 *
 * @dev Shards keep their own `follower -> index` bookkeeping so swap-and-pop removal never needs
 *      a call back into the registry. Reads are public — consumers may query a shard directly
 *      (cheaper) or go through the registry's routed views (simpler).
 */
contract EFPInboundShardV204 {
    /// @notice Registry allowed to mutate this shard.
    address public immutable registry;

    mapping(address target => address[]) private _followers;

    /// @dev Position + 1 of a follower in `_followers[target]`; 0 means absent.
    mapping(address target => mapping(address follower => uint256)) private _indexPlus1;

    constructor(address registry_) {
        registry = registry_;
    }

    modifier onlyRegistry() {
        require(msg.sender == registry, "EFPInboundShardV204: not registry");
        _;
    }

    /// @notice Appends `follower` to `target`'s follower set. Registry-only.
    function addFollower(address target, address follower) external onlyRegistry {
        require(_indexPlus1[target][follower] == 0, "EFPInboundShardV204: already present");
        _followers[target].push(follower);
        _indexPlus1[target][follower] = _followers[target].length;
    }

    /// @notice Removes `follower` from `target`'s follower set via swap-and-pop. Registry-only.
    function removeFollower(address target, address follower) external onlyRegistry {
        uint256 indexPlus1 = _indexPlus1[target][follower];
        require(indexPlus1 != 0, "EFPInboundShardV204: not present");

        address[] storage list = _followers[target];
        uint256 index = indexPlus1 - 1;
        uint256 lastIndex = list.length - 1;
        if (index != lastIndex) {
            address moved = list[lastIndex];
            list[index] = moved;
            _indexPlus1[target][moved] = indexPlus1;
        }
        list.pop();
        delete _indexPlus1[target][follower];
    }

    /// @return True when `follower` is in `target`'s follower set.
    function hasFollower(address target, address follower) external view returns (bool) {
        return _indexPlus1[target][follower] != 0;
    }

    /// @return Number of followers stored for `target` on this shard.
    function followerCount(address target) external view returns (uint256) {
        return _followers[target].length;
    }

    /// @return Follower at `index` (order unstable under churn).
    function followerAt(address target, uint256 index) external view returns (address) {
        return _followers[target][index];
    }

    /**
     * @notice Bounded page of `target`'s followers starting at `cursor`.
     * @return page Slice `[cursor, cursor + limit)` clamped to the array end.
     * @return nextCursor Cursor for the next page, or 0 when the array is exhausted.
     */
    function followersPage(address target, uint256 cursor, uint256 limit)
        external
        view
        returns (address[] memory page, uint256 nextCursor)
    {
        require(limit != 0, "EFPInboundShardV204: zero limit"); // limit 0 would loop the cursor protocol
        address[] storage list = _followers[target];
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
