// SPDX-License-Identifier: MIT
pragma solidity ^0.8.23;

import {Test} from "forge-std/Test.sol";

import {EFPCompressedGraphV203} from "@efp/v2/V203/EFPCompressedGraphV203.sol";

import {ConceptGasBench} from "../concepts/ConceptGasBench.sol";

/// @title EFPCompressedGraphV203Test
/// @notice Unit tests for {EFPCompressedGraphV203}: lazy vertex-id assignment, id stability,
///         packed adjacency bookkeeping and address translation on the read surface.
contract EFPCompressedGraphV203Test is Test {
    EFPCompressedGraphV203 internal graph;

    address internal alice = address(0xA11CE);
    address internal bob = address(0xB0B);
    address internal carol = address(0xCA801);
    address internal dave = address(0xDA7E);
    address internal eve = address(0xE7E);

    function setUp() public {
        graph = new EFPCompressedGraphV203();
    }

    function test_Follow_AssignsVertexIdsLazily() public {
        assertEq(graph.idOf(alice), 0);
        assertEq(graph.idOf(bob), 0);

        vm.expectEmit(true, true, false, false);
        emit EFPCompressedGraphV203.VertexRegistered(alice, 1);
        vm.expectEmit(true, true, false, false);
        emit EFPCompressedGraphV203.VertexRegistered(bob, 2);
        vm.expectEmit(true, true, false, false);
        emit EFPCompressedGraphV203.Follow(alice, bob);

        vm.prank(alice);
        graph.follow(bob);

        assertEq(graph.idOf(alice), 1);
        assertEq(graph.idOf(bob), 2);
        assertEq(graph.addressOf(1), alice);
        assertEq(graph.addressOf(2), bob);
        assertEq(graph.totalVertices(), 2);

        assertTrue(graph.isFollowing(alice, bob));
        assertEq(graph.followingCount(alice), 1);
        assertEq(graph.followerCount(bob), 1);
        assertEq(graph.followingAt(alice, 0), bob);
        assertEq(graph.followerAt(bob, 0), alice);
    }

    function test_VertexIds_StableAcrossUnfollowAndRefollow() public {
        vm.startPrank(alice);
        graph.follow(bob);
        uint64 aliceId = graph.idOf(alice);
        uint64 bobId = graph.idOf(bob);

        graph.unfollow(bob);
        graph.follow(bob);
        vm.stopPrank();

        assertEq(graph.idOf(alice), aliceId);
        assertEq(graph.idOf(bob), bobId);
        assertEq(graph.totalVertices(), 2);
    }

    function test_ExistingVertices_GetNoNewIds() public {
        vm.prank(alice);
        graph.follow(bob); // ids 1, 2

        vm.prank(carol);
        graph.follow(bob); // carol gets 3, bob keeps 2

        assertEq(graph.idOf(carol), 3);
        assertEq(graph.idOf(bob), 2);
        assertEq(graph.totalVertices(), 3);
    }

    function test_IsFollowing_FalseForUnregisteredAccounts() public view {
        assertFalse(graph.isFollowing(alice, bob));
    }

    function test_Unfollow_SwapAndPop_FixesInboundIndexes() public {
        vm.prank(carol);
        graph.follow(bob);
        vm.prank(dave);
        graph.follow(bob);
        vm.prank(eve);
        graph.follow(bob);

        vm.prank(carol);
        graph.unfollow(bob);

        assertEq(graph.followerCount(bob), 2);
        assertEq(graph.followerAt(bob, 0), eve); // last element moved into slot 0
        assertEq(graph.followerAt(bob, 1), dave);

        // The moved entry must still unfollow cleanly (its recorded index was repaired).
        vm.prank(eve);
        graph.unfollow(bob);
        assertEq(graph.followerCount(bob), 1);
        assertEq(graph.followerAt(bob, 0), dave);
    }

    function test_Unfollow_SwapAndPop_FixesOutboundIndexes() public {
        vm.startPrank(alice);
        graph.follow(bob);
        graph.follow(carol);
        graph.follow(dave);
        graph.unfollow(carol);
        vm.stopPrank();

        assertEq(graph.followingCount(alice), 2);
        assertEq(graph.followingAt(alice, 0), bob);
        assertEq(graph.followingAt(alice, 1), dave);

        vm.prank(alice);
        graph.unfollow(dave);
        assertEq(graph.followingCount(alice), 1);
        assertEq(graph.followingAt(alice, 0), bob);
    }

    function test_FollowedAt_StoredInsidePackedEdge() public {
        vm.warp(1234);
        vm.prank(alice);
        graph.follow(bob);
        assertEq(graph.followedAt(alice, bob), 1234);

        vm.prank(alice);
        graph.unfollow(bob);
        assertEq(graph.followedAt(alice, bob), 0);
    }

    function test_FollowersPage_TranslatesIdsToAddresses() public {
        vm.prank(carol);
        graph.follow(bob);
        vm.prank(dave);
        graph.follow(bob);
        vm.prank(eve);
        graph.follow(bob);

        (address[] memory page1, uint256 next1) = graph.followersPage(bob, 0, 2);
        assertEq(page1.length, 2);
        assertEq(page1[0], carol);
        assertEq(page1[1], dave);
        assertEq(next1, 2);

        (address[] memory page2, uint256 next2) = graph.followersPage(bob, next1, 2);
        assertEq(page2.length, 1);
        assertEq(page2[0], eve);
        assertEq(next2, 0);

        vm.expectRevert(bytes("EFPCompressedGraphV203: zero limit"));
        graph.followersPage(bob, 1, 0);
    }

    function test_FollowingPage_TranslatesIdsToAddresses() public {
        vm.startPrank(alice);
        graph.follow(bob);
        graph.follow(carol);
        vm.stopPrank();

        (address[] memory page, uint256 next) = graph.followingPage(alice, 0, 10);
        assertEq(page.length, 2);
        assertEq(page[0], bob);
        assertEq(page[1], carol);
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
        assertEq(graph.totalVertices(), 4);

        vm.prank(alice);
        graph.batchUnfollow(targets);
        assertEq(graph.followingCount(alice), 0);
        assertEq(graph.totalVertices(), 4); // ids are never reclaimed
    }

    function test_RevertWhen_DoubleFollow() public {
        vm.startPrank(alice);
        graph.follow(bob);
        vm.expectRevert(bytes("EFPCompressedGraphV203: already following"));
        graph.follow(bob);
        vm.stopPrank();
    }

    function test_RevertWhen_UnfollowWithoutEdge() public {
        vm.prank(alice);
        vm.expectRevert(bytes("EFPCompressedGraphV203: not following"));
        graph.unfollow(bob);
    }

    function test_RevertWhen_SelfOrZeroTarget() public {
        vm.startPrank(alice);
        vm.expectRevert(bytes("EFPCompressedGraphV203: self edge"));
        graph.follow(alice);
        vm.expectRevert(bytes("EFPCompressedGraphV203: zero target"));
        graph.follow(address(0));
        vm.stopPrank();
    }

    /// @dev Round trip for any distinct pair: ids persist, adjacency empties.
    function testFuzz_FollowUnfollow_RoundTrip(address from, address to) public {
        vm.assume(from != address(0) && to != address(0) && from != to);

        vm.startPrank(from);
        graph.follow(to);
        assertTrue(graph.isFollowing(from, to));

        graph.unfollow(to);
        vm.stopPrank();

        assertFalse(graph.isFollowing(from, to));
        assertEq(graph.followingCount(from), 0);
        assertEq(graph.followerCount(to), 0);
        assertEq(graph.addressOf(graph.idOf(from)), from);
        assertEq(graph.addressOf(graph.idOf(to)), to);
    }
}

/// @title EFPCompressedGraphV203GasBench
/// @notice Shared concept gas scenarios over {EFPCompressedGraphV203}. The cold-actor scenario
///         includes one-time vertex-id assignment; the warm scenario shows packed-array marginals.
contract EFPCompressedGraphV203GasBench is ConceptGasBench {
    EFPCompressedGraphV203 internal graph;

    function setUp() public {
        graph = new EFPCompressedGraphV203();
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
