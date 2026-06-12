// SPDX-License-Identifier: MIT
pragma solidity ^0.8.23;

import {Test} from "forge-std/Test.sol";
import {StdInvariant} from "forge-std/StdInvariant.sol";

import {EFPEdgeFlagsV201} from "@efp/v2/V201/EFPEdgeFlagsV201.sol";
import {EFPEdgeFlagsV201Asm} from "@efp/v2/V201/EFPEdgeFlagsV201Asm.sol";

/**
 * @title V201LockstepHandler
 * @notice Invariant-fuzzing handler that drives the Solidity reference and the assembly twin in
 *         lockstep while mirroring the intended edge semantics in ghost storage. Calls are made
 *         low-level so reverting picks (double follow, top8 saturation, zero/self targets) stay
 *         inside the explored sequence instead of aborting it — both implementations must agree
 *         on every revert, and ghosts advance only on success.
 */
contract V201LockstepHandler is Test {
    EFPEdgeFlagsV201 public ref;
    EFPEdgeFlagsV201Asm public alt;

    address[] public actors;

    /// @dev Ghost mirror of each edge's flag word, maintained from first principles.
    mapping(address from => mapping(address to => uint256)) public ghostFlags;
    /// @dev Ghost mirror of the current follow stint start, 0 when not following.
    mapping(address from => mapping(address to => uint256)) public ghostFollowedAt;

    uint256 public calls;
    uint256 public reverts;

    constructor(EFPEdgeFlagsV201 ref_, EFPEdgeFlagsV201Asm alt_) {
        ref = ref_;
        alt = alt_;
        for (uint256 i = 1; i <= 5; i++) {
            actors.push(address(uint160(0x1417000 + i)));
        }
    }

    function actorCount() external view returns (uint256) {
        return actors.length;
    }

    function follow(uint256 fromSeed, uint256 toSeed) external {
        (address from, address to) = _pick(fromSeed, toSeed);
        bool ok = _callBoth(from, abi.encodeCall(EFPEdgeFlagsV201.follow, (to)));
        if (ok) {
            ghostFlags[from][to] |= ref.FLAG_FOLLOW();
            ghostFollowedAt[from][to] = block.timestamp;
        }
    }

    function unfollow(uint256 fromSeed, uint256 toSeed) external {
        (address from, address to) = _pick(fromSeed, toSeed);
        bool ok = _callBoth(from, abi.encodeCall(EFPEdgeFlagsV201.unfollow, (to)));
        if (ok) {
            ghostFlags[from][to] &= ~ref.FLAG_FOLLOW();
            ghostFollowedAt[from][to] = 0;
        }
    }

    function setBlocked(uint256 fromSeed, uint256 toSeed, bool enabled) external {
        _setFlag(fromSeed, toSeed, ref.FLAG_BLOCK(), enabled, EFPEdgeFlagsV201.setBlocked.selector);
    }

    function setMuted(uint256 fromSeed, uint256 toSeed, bool enabled) external {
        _setFlag(fromSeed, toSeed, ref.FLAG_MUTE(), enabled, EFPEdgeFlagsV201.setMuted.selector);
    }

    function setTop8(uint256 fromSeed, uint256 toSeed, bool enabled) external {
        _setFlag(fromSeed, toSeed, ref.FLAG_TOP8(), enabled, EFPEdgeFlagsV201.setTop8.selector);
    }

    /// @notice Time travel between operations so follow stints get distinct timestamps.
    function warp(uint256 jump) external {
        vm.warp(block.timestamp + bound(jump, 1, 30 days));
    }

    function _setFlag(uint256 fromSeed, uint256 toSeed, uint256 flag, bool enabled, bytes4 selector) internal {
        (address from, address to) = _pick(fromSeed, toSeed);
        bool ok = _callBoth(from, abi.encodeWithSelector(selector, to, enabled));
        if (ok) {
            if (enabled) ghostFlags[from][to] |= flag;
            else ghostFlags[from][to] &= ~flag;
        }
    }

    /// @dev Every tenth target pick is hostile (zero address or self) to keep revert-path
    ///      agreement under continuous test.
    function _pick(uint256 fromSeed, uint256 toSeed) internal view returns (address from, address to) {
        from = actors[bound(fromSeed, 0, actors.length - 1)];
        uint256 t = bound(toSeed, 0, actors.length * 10);
        if (t == actors.length * 10) return (from, address(0));
        if (t == actors.length * 10 - 1) return (from, from);
        to = actors[t % actors.length];
    }

    function _callBoth(address from, bytes memory callData) internal returns (bool ok) {
        calls++;
        vm.prank(from);
        (bool okRef, bytes memory retRef) = address(ref).call(callData);
        vm.prank(from);
        (bool okAlt, bytes memory retAlt) = address(alt).call(callData);
        assertEq(okRef, okAlt, "handler: success flag diverged");
        assertEq(retRef, retAlt, "handler: returndata diverged");
        if (!okRef) reverts++;
        return okRef;
    }
}

/**
 * @title EFPEdgeFlagsV201InvariantTest
 * @notice Stateful-fuzzing safety net for V201's bookkeeping — the property class the design
 *         actually risks (counter drift between raw/effective tallies and the edge words) —
 *         checked simultaneously against the Solidity reference and the assembly twin after
 *         every fuzzed call sequence.
 */
contract EFPEdgeFlagsV201InvariantTest is StdInvariant, Test {
    EFPEdgeFlagsV201 internal ref;
    EFPEdgeFlagsV201Asm internal alt;
    V201LockstepHandler internal handler;

    function setUp() public {
        ref = new EFPEdgeFlagsV201();
        alt = new EFPEdgeFlagsV201Asm();
        handler = new V201LockstepHandler(ref, alt);
        targetContract(address(handler));
    }

    /// @notice Edge words in both implementations always equal the ghost built from first
    ///         principles, and a stint timestamp exists exactly while the FOLLOW flag does.
    function invariant_EdgeStateMatchesGhost() public view {
        uint256 n = handler.actorCount();
        for (uint256 i = 0; i < n; i++) {
            address a = handler.actors(i);
            for (uint256 j = 0; j < n; j++) {
                if (i == j) continue;
                address b = handler.actors(j);
                uint256 ghost = handler.ghostFlags(a, b);
                assertEq(ref.edgeFlags(a, b), ghost, "ref edgeFlags != ghost");
                assertEq(alt.edgeFlags(a, b), ghost, "asm edgeFlags != ghost");
                assertEq(ref.followedAt(a, b), handler.ghostFollowedAt(a, b), "ref followedAt != ghost");
                assertEq(alt.followedAt(a, b), handler.ghostFollowedAt(a, b), "asm followedAt != ghost");
                assertEq(ref.followedAt(a, b) != 0, ref.isFollowing(a, b), "stint timestamp without FOLLOW flag (ref)");
                assertEq(alt.followedAt(a, b) != 0, alt.isFollowing(a, b), "stint timestamp without FOLLOW flag (asm)");
            }
        }
    }

    /// @notice All four packed tallies always equal a full recount of the ghost edge matrix —
    ///         no sequence of follows/unfollows/flag flips may ever drift a counter.
    function invariant_CountsMatchEdgeRecount() public view {
        uint256 n = handler.actorCount();
        for (uint256 i = 0; i < n; i++) {
            address a = handler.actors(i);
            uint256 following;
            uint256 followers;
            uint256 effFollowing;
            uint256 effFollowers;
            uint256 top8;

            for (uint256 j = 0; j < n; j++) {
                if (i == j) continue;
                address b = handler.actors(j);

                uint256 outbound = handler.ghostFlags(a, b);
                if (outbound & ref.FLAG_FOLLOW() != 0) {
                    following++;
                    if (outbound & (ref.FLAG_BLOCK() | ref.FLAG_MUTE()) == 0) effFollowing++;
                }
                if (outbound & ref.FLAG_TOP8() != 0) top8++;

                uint256 inbound = handler.ghostFlags(b, a);
                if (inbound & ref.FLAG_FOLLOW() != 0) {
                    followers++;
                    if (inbound & (ref.FLAG_BLOCK() | ref.FLAG_MUTE()) == 0) effFollowers++;
                }
            }

            assertEq(ref.followingCount(a), following, "ref followingCount drift");
            assertEq(ref.followerCount(a), followers, "ref followerCount drift");
            assertEq(ref.effectiveFollowingCount(a), effFollowing, "ref effectiveFollowingCount drift");
            assertEq(ref.effectiveFollowerCount(a), effFollowers, "ref effectiveFollowerCount drift");
            assertEq(ref.top8Count(a), top8, "ref top8Count drift");

            assertEq(alt.followingCount(a), following, "asm followingCount drift");
            assertEq(alt.followerCount(a), followers, "asm followerCount drift");
            assertEq(alt.effectiveFollowingCount(a), effFollowing, "asm effectiveFollowingCount drift");
            assertEq(alt.effectiveFollowerCount(a), effFollowers, "asm effectiveFollowerCount drift");
            assertEq(alt.top8Count(a), top8, "asm top8Count drift");

            assertLe(ref.effectiveFollowingCount(a), ref.followingCount(a), "effective > raw (ref)");
            assertLe(alt.effectiveFollowingCount(a), alt.followingCount(a), "effective > raw (asm)");
            assertLe(ref.top8Count(a), ref.MAX_TOP8(), "top8 cap broken (ref)");
            assertLe(alt.top8Count(a), alt.MAX_TOP8(), "top8 cap broken (asm)");
        }
    }

    /// @notice The packed `relation` word always agrees with the per-direction flag reads on
    ///         both implementations.
    function invariant_RelationPackingConsistent() public view {
        uint256 n = handler.actorCount();
        for (uint256 i = 0; i < n; i++) {
            for (uint256 j = i + 1; j < n; j++) {
                address a = handler.actors(i);
                address b = handler.actors(j);
                uint256 expected = ref.edgeFlags(a, b) | (ref.edgeFlags(b, a) << 128);
                assertEq(ref.relation(a, b), expected, "ref relation packing broken");
                assertEq(alt.relation(a, b), expected, "asm relation packing broken");
            }
        }
    }
}
