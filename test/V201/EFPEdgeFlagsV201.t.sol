// SPDX-License-Identifier: MIT
pragma solidity ^0.8.23;

import {Test} from "forge-std/Test.sol";

import {EFPEdgeFlagsV201} from "@efp/v2/V201/EFPEdgeFlagsV201.sol";

import {ConceptGasBench} from "../concepts/ConceptGasBench.sol";

/// @title EFPEdgeFlagsV201Test
/// @notice Unit tests for {EFPEdgeFlagsV201}: flag transitions, count integrity, relation views.
contract EFPEdgeFlagsV201Test is Test {
    EFPEdgeFlagsV201 internal graph;

    address internal alice = address(0xA11CE);
    address internal bob = address(0xB0B);
    address internal carol = address(0xCA801);

    function setUp() public virtual {
        graph = new EFPEdgeFlagsV201();
    }

    function test_Follow_SetsFlagAndCounts() public {
        vm.expectEmit(true, true, false, false);
        emit EFPEdgeFlagsV201.Follow(alice, bob);

        vm.prank(alice);
        graph.follow(bob);

        assertTrue(graph.isFollowing(alice, bob));
        assertFalse(graph.isFollowing(bob, alice));
        assertEq(graph.followerCount(bob), 1);
        assertEq(graph.followingCount(alice), 1);
        assertEq(graph.followerCount(alice), 0);
        // A clean follow counts toward the v1 Followers/Following definitions too.
        assertEq(graph.effectiveFollowerCount(bob), 1);
        assertEq(graph.effectiveFollowingCount(alice), 1);
        assertEq(graph.edgeFlags(alice, bob), graph.FLAG_FOLLOW());
    }

    function test_RevertWhen_FollowSelf() public {
        vm.prank(alice);
        vm.expectRevert(bytes("EFPEdgeFlagsV201: self edge"));
        graph.follow(alice);
    }

    function test_RevertWhen_FollowZeroAddress() public {
        vm.prank(alice);
        vm.expectRevert(bytes("EFPEdgeFlagsV201: zero target"));
        graph.follow(address(0));
    }

    function test_RevertWhen_DoubleFollow() public {
        vm.startPrank(alice);
        graph.follow(bob);
        vm.expectRevert(bytes("EFPEdgeFlagsV201: already following"));
        graph.follow(bob);
        vm.stopPrank();
    }

    function test_Unfollow_ClearsFlagAndCounts() public {
        vm.startPrank(alice);
        graph.follow(bob);

        vm.expectEmit(true, true, false, false);
        emit EFPEdgeFlagsV201.Unfollow(alice, bob);
        graph.unfollow(bob);
        vm.stopPrank();

        assertFalse(graph.isFollowing(alice, bob));
        assertEq(graph.followerCount(bob), 0);
        assertEq(graph.followingCount(alice), 0);
        assertEq(graph.effectiveFollowerCount(bob), 0);
        assertEq(graph.effectiveFollowingCount(alice), 0);
        assertEq(graph.edgeFlags(alice, bob), 0);
    }

    function test_RevertWhen_UnfollowWithoutEdge() public {
        vm.prank(alice);
        vm.expectRevert(bytes("EFPEdgeFlagsV201: not following"));
        graph.unfollow(bob);
    }

    function test_Unfollow_PreservesOtherFlags() public {
        vm.startPrank(alice);
        graph.follow(bob);
        graph.setMuted(bob, true);
        graph.unfollow(bob);
        vm.stopPrank();

        assertFalse(graph.isFollowing(alice, bob));
        assertTrue(graph.isMuted(alice, bob));
        assertEq(graph.edgeFlags(alice, bob), graph.FLAG_MUTE());
    }

    function test_BatchFollow_And_BatchUnfollow() public {
        address[] memory targets = new address[](2);
        targets[0] = bob;
        targets[1] = carol;

        vm.prank(alice);
        graph.batchFollow(targets);

        assertTrue(graph.isFollowing(alice, bob));
        assertTrue(graph.isFollowing(alice, carol));
        assertEq(graph.followingCount(alice), 2);
        assertEq(graph.followerCount(bob), 1);
        assertEq(graph.followerCount(carol), 1);

        vm.prank(alice);
        graph.batchUnfollow(targets);

        assertFalse(graph.isFollowing(alice, bob));
        assertFalse(graph.isFollowing(alice, carol));
        assertEq(graph.followingCount(alice), 0);
    }

    function test_SetBlocked_ExcludesFromEffectiveCountsButKeepsRaw() public {
        vm.prank(alice);
        graph.follow(bob);

        vm.expectEmit(true, true, false, true);
        emit EFPEdgeFlagsV201.EdgeFlagsUpdated(alice, bob, graph.FLAG_FOLLOW() | graph.FLAG_BLOCK());

        vm.prank(alice);
        graph.setBlocked(bob, true);

        assertTrue(graph.isBlocked(alice, bob));
        assertTrue(graph.isFollowing(alice, bob)); // raw edge survives

        // v1 semantics: a list that blocks an account is excluded from that account's Followers
        // (and from the list's own Following) — raw counts keep the underlying edge.
        assertEq(graph.followerCount(bob), 1);
        assertEq(graph.followingCount(alice), 1);
        assertEq(graph.effectiveFollowerCount(bob), 0);
        assertEq(graph.effectiveFollowingCount(alice), 0);

        vm.prank(alice);
        graph.setBlocked(bob, false);
        assertFalse(graph.isBlocked(alice, bob));
        assertEq(graph.effectiveFollowerCount(bob), 1);
        assertEq(graph.effectiveFollowingCount(alice), 1);
    }

    function test_PreemptiveMute_ExcludesLaterFollowFromEffectiveCounts() public {
        // Flags are per-edge state and may exist before the follow does.
        vm.startPrank(alice);
        graph.setMuted(bob, true);
        graph.follow(bob);
        vm.stopPrank();

        assertEq(graph.followerCount(bob), 1);
        assertEq(graph.effectiveFollowerCount(bob), 0);
        assertEq(graph.effectiveFollowingCount(alice), 0);

        vm.prank(alice);
        graph.setMuted(bob, false);
        assertEq(graph.effectiveFollowerCount(bob), 1);
        assertEq(graph.effectiveFollowingCount(alice), 1);
    }

    function test_UnfollowWhileBlocked_EffectiveCountsStayConsistent() public {
        vm.startPrank(alice);
        graph.follow(bob);
        graph.setBlocked(bob, true); // effective already 0 here
        graph.unfollow(bob); // raw drops; effective must not underflow
        vm.stopPrank();

        assertEq(graph.followerCount(bob), 0);
        assertEq(graph.effectiveFollowerCount(bob), 0);

        // Refollow while the block flag still stands: raw returns, effective does not.
        vm.prank(alice);
        graph.follow(bob);
        assertEq(graph.followerCount(bob), 1);
        assertEq(graph.effectiveFollowerCount(bob), 0);
    }

    function test_EffectiveCounts_RequireClearingEveryExclusionFlag() public {
        vm.startPrank(alice);
        graph.follow(bob);
        graph.setBlocked(bob, true);
        graph.setMuted(bob, true);

        // Clearing only one of two exclusion flags is not enough (v1: block and mute both exclude).
        graph.setBlocked(bob, false);
        assertEq(graph.effectiveFollowerCount(bob), 0);

        graph.setMuted(bob, false);
        vm.stopPrank();
        assertEq(graph.effectiveFollowerCount(bob), 1);
    }

    function test_SetMuted_IsIdempotent() public {
        vm.startPrank(alice);
        graph.setMuted(bob, true);
        graph.setMuted(bob, true);
        vm.stopPrank();

        assertTrue(graph.isMuted(alice, bob));

        vm.prank(alice);
        graph.setMuted(bob, false);
        assertFalse(graph.isMuted(alice, bob));
    }

    function test_Top8_CappedAtEight() public {
        vm.startPrank(alice);
        for (uint256 i = 1; i <= 8; i++) {
            graph.setTop8(address(uint160(0x70801000 + i)), true);
        }
        assertEq(graph.top8Count(alice), 8);

        vm.expectRevert(bytes("EFPEdgeFlagsV201: top8 full"));
        graph.setTop8(bob, true);

        // Removing one frees capacity again.
        graph.setTop8(address(uint160(0x70801001)), false);
        graph.setTop8(bob, true);
        vm.stopPrank();

        assertEq(graph.top8Count(alice), 8);
        assertTrue(graph.isTop8(alice, bob));
    }

    function test_Top8_SettingTwiceDoesNotInflateCount() public {
        vm.startPrank(alice);
        graph.setTop8(bob, true);
        graph.setTop8(bob, true);
        vm.stopPrank();

        assertEq(graph.top8Count(alice), 1);
    }

    function test_FollowedAt_TracksCurrentFollowStint() public {
        assertEq(graph.followedAt(alice, bob), 0);

        vm.warp(1000);
        vm.prank(alice);
        graph.follow(bob);
        assertEq(graph.followedAt(alice, bob), 1000);

        // Flag changes on the edge keep the stint timestamp intact.
        vm.warp(2000);
        vm.prank(alice);
        graph.setMuted(bob, true);
        assertEq(graph.followedAt(alice, bob), 1000);

        vm.prank(alice);
        graph.unfollow(bob);
        assertEq(graph.followedAt(alice, bob), 0);
        assertTrue(graph.isMuted(alice, bob)); // other flags survive the timestamp reset

        vm.warp(3000);
        vm.prank(alice);
        graph.follow(bob);
        assertEq(graph.followedAt(alice, bob), 3000); // a refollow starts a new stint
    }

    function test_Relation_PacksBothDirections() public {
        vm.prank(alice);
        graph.follow(bob);
        vm.prank(bob);
        graph.setBlocked(alice, true);

        uint256 packed = graph.relation(alice, bob);
        assertEq(packed & type(uint128).max, graph.FLAG_FOLLOW()); // alice -> bob
        assertEq(packed >> 128, graph.FLAG_BLOCK()); // bob -> alice
    }

    function test_RelationDetailed() public {
        vm.prank(alice);
        graph.follow(bob);
        vm.prank(bob);
        graph.setBlocked(alice, true);
        vm.prank(bob);
        graph.setMuted(alice, true);

        (bool aFollowsB, bool bFollowsA, bool aBlocksB, bool bBlocksA, bool aMutesB, bool bMutesA) =
            graph.relationDetailed(alice, bob);

        assertTrue(aFollowsB);
        assertFalse(bFollowsA);
        assertFalse(aBlocksB);
        assertTrue(bBlocksA);
        assertFalse(aMutesB);
        assertTrue(bMutesA);
    }

    function test_IsMutual() public {
        vm.prank(alice);
        graph.follow(bob);
        assertFalse(graph.isMutual(alice, bob));

        vm.prank(bob);
        graph.follow(alice);
        assertTrue(graph.isMutual(alice, bob));
        assertTrue(graph.isMutual(bob, alice));
    }

    /// @dev Any distinct non-zero pair can follow and unfollow with counts returning to zero.
    function testFuzz_FollowUnfollow_RoundTrip(address from, address to) public {
        vm.assume(from != address(0) && to != address(0) && from != to);

        vm.startPrank(from);
        graph.follow(to);
        assertTrue(graph.isFollowing(from, to));
        assertEq(graph.followerCount(to), 1);
        assertEq(graph.followingCount(from), 1);

        graph.unfollow(to);
        vm.stopPrank();

        assertFalse(graph.isFollowing(from, to));
        assertEq(graph.followerCount(to), 0);
        assertEq(graph.followingCount(from), 0);
        assertEq(graph.effectiveFollowerCount(to), 0);
        assertEq(graph.effectiveFollowingCount(from), 0);
    }
}

/// @title EFPEdgeFlagsV201GasBench
/// @notice Shared concept gas scenarios over {EFPEdgeFlagsV201}.
contract EFPEdgeFlagsV201GasBench is ConceptGasBench {
    EFPEdgeFlagsV201 internal graph;

    function setUp() public virtual {
        graph = new EFPEdgeFlagsV201();
        _seedGraph();
    }

    function _gasFollow(address from, address to) internal override {
        vm.prank(from);
        graph.follow(to);
    }

    function _gasUnfollow(address from, address to) internal override {
        vm.prank(from);
        graph.unfollow(to);
    }

    function _gasBatchFollow(address from, address[] memory targets) internal override {
        vm.prank(from);
        graph.batchFollow(targets);
    }
}
