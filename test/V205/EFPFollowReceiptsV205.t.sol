// SPDX-License-Identifier: MIT
pragma solidity ^0.8.23;

import {Test} from "forge-std/Test.sol";
import {IERC1155} from "@openzeppelin/contracts/token/ERC1155/IERC1155.sol";

import {EFPFollowReceiptsV205} from "@efp/v2/V205/EFPFollowReceiptsV205.sol";

import {ConceptGasBench} from "../concepts/ConceptGasBench.sol";

/// @title EFPFollowReceiptsV205Test
/// @notice Unit tests for {EFPFollowReceiptsV205}: mint/burn semantics, soulbound enforcement,
///         holder enumeration and ERC-1155 surface conformance.
contract EFPFollowReceiptsV205Test is Test {
    EFPFollowReceiptsV205 internal receipts;

    address internal alice = address(0xA11CE);
    address internal bob = address(0xB0B);
    address internal carol = address(0xCA801);
    address internal dave = address(0xDA7E);

    function setUp() public {
        receipts = new EFPFollowReceiptsV205();
    }

    function test_Follow_MintsReceiptAndTracksHolder() public {
        uint256 id = receipts.targetId(bob);

        // Bookkeeping emits Follow first; the ERC-1155 mint then emits TransferSingle.
        vm.expectEmit(true, true, false, false);
        emit EFPFollowReceiptsV205.Follow(alice, bob);
        vm.expectEmit(true, true, true, true);
        emit IERC1155.TransferSingle(alice, address(0), alice, id, 1);

        vm.prank(alice);
        receipts.follow(bob);

        assertEq(receipts.balanceOf(alice, id), 1);
        assertTrue(receipts.isFollowing(alice, bob));
        assertEq(receipts.followingCount(alice), 1);
        assertEq(receipts.followerCount(bob), 1);
        assertEq(receipts.followerAt(bob, 0), alice);
    }

    function test_Unfollow_BurnsReceiptAndRemovesHolder() public {
        vm.startPrank(alice);
        receipts.follow(bob);

        vm.expectEmit(true, true, false, false);
        emit EFPFollowReceiptsV205.Unfollow(alice, bob);
        receipts.unfollow(bob);
        vm.stopPrank();

        assertEq(receipts.balanceOf(alice, receipts.targetId(bob)), 0);
        assertFalse(receipts.isFollowing(alice, bob));
        assertEq(receipts.followingCount(alice), 0);
        assertEq(receipts.followerCount(bob), 0);
    }

    function test_TargetIdRoundTrip() public view {
        uint256 id = receipts.targetId(bob);
        assertEq(id, uint256(uint160(bob)));
        assertEq(receipts.targetOf(id), bob);
    }

    function test_RevertWhen_TargetOfOutOfRange() public {
        vm.expectRevert(bytes("EFPFollowReceiptsV205: not a target id"));
        receipts.targetOf(uint256(type(uint160).max) + 1);
    }

    function test_RevertWhen_TransferAttempted() public {
        vm.prank(alice);
        receipts.follow(bob);

        uint256 id = receipts.targetId(bob);
        vm.prank(alice);
        vm.expectRevert(bytes("EFPFollowReceiptsV205: soulbound"));
        receipts.safeTransferFrom(alice, carol, id, 1, "");
    }

    function test_RevertWhen_BatchTransferAttempted() public {
        vm.prank(alice);
        receipts.follow(bob);

        uint256[] memory ids = new uint256[](1);
        ids[0] = receipts.targetId(bob);
        uint256[] memory values = new uint256[](1);
        values[0] = 1;

        vm.prank(alice);
        vm.expectRevert(bytes("EFPFollowReceiptsV205: soulbound"));
        receipts.safeBatchTransferFrom(alice, carol, ids, values, "");
    }

    function test_RevertWhen_ApprovalAttempted() public {
        vm.prank(alice);
        vm.expectRevert(bytes("EFPFollowReceiptsV205: approvals disabled"));
        receipts.setApprovalForAll(carol, true);
    }

    function test_RevertWhen_DoubleFollow() public {
        vm.startPrank(alice);
        receipts.follow(bob);
        vm.expectRevert(bytes("EFPFollowReceiptsV205: already following"));
        receipts.follow(bob);
        vm.stopPrank();
    }

    function test_RevertWhen_UnfollowWithoutReceipt() public {
        vm.prank(alice);
        vm.expectRevert(bytes("EFPFollowReceiptsV205: not following"));
        receipts.unfollow(bob);
    }

    function test_RevertWhen_SelfOrZeroTarget() public {
        vm.startPrank(alice);
        vm.expectRevert(bytes("EFPFollowReceiptsV205: self edge"));
        receipts.follow(alice);
        vm.expectRevert(bytes("EFPFollowReceiptsV205: zero target"));
        receipts.follow(address(0));
        vm.stopPrank();
    }

    function test_BatchFollow_MintsBatchAndTracksAllTargets() public {
        address[] memory targets = new address[](3);
        targets[0] = bob;
        targets[1] = carol;
        targets[2] = dave;

        vm.prank(alice);
        receipts.batchFollow(targets);

        assertEq(receipts.followingCount(alice), 3);
        for (uint256 i = 0; i < targets.length; i++) {
            assertTrue(receipts.isFollowing(alice, targets[i]));
            assertEq(receipts.followerCount(targets[i]), 1);
            assertEq(receipts.followerAt(targets[i], 0), alice);
        }

        vm.prank(alice);
        receipts.batchUnfollow(targets);
        assertEq(receipts.followingCount(alice), 0);
        assertFalse(receipts.isFollowing(alice, bob));
        assertEq(receipts.followerCount(carol), 0);
    }

    function test_BalanceOfBatch_AnswersMembershipQueries() public {
        vm.prank(alice);
        receipts.follow(bob);
        vm.prank(carol);
        receipts.follow(bob);

        address[] memory accounts = new address[](3);
        accounts[0] = alice;
        accounts[1] = carol;
        accounts[2] = dave;
        uint256[] memory ids = new uint256[](3);
        ids[0] = receipts.targetId(bob);
        ids[1] = receipts.targetId(bob);
        ids[2] = receipts.targetId(bob);

        uint256[] memory balances = receipts.balanceOfBatch(accounts, ids);
        assertEq(balances[0], 1);
        assertEq(balances[1], 1);
        assertEq(balances[2], 0);
    }

    function test_HolderEnumeration_SwapAndPopStaysConsistent() public {
        vm.prank(alice);
        receipts.follow(bob);
        vm.prank(carol);
        receipts.follow(bob);
        vm.prank(dave);
        receipts.follow(bob);

        vm.prank(alice);
        receipts.unfollow(bob);

        assertEq(receipts.followerCount(bob), 2);
        assertEq(receipts.followerAt(bob, 0), dave); // last holder moved into slot 0
        assertEq(receipts.followerAt(bob, 1), carol);

        vm.prank(dave);
        receipts.unfollow(bob);
        assertEq(receipts.followerCount(bob), 1);
        assertEq(receipts.followerAt(bob, 0), carol);
    }

    function test_FollowersPage_Paginates() public {
        vm.prank(alice);
        receipts.follow(bob);
        vm.prank(carol);
        receipts.follow(bob);
        vm.prank(dave);
        receipts.follow(bob);

        (address[] memory page1, uint256 next1) = receipts.followersPage(bob, 0, 2);
        assertEq(page1.length, 2);
        assertEq(next1, 2);

        (address[] memory page2, uint256 next2) = receipts.followersPage(bob, next1, 2);
        assertEq(page2.length, 1);
        assertEq(page2[0], dave);
        assertEq(next2, 0);

        vm.expectRevert(bytes("EFPFollowReceiptsV205: zero limit"));
        receipts.followersPage(bob, 1, 0);
    }

    function test_SupportsERC1155Interface() public view {
        assertTrue(receipts.supportsInterface(type(IERC1155).interfaceId));
    }

    /// @dev Receipt round trip for any distinct pair of EOA-like accounts.
    function testFuzz_FollowUnfollow_RoundTrip(address from, address to) public {
        vm.assume(from != address(0) && to != address(0) && from != to);
        vm.assume(from.code.length == 0); // plain accounts: no ERC1155Receiver requirement

        vm.startPrank(from);
        receipts.follow(to);
        assertTrue(receipts.isFollowing(from, to));

        receipts.unfollow(to);
        vm.stopPrank();

        assertFalse(receipts.isFollowing(from, to));
        assertEq(receipts.followerCount(to), 0);
        assertEq(receipts.followingCount(from), 0);
    }
}

/// @title EFPFollowReceiptsV205GasBench
/// @notice Shared concept gas scenarios over {EFPFollowReceiptsV205}. Carries the ERC-1155
///         standard's event/bookkeeping overhead on top of the holder-enumeration writes.
contract EFPFollowReceiptsV205GasBench is ConceptGasBench {
    EFPFollowReceiptsV205 internal receipts;

    function setUp() public {
        receipts = new EFPFollowReceiptsV205();
        _seedGraph();
    }

    function _gasFollow(address from, address to) internal override {
        vm.prank(from);
        receipts.follow(to);
    }

    function _gasUnfollow(address from, address to) internal override {
        vm.prank(from);
        receipts.unfollow(to);
    }

    function _gasBatchFollow(address from, address[] memory targets) internal override {
        vm.prank(from);
        receipts.batchFollow(targets);
    }
}
