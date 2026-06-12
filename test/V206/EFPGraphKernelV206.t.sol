// SPDX-License-Identifier: MIT
pragma solidity ^0.8.23;

import {Test} from "forge-std/Test.sol";

import {EFPGraphKernelV206} from "@efp/v2/V206/EFPGraphKernelV206.sol";

import {ConceptGasBench} from "../concepts/ConceptGasBench.sol";

/// @title EFPGraphKernelV206Test
/// @notice Unit tests for {EFPGraphKernelV206}: namespaced edges, promoted-vs-unpromoted
///         indexing, upsert/clear semantics and the address-flavored follow sugar.
contract EFPGraphKernelV206Test is Test {
    EFPGraphKernelV206 internal kernel;

    address internal alice = address(0xA11CE);
    address internal bob = address(0xB0B);
    address internal carol = address(0xCA801);
    address internal dave = address(0xDA7E);
    address internal eve = address(0xE7E);

    // Local mirrors so pranked calls never evaluate kernel getters in their argument lists
    // (vm.prank/vm.expectRevert would be consumed by those external view calls).
    bytes32 internal constant NS_FOLLOW = keccak256("FOLLOW");
    bytes32 internal constant NS_BLOCK = keccak256("BLOCK");
    bytes32 internal constant NS_MUTE = keccak256("MUTE");
    bytes32 internal constant NS_TOP8 = keccak256("TOP8");
    bytes32 internal constant NS_APP_CUSTOM = keccak256("APP_CUSTOM");

    function setUp() public {
        kernel = new EFPGraphKernelV206();
    }

    /// @dev Pure local vertex encoding (no kernel call — keeps pranks/expectReverts intact).
    function _v(address account) internal pure returns (bytes32) {
        return bytes32(uint256(uint160(account)));
    }

    function test_PromotedNamespaces() public view {
        // Local mirrors must match the kernel's constants.
        assertEq(kernel.NS_FOLLOW(), NS_FOLLOW);
        assertEq(kernel.NS_BLOCK(), NS_BLOCK);
        assertEq(kernel.NS_MUTE(), NS_MUTE);
        assertEq(kernel.NS_TOP8(), NS_TOP8);

        assertTrue(kernel.isPromoted(NS_FOLLOW));
        assertTrue(kernel.isPromoted(NS_BLOCK));
        assertTrue(kernel.isPromoted(NS_MUTE));
        assertTrue(kernel.isPromoted(NS_TOP8));
        assertFalse(kernel.isPromoted(NS_APP_CUSTOM));
    }

    function test_FollowSugar_WritesFollowNamespace() public {
        vm.warp(1000);
        // The FOLLOW payload doubles as the stint timestamp (nonzero == edge exists).
        vm.expectEmit(true, true, true, true);
        emit EFPGraphKernelV206.EdgeSet(NS_FOLLOW, _v(alice), _v(bob), 1000);

        vm.prank(alice);
        kernel.follow(bob);

        assertTrue(kernel.isFollowing(alice, bob));
        assertTrue(kernel.hasEdge(NS_FOLLOW, _v(alice), _v(bob)));
        assertEq(kernel.edgeData(NS_FOLLOW, _v(alice), _v(bob)), 1000);
        assertEq(kernel.followedAt(alice, bob), 1000);
        assertEq(kernel.followingCount(alice), 1);
        assertEq(kernel.followerCount(bob), 1);
        assertEq(kernel.followerAt(bob, 0), alice);
        assertEq(kernel.followingAt(alice, 0), bob);
        assertEq(kernel.outDegree(NS_FOLLOW, _v(alice)), 1);
        assertEq(kernel.inDegree(NS_FOLLOW, _v(bob)), 1);
    }

    function test_FollowedAt_PayloadIsStintTimestamp() public {
        vm.warp(100);
        vm.prank(alice);
        kernel.follow(bob);
        assertEq(kernel.followedAt(alice, bob), 100);

        vm.prank(alice);
        kernel.unfollow(bob);
        assertEq(kernel.followedAt(alice, bob), 0);

        vm.warp(900);
        vm.prank(alice);
        kernel.follow(bob);
        assertEq(kernel.followedAt(alice, bob), 900); // refollow stamps a fresh stint
    }

    function test_UnfollowSugar_ClearsEdge() public {
        vm.startPrank(alice);
        kernel.follow(bob);

        vm.expectEmit(true, true, true, false);
        emit EFPGraphKernelV206.EdgeCleared(NS_FOLLOW, _v(alice), _v(bob));
        kernel.unfollow(bob);
        vm.stopPrank();

        assertFalse(kernel.isFollowing(alice, bob));
        assertEq(kernel.followerCount(bob), 0);
        assertEq(kernel.followingCount(alice), 0);
        assertEq(kernel.edgeData(NS_FOLLOW, _v(alice), _v(bob)), 0);
    }

    function test_Namespaces_AreIndependent() public {
        vm.startPrank(alice);
        kernel.follow(bob);
        kernel.setEdge(NS_BLOCK, _v(bob), 1);
        kernel.setEdge(NS_MUTE, _v(bob), 1);
        vm.stopPrank();

        assertTrue(kernel.hasEdge(NS_FOLLOW, _v(alice), _v(bob)));
        assertTrue(kernel.hasEdge(NS_BLOCK, _v(alice), _v(bob)));
        assertTrue(kernel.hasEdge(NS_MUTE, _v(alice), _v(bob)));
        assertFalse(kernel.hasEdge(NS_TOP8, _v(alice), _v(bob)));

        // Clearing one namespace leaves the others untouched.
        vm.prank(alice);
        kernel.clearEdge(NS_BLOCK, _v(bob));

        assertFalse(kernel.hasEdge(NS_BLOCK, _v(alice), _v(bob)));
        assertTrue(kernel.hasEdge(NS_FOLLOW, _v(alice), _v(bob)));
        assertEq(kernel.inDegree(NS_FOLLOW, _v(bob)), 1);
        assertEq(kernel.inDegree(NS_BLOCK, _v(bob)), 0);
    }

    function test_SetEdge_UpsertsDataWithoutReindexing() public {
        vm.startPrank(alice);
        kernel.setEdge(NS_TOP8, _v(bob), 1);
        kernel.setEdge(NS_TOP8, _v(bob), 42); // update payload in place
        vm.stopPrank();

        assertEq(kernel.edgeData(NS_TOP8, _v(alice), _v(bob)), 42);
        assertEq(kernel.outDegree(NS_TOP8, _v(alice)), 1); // not double-indexed
        assertEq(kernel.inDegree(NS_TOP8, _v(bob)), 1);
    }

    function test_UnpromotedNamespace_PointQueryOnly() public {
        vm.prank(alice);
        kernel.setEdge(NS_APP_CUSTOM, _v(bob), 0xBEEF);

        // Point query works...
        assertTrue(kernel.hasEdge(NS_APP_CUSTOM, _v(alice), _v(bob)));
        assertEq(kernel.edgeData(NS_APP_CUSTOM, _v(alice), _v(bob)), 0xBEEF);

        // ...but no reverse/forward indexes are maintained.
        assertEq(kernel.inDegree(NS_APP_CUSTOM, _v(bob)), 0);
        assertEq(kernel.outDegree(NS_APP_CUSTOM, _v(alice)), 0);

        vm.prank(alice);
        kernel.clearEdge(NS_APP_CUSTOM, _v(bob));
        assertFalse(kernel.hasEdge(NS_APP_CUSTOM, _v(alice), _v(bob)));
    }

    function test_ClearEdge_SwapAndPop_KeepsPromotedIndexConsistent() public {
        vm.prank(carol);
        kernel.follow(bob);
        vm.prank(dave);
        kernel.follow(bob);
        vm.prank(eve);
        kernel.follow(bob);

        vm.prank(carol);
        kernel.unfollow(bob);

        assertEq(kernel.followerCount(bob), 2);
        assertEq(kernel.followerAt(bob, 0), eve); // last in-edge moved into the vacated slot
        assertEq(kernel.followerAt(bob, 1), dave);
        assertEq(kernel.inEdgeAt(NS_FOLLOW, _v(bob), 0), _v(eve));

        vm.prank(eve);
        kernel.unfollow(bob);
        assertEq(kernel.followerCount(bob), 1);
        assertEq(kernel.followerAt(bob, 0), dave);
    }

    function test_BatchFollow_And_BatchUnfollow() public {
        address[] memory targets = new address[](3);
        targets[0] = bob;
        targets[1] = carol;
        targets[2] = dave;

        vm.prank(alice);
        kernel.batchFollow(targets);
        assertEq(kernel.followingCount(alice), 3);
        assertEq(kernel.followerCount(carol), 1);

        vm.prank(alice);
        kernel.batchUnfollow(targets);
        assertEq(kernel.followingCount(alice), 0);
        assertEq(kernel.followerCount(carol), 0);
    }

    function test_RevertWhen_DoubleFollowViaSugar() public {
        vm.startPrank(alice);
        kernel.follow(bob);
        vm.expectRevert(bytes("EFPGraphKernelV206: already following"));
        kernel.follow(bob);
        vm.stopPrank();
    }

    function test_RevertWhen_UnfollowWithoutEdge() public {
        vm.prank(alice);
        vm.expectRevert(bytes("EFPGraphKernelV206: no edge"));
        kernel.unfollow(bob);
    }

    function test_RevertWhen_SetEdgeWithZeroData() public {
        vm.prank(alice);
        vm.expectRevert(bytes("EFPGraphKernelV206: zero data"));
        kernel.setEdge(NS_APP_CUSTOM, _v(bob), 0);
    }

    function test_RevertWhen_SelfOrZeroVertex() public {
        vm.startPrank(alice);
        vm.expectRevert(bytes("EFPGraphKernelV206: self edge"));
        kernel.setEdge(NS_APP_CUSTOM, _v(alice), 1);
        vm.expectRevert(bytes("EFPGraphKernelV206: zero vertex"));
        kernel.setEdge(NS_APP_CUSTOM, bytes32(0), 1);
        vm.stopPrank();
    }

    function test_AddressVertexRoundTrip() public view {
        bytes32 vertex = kernel.addressVertex(bob);
        assertEq(vertex, bytes32(uint256(uint160(bob))));
        assertEq(kernel.vertexAddress(vertex), bob);
    }

    /// @dev Sugar round trip leaves the FOLLOW namespace empty for any distinct pair.
    function testFuzz_FollowUnfollow_RoundTrip(address from, address to) public {
        vm.assume(from != address(0) && to != address(0) && from != to);

        vm.startPrank(from);
        kernel.follow(to);
        assertTrue(kernel.isFollowing(from, to));

        kernel.unfollow(to);
        vm.stopPrank();

        assertFalse(kernel.isFollowing(from, to));
        assertEq(kernel.followerCount(to), 0);
        assertEq(kernel.followingCount(from), 0);
    }
}

/// @title EFPGraphKernelV206GasBench
/// @notice Shared concept gas scenarios over {EFPGraphKernelV206} through the follow sugar
///         (promoted namespace: full dual-index cost plus the namespace mapping dimension).
contract EFPGraphKernelV206GasBench is ConceptGasBench {
    EFPGraphKernelV206 internal kernel;

    function setUp() public {
        kernel = new EFPGraphKernelV206();
        _seedGraph();
    }

    function _gasFollow(address from, address to) internal override {
        vm.prank(from);
        kernel.follow(to);
    }

    function _gasUnfollow(address from, address to) internal override {
        vm.prank(from);
        kernel.unfollow(to);
    }

    function _gasBatchFollow(address from, address[] memory targets) internal override {
        vm.prank(from);
        kernel.batchFollow(targets);
    }
}
