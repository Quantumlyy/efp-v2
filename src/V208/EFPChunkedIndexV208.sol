// SPDX-License-Identifier: MIT
pragma solidity ^0.8.23;

/**
 * @title EFPChunkedIndexV208
 * @notice Concept V208 — chunked append-only reverse index with an active bitmap. Followers are
 *         appended to a permanent per-target log; one bit per log entry says whether that edge is
 *         currently active. Unfollow clears a bit instead of moving array elements, and a
 *         refollow re-sets the same bit — the original chronological position is kept.
 *
 * @dev The tradeoff inverse of V202: chronological order is preserved and deletion is cheap and
 *      O(1) with no element moves, but pages may contain holes — `followersPage` bounds the
 *      *scan window* with `limit`, so a page can return fewer entries than `limit`. Follower
 *      positions are permanent (`positionOf` is assigned once per follower per target).
 *
 *      Outbound state is intentionally V201-style (count only, events for enumeration): this
 *      concept isolates the *inbound* storage design, which is where the chat's
 *      large-account/churn concerns live.
 */
contract EFPChunkedIndexV208 {
    /// @notice Next log sequence number for `target` (== total entries ever appended).
    mapping(address target => uint256) public followerAppendCursor;

    /// @notice Number of currently-active followers of `target`.
    mapping(address target => uint256) public activeFollowerCount;

    /// @notice Active bitmap word for `target`; bit `seq % 256` of word `seq / 256`.
    mapping(address target => mapping(uint256 word => uint256)) public activeBitmap;

    /// @notice Permanent log position + 1 of `follower` in `target`'s log; 0 means "never followed".
    mapping(address target => mapping(address follower => uint256)) public positionOf;

    /// @notice Number of accounts `account` currently follows (outbound is count + events only).
    mapping(address account => uint256) public followingCount;

    /// @dev Packed log entry: bits 0..159 follower address, bits 160..255 first-follow timestamp.
    ///      The 12 spare bytes beside the address make `firstFollowedAt` free.
    mapping(address target => mapping(uint256 seq => uint256)) private _followerLog;

    /// @notice Canonical follow event.
    event Follow(address indexed follower, address indexed target);

    /// @notice Canonical unfollow event.
    event Unfollow(address indexed follower, address indexed target);

    /// @notice Activates the `msg.sender -> target` edge (appending to the log on first follow).
    function follow(address target) external {
        _follow(msg.sender, target);
    }

    /// @notice Deactivates the `msg.sender -> target` edge; the log entry is kept forever.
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

    /// @return True when `from`'s log entry for `to` exists and its active bit is set.
    function isFollowing(address from, address to) external view returns (bool) {
        uint256 positionPlus1 = positionOf[to][from];
        if (positionPlus1 == 0) {
            return false;
        }
        return _isActive(to, positionPlus1 - 1);
    }

    /// @return Number of currently-active followers of `target` (alias of {activeFollowerCount}).
    function followerCount(address target) external view returns (uint256) {
        return activeFollowerCount[target];
    }

    /// @return The follower recorded at log position `seq` (regardless of active state).
    function followerAtSeq(address target, uint256 seq) external view returns (address) {
        return address(uint160(_followerLog[target][seq]));
    }

    /**
     * @notice Timestamp of `follower`'s FIRST-ever follow of `target`; 0 when no history exists.
     * @dev Permanent, like the log itself: unfollow and refollow never change it, matching this
     *      design's chronological-identity model. The *current* stint start is an indexer
     *      question here (events), unlike V201/V202 which track it onchain.
     */
    function firstFollowedAt(address target, address follower) external view returns (uint256) {
        uint256 positionPlus1 = positionOf[target][follower];
        if (positionPlus1 == 0) {
            return 0;
        }
        return _followerLog[target][positionPlus1 - 1] >> 160;
    }

    /// @return True when log position `seq` of `target` is currently active.
    function isActiveAt(address target, uint256 seq) external view returns (bool) {
        return _isActive(target, seq);
    }

    /**
     * @notice Scans log positions `[cursor, cursor + limit)` and returns the active followers in
     *         chronological (first-follow) order.
     * @dev `limit` bounds the scan window, not the result size — holes mean a page can carry
     *      fewer than `limit` entries. Keep paging until `nextCursor == 0`.
     * @return page Active followers found in the scanned window.
     * @return nextCursor Next scan cursor, or 0 when the log is exhausted.
     */
    function followersPage(address target, uint256 cursor, uint256 limit)
        external
        view
        returns (address[] memory page, uint256 nextCursor)
    {
        require(limit != 0, "EFPChunkedIndexV208: zero limit"); // limit 0 would return nextCursor == cursor forever
        uint256 end = followerAppendCursor[target];
        if (cursor >= end) {
            return (new address[](0), 0);
        }
        uint256 scanEnd = cursor + limit;
        if (scanEnd > end) {
            scanEnd = end;
        }

        page = new address[](scanEnd - cursor);
        uint256 found = 0;
        for (uint256 seq = cursor; seq < scanEnd; seq++) {
            if (_isActive(target, seq)) {
                page[found] = address(uint160(_followerLog[target][seq]));
                found++;
            }
        }
        // Trim the over-allocated array to the number of active entries found.
        assembly {
            mstore(page, found)
        }
        nextCursor = scanEnd == end ? 0 : scanEnd;
    }

    function _follow(address from, address to) internal {
        require(to != address(0), "EFPChunkedIndexV208: zero target");
        require(to != from, "EFPChunkedIndexV208: self edge");

        uint256 positionPlus1 = positionOf[to][from];
        if (positionPlus1 == 0) {
            // First-ever follow: append a permanent log entry.
            uint256 seq = followerAppendCursor[to];
            unchecked {
                followerAppendCursor[to] = seq + 1;
            }
            _followerLog[to][seq] = uint256(uint160(from)) | (uint256(uint96(block.timestamp)) << 160);
            positionOf[to][from] = seq + 1;
            _setActive(to, seq);
        } else {
            // Refollow: re-activate the original slot, preserving chronological position.
            uint256 seq = positionPlus1 - 1;
            require(!_isActive(to, seq), "EFPChunkedIndexV208: already following");
            _setActive(to, seq);
        }

        unchecked {
            activeFollowerCount[to]++;
            followingCount[from]++;
        }
        emit Follow(from, to);
    }

    function _unfollow(address from, address to) internal {
        uint256 positionPlus1 = positionOf[to][from];
        require(positionPlus1 != 0, "EFPChunkedIndexV208: not following");
        uint256 seq = positionPlus1 - 1;
        require(_isActive(to, seq), "EFPChunkedIndexV208: not following");

        activeBitmap[to][seq >> 8] &= ~(uint256(1) << (seq & 0xff));
        unchecked {
            activeFollowerCount[to]--;
            followingCount[from]--;
        }
        emit Unfollow(from, to);
    }

    function _setActive(address target, uint256 seq) internal {
        activeBitmap[target][seq >> 8] |= uint256(1) << (seq & 0xff);
    }

    function _isActive(address target, uint256 seq) internal view returns (bool) {
        return activeBitmap[target][seq >> 8] & (uint256(1) << (seq & 0xff)) != 0;
    }
}
