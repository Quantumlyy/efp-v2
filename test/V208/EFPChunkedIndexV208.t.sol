// SPDX-License-Identifier: MIT
pragma solidity ^0.8.23;

import {Test} from "forge-std/Test.sol";

import {EFPChunkedIndexV208} from "@efp/v2/V208/EFPChunkedIndexV208.sol";

import {ConceptGasBench} from "../concepts/ConceptGasBench.sol";

/// @title EFPChunkedIndexV208Test
/// @notice Unit tests for {EFPChunkedIndexV208}: append-only log semantics, bitmap activation,
///         chronological slot reuse, holey pagination and word-boundary behavior.
contract EFPChunkedIndexV208Test is Test {
    EFPChunkedIndexV208 internal graph;

    address internal alice = address(0xA11CE);
    address internal bob = address(0xB0B);
    address internal carol = address(0xCA801);
    address internal dave = address(0xDA7E);
    address internal eve = address(0xE7E);

    function setUp() public {
        graph = new EFPChunkedIndexV208();
    }

    function test_Follow_AppendsToLogAndSetsBit() public {
        vm.expectEmit(true, true, false, false);
        emit EFPChunkedIndexV208.Follow(alice, bob);

        vm.prank(alice);
        graph.follow(bob);

        assertTrue(graph.isFollowing(alice, bob));
        assertEq(graph.followerAppendCursor(bob), 1);
        assertEq(graph.activeFollowerCount(bob), 1);
        assertEq(graph.followerCount(bob), 1);
        assertEq(graph.followingCount(alice), 1);
        assertEq(graph.positionOf(bob, alice), 1); // seq 0, stored as seq + 1
        assertEq(graph.followerAtSeq(bob, 0), alice);
        assertTrue(graph.isActiveAt(bob, 0));
        assertEq(graph.activeBitmap(bob, 0), 1); // bit 0 of word 0
    }

    function test_Unfollow_ClearsBitButPreservesLog() public {
        vm.startPrank(alice);
        graph.follow(bob);

        vm.expectEmit(true, true, false, false);
        emit EFPChunkedIndexV208.Unfollow(alice, bob);
        graph.unfollow(bob);
        vm.stopPrank();

        assertFalse(graph.isFollowing(alice, bob));
        assertEq(graph.activeFollowerCount(bob), 0);
        assertEq(graph.followingCount(alice), 0);

        // The log entry is never deleted — only deactivated.
        assertEq(graph.followerAppendCursor(bob), 1);
        assertEq(graph.followerAtSeq(bob, 0), alice);
        assertFalse(graph.isActiveAt(bob, 0));
        assertEq(graph.positionOf(bob, alice), 1);
    }

    function test_Refollow_ReusesOriginalChronologicalSlot() public {
        vm.prank(alice);
        graph.follow(bob);
        vm.prank(carol);
        graph.follow(bob);

        vm.startPrank(alice);
        graph.unfollow(bob);
        graph.follow(bob); // re-activation, no new log entry
        vm.stopPrank();

        assertEq(graph.followerAppendCursor(bob), 2); // unchanged by the refollow
        assertEq(graph.positionOf(bob, alice), 1); // original seq 0 retained
        assertTrue(graph.isActiveAt(bob, 0));
        assertEq(graph.activeFollowerCount(bob), 2);

        // Chronological order preserved: alice (first-ever follow) still precedes carol.
        (address[] memory page,) = graph.followersPage(bob, 0, 10);
        assertEq(page.length, 2);
        assertEq(page[0], alice);
        assertEq(page[1], carol);
    }

    function test_FollowersPage_SkipsHoles() public {
        address[5] memory followers = [alice, carol, dave, eve, address(0xF00D)];
        for (uint256 i = 0; i < followers.length; i++) {
            vm.prank(followers[i]);
            graph.follow(bob);
        }

        // Punch holes at seq 1 (carol) and seq 3 (eve).
        vm.prank(carol);
        graph.unfollow(bob);
        vm.prank(eve);
        graph.unfollow(bob);

        // limit bounds the SCAN window, so pages can return fewer than `limit` entries.
        (address[] memory page1, uint256 next1) = graph.followersPage(bob, 0, 2);
        assertEq(page1.length, 1); // seq 0 active, seq 1 is a hole
        assertEq(page1[0], alice);
        assertEq(next1, 2);

        (address[] memory page2, uint256 next2) = graph.followersPage(bob, next1, 2);
        assertEq(page2.length, 1); // seq 2 active, seq 3 is a hole
        assertEq(page2[0], dave);
        assertEq(next2, 4);

        (address[] memory page3, uint256 next3) = graph.followersPage(bob, next2, 2);
        assertEq(page3.length, 1);
        assertEq(page3[0], address(0xF00D));
        assertEq(next3, 0); // log exhausted

        // Full scan in one go returns only active entries.
        (address[] memory all, uint256 nextAll) = graph.followersPage(bob, 0, 100);
        assertEq(all.length, 3);
        assertEq(nextAll, 0);

        // limit == 0 with a mid-log cursor would return nextCursor == cursor forever; reject it.
        vm.expectRevert(bytes("EFPChunkedIndexV208: zero limit"));
        graph.followersPage(bob, 1, 0);
    }

    function test_BitmapWordBoundary_Above256Followers() public {
        // 300 sequential followers crosses into the second bitmap word (seq 256+).
        for (uint256 i = 0; i < 300; i++) {
            vm.prank(address(uint160(0x500000 + i)));
            graph.follow(bob);
        }
        assertEq(graph.activeFollowerCount(bob), 300);
        assertEq(graph.followerAppendCursor(bob), 300);

        // Deactivate seq 270 (word 1, bit 14).
        address follower270 = address(uint160(0x500000 + 270));
        vm.prank(follower270);
        graph.unfollow(bob);

        assertFalse(graph.isFollowing(follower270, bob));
        assertFalse(graph.isActiveAt(bob, 270));
        assertTrue(graph.isActiveAt(bob, 269));
        assertEq(graph.activeBitmap(bob, 1) & (1 << 14), 0);
        assertEq(graph.activeFollowerCount(bob), 299);

        // Page across the word boundary skips exactly the punched hole.
        (address[] memory page, uint256 next) = graph.followersPage(bob, 250, 30);
        assertEq(page.length, 29);
        assertEq(next, 280);
        assertEq(page[0], address(uint160(0x500000 + 250)));
        // seq 270 is skipped: entry 20 in the page is seq 271.
        assertEq(page[20], address(uint160(0x500000 + 271)));
    }

    function test_FirstFollowedAt_PermanentAcrossRefollow() public {
        assertEq(graph.firstFollowedAt(bob, alice), 0); // never followed

        vm.warp(100);
        vm.prank(alice);
        graph.follow(bob);
        assertEq(graph.firstFollowedAt(bob, alice), 100);
        assertEq(graph.followerAtSeq(bob, 0), alice); // address survives the packing

        vm.warp(300);
        vm.startPrank(alice);
        graph.unfollow(bob);
        assertEq(graph.firstFollowedAt(bob, alice), 100); // history is permanent
        graph.follow(bob);
        vm.stopPrank();

        // Refollow reuses the original log slot: first-follow identity is preserved.
        assertEq(graph.firstFollowedAt(bob, alice), 100);
        assertEq(graph.followerAppendCursor(bob), 1);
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

        vm.prank(alice);
        graph.batchUnfollow(targets);
        assertEq(graph.followingCount(alice), 0);
        assertEq(graph.followerCount(bob), 0);
    }

    function test_RevertWhen_DoubleFollow() public {
        vm.startPrank(alice);
        graph.follow(bob);
        vm.expectRevert(bytes("EFPChunkedIndexV208: already following"));
        graph.follow(bob);
        vm.stopPrank();
    }

    function test_RevertWhen_UnfollowWithoutHistory() public {
        vm.prank(alice);
        vm.expectRevert(bytes("EFPChunkedIndexV208: not following"));
        graph.unfollow(bob);
    }

    function test_RevertWhen_UnfollowTwice() public {
        vm.startPrank(alice);
        graph.follow(bob);
        graph.unfollow(bob);
        vm.expectRevert(bytes("EFPChunkedIndexV208: not following"));
        graph.unfollow(bob);
        vm.stopPrank();
    }

    function test_RevertWhen_SelfOrZeroTarget() public {
        vm.startPrank(alice);
        vm.expectRevert(bytes("EFPChunkedIndexV208: self edge"));
        graph.follow(alice);
        vm.expectRevert(bytes("EFPChunkedIndexV208: zero target"));
        graph.follow(address(0));
        vm.stopPrank();
    }

    /// @dev Round trip: counts return to zero, log history remains.
    function testFuzz_FollowUnfollow_RoundTrip(address from, address to) public {
        vm.assume(from != address(0) && to != address(0) && from != to);

        vm.startPrank(from);
        graph.follow(to);
        assertTrue(graph.isFollowing(from, to));

        graph.unfollow(to);
        vm.stopPrank();

        assertFalse(graph.isFollowing(from, to));
        assertEq(graph.activeFollowerCount(to), 0);
        assertEq(graph.followingCount(from), 0);
        assertEq(graph.followerAppendCursor(to), 1); // history is permanent
    }
}

/// @title EFPChunkedIndexV208GasBench
/// @notice Shared concept gas scenarios over {EFPChunkedIndexV208}. The design's headline is the
///         unfollow/refollow profile: bit flips instead of array surgery.
contract EFPChunkedIndexV208GasBench is ConceptGasBench {
    EFPChunkedIndexV208 internal graph;

    function setUp() public {
        graph = new EFPChunkedIndexV208();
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
