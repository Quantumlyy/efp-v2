// SPDX-License-Identifier: MIT
pragma solidity ^0.8.23;

import {ERC1155} from "@openzeppelin/contracts/token/ERC1155/ERC1155.sol";

/**
 * @title EFPFollowReceiptsV205
 * @notice Concept V205 — non-transferable ERC-1155 follow receipts. Each target address is a
 *         token id (`uint256(uint160(target))`); holding exactly one unit of a target's id means
 *         "I follow this target". Follow mints, unfollow burns, transfers and approvals are
 *         disabled (soulbound).
 *
 * @dev The standard buys composability: any ERC-1155-aware contract, indexer or wallet can answer
 *      `balanceOf(follower, targetId) == 1` membership checks (and batch them) without knowing
 *      anything about EFP. ERC-1155 alone gives no holder enumeration, so this variant also
 *      maintains an inbound holder list per id — the chat's "ERC-1155 + inbound holder list"
 *      flavor. That extra index is what makes writes converge toward graph-registry costs; the
 *      receipt model without it is only a point-query credential.
 */
contract EFPFollowReceiptsV205 is ERC1155 {
    /// @notice Number of receipts `account` currently holds (accounts it follows).
    mapping(address account => uint256) public followingCount;

    mapping(address target => address[]) private _followers;

    /// @dev Position + 1 of a follower in `_followers[target]`; 0 means absent.
    mapping(address target => mapping(address follower => uint256)) private _followerIndexPlus1;

    /// @notice Canonical follow event (alongside the standard's TransferSingle/TransferBatch).
    event Follow(address indexed follower, address indexed target);

    /// @notice Canonical unfollow event.
    event Unfollow(address indexed follower, address indexed target);

    constructor() ERC1155("") {}

    /// @return The ERC-1155 token id representing follows of `target`.
    function targetId(address target) public pure returns (uint256) {
        return uint256(uint160(target));
    }

    /// @return The target address a token id represents.
    function targetOf(uint256 id) public pure returns (address) {
        require(id <= type(uint160).max, "EFPFollowReceiptsV205: not a target id");
        return address(uint160(id));
    }

    /// @notice Mints the `target` receipt to `msg.sender` and records the holder.
    function follow(address target) external {
        _follow(msg.sender, target);
        _mint(msg.sender, targetId(target), 1, "");
    }

    /// @notice Burns `msg.sender`'s receipt for `target` and removes the holder record.
    function unfollow(address target) external {
        _unfollow(msg.sender, target);
        _burn(msg.sender, targetId(target), 1);
    }

    /// @notice Follows every entry of `targets` with a single ERC-1155 batch mint.
    function batchFollow(address[] calldata targets) external {
        uint256 len = targets.length;
        uint256[] memory ids = new uint256[](len);
        uint256[] memory values = new uint256[](len);
        for (uint256 i = 0; i < len; i++) {
            _follow(msg.sender, targets[i]);
            ids[i] = targetId(targets[i]);
            values[i] = 1;
        }
        _mintBatch(msg.sender, ids, values, "");
    }

    /// @notice Unfollows every entry of `targets` with a single ERC-1155 batch burn.
    function batchUnfollow(address[] calldata targets) external {
        uint256 len = targets.length;
        uint256[] memory ids = new uint256[](len);
        uint256[] memory values = new uint256[](len);
        for (uint256 i = 0; i < len; i++) {
            _unfollow(msg.sender, targets[i]);
            ids[i] = targetId(targets[i]);
            values[i] = 1;
        }
        _burnBatch(msg.sender, ids, values);
    }

    /// @return True when `from` holds the receipt for `to`.
    function isFollowing(address from, address to) external view returns (bool) {
        return balanceOf(from, targetId(to)) == 1;
    }

    /// @return Number of receipt holders (followers) for `target`.
    function followerCount(address target) external view returns (uint256) {
        return _followers[target].length;
    }

    /// @return Holder of `target`'s receipt at `index` (order unstable under churn).
    function followerAt(address target, uint256 index) external view returns (address) {
        return _followers[target][index];
    }

    /**
     * @notice Bounded page of `target`'s receipt holders starting at `cursor`.
     * @return page Slice `[cursor, cursor + limit)` clamped to the set end.
     * @return nextCursor Cursor for the next page, or 0 when exhausted.
     */
    function followersPage(address target, uint256 cursor, uint256 limit)
        external
        view
        returns (address[] memory page, uint256 nextCursor)
    {
        require(limit != 0, "EFPFollowReceiptsV205: zero limit"); // limit 0 would loop the cursor protocol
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

    /// @notice Approvals are pointless on a soulbound token; disabled to avoid phishing surface.
    function setApprovalForAll(address, bool) public pure override {
        revert("EFPFollowReceiptsV205: approvals disabled");
    }

    /// @dev Soulbound enforcement: only mints (`from == 0`) and burns (`to == 0`) may move units.
    function _update(address from, address to, uint256[] memory ids, uint256[] memory values) internal override {
        require(from == address(0) || to == address(0), "EFPFollowReceiptsV205: soulbound");
        super._update(from, to, ids, values);
    }

    /// @dev Pre-mint bookkeeping: validity checks, duplicate guard, holder list, counts, event.
    function _follow(address from, address to) internal {
        require(to != address(0), "EFPFollowReceiptsV205: zero target");
        require(to != from, "EFPFollowReceiptsV205: self edge");
        require(_followerIndexPlus1[to][from] == 0, "EFPFollowReceiptsV205: already following");

        _followers[to].push(from);
        _followerIndexPlus1[to][from] = _followers[to].length;
        unchecked {
            followingCount[from]++;
        }
        emit Follow(from, to);
    }

    /// @dev Pre-burn bookkeeping: existence check, swap-and-pop holder removal, counts, event.
    function _unfollow(address from, address to) internal {
        uint256 indexPlus1 = _followerIndexPlus1[to][from];
        require(indexPlus1 != 0, "EFPFollowReceiptsV205: not following");

        address[] storage list = _followers[to];
        uint256 index = indexPlus1 - 1;
        uint256 lastIndex = list.length - 1;
        if (index != lastIndex) {
            address moved = list[lastIndex];
            list[index] = moved;
            _followerIndexPlus1[to][moved] = indexPlus1;
        }
        list.pop();
        delete _followerIndexPlus1[to][from];
        unchecked {
            followingCount[from]--;
        }
        emit Unfollow(from, to);
    }
}
