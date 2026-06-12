// SPDX-License-Identifier: MIT
pragma solidity ^0.8.23;

import {Test} from "forge-std/Test.sol";

import {EFPEdgeFlagsV201} from "@efp/v2/V201/EFPEdgeFlagsV201.sol";

/**
 * @title MutualGateExample
 * @notice Demonstration consumer: gates a write function on EFP mutual-follow state with one
 *         external call. `relation(a, b)` packs both directions into a single word (bits 0..127
 *         are `a -> b` flags, bits 128..255 are `b -> a`), so "are we mutuals" is one staticcall
 *         and two bit tests.
 */
contract MutualGateExample {
    /// @dev Mirrors {EFPEdgeFlagsV201.FLAG_FOLLOW}; bit 0 of each direction's flag half.
    uint256 private constant FLAG_FOLLOW = 1;

    /// @notice The EFP V201 graph this gate reads.
    EFPEdgeFlagsV201 public immutable graph;

    /// @notice Number of super pokes each account has sent through the gate.
    mapping(address sender => uint256) public superPokeCount;

    /// @notice Emitted when a mutual pair exchanges a super poke.
    event SuperPoke(address indexed from, address indexed to);

    constructor(address graph_) {
        graph = EFPEdgeFlagsV201(graph_);
    }

    /// @notice Sends a super poke to `to`; only mutual follows may pass the gate.
    function sendSuperPoke(address to) external {
        uint256 packed = graph.relation(msg.sender, to);
        bool senderFollowsTo = packed & FLAG_FOLLOW != 0; // low half: msg.sender -> to
        bool toFollowsSender = (packed >> 128) & FLAG_FOLLOW != 0; // high half: to -> msg.sender
        require(senderFollowsTo && toFollowsSender, "MutualGateExample: not mutuals");

        superPokeCount[msg.sender]++;
        emit SuperPoke(msg.sender, to);
    }
}

/**
 * @title LoyalFollowerGateExample
 * @notice Demonstration consumer: gates on follow *duration*. `followedAt` stamps the current
 *         follow stint onchain, so "has this fan followed the creator for at least a week" needs
 *         no indexer. Unfollow clears the stamp; a refollow restarts the clock.
 */
contract LoyalFollowerGateExample {
    /// @notice Minimum length of the current follow stint before the gate opens.
    uint256 public constant LOYALTY_PERIOD = 7 days;

    /// @notice The EFP V201 graph this gate reads.
    EFPEdgeFlagsV201 public immutable graph;

    /// @notice The account fans must have followed for {LOYALTY_PERIOD}.
    address public immutable creator;

    /// @notice Loyalty badges claimed per fan.
    mapping(address fan => uint256) public badgeCount;

    /// @notice Emitted when a loyal follower claims a badge.
    event BadgeClaimed(address indexed fan);

    constructor(address graph_, address creator_) {
        graph = EFPEdgeFlagsV201(graph_);
        creator = creator_;
    }

    /// @notice Claims a loyalty badge; requires an unbroken follow of `creator` >= 7 days old.
    function claimBadge() external {
        // The isFollowing check also guards the duration math: followedAt is 0 for non-followers,
        // which would otherwise read as an arbitrarily old stint.
        require(
            graph.isFollowing(msg.sender, creator)
                && block.timestamp - graph.followedAt(msg.sender, creator) >= LOYALTY_PERIOD,
            "LoyalFollowerGateExample: follow longer"
        );

        badgeCount[msg.sender]++;
        emit BadgeClaimed(msg.sender);
    }
}

/// @title FollowGateExampleTest
/// @notice Proves outside contracts can gate writes on EFP V201 state: mutual-follow gating via
///         {EFPEdgeFlagsV201.relation} and follow-duration gating via {EFPEdgeFlagsV201.followedAt}.
contract FollowGateExampleTest is Test {
    EFPEdgeFlagsV201 internal graph;
    MutualGateExample internal mutualGate;
    LoyalFollowerGateExample internal loyaltyGate;

    address internal alice = address(0xA11CE);
    address internal bob = address(0xB0B);
    address internal creator = address(0xC4EA704);

    function setUp() public {
        graph = new EFPEdgeFlagsV201();
        mutualGate = new MutualGateExample(address(graph));
        loyaltyGate = new LoyalFollowerGateExample(address(graph), creator);
    }

    function test_SuperPoke_RevertWhen_NoEdgeAtAll() public {
        vm.prank(alice);
        vm.expectRevert(bytes("MutualGateExample: not mutuals"));
        mutualGate.sendSuperPoke(bob);
    }

    function test_SuperPoke_RevertWhen_OnlySenderFollows() public {
        vm.prank(alice);
        graph.follow(bob);

        vm.prank(alice);
        vm.expectRevert(bytes("MutualGateExample: not mutuals"));
        mutualGate.sendSuperPoke(bob);
    }

    function test_SuperPoke_RevertWhen_OnlyTargetFollows() public {
        vm.prank(bob);
        graph.follow(alice);

        vm.prank(alice);
        vm.expectRevert(bytes("MutualGateExample: not mutuals"));
        mutualGate.sendSuperPoke(bob);
    }

    function test_SuperPoke_PassesForMutuals() public {
        vm.prank(alice);
        graph.follow(bob);
        vm.prank(bob);
        graph.follow(alice);

        vm.expectEmit(true, true, false, false, address(mutualGate));
        emit MutualGateExample.SuperPoke(alice, bob);

        vm.prank(alice);
        mutualGate.sendSuperPoke(bob);

        assertEq(mutualGate.superPokeCount(alice), 1);
        assertEq(mutualGate.superPokeCount(bob), 0);

        // The gate is symmetric: the mutual edge lets bob poke back too.
        vm.prank(bob);
        mutualGate.sendSuperPoke(alice);
        assertEq(mutualGate.superPokeCount(bob), 1);
    }

    function test_SuperPoke_RevertWhen_MutualBrokenByUnfollow() public {
        vm.prank(alice);
        graph.follow(bob);
        vm.prank(bob);
        graph.follow(alice);

        vm.prank(bob);
        graph.unfollow(alice);

        vm.prank(alice);
        vm.expectRevert(bytes("MutualGateExample: not mutuals"));
        mutualGate.sendSuperPoke(bob);
    }

    function test_ClaimBadge_RevertWhen_NotFollowing() public {
        vm.prank(alice);
        vm.expectRevert(bytes("LoyalFollowerGateExample: follow longer"));
        loyaltyGate.claimBadge();
    }

    function test_ClaimBadge_RevertWhen_FollowTooFresh() public {
        vm.warp(1000);
        vm.prank(alice);
        graph.follow(creator);

        // Immediately after following.
        vm.prank(alice);
        vm.expectRevert(bytes("LoyalFollowerGateExample: follow longer"));
        loyaltyGate.claimBadge();

        // One second short of the loyalty period.
        vm.warp(1000 + 7 days - 1);
        vm.prank(alice);
        vm.expectRevert(bytes("LoyalFollowerGateExample: follow longer"));
        loyaltyGate.claimBadge();
    }

    function test_ClaimBadge_PassesAfterSevenDays() public {
        vm.warp(1000);
        vm.prank(alice);
        graph.follow(creator);

        vm.warp(1000 + 7 days);

        vm.expectEmit(true, false, false, false, address(loyaltyGate));
        emit LoyalFollowerGateExample.BadgeClaimed(alice);

        vm.prank(alice);
        loyaltyGate.claimBadge();

        assertEq(loyaltyGate.badgeCount(alice), 1);
        assertEq(loyaltyGate.badgeCount(bob), 0);
    }

    function test_ClaimBadge_RevertWhen_RefollowResetsTheClock() public {
        vm.warp(1000);
        vm.prank(alice);
        graph.follow(creator);

        // A week passes, but alice breaks the stint and refollows: the clock restarts.
        vm.warp(1000 + 7 days);
        vm.prank(alice);
        graph.unfollow(creator);
        vm.prank(alice);
        graph.follow(creator);

        vm.prank(alice);
        vm.expectRevert(bytes("LoyalFollowerGateExample: follow longer"));
        loyaltyGate.claimBadge();

        // The new stint matures on its own schedule.
        vm.warp(1000 + 14 days);
        vm.prank(alice);
        loyaltyGate.claimBadge();
        assertEq(loyaltyGate.badgeCount(alice), 1);
    }
}
