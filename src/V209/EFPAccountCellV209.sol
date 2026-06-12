// SPDX-License-Identifier: MIT
pragma solidity ^0.8.23;

/**
 * @title EFPAccountCellV209
 * @notice Per-account state cell for the V209 actor-owned graph. Each cell stores both sides of
 *         its account's relationships — the outgoing follows ("ext" in the design sketches) and
 *         the incoming followers ("int") — plus the account's incoming-block policy.
 *
 * @dev Graph mutations are registry-only: the registry is the sole writer that can keep the
 *      `out(a, b) == in(b, a)` invariant true, because it performs both cell writes in one
 *      transaction. Policy is account-controlled but registry-routed: the cell owner flags
 *      incoming peers through the registry's `setIncomingBlocked`, which keeps the canonical
 *      event stream complete on one static address. The flag hides the edge from "visible"
 *      views and counts without deleting the peer's follow (the ❌ entry from the diagrams).
 *
 *      Position bookkeeping packs two facts into one slot per peer: bits 0..127 hold
 *      `index + 1` in the adjacency array (0 = absent) and bits 128..191 hold the edge's
 *      since-timestamp — so "followed since" costs no extra storage. Swap-and-pop repairs only
 *      the index half of a moved entry, preserving its timestamp.
 */
contract EFPAccountCellV209 {
    /// @notice Registry allowed to mutate graph state in this cell.
    address public immutable registry;

    /// @notice Account this cell belongs to; controls cell policy (via the registry).
    address public immutable account;

    /// @dev Low 128 bits of a position entry hold `index + 1`; bits above hold the timestamp.
    uint256 private constant INDEX_MASK = type(uint128).max;
    uint256 private constant SINCE_SHIFT = 128;

    address[] private _outgoing; // ext: accounts this cell's owner follows
    address[] private _incoming; // int: accounts following this cell's owner

    /// @dev Packed position entries; 0 means absent. See contract-level layout note.
    mapping(address peer => uint256) private _outEntries;
    mapping(address peer => uint256) private _inEntries;

    /// @notice Standing block flags on incoming peers; persists independently of edges.
    mapping(address peer => bool) public incomingBlocked;

    /// @notice Incoming edges not hidden by a block flag.
    uint256 public visibleIncomingCount;

    /// @notice Emitted when the cell owner flags or unflags an incoming peer.
    event IncomingBlockSet(address indexed peer, bool blocked);

    constructor(address registry_, address account_) {
        registry = registry_;
        account = account_;
    }

    modifier onlyRegistry() {
        require(msg.sender == registry, "EFPAccountCellV209: not registry");
        _;
    }

    /// @notice Records that this cell's account follows `to`. Registry-only.
    function addOutgoing(address to) external onlyRegistry {
        require(_outEntries[to] == 0, "EFPAccountCellV209: outgoing exists");
        _outgoing.push(to);
        _outEntries[to] = _outgoing.length | (uint256(uint64(block.timestamp)) << SINCE_SHIFT);
    }

    /// @notice Removes the outgoing edge to `to`. Registry-only.
    function removeOutgoing(address to) external onlyRegistry {
        uint256 entry = _outEntries[to];
        require(entry != 0, "EFPAccountCellV209: no outgoing");
        _removeAt(_outgoing, _outEntries, to, entry & INDEX_MASK);
    }

    /// @notice Records that `from` follows this cell's account. Registry-only.
    function addIncoming(address from) external onlyRegistry {
        require(_inEntries[from] == 0, "EFPAccountCellV209: incoming exists");
        _incoming.push(from);
        _inEntries[from] = _incoming.length | (uint256(uint64(block.timestamp)) << SINCE_SHIFT);
        if (!incomingBlocked[from]) {
            unchecked {
                visibleIncomingCount++;
            }
        }
    }

    /// @notice Removes the incoming edge from `from`. Registry-only.
    function removeIncoming(address from) external onlyRegistry {
        uint256 entry = _inEntries[from];
        require(entry != 0, "EFPAccountCellV209: no incoming");
        _removeAt(_incoming, _inEntries, from, entry & INDEX_MASK);
        if (!incomingBlocked[from]) {
            unchecked {
                visibleIncomingCount--;
            }
        }
    }

    /**
     * @notice Flags or unflags `peer`'s incoming edge as blocked. Registry-only: ALL policy
     *         writes route through the registry so its mirror event stream is complete — no
     *         path can change visibility without a log at the static registry address.
     * @dev A standing rule: it applies to existing incoming edges immediately and to any future
     *      ones (preemptive blocks), and survives unfollow/refollow cycles.
     * @return changed False on idempotent no-ops, letting the registry skip its mirror event.
     */
    function setIncomingBlocked(address peer, bool blocked) external onlyRegistry returns (bool changed) {
        if (incomingBlocked[peer] == blocked) {
            return false; // idempotent: never double-adjust the visible count
        }
        incomingBlocked[peer] = blocked;
        if (_inEntries[peer] != 0) {
            unchecked {
                blocked ? visibleIncomingCount-- : visibleIncomingCount++;
            }
        }
        emit IncomingBlockSet(peer, blocked);
        return true;
    }

    /// @return True when this cell's account follows `to`.
    function hasOutgoing(address to) external view returns (bool) {
        return _outEntries[to] != 0;
    }

    /// @return True when `from` follows this cell's account (raw, ignoring block flags).
    function hasIncoming(address from) external view returns (bool) {
        return _inEntries[from] != 0;
    }

    /// @return Timestamp this cell's account started following `to` (0 when not following).
    function outgoingSince(address to) external view returns (uint256) {
        return _outEntries[to] >> SINCE_SHIFT;
    }

    /// @return Timestamp `from` started following this cell's account (0 when not following).
    function incomingSince(address from) external view returns (uint256) {
        return _inEntries[from] >> SINCE_SHIFT;
    }

    /// @return Number of accounts this cell's owner follows.
    function outgoingCount() external view returns (uint256) {
        return _outgoing.length;
    }

    /// @return Number of accounts following this cell's owner (raw, ignoring block flags).
    function incomingCount() external view returns (uint256) {
        return _incoming.length;
    }

    /// @return Outgoing edge at `index` (order unstable under churn).
    function outgoingAt(uint256 index) external view returns (address) {
        return _outgoing[index];
    }

    /// @return Incoming edge at `index` (order unstable under churn; may include blocked peers).
    function incomingAt(uint256 index) external view returns (address) {
        return _incoming[index];
    }

    /// @dev Shared swap-and-pop. Repairs the moved entry's index half only — its since-timestamp
    ///      travels with it untouched.
    function _removeAt(
        address[] storage list,
        mapping(address => uint256) storage entriesOf,
        address peer,
        uint256 indexPlus1
    ) internal {
        uint256 index = indexPlus1 - 1;
        uint256 lastIndex = list.length - 1;
        if (index != lastIndex) {
            address moved = list[lastIndex];
            list[index] = moved;
            entriesOf[moved] = (entriesOf[moved] & ~INDEX_MASK) | indexPlus1;
        }
        list.pop();
        delete entriesOf[peer];
    }
}
