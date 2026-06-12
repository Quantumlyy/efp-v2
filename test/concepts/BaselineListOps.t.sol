// SPDX-License-Identifier: MIT
pragma solidity ^0.8.23;

import {Test} from "forge-std/Test.sol";

import {ConceptGasBench} from "./ConceptGasBench.sol";

/**
 * @title BaselineListOpsV1Style
 * @notice Test-only replica of the v1 `EFPListRecords` write path: an append-only `bytes[]` op log
 *         per slot, plus the slot-manager authorization SLOAD that guards every write.
 *
 * @dev This is the gas baseline every `src/V2xx` concept is measured against. It intentionally
 *      reproduces only the storage shape that dominates v1 write costs (`listOps[slot].push(op)`
 *      + event), not the metadata/claim machinery. Ops use the v1 24-byte address-record encoding:
 *      `version (1) | opcode (1) | record version (1) | record type (1) | address (20)`.
 *      Nothing here is query-able onchain — state is reconstructed by indexers, which is exactly
 *      the tradeoff the concepts explore.
 */
contract BaselineListOpsV1Style {
    /// @notice Mirrors the v1 `ListOp` event indexers consume.
    event ListOp(uint256 indexed slot, bytes op);

    /// @notice Manager allowed to write to a slot (one-time claim, no transfer — bench-only).
    mapping(uint256 slot => address) public managerOf;

    /// @notice Append-only operation log per slot, as in v1 `EFPListRecords`.
    mapping(uint256 slot => bytes[]) public listOps;

    /// @notice Claims an unclaimed slot for `msg.sender`.
    function claimSlot(uint256 slot) external {
        require(managerOf[slot] == address(0), "BaselineListOpsV1Style: slot already claimed");
        managerOf[slot] = msg.sender;
    }

    /// @notice Appends a single op to `slot`'s log.
    function applyListOp(uint256 slot, bytes calldata op) external onlySlotManager(slot) {
        _applyListOp(slot, op);
    }

    /// @notice Appends multiple ops to `slot`'s log in one transaction.
    function applyListOps(uint256 slot, bytes[] calldata ops) external onlySlotManager(slot) {
        uint256 len = ops.length;
        for (uint256 i = 0; i < len; i++) {
            _applyListOp(slot, ops[i]);
        }
    }

    /// @return Number of ops ever appended to `slot` (removals are appended ops too).
    function getListOpCount(uint256 slot) external view returns (uint256) {
        return listOps[slot].length;
    }

    modifier onlySlotManager(uint256 slot) {
        require(managerOf[slot] == msg.sender, "BaselineListOpsV1Style: not slot manager");
        _;
    }

    function _applyListOp(uint256 slot, bytes calldata op) internal {
        listOps[slot].push(op);
        emit ListOp(slot, op);
    }
}

/// @title BaselineListOpsTest
/// @notice Sanity checks that the baseline fixture behaves like the v1 write path it replicates.
contract BaselineListOpsTest is Test {
    BaselineListOpsV1Style internal ops;

    address internal alice = address(0xA11CE);
    address internal bob = address(0xB0B);

    uint256 internal constant SLOT = 1;

    function setUp() public {
        ops = new BaselineListOpsV1Style();
        vm.prank(alice);
        ops.claimSlot(SLOT);
    }

    function test_ApplyListOp_AppendsAndEmits() public {
        bytes memory op = abi.encodePacked(uint8(0x01), uint8(0x01), uint8(0x01), uint8(0x01), bob);

        vm.expectEmit(true, false, false, true);
        emit BaselineListOpsV1Style.ListOp(SLOT, op);

        vm.prank(alice);
        ops.applyListOp(SLOT, op);

        assertEq(ops.getListOpCount(SLOT), 1);
        assertEq(ops.listOps(SLOT, 0), op);
    }

    function test_RevertWhen_NotSlotManager() public {
        vm.prank(bob);
        vm.expectRevert(bytes("BaselineListOpsV1Style: not slot manager"));
        ops.applyListOp(SLOT, hex"01010101");
    }

    function test_RevertWhen_SlotAlreadyClaimed() public {
        vm.prank(bob);
        vm.expectRevert(bytes("BaselineListOpsV1Style: slot already claimed"));
        ops.claimSlot(SLOT);
    }
}

/// @title BaselineListOpsGasBench
/// @notice V1-style append-only write costs under the shared concept scenarios. "Unfollow" appends
///         a remove op (the log never shrinks), so every operation is the same storage shape.
contract BaselineListOpsGasBench is ConceptGasBench {
    BaselineListOpsV1Style internal ops;

    function setUp() public {
        ops = new BaselineListOpsV1Style();
        // Writers claim their slots up front so benches measure ops, not one-time slot claims.
        _claim(gAlice);
        _claim(gCarol);
        _claim(gDave);
        _claim(gEve);
        _claim(gFrank);
        _seedGraph();
    }

    function _claim(address actor) internal {
        vm.prank(actor);
        ops.claimSlot(_slotOf(actor));
    }

    function _slotOf(address actor) internal pure returns (uint256) {
        return uint256(uint160(actor));
    }

    /// @dev v1 address-record op: version | opcode | record version | record type | 20-byte address.
    function _encodeOp(uint8 opcode, address target) internal pure returns (bytes memory) {
        return abi.encodePacked(uint8(0x01), opcode, uint8(0x01), uint8(0x01), target);
    }

    function _gasFollow(address from, address to) internal override {
        vm.prank(from);
        ops.applyListOp(_slotOf(from), _encodeOp(0x01, to));
    }

    function _gasUnfollow(address from, address to) internal override {
        vm.prank(from);
        ops.applyListOp(_slotOf(from), _encodeOp(0x02, to));
    }

    function _gasBatchFollow(address from, address[] memory targets) internal override {
        bytes[] memory encoded = new bytes[](targets.length);
        for (uint256 i = 0; i < targets.length; i++) {
            encoded[i] = _encodeOp(0x01, targets[i]);
        }
        vm.prank(from);
        ops.applyListOps(_slotOf(from), encoded);
    }
}
