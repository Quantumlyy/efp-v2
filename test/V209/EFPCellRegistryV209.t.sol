// SPDX-License-Identifier: MIT
pragma solidity ^0.8.23;

import {Test} from "forge-std/Test.sol";

import {EFPAccountCellV209} from "@efp/v2/V209/EFPAccountCellV209.sol";
import {EFPCellRegistryV209} from "@efp/v2/V209/EFPCellRegistryV209.sol";

import {ConceptGasBench} from "../concepts/ConceptGasBench.sol";

/// @title EFPCellRegistryV209Test
/// @notice Unit tests for {EFPCellRegistryV209} + {EFPAccountCellV209}: lazy cell deployment,
///         mandatory dual-sided writes (ext/int), and owner-controlled incoming-block policy.
contract EFPCellRegistryV209Test is Test {
    EFPCellRegistryV209 internal registry;

    address internal alice = address(0xA11CE);
    address internal bob = address(0xB0B);
    address internal carol = address(0xCA801);
    address internal dave = address(0xDA7E);
    address internal eve = address(0xE7E);

    function setUp() public {
        registry = new EFPCellRegistryV209();
    }

    function test_EnsureCell_DeploysOncePerAccount() public {
        assertEq(address(registry.cellOf(alice)), address(0));

        address cell = address(registry.ensureCell(alice));
        assertTrue(cell != address(0));
        assertEq(address(registry.cellOf(alice)), cell);
        assertEq(EFPAccountCellV209(cell).account(), alice);
        assertEq(EFPAccountCellV209(cell).registry(), address(registry));

        // Idempotent: a second call returns the same cell.
        assertEq(address(registry.ensureCell(alice)), cell);
    }

    function test_Follow_WritesExtAndIntSidesAtomically() public {
        vm.expectEmit(true, true, false, false);
        emit EFPCellRegistryV209.Follow(alice, bob);

        vm.prank(alice);
        registry.follow(bob);

        // Both cells were lazily deployed by the follow.
        EFPAccountCellV209 aliceCell = registry.cellOf(alice);
        EFPAccountCellV209 bobCell = registry.cellOf(bob);
        assertTrue(address(aliceCell) != address(0) && address(bobCell) != address(0));

        // ext side: alice's cell records the outgoing edge.
        assertTrue(aliceCell.hasOutgoing(bob));
        assertEq(aliceCell.outgoingCount(), 1);
        assertEq(aliceCell.outgoingAt(0), bob);

        // int side: bob's cell records the incoming edge.
        assertTrue(bobCell.hasIncoming(alice));
        assertEq(bobCell.incomingCount(), 1);
        assertEq(bobCell.incomingAt(0), alice);

        // Registry-routed views agree.
        assertTrue(registry.isFollowing(alice, bob));
        assertTrue(registry.isVisibleFollower(alice, bob));
        assertEq(registry.followingCount(alice), 1);
        assertEq(registry.followerCount(bob), 1);
        assertEq(registry.visibleFollowerCount(bob), 1);
        assertEq(registry.followerAt(bob, 0), alice);
        assertEq(registry.followingAt(alice, 0), bob);
    }

    function test_Unfollow_RemovesBothSides() public {
        vm.startPrank(alice);
        registry.follow(bob);

        vm.expectEmit(true, true, false, false);
        emit EFPCellRegistryV209.Unfollow(alice, bob);
        registry.unfollow(bob);
        vm.stopPrank();

        assertFalse(registry.isFollowing(alice, bob));
        assertFalse(registry.cellOf(alice).hasOutgoing(bob));
        assertFalse(registry.cellOf(bob).hasIncoming(alice));
        assertEq(registry.followerCount(bob), 0);
        assertEq(registry.visibleFollowerCount(bob), 0);
        assertEq(registry.followingCount(alice), 0);
    }

    function test_DualWriteInvariant_HoldsAcrossSequences() public {
        vm.prank(alice);
        registry.follow(bob);
        vm.prank(carol);
        registry.follow(bob);
        vm.prank(alice);
        registry.follow(carol);
        vm.prank(alice);
        registry.unfollow(bob);

        // out(a, b) must mirror in(b, a) for every pair we touched.
        assertEq(registry.cellOf(alice).hasOutgoing(bob), registry.cellOf(bob).hasIncoming(alice));
        assertEq(registry.cellOf(carol).hasOutgoing(bob), registry.cellOf(bob).hasIncoming(carol));
        assertEq(registry.cellOf(alice).hasOutgoing(carol), registry.cellOf(carol).hasIncoming(alice));
        assertTrue(registry.isFollowing(carol, bob));
        assertTrue(registry.isFollowing(alice, carol));
        assertFalse(registry.isFollowing(alice, bob));
    }

    function test_IncomingSwapAndPop_KeepsSetConsistent() public {
        vm.prank(carol);
        registry.follow(bob);
        vm.prank(dave);
        registry.follow(bob);
        vm.prank(eve);
        registry.follow(bob);

        vm.prank(carol);
        registry.unfollow(bob);

        assertEq(registry.followerCount(bob), 2);
        assertEq(registry.followerAt(bob, 0), eve); // last entry moved into the vacated slot
        assertEq(registry.followerAt(bob, 1), dave);

        vm.prank(eve);
        registry.unfollow(bob);
        assertEq(registry.followerCount(bob), 1);
        assertEq(registry.followerAt(bob, 0), dave);
    }

    function test_BlockExistingFollower_HidesWithoutDeletingEdge() public {
        vm.prank(carol);
        registry.follow(bob);

        EFPAccountCellV209 bobCell = registry.cellOf(bob);
        vm.expectEmit(true, false, false, true);
        emit EFPAccountCellV209.IncomingBlockSet(carol, true);

        vm.prank(bob);
        bobCell.setIncomingBlocked(carol, true);

        // The raw edge survives (Figma: the entry is flagged, not removed)...
        assertTrue(registry.isFollowing(carol, bob));
        assertEq(registry.followerCount(bob), 1);
        // ...but it disappears from the effective view.
        assertFalse(registry.isVisibleFollower(carol, bob));
        assertEq(registry.visibleFollowerCount(bob), 0);

        // Unblock restores visibility.
        vm.prank(bob);
        bobCell.setIncomingBlocked(carol, false);
        assertTrue(registry.isVisibleFollower(carol, bob));
        assertEq(registry.visibleFollowerCount(bob), 1);
    }

    function test_PreemptiveBlock_AppliesToLaterFollow() public {
        // bob blocks eve before any edge exists.
        EFPAccountCellV209 bobCell = registry.ensureCell(bob);
        vm.prank(bob);
        bobCell.setIncomingBlocked(eve, true);

        vm.prank(eve);
        registry.follow(bob);

        assertTrue(registry.isFollowing(eve, bob)); // follow is not prevented...
        assertEq(registry.followerCount(bob), 1);
        assertFalse(registry.isVisibleFollower(eve, bob)); // ...just invisible
        assertEq(registry.visibleFollowerCount(bob), 0);
    }

    function test_UnfollowAndRefollowWhileBlocked_CountsStayConsistent() public {
        vm.prank(carol);
        registry.follow(bob);

        EFPAccountCellV209 bobCell = registry.cellOf(bob);
        vm.prank(bob);
        bobCell.setIncomingBlocked(carol, true);

        // Unfollow while blocked: raw count drops, visible count must not underflow.
        vm.prank(carol);
        registry.unfollow(bob);
        assertEq(registry.followerCount(bob), 0);
        assertEq(registry.visibleFollowerCount(bob), 0);

        // Refollow while still blocked: raw returns, visibility does not.
        vm.prank(carol);
        registry.follow(bob);
        assertEq(registry.followerCount(bob), 1);
        assertEq(registry.visibleFollowerCount(bob), 0);
        assertFalse(registry.isVisibleFollower(carol, bob));
    }

    function test_BlockIsIdempotent_NoDoubleCounting() public {
        vm.prank(carol);
        registry.follow(bob);

        EFPAccountCellV209 bobCell = registry.cellOf(bob);
        vm.startPrank(bob);
        bobCell.setIncomingBlocked(carol, true);
        bobCell.setIncomingBlocked(carol, true); // no-op, must not double-decrement
        vm.stopPrank();

        assertEq(registry.visibleFollowerCount(bob), 0);

        vm.prank(bob);
        bobCell.setIncomingBlocked(carol, false);
        assertEq(registry.visibleFollowerCount(bob), 1);
    }

    function test_RevertWhen_CellGraphMutatedDirectly() public {
        registry.ensureCell(bob);
        EFPAccountCellV209 bobCell = registry.cellOf(bob);

        vm.startPrank(alice);
        vm.expectRevert(bytes("EFPAccountCellV209: not registry"));
        bobCell.addIncoming(alice);
        vm.expectRevert(bytes("EFPAccountCellV209: not registry"));
        bobCell.addOutgoing(alice);
        vm.stopPrank();
    }

    function test_RevertWhen_PolicySetByNonOwner() public {
        EFPAccountCellV209 bobCell = registry.ensureCell(bob);

        vm.prank(alice);
        vm.expectRevert(bytes("EFPAccountCellV209: not cell account"));
        bobCell.setIncomingBlocked(alice, true);
    }

    function test_BatchFollow_And_BatchUnfollow() public {
        address[] memory targets = new address[](3);
        targets[0] = bob;
        targets[1] = carol;
        targets[2] = dave;

        vm.prank(alice);
        registry.batchFollow(targets);
        assertEq(registry.followingCount(alice), 3);
        assertEq(registry.followerCount(bob), 1);
        assertEq(registry.followerCount(carol), 1);

        vm.prank(alice);
        registry.batchUnfollow(targets);
        assertEq(registry.followingCount(alice), 0);
        assertEq(registry.followerCount(bob), 0);
    }

    function test_RevertWhen_DoubleFollow() public {
        vm.startPrank(alice);
        registry.follow(bob);
        vm.expectRevert(bytes("EFPCellRegistryV209: already following"));
        registry.follow(bob);
        vm.stopPrank();
    }

    function test_RevertWhen_UnfollowWithoutEdge() public {
        vm.prank(alice);
        vm.expectRevert(bytes("EFPCellRegistryV209: not following"));
        registry.unfollow(bob);
    }

    function test_RevertWhen_SelfOrZeroTarget() public {
        vm.startPrank(alice);
        vm.expectRevert(bytes("EFPCellRegistryV209: self edge"));
        registry.follow(alice);
        vm.expectRevert(bytes("EFPCellRegistryV209: zero target"));
        registry.follow(address(0));
        vm.stopPrank();
    }

    /// @dev Dual-write round trip for any distinct pair.
    function testFuzz_FollowUnfollow_RoundTrip(address from, address to) public {
        vm.assume(from != address(0) && to != address(0) && from != to);

        vm.startPrank(from);
        registry.follow(to);
        assertTrue(registry.isFollowing(from, to));
        assertTrue(registry.cellOf(to).hasIncoming(from));

        registry.unfollow(to);
        vm.stopPrank();

        assertFalse(registry.isFollowing(from, to));
        assertEq(registry.followerCount(to), 0);
        assertEq(registry.followingCount(from), 0);
    }
}

/// @title EFPCellRegistryV209GasBench
/// @notice Shared concept gas scenarios over {EFPCellRegistryV209}. Cold paths include full cell
///         deployments (the design's bootstrapping cost); warm paths show steady-state dual-write
///         cost plus two external call hops.
contract EFPCellRegistryV209GasBench is ConceptGasBench {
    EFPCellRegistryV209 internal registry;

    function setUp() public {
        registry = new EFPCellRegistryV209();
        _seedGraph();
    }

    function _gasFollow(address from, address to) internal override {
        vm.prank(from);
        registry.follow(to);
    }

    function _gasUnfollow(address from, address to) internal override {
        vm.prank(from);
        registry.unfollow(to);
    }

    function _gasBatchFollow(address from, address[] memory targets) internal override {
        vm.prank(from);
        registry.batchFollow(targets);
    }
}
