// SPDX-License-Identifier: MIT
pragma solidity ^0.8.23;

import {Test} from "forge-std/Test.sol";

import {EFPEdgeRegistryV202} from "@efp/v2/V202/EFPEdgeRegistryV202.sol";

import {ConceptGasBench} from "../concepts/ConceptGasBench.sol";

/// @title EFPEdgeRegistryV202Test
/// @notice Unit tests for {EFPEdgeRegistryV202}: dual adjacency bookkeeping, swap-and-pop index
///         integrity, enumeration and pagination.
contract EFPEdgeRegistryV202Test is Test {
    EFPEdgeRegistryV202 internal graph;

    address internal alice = address(0xA11CE);
    address internal bob = address(0xB0B);
    address internal carol = address(0xCA801);
    address internal dave = address(0xDA7E);
    address internal eve = address(0xE7E);

    function setUp() public {
        graph = new EFPEdgeRegistryV202();
    }

    function test_Follow_WritesEdgeAndBothAdjacencies() public {
        vm.warp(1000);

        vm.expectEmit(true, true, false, false);
        emit EFPEdgeRegistryV202.Follow(alice, bob);

        vm.prank(alice);
        graph.follow(bob);

        assertTrue(graph.isFollowing(alice, bob));
        assertEq(graph.followingCount(alice), 1);
        assertEq(graph.followerCount(bob), 1);
        assertEq(graph.followingAt(alice, 0), bob);
        assertEq(graph.followerAt(bob, 0), alice);

        (bool active, uint32 outIndex, uint32 inIndex, uint64 followedAt) = graph.edgeState(alice, bob);
        assertTrue(active);
        assertEq(outIndex, 0);
        assertEq(inIndex, 0);
        assertEq(followedAt, 1000);
        assertEq(graph.followedAt(alice, bob), 1000);
    }

    function test_Unfollow_RemovesEdgeAndClearsState() public {
        vm.startPrank(alice);
        graph.follow(bob);

        vm.expectEmit(true, true, false, false);
        emit EFPEdgeRegistryV202.Unfollow(alice, bob);
        graph.unfollow(bob);
        vm.stopPrank();

        assertFalse(graph.isFollowing(alice, bob));
        assertEq(graph.followingCount(alice), 0);
        assertEq(graph.followerCount(bob), 0);

        (bool active, uint32 outIndex, uint32 inIndex, uint64 followedAt) = graph.edgeState(alice, bob);
        assertFalse(active);
        assertEq(outIndex, 0);
        assertEq(inIndex, 0);
        assertEq(followedAt, 0);
        assertEq(graph.followedAt(alice, bob), 0);
    }

    function test_Unfollow_SwapAndPop_FixesInboundIndexes() public {
        vm.prank(carol);
        graph.follow(bob); // inIndex 0
        vm.prank(dave);
        graph.follow(bob); // inIndex 1
        vm.prank(eve);
        graph.follow(bob); // inIndex 2

        // Removing the first element moves the last (eve) into its place.
        vm.prank(carol);
        graph.unfollow(bob);

        assertEq(graph.followerCount(bob), 2);
        assertEq(graph.followerAt(bob, 0), eve);
        assertEq(graph.followerAt(bob, 1), dave);

        (,, uint32 eveIn,) = graph.edgeState(eve, bob);
        assertEq(eveIn, 0);

        // Remove the moved element again to prove its recorded index stayed correct.
        vm.prank(eve);
        graph.unfollow(bob);

        assertEq(graph.followerCount(bob), 1);
        assertEq(graph.followerAt(bob, 0), dave);
        (,, uint32 daveIn,) = graph.edgeState(dave, bob);
        assertEq(daveIn, 0);
    }

    function test_Unfollow_SwapAndPop_FixesOutboundIndexes() public {
        vm.startPrank(alice);
        graph.follow(bob); // outIndex 0
        graph.follow(carol); // outIndex 1
        graph.follow(dave); // outIndex 2

        // Removing the middle entry moves the last (dave) into index 1.
        graph.unfollow(carol);
        vm.stopPrank();

        assertEq(graph.followingCount(alice), 2);
        assertEq(graph.followingAt(alice, 0), bob);
        assertEq(graph.followingAt(alice, 1), dave);

        (, uint32 daveOut,,) = graph.edgeState(alice, dave);
        assertEq(daveOut, 1);
    }

    function test_Refollow_AppendsAtEnd() public {
        vm.warp(500);
        vm.startPrank(alice);
        graph.follow(bob);
        graph.follow(carol);
        graph.unfollow(bob);
        vm.warp(900);
        graph.follow(bob);
        vm.stopPrank();

        assertEq(graph.followingCount(alice), 2);
        assertEq(graph.followingAt(alice, 0), carol);
        assertEq(graph.followingAt(alice, 1), bob);
        (, uint32 outIndex,,) = graph.edgeState(alice, bob);
        assertEq(outIndex, 1);
        assertEq(graph.followedAt(alice, bob), 900); // refollow starts a fresh stint
    }

    function test_FollowersPage_WalksWithCursor() public {
        address[5] memory followers = [carol, dave, eve, address(0xF00D), address(0xFEED)];
        for (uint256 i = 0; i < followers.length; i++) {
            vm.prank(followers[i]);
            graph.follow(bob);
        }

        (address[] memory page1, uint256 next1) = graph.followersPage(bob, 0, 2);
        assertEq(page1.length, 2);
        assertEq(page1[0], carol);
        assertEq(page1[1], dave);
        assertEq(next1, 2);

        (address[] memory page2, uint256 next2) = graph.followersPage(bob, next1, 2);
        assertEq(page2.length, 2);
        assertEq(page2[0], eve);
        assertEq(next2, 4);

        (address[] memory page3, uint256 next3) = graph.followersPage(bob, next2, 2);
        assertEq(page3.length, 1);
        assertEq(page3[0], address(0xFEED));
        assertEq(next3, 0); // 0 signals exhaustion

        (address[] memory empty, uint256 next4) = graph.followersPage(bob, 99, 2);
        assertEq(empty.length, 0);
        assertEq(next4, 0);

        // limit == 0 would make the nextCursor protocol loop forever; reject it outright.
        vm.expectRevert(bytes("EFPEdgeRegistryV202: zero limit"));
        graph.followersPage(bob, 1, 0);
    }

    function test_FollowingPage_WalksWithCursor() public {
        vm.startPrank(alice);
        graph.follow(bob);
        graph.follow(carol);
        graph.follow(dave);
        vm.stopPrank();

        (address[] memory page, uint256 next) = graph.followingPage(alice, 1, 10);
        assertEq(page.length, 2);
        assertEq(page[0], carol);
        assertEq(page[1], dave);
        assertEq(next, 0);
    }

    function test_BatchFollow_And_BatchUnfollow() public {
        address[] memory targets = new address[](3);
        targets[0] = bob;
        targets[1] = carol;
        targets[2] = dave;

        vm.prank(alice);
        graph.batchFollow(targets);
        assertEq(graph.followingCount(alice), 3);
        assertEq(graph.followerCount(carol), 1);

        vm.prank(alice);
        graph.batchUnfollow(targets);
        assertEq(graph.followingCount(alice), 0);
        assertEq(graph.followerCount(carol), 0);
    }

    function test_RevertWhen_DoubleFollow() public {
        vm.startPrank(alice);
        graph.follow(bob);
        vm.expectRevert(bytes("EFPEdgeRegistryV202: already following"));
        graph.follow(bob);
        vm.stopPrank();
    }

    function test_RevertWhen_UnfollowWithoutEdge() public {
        vm.prank(alice);
        vm.expectRevert(bytes("EFPEdgeRegistryV202: not following"));
        graph.unfollow(bob);
    }

    function test_RevertWhen_SelfOrZeroTarget() public {
        vm.startPrank(alice);
        vm.expectRevert(bytes("EFPEdgeRegistryV202: self edge"));
        graph.follow(alice);
        vm.expectRevert(bytes("EFPEdgeRegistryV202: zero target"));
        graph.follow(address(0));
        vm.stopPrank();
    }

    /// @dev Follow/unfollow round trip leaves both adjacency sets empty for any distinct pair.
    function testFuzz_FollowUnfollow_RoundTrip(address from, address to) public {
        vm.assume(from != address(0) && to != address(0) && from != to);

        vm.startPrank(from);
        graph.follow(to);
        assertTrue(graph.isFollowing(from, to));
        assertEq(graph.followerAt(to, 0), from);

        graph.unfollow(to);
        vm.stopPrank();

        assertFalse(graph.isFollowing(from, to));
        assertEq(graph.followingCount(from), 0);
        assertEq(graph.followerCount(to), 0);
    }
}

/// @title EFPEdgeRegistryV202GasBench
/// @notice Shared concept gas scenarios over {EFPEdgeRegistryV202}.
contract EFPEdgeRegistryV202GasBench is ConceptGasBench {
    EFPEdgeRegistryV202 internal graph;

    function setUp() public {
        graph = new EFPEdgeRegistryV202();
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
