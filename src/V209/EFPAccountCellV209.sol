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
 *      transaction. Policy is account-only: the cell owner can flag any incoming peer as blocked,
 *      which hides the edge from "visible" views and counts without deleting the peer's follow
 *      (the ❌ entry from the diagrams, not a removal).
 */
contract EFPAccountCellV209 {
    /// @notice Registry allowed to mutate graph state in this cell.
    address public immutable registry;

    /// @notice Account this cell belongs to; sole controller of cell policy.
    address public immutable account;

    address[] private _outgoing; // ext: accounts this cell's owner follows
    address[] private _incoming; // int: accounts following this cell's owner

    /// @dev Position + 1 in `_outgoing` / `_incoming`; 0 means absent.
    mapping(address peer => uint256) private _outIndexPlus1;
    mapping(address peer => uint256) private _inIndexPlus1;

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

    modifier onlyAccount() {
        require(msg.sender == account, "EFPAccountCellV209: not cell account");
        _;
    }

    /// @notice Records that this cell's account follows `to`. Registry-only.
    function addOutgoing(address to) external onlyRegistry {
        require(_outIndexPlus1[to] == 0, "EFPAccountCellV209: outgoing exists");
        _outgoing.push(to);
        _outIndexPlus1[to] = _outgoing.length;
    }

    /// @notice Removes the outgoing edge to `to`. Registry-only.
    function removeOutgoing(address to) external onlyRegistry {
        uint256 indexPlus1 = _outIndexPlus1[to];
        require(indexPlus1 != 0, "EFPAccountCellV209: no outgoing");
        _removeAt(_outgoing, _outIndexPlus1, to, indexPlus1);
    }

    /// @notice Records that `from` follows this cell's account. Registry-only.
    function addIncoming(address from) external onlyRegistry {
        require(_inIndexPlus1[from] == 0, "EFPAccountCellV209: incoming exists");
        _incoming.push(from);
        _inIndexPlus1[from] = _incoming.length;
        if (!incomingBlocked[from]) {
            unchecked {
                visibleIncomingCount++;
            }
        }
    }

    /// @notice Removes the incoming edge from `from`. Registry-only.
    function removeIncoming(address from) external onlyRegistry {
        uint256 indexPlus1 = _inIndexPlus1[from];
        require(indexPlus1 != 0, "EFPAccountCellV209: no incoming");
        _removeAt(_incoming, _inIndexPlus1, from, indexPlus1);
        if (!incomingBlocked[from]) {
            unchecked {
                visibleIncomingCount--;
            }
        }
    }

    /**
     * @notice Flags or unflags `peer`'s incoming edge as blocked. Cell-account-only.
     * @dev A standing rule: it applies to existing incoming edges immediately and to any future
     *      ones (preemptive blocks), and survives unfollow/refollow cycles.
     */
    function setIncomingBlocked(address peer, bool blocked) external onlyAccount {
        if (incomingBlocked[peer] == blocked) {
            return; // idempotent: never double-adjust the visible count
        }
        incomingBlocked[peer] = blocked;
        if (_inIndexPlus1[peer] != 0) {
            unchecked {
                blocked ? visibleIncomingCount-- : visibleIncomingCount++;
            }
        }
        emit IncomingBlockSet(peer, blocked);
    }

    /// @return True when this cell's account follows `to`.
    function hasOutgoing(address to) external view returns (bool) {
        return _outIndexPlus1[to] != 0;
    }

    /// @return True when `from` follows this cell's account (raw, ignoring block flags).
    function hasIncoming(address from) external view returns (bool) {
        return _inIndexPlus1[from] != 0;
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

    /// @dev Shared swap-and-pop with index-map repair.
    function _removeAt(
        address[] storage list,
        mapping(address => uint256) storage indexPlus1Of,
        address peer,
        uint256 indexPlus1
    ) internal {
        uint256 index = indexPlus1 - 1;
        uint256 lastIndex = list.length - 1;
        if (index != lastIndex) {
            address moved = list[lastIndex];
            list[index] = moved;
            indexPlus1Of[moved] = indexPlus1;
        }
        list.pop();
        delete indexPlus1Of[peer];
    }
}
