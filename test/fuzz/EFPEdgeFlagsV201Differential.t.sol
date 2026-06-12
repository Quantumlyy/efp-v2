// SPDX-License-Identifier: MIT
pragma solidity ^0.8.23;

import {Test, Vm} from "forge-std/Test.sol";

import {EFPEdgeFlagsV201} from "@efp/v2/V201/EFPEdgeFlagsV201.sol";
import {EFPEdgeFlagsV201Asm} from "@efp/v2/V201/EFPEdgeFlagsV201Asm.sol";

/**
 * @title EFPEdgeFlagsV201DifferentialTest
 * @notice Differential fuzzing of the assembly twin against the Solidity reference: every fuzz
 *         run replays one random operation sequence against both contracts with byte-identical
 *         calldata and asserts that success flags, returndata (including revert payloads),
 *         emitted logs, and the complete observable state never diverge.
 *
 * @dev The actor pool is small on purpose — six addresses plus injected zero-target and
 *         self-target picks — so sequences collide on the same edges and exercise the stateful
 *         transitions (refollow over dirty slots, flag flips on live edges, top8 saturation)
 *         rather than spraying isolated writes. Revert paths are first-class here: the twin
 *         reuses the reference's revert strings precisely so failures can be compared
 *         byte-for-byte.
 */
contract EFPEdgeFlagsV201DifferentialTest is Test {
    EFPEdgeFlagsV201 internal ref;
    EFPEdgeFlagsV201Asm internal alt;

    address[] internal actors;

    /// @dev One fuzzed operation; `kind` selects the call, seeds select actors.
    struct Op {
        uint8 kind;
        uint8 fromSeed;
        uint8 toSeed;
        bool enabled;
        uint16 timeJump;
    }

    uint256 internal constant MAX_OPS = 24;
    uint256 internal constant OP_KINDS = 7;

    function setUp() public {
        ref = new EFPEdgeFlagsV201();
        alt = new EFPEdgeFlagsV201Asm();
        for (uint256 i = 1; i <= 6; i++) {
            actors.push(address(uint160(0xD1FF000 + i)));
        }
    }

    function testFuzz_LockstepOperationSequence(Op[] memory ops) public {
        uint256 n = ops.length > MAX_OPS ? MAX_OPS : ops.length;
        for (uint256 i = 0; i < n; i++) {
            Op memory op = ops[i];
            address from = actors[op.fromSeed % actors.length];

            // Two extra picks beyond the pool route the sequence into the revert paths:
            // zero target and self edge.
            uint256 t = op.toSeed % (actors.length + 2);
            address to;
            if (t < actors.length) {
                to = actors[t];
            } else if (t == actors.length) {
                to = address(0);
            } else {
                to = from;
            }

            vm.warp(block.timestamp + op.timeJump);
            _callBoth(from, _encodeOp(op.kind % OP_KINDS, to, op.enabled));
        }
        _assertObservableStateIdentical();
    }

    /// @dev Builds calldata for one fuzzed op; batch ops pair `to` with a second pool actor.
    function _encodeOp(uint256 kind, address to, bool enabled) internal view returns (bytes memory) {
        if (kind == 0) return abi.encodeCall(EFPEdgeFlagsV201.follow, (to));
        if (kind == 1) return abi.encodeCall(EFPEdgeFlagsV201.unfollow, (to));
        if (kind == 2) return abi.encodeCall(EFPEdgeFlagsV201.setBlocked, (to, enabled));
        if (kind == 3) return abi.encodeCall(EFPEdgeFlagsV201.setMuted, (to, enabled));
        if (kind == 4) return abi.encodeCall(EFPEdgeFlagsV201.setTop8, (to, enabled));

        address[] memory targets = new address[](2);
        targets[0] = to;
        targets[1] = actors[(uint160(to) + 1) % actors.length];
        if (kind == 5) return abi.encodeCall(EFPEdgeFlagsV201.batchFollow, (targets));
        return abi.encodeCall(EFPEdgeFlagsV201.batchUnfollow, (targets));
    }

    /// @dev Sends identical calldata to both implementations and demands identical outcomes:
    ///      same success flag, same returndata (so identical revert selectors + messages), and
    ///      the same log sequence (topics and data, in order).
    function _callBoth(address from, bytes memory callData) internal {
        vm.recordLogs();

        vm.prank(from);
        (bool okRef, bytes memory retRef) = address(ref).call(callData);
        vm.prank(from);
        (bool okAlt, bytes memory retAlt) = address(alt).call(callData);

        assertEq(okRef, okAlt, "success flag diverged");
        assertEq(retRef, retAlt, "returndata diverged");

        Vm.Log[] memory logs = vm.getRecordedLogs();
        uint256 refLogs;
        for (uint256 i = 0; i < logs.length; i++) {
            if (logs[i].emitter == address(ref)) refLogs++;
        }
        assertEq(logs.length, refLogs * 2, "log count diverged");

        // Both calls ran back-to-back, so the recorder holds the reference's logs followed by
        // the twin's; the i-th log of each call must match exactly.
        for (uint256 i = 0; i < refLogs; i++) {
            Vm.Log memory a = logs[i];
            Vm.Log memory b = logs[refLogs + i];
            assertEq(a.emitter, address(ref), "log ordering assumption broken");
            assertEq(b.emitter, address(alt), "log ordering assumption broken");
            assertEq(a.topics.length, b.topics.length, "log topic count diverged");
            for (uint256 j = 0; j < a.topics.length; j++) {
                assertEq(a.topics[j], b.topics[j], "log topic diverged");
            }
            assertEq(a.data, b.data, "log data diverged");
        }
    }

    /// @dev Every view the contracts expose, across the full actor matrix, must agree.
    function _assertObservableStateIdentical() internal view {
        uint256 len = actors.length;
        for (uint256 i = 0; i < len; i++) {
            address a = actors[i];
            assertEq(ref.followerCount(a), alt.followerCount(a), "followerCount diverged");
            assertEq(ref.followingCount(a), alt.followingCount(a), "followingCount diverged");
            assertEq(ref.effectiveFollowerCount(a), alt.effectiveFollowerCount(a), "effectiveFollowerCount diverged");
            assertEq(ref.effectiveFollowingCount(a), alt.effectiveFollowingCount(a), "effectiveFollowingCount diverged");
            assertEq(ref.top8Count(a), alt.top8Count(a), "top8Count diverged");

            for (uint256 j = 0; j < len; j++) {
                if (i == j) continue;
                address b = actors[j];
                assertEq(ref.edgeFlags(a, b), alt.edgeFlags(a, b), "edgeFlags diverged");
                assertEq(ref.followedAt(a, b), alt.followedAt(a, b), "followedAt diverged");
                assertEq(ref.relation(a, b), alt.relation(a, b), "relation diverged");
                assertEq(ref.isFollowing(a, b), alt.isFollowing(a, b), "isFollowing diverged");
                assertEq(ref.isMutual(a, b), alt.isMutual(a, b), "isMutual diverged");
                assertEq(ref.isBlocked(a, b), alt.isBlocked(a, b), "isBlocked diverged");
                assertEq(ref.isMuted(a, b), alt.isMuted(a, b), "isMuted diverged");
                assertEq(ref.isTop8(a, b), alt.isTop8(a, b), "isTop8 diverged");
            }
        }
    }
}
