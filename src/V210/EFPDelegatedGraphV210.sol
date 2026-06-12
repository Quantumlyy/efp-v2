// SPDX-License-Identifier: MIT
pragma solidity ^0.8.23;

import {EFPDelegationRegistryV210} from "./EFPDelegationRegistryV210.sol";

/**
 * @title EFPDelegatedGraphV210
 * @notice Concept V210 (part 2) — a follow graph whose every write can be performed either by
 *         the account itself or by an operator the account approved in
 *         {EFPDelegationRegistryV210}. Combined with the registry's signature-based approval,
 *         this gives apps the full gasless UX: the user signs once, the app transacts for them.
 *
 * @dev Storage is a deliberately slim V201-style edge mapping (flags word + raw counters) so
 *      the delegation overhead is easy to read in the gas bench: each write adds exactly one
 *      external `hasRoles` staticcall versus V201. The pattern composes with ANY of the other
 *      concept graphs — they would expose the same `*For` surface and consult the same registry.
 *      Events carry the executing operator so indexers can attribute delegated writes.
 */
contract EFPDelegatedGraphV210 {
    uint256 public constant FLAG_FOLLOW = 1 << 0;
    uint256 public constant FLAG_BLOCK = 1 << 1;
    uint256 public constant FLAG_MUTE = 1 << 2;

    // Mirrors of the registry's role bits (asserted equal in tests).
    uint256 public constant ROLE_FOLLOW = 1 << 0;
    uint256 public constant ROLE_UNFOLLOW = 1 << 1;
    uint256 public constant ROLE_FLAGS = 1 << 2;

    /// @notice Approval registry consulted for every delegated write.
    EFPDelegationRegistryV210 public immutable delegation;

    /// @notice Packed relationship flags for the directed pair `from -> to`.
    mapping(address from => mapping(address to => uint256)) public edgeFlags;

    /// @notice Raw follower tally (see V201 for the effective/v1-definition layer).
    mapping(address account => uint256) public followerCount;

    /// @notice Raw following tally.
    mapping(address account => uint256) public followingCount;

    /// @notice Canonical follow event; `operator` attributes delegated writes for indexers.
    event Follow(address indexed follower, address indexed target, address operator);

    /// @notice Canonical unfollow event.
    event Unfollow(address indexed follower, address indexed target, address operator);

    /// @notice Emitted on block/mute changes with the resulting full flags word.
    event EdgeFlagsUpdated(address indexed from, address indexed to, uint256 flags, address operator);

    constructor(address delegation_) {
        delegation = EFPDelegationRegistryV210(delegation_);
    }

    /// @dev Account itself always passes; otherwise the registry must report every role bit.
    modifier onlyAuthorized(address account, uint256 roles) {
        require(delegation.hasRoles(account, msg.sender, roles), "EFPDelegatedGraphV210: not authorized");
        _;
    }

    // ------------------------------------------------------------------ self entry points

    /// @notice Follows `target` as `msg.sender`.
    function follow(address target) external {
        _follow(msg.sender, target);
    }

    /// @notice Unfollows `target` as `msg.sender`.
    function unfollow(address target) external {
        _unfollow(msg.sender, target);
    }

    /// @notice Follows every entry of `targets` as `msg.sender`.
    function batchFollow(address[] calldata targets) external {
        uint256 len = targets.length;
        for (uint256 i = 0; i < len; i++) {
            _follow(msg.sender, targets[i]);
        }
    }

    /// @notice Unfollows every entry of `targets` as `msg.sender`.
    function batchUnfollow(address[] calldata targets) external {
        uint256 len = targets.length;
        for (uint256 i = 0; i < len; i++) {
            _unfollow(msg.sender, targets[i]);
        }
    }

    /// @notice Sets or clears the block flag as `msg.sender`.
    function setBlocked(address target, bool blocked) external {
        _setFlag(msg.sender, target, FLAG_BLOCK, blocked);
    }

    /// @notice Sets or clears the mute flag as `msg.sender`.
    function setMuted(address target, bool muted) external {
        _setFlag(msg.sender, target, FLAG_MUTE, muted);
    }

    // ------------------------------------------------------------- delegated entry points

    /// @notice Follows `target` on behalf of `account`; requires ROLE_FOLLOW.
    function followFor(address account, address target) external onlyAuthorized(account, ROLE_FOLLOW) {
        _follow(account, target);
    }

    /// @notice Unfollows `target` on behalf of `account`; requires ROLE_UNFOLLOW.
    function unfollowFor(address account, address target) external onlyAuthorized(account, ROLE_UNFOLLOW) {
        _unfollow(account, target);
    }

    /// @notice Batch follow on behalf of `account`; requires ROLE_FOLLOW.
    function batchFollowFor(address account, address[] calldata targets) external onlyAuthorized(account, ROLE_FOLLOW) {
        uint256 len = targets.length;
        for (uint256 i = 0; i < len; i++) {
            _follow(account, targets[i]);
        }
    }

    /// @notice Batch unfollow on behalf of `account`; requires ROLE_UNFOLLOW.
    function batchUnfollowFor(address account, address[] calldata targets)
        external
        onlyAuthorized(account, ROLE_UNFOLLOW)
    {
        uint256 len = targets.length;
        for (uint256 i = 0; i < len; i++) {
            _unfollow(account, targets[i]);
        }
    }

    /// @notice Sets or clears the block flag on behalf of `account`; requires ROLE_FLAGS.
    function setBlockedFor(address account, address target, bool blocked) external onlyAuthorized(account, ROLE_FLAGS) {
        _setFlag(account, target, FLAG_BLOCK, blocked);
    }

    /// @notice Sets or clears the mute flag on behalf of `account`; requires ROLE_FLAGS.
    function setMutedFor(address account, address target, bool muted) external onlyAuthorized(account, ROLE_FLAGS) {
        _setFlag(account, target, FLAG_MUTE, muted);
    }

    // ----------------------------------------------------------------------------- views

    /// @return True when `from`'s FOLLOW flag points at `to`.
    function isFollowing(address from, address to) external view returns (bool) {
        return edgeFlags[from][to] & FLAG_FOLLOW != 0;
    }

    /// @return True when `from` has blocked `to`.
    function isBlocked(address from, address to) external view returns (bool) {
        return edgeFlags[from][to] & FLAG_BLOCK != 0;
    }

    /// @return True when `from` has muted `to`.
    function isMuted(address from, address to) external view returns (bool) {
        return edgeFlags[from][to] & FLAG_MUTE != 0;
    }

    // ------------------------------------------------------------------------- internals

    function _follow(address from, address to) internal {
        _checkTarget(from, to);
        uint256 flags = edgeFlags[from][to];
        require(flags & FLAG_FOLLOW == 0, "EFPDelegatedGraphV210: already following");
        edgeFlags[from][to] = flags | FLAG_FOLLOW;
        unchecked {
            followingCount[from]++;
            followerCount[to]++;
        }
        emit Follow(from, to, msg.sender);
    }

    function _unfollow(address from, address to) internal {
        uint256 flags = edgeFlags[from][to];
        require(flags & FLAG_FOLLOW != 0, "EFPDelegatedGraphV210: not following");
        edgeFlags[from][to] = flags & ~FLAG_FOLLOW;
        unchecked {
            followingCount[from]--;
            followerCount[to]--;
        }
        emit Unfollow(from, to, msg.sender);
    }

    function _setFlag(address from, address to, uint256 flag, bool enabled) internal {
        _checkTarget(from, to);
        uint256 flags = edgeFlags[from][to];
        flags = enabled ? flags | flag : flags & ~flag;
        edgeFlags[from][to] = flags;
        emit EdgeFlagsUpdated(from, to, flags, msg.sender);
    }

    function _checkTarget(address from, address to) internal pure {
        require(to != address(0), "EFPDelegatedGraphV210: zero target");
        require(to != from, "EFPDelegatedGraphV210: self edge");
    }
}
