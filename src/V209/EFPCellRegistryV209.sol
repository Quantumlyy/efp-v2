// SPDX-License-Identifier: MIT
pragma solidity ^0.8.23;

import {EFPAccountCellV209} from "./EFPAccountCellV209.sol";

/**
 * @title EFPCellRegistryV209
 * @notice Concept V209 — actor-owned state cells with mandatory reverse writes. Every account
 *         gets its own storage cell (deployed lazily); a follow atomically writes the outgoing
 *         edge into the follower's cell ("ext") and the incoming edge into the target's cell
 *         ("int"). This is the registry-routes-to-per-account-stores architecture from the
 *         design sketches: `a -> Reg -> EFP-a1` plus the yellow reverse write into `EFP-b`.
 *
 * @dev The registry is the single graph writer, which is what makes the reverse write
 *      *mandatory*: either both cells update or the whole transaction reverts, so the
 *      `out(a, b) == in(b, a)` invariant cannot break. Cells stay actor-owned for policy — the
 *      cell account can flag incoming peers (the ❌ entries) to hide them from visible-follower
 *      views without deleting the peer's edge.
 *
 *      Cost shape: steady-state writes pay the dual-array storage plus two external call hops;
 *      first-touch pays a full cell deployment per new account. A production build would use
 *      CREATE2 minimal-proxy clones to shrink that bootstrap dramatically; plain `new` is used
 *      here to keep the concept readable.
 */
contract EFPCellRegistryV209 {
    /// @notice Storage cell per account; zero until first touch.
    mapping(address account => EFPAccountCellV209) public cellOf;

    /// @notice Emitted once per account when its cell is deployed.
    event CellCreated(address indexed account, address cell);

    /// @notice Canonical follow event (the registry is the single write entry point).
    event Follow(address indexed follower, address indexed target);

    /// @notice Canonical unfollow event.
    event Unfollow(address indexed follower, address indexed target);

    /// @notice Mirror of cell-level policy changes at this static address, so indexers can
    ///         reconstruct visibility history without discovering and watching every cell.
    ///         Complete (cells only accept policy writes from the registry) and minimal
    ///         (idempotent no-ops emit nothing).
    event IncomingBlockSet(address indexed account, address indexed peer, bool blocked);

    /// @notice Returns `account`'s cell, deploying it on first touch. Permissionless: graph
    ///         and policy writes both stay registry-gated regardless of who pays for the
    ///         deployment, and policy is only accepted from the cell's own account.
    function ensureCell(address account) public returns (EFPAccountCellV209 cell) {
        require(account != address(0), "EFPCellRegistryV209: zero account");
        cell = cellOf[account];
        if (address(cell) == address(0)) {
            cell = new EFPAccountCellV209(address(this), account);
            cellOf[account] = cell;
            emit CellCreated(account, address(cell));
        }
    }

    /// @notice Follows `target`: ext write into `msg.sender`'s cell, int write into `target`'s.
    function follow(address target) external {
        _follow(msg.sender, target);
    }

    /// @notice Unfollows `target`, removing the edge from both cells.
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

    /// @notice The only policy entry point: flags or unflags `peer` on `msg.sender`'s own cell,
    ///         lazily deploying the cell, and mirrors real changes at this static address.
    function setIncomingBlocked(address peer, bool blocked) external {
        EFPAccountCellV209 cell = ensureCell(msg.sender);
        if (cell.setIncomingBlocked(peer, blocked)) {
            emit IncomingBlockSet(msg.sender, peer, blocked);
        }
    }

    /// @return Timestamp `from` started following `to` (0 when not following).
    function followedAt(address from, address to) external view returns (uint256) {
        EFPAccountCellV209 cell = cellOf[from];
        return address(cell) == address(0) ? 0 : cell.outgoingSince(to);
    }

    /// @return True when `from`'s cell holds an outgoing edge to `to` (raw graph state).
    function isFollowing(address from, address to) public view returns (bool) {
        EFPAccountCellV209 cell = cellOf[from];
        return address(cell) != address(0) && cell.hasOutgoing(to);
    }

    /// @return True when `from` follows `to` and `to` has not flagged `from` as blocked.
    function isVisibleFollower(address from, address to) external view returns (bool) {
        EFPAccountCellV209 cell = cellOf[to];
        return address(cell) != address(0) && cell.hasIncoming(from) && !cell.incomingBlocked(from);
    }

    /// @return Raw follower count of `target` (blocked incoming edges included).
    function followerCount(address target) external view returns (uint256) {
        EFPAccountCellV209 cell = cellOf[target];
        return address(cell) == address(0) ? 0 : cell.incomingCount();
    }

    /// @return Follower count of `target` excluding peers `target` has flagged as blocked.
    function visibleFollowerCount(address target) external view returns (uint256) {
        EFPAccountCellV209 cell = cellOf[target];
        return address(cell) == address(0) ? 0 : cell.visibleIncomingCount();
    }

    /// @return Number of accounts `account` follows.
    function followingCount(address account) external view returns (uint256) {
        EFPAccountCellV209 cell = cellOf[account];
        return address(cell) == address(0) ? 0 : cell.outgoingCount();
    }

    /// @return Follower of `target` at `index` (raw incoming set; may include blocked peers).
    function followerAt(address target, uint256 index) external view returns (address) {
        return cellOf[target].incomingAt(index);
    }

    /// @return Account `account` follows at `index`.
    function followingAt(address account, uint256 index) external view returns (address) {
        return cellOf[account].outgoingAt(index);
    }

    function _follow(address from, address to) internal {
        require(to != address(0), "EFPCellRegistryV209: zero target");
        require(to != from, "EFPCellRegistryV209: self edge");

        EFPAccountCellV209 fromCell = ensureCell(from);
        require(!fromCell.hasOutgoing(to), "EFPCellRegistryV209: already following");
        EFPAccountCellV209 toCell = ensureCell(to);

        // Mandatory dual write: both sides update or the whole transaction reverts.
        fromCell.addOutgoing(to);
        toCell.addIncoming(from);

        emit Follow(from, to);
    }

    function _unfollow(address from, address to) internal {
        require(isFollowing(from, to), "EFPCellRegistryV209: not following");

        cellOf[from].removeOutgoing(to);
        cellOf[to].removeIncoming(from);

        emit Unfollow(from, to);
    }
}
