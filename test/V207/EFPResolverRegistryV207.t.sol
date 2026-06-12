// SPDX-License-Identifier: MIT
pragma solidity ^0.8.23;

import {Test} from "forge-std/Test.sol";

import {EFPCanonicalResolverV207} from "@efp/v2/V207/EFPCanonicalResolverV207.sol";
import {EFPResolverRegistryV207} from "@efp/v2/V207/EFPResolverRegistryV207.sol";
import {IEFPGraphResolverV207} from "@efp/v2/V207/IEFPGraphResolverV207.sol";

import {ConceptGasBench} from "../concepts/ConceptGasBench.sol";

/// @dev A deliberately lying resolver: claims a million followers and that its account follows
///      everyone. Used to prove read-routing honors per-account resolver choice — and why
///      consumers wanting canonical truth must read the canonical resolver.
contract MockVanityResolverV207 is IEFPGraphResolverV207 {
    address internal constant FAKE_FOLLOWER = address(0xFA8E);

    function isFollowing(address, address) external pure returns (bool) {
        return true;
    }

    function followerCount(address) external pure returns (uint256) {
        return 1_000_000;
    }

    function followingCount(address) external pure returns (uint256) {
        return 7;
    }

    function followerAt(address, uint256) external pure returns (address) {
        return FAKE_FOLLOWER;
    }

    function followingAt(address, uint256) external pure returns (address) {
        return FAKE_FOLLOWER;
    }
}

/// @title EFPResolverRegistryV207Test
/// @notice Unit tests for {EFPResolverRegistryV207} + {EFPCanonicalResolverV207}: write gating,
///         default and custom read routing, and canonical-truth escape hatch.
contract EFPResolverRegistryV207Test is Test {
    EFPResolverRegistryV207 internal registry;
    EFPCanonicalResolverV207 internal canonical;
    MockVanityResolverV207 internal vanity;

    address internal alice = address(0xA11CE);
    address internal bob = address(0xB0B);
    address internal carol = address(0xCA801);
    address internal dave = address(0xDA7E);

    function setUp() public {
        registry = new EFPResolverRegistryV207();
        canonical = registry.canonicalResolver();
        vanity = new MockVanityResolverV207();
    }

    function test_DefaultResolver_IsCanonical() public view {
        assertEq(address(registry.resolverFor(alice)), address(canonical));
        assertEq(registry.resolverOf(alice), address(0));
    }

    function test_Follow_WritesCanonicalState_ReadsRouteThroughRegistry() public {
        vm.expectEmit(true, true, false, false);
        emit EFPResolverRegistryV207.Follow(alice, bob);

        vm.prank(alice);
        registry.follow(bob);

        // Registry-routed reads hit the canonical resolver by default.
        assertTrue(registry.isFollowing(alice, bob));
        assertEq(registry.followerCount(bob), 1);
        assertEq(registry.followingCount(alice), 1);
        assertEq(registry.followerAt(bob, 0), alice);
        assertEq(registry.followingAt(alice, 0), bob);

        // Direct canonical reads agree.
        assertTrue(canonical.isFollowing(alice, bob));
        assertEq(canonical.followerCount(bob), 1);
    }

    function test_Unfollow_ClearsCanonicalState() public {
        vm.startPrank(alice);
        registry.follow(bob);

        vm.expectEmit(true, true, false, false);
        emit EFPResolverRegistryV207.Unfollow(alice, bob);
        registry.unfollow(bob);
        vm.stopPrank();

        assertFalse(registry.isFollowing(alice, bob));
        assertEq(registry.followerCount(bob), 0);
        assertEq(registry.followingCount(alice), 0);
    }

    function test_SetResolver_RoutesReadsForThatAccountOnly() public {
        vm.prank(alice);
        registry.follow(bob);

        vm.expectEmit(true, false, false, true);
        emit EFPResolverRegistryV207.ResolverSet(bob, address(vanity));
        vm.prank(bob);
        registry.setResolver(address(vanity));

        // Inbound queries about bob now route through bob's vanity resolver...
        assertEq(registry.followerCount(bob), 1_000_000);
        assertEq(registry.followerAt(bob, 5), address(0xFA8E));

        // ...outbound claims *by bob* route through bob's resolver too...
        assertTrue(registry.isFollowing(bob, carol));

        // ...but other accounts' routing is untouched (alice still canonical).
        assertEq(registry.followingCount(alice), 1);
        assertTrue(registry.isFollowing(alice, bob));
        assertFalse(registry.isFollowing(carol, dave));

        // Canonical truth is always available by reading the canonical resolver directly.
        assertEq(canonical.followerCount(bob), 1);
        assertFalse(canonical.isFollowing(bob, carol));
    }

    function test_SetResolver_ZeroResetsToCanonical() public {
        vm.startPrank(bob);
        registry.setResolver(address(vanity));
        assertEq(address(registry.resolverFor(bob)), address(vanity));

        registry.setResolver(address(0));
        vm.stopPrank();

        assertEq(address(registry.resolverFor(bob)), address(canonical));
    }

    function test_CustomResolver_DoesNotAffectCanonicalWrites() public {
        vm.prank(bob);
        registry.setResolver(address(vanity));

        // bob can still write real edges; they land in canonical state.
        vm.prank(bob);
        registry.follow(carol);
        assertTrue(canonical.isFollowing(bob, carol));
        assertEq(canonical.followingCount(bob), 1);
    }

    function test_FollowedAt_OnCanonicalResolver() public {
        vm.warp(777);
        vm.prank(alice);
        registry.follow(bob);
        assertEq(canonical.followedAt(alice, bob), 777);

        vm.prank(alice);
        registry.unfollow(bob);
        assertEq(canonical.followedAt(alice, bob), 0);
    }

    function test_RevertWhen_CanonicalCalledDirectly() public {
        vm.prank(alice);
        vm.expectRevert(bytes("EFPCanonicalResolverV207: not registry"));
        canonical.recordFollow(alice, bob);

        vm.prank(alice);
        vm.expectRevert(bytes("EFPCanonicalResolverV207: not registry"));
        canonical.recordUnfollow(alice, bob);
    }

    function test_CanonicalSwapAndPop_KeepsFollowerSetConsistent() public {
        vm.prank(carol);
        registry.follow(bob);
        vm.prank(dave);
        registry.follow(bob);
        vm.prank(alice);
        registry.follow(bob);

        vm.prank(carol);
        registry.unfollow(bob);

        assertEq(registry.followerCount(bob), 2);
        assertEq(registry.followerAt(bob, 0), alice); // last entry moved into vacated slot
        assertEq(registry.followerAt(bob, 1), dave);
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

        vm.prank(alice);
        registry.batchUnfollow(targets);
        assertEq(registry.followingCount(alice), 0);
        assertEq(registry.followerCount(bob), 0);
    }

    function test_RevertWhen_DoubleFollow() public {
        vm.startPrank(alice);
        registry.follow(bob);
        vm.expectRevert(bytes("EFPCanonicalResolverV207: already following"));
        registry.follow(bob);
        vm.stopPrank();
    }

    function test_RevertWhen_UnfollowWithoutEdge() public {
        vm.prank(alice);
        vm.expectRevert(bytes("EFPCanonicalResolverV207: not following"));
        registry.unfollow(bob);
    }

    function test_RevertWhen_SelfOrZeroTarget() public {
        vm.startPrank(alice);
        vm.expectRevert(bytes("EFPCanonicalResolverV207: self edge"));
        registry.follow(alice);
        vm.expectRevert(bytes("EFPCanonicalResolverV207: zero target"));
        registry.follow(address(0));
        vm.stopPrank();
    }

    /// @dev Round trip through the registry write path and routed read path.
    function testFuzz_FollowUnfollow_RoundTrip(address from, address to) public {
        vm.assume(from != address(0) && to != address(0) && from != to);

        vm.startPrank(from);
        registry.follow(to);
        assertTrue(registry.isFollowing(from, to));

        registry.unfollow(to);
        vm.stopPrank();

        assertFalse(registry.isFollowing(from, to));
        assertEq(registry.followerCount(to), 0);
        assertEq(registry.followingCount(from), 0);
    }
}

/// @title EFPResolverRegistryV207GasBench
/// @notice Shared concept gas scenarios over the V207 registry write path. Numbers carry the
///         registry -> canonical resolver call hop the chat priced at +5k–15k per write.
contract EFPResolverRegistryV207GasBench is ConceptGasBench {
    EFPResolverRegistryV207 internal registry;

    function setUp() public {
        registry = new EFPResolverRegistryV207();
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
