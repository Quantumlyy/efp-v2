// SPDX-License-Identifier: MIT
pragma solidity ^0.8.23;

import {Test} from "forge-std/Test.sol";

import {EFPInboundShardV204} from "@efp/v2/V204/EFPInboundShardV204.sol";
import {EFPShardedGraphV204} from "@efp/v2/V204/EFPShardedGraphV204.sol";

import {ConceptGasBench} from "../concepts/ConceptGasBench.sol";

/// @title EFPShardedGraphV204Test
/// @notice Unit tests for {EFPShardedGraphV204}: deterministic shard routing, registry-gated shard
///         writes, and cross-contract follower bookkeeping.
contract EFPShardedGraphV204Test is Test {
    EFPShardedGraphV204 internal graph;

    address internal alice = address(0xA11CE);
    address internal bob = address(0xB0B);
    address internal carol = address(0xCA801);
    address internal dave = address(0xDA7E);
    address internal eve = address(0xE7E);

    function setUp() public {
        graph = new EFPShardedGraphV204();
    }

    function test_Constructor_DeploysAllShards() public view {
        for (uint256 i = 0; i < graph.SHARD_COUNT(); i++) {
            address shard = graph.shardAt(i);
            assertTrue(shard != address(0));
            assertEq(EFPInboundShardV204(shard).registry(), address(graph));
        }
    }

    function test_ShardRouting_IsDeterministicModulo() public view {
        uint256 expected = uint256(uint160(bob)) % graph.SHARD_COUNT();
        assertEq(graph.shardIndexOf(bob), expected);
        assertEq(address(graph.shardFor(bob)), graph.shardAt(expected));
        // Same input, same shard, every time.
        assertEq(address(graph.shardFor(bob)), address(graph.shardFor(bob)));
    }

    function test_Follow_WritesOutboundLocallyAndInboundToShard() public {
        vm.expectEmit(true, true, false, false);
        emit EFPShardedGraphV204.Follow(alice, bob);

        vm.prank(alice);
        graph.follow(bob);

        assertTrue(graph.isFollowing(alice, bob));
        assertEq(graph.followingCount(alice), 1);
        assertEq(graph.followingAt(alice, 0), bob);

        // Inbound state lives on bob's shard; the registry view routes there.
        EFPInboundShardV204 shard = graph.shardFor(bob);
        assertEq(shard.followerCount(bob), 1);
        assertEq(shard.followerAt(bob, 0), alice);
        assertTrue(shard.hasFollower(bob, alice));
        assertEq(graph.followerCount(bob), 1);
        assertEq(graph.followerAt(bob, 0), alice);
    }

    function test_Unfollow_RemovesFromBothSides() public {
        vm.startPrank(alice);
        graph.follow(bob);

        vm.expectEmit(true, true, false, false);
        emit EFPShardedGraphV204.Unfollow(alice, bob);
        graph.unfollow(bob);
        vm.stopPrank();

        assertFalse(graph.isFollowing(alice, bob));
        assertEq(graph.followingCount(alice), 0);
        assertEq(graph.followerCount(bob), 0);
        assertFalse(graph.shardFor(bob).hasFollower(bob, alice));
    }

    function test_ShardSwapAndPop_KeepsFollowerSetConsistent() public {
        vm.prank(carol);
        graph.follow(bob);
        vm.prank(dave);
        graph.follow(bob);
        vm.prank(eve);
        graph.follow(bob);

        vm.prank(carol);
        graph.unfollow(bob);

        assertEq(graph.followerCount(bob), 2);
        assertEq(graph.followerAt(bob, 0), eve); // last entry moved into the vacated slot
        assertEq(graph.followerAt(bob, 1), dave);

        // The moved follower can still unfollow cleanly afterwards.
        vm.prank(eve);
        graph.unfollow(bob);
        assertEq(graph.followerCount(bob), 1);
        assertEq(graph.followerAt(bob, 0), dave);
    }

    function test_OutboundSwapAndPop_KeepsFollowingSetConsistent() public {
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

    function test_FollowedAt_StoredOnRegistryEdge() public {
        vm.warp(4242);
        vm.prank(alice);
        graph.follow(bob);
        assertEq(graph.followedAt(alice, bob), 4242);

        vm.prank(alice);
        graph.unfollow(bob);
        assertEq(graph.followedAt(alice, bob), 0);
    }

    function test_FollowersPage_RoutesThroughShard() public {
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

        vm.expectRevert(bytes("EFPInboundShardV204: zero limit"));
        graph.followersPage(bob, 1, 0);
    }

    function test_RevertWhen_ShardCalledDirectly() public {
        EFPInboundShardV204 shard = graph.shardFor(bob);

        vm.prank(alice);
        vm.expectRevert(bytes("EFPInboundShardV204: not registry"));
        shard.addFollower(bob, alice);

        vm.prank(alice);
        vm.expectRevert(bytes("EFPInboundShardV204: not registry"));
        shard.removeFollower(bob, alice);
    }

    function test_BatchFollow_And_BatchUnfollow() public {
        address[] memory targets = new address[](3);
        targets[0] = bob;
        targets[1] = carol;
        targets[2] = dave;

        vm.prank(alice);
        graph.batchFollow(targets);
        assertEq(graph.followingCount(alice), 3);
        assertEq(graph.followerCount(bob), 1);
        assertEq(graph.followerCount(carol), 1);
        assertEq(graph.followerCount(dave), 1);

        vm.prank(alice);
        graph.batchUnfollow(targets);
        assertEq(graph.followingCount(alice), 0);
        assertEq(graph.followerCount(bob), 0);
    }

    function test_RevertWhen_DoubleFollow() public {
        vm.startPrank(alice);
        graph.follow(bob);
        vm.expectRevert(bytes("EFPShardedGraphV204: already following"));
        graph.follow(bob);
        vm.stopPrank();
    }

    function test_RevertWhen_UnfollowWithoutEdge() public {
        vm.prank(alice);
        vm.expectRevert(bytes("EFPShardedGraphV204: not following"));
        graph.unfollow(bob);
    }

    function test_RevertWhen_SelfOrZeroTarget() public {
        vm.startPrank(alice);
        vm.expectRevert(bytes("EFPShardedGraphV204: self edge"));
        graph.follow(alice);
        vm.expectRevert(bytes("EFPShardedGraphV204: zero target"));
        graph.follow(address(0));
        vm.stopPrank();
    }

    /// @dev Round trip for any distinct pair, including shard-side state.
    function testFuzz_FollowUnfollow_RoundTrip(address from, address to) public {
        vm.assume(from != address(0) && to != address(0) && from != to);

        vm.startPrank(from);
        graph.follow(to);
        assertTrue(graph.isFollowing(from, to));
        assertTrue(graph.shardFor(to).hasFollower(to, from));

        graph.unfollow(to);
        vm.stopPrank();

        assertFalse(graph.isFollowing(from, to));
        assertEq(graph.followerCount(to), 0);
        assertEq(graph.followingCount(from), 0);
    }
}

/// @title EFPShardedGraphV204GasBench
/// @notice Shared concept gas scenarios over {EFPShardedGraphV204}. Numbers carry the external
///         call + cold-account overhead the chat attributed to sharding (~+5k–15k per write).
contract EFPShardedGraphV204GasBench is ConceptGasBench {
    EFPShardedGraphV204 internal graph;

    function setUp() public {
        graph = new EFPShardedGraphV204();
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
