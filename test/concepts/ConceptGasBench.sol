// SPDX-License-Identifier: MIT
pragma solidity ^0.8.23;

import {Test} from "forge-std/Test.sol";

/**
 * @title ConceptGasBench
 * @notice Shared gas benchmark harness for the `src/V2xx` concept contracts.
 *
 * @dev Every concept test file declares a `<Concept>GasBench is ConceptGasBench` contract that
 *      implements the three write hooks. All variants then run the *same* scenario shapes, so
 *      `forge snapshot --match-test test_Gas` (or `forge test --match-test test_Gas -vv`) yields
 *      directly comparable numbers:
 *
 *      - `test_Gas_Follow_ColdActor`  first-ever write by a fresh account against an established
 *                                     target (includes any id-assignment / cell-deploy overhead).
 *      - `test_Gas_Follow_WarmActor`  marginal follow by an account that already has state.
 *      - `test_Gas_Unfollow`          removing an existing edge.
 *      - `test_Gas_Refollow`          re-creating an edge over dirty storage slots.
 *      - `test_Gas_BatchFollow10`     one transaction, ten fresh targets (marginal batch cost).
 *
 *      Numbers include the fixed forge test-call overhead (~21k base + calldata), identical across
 *      variants, so *relative* comparison is what matters. Forge does not model end-of-transaction
 *      EIP-3529 refunds in these figures, so unfollow numbers are gross costs — the same framing the
 *      source ChatGPT analysis used.
 *
 *      Scenario seeding (`_seedGraph`): carol, dave and eve already follow bob (his inbound
 *      structures exist), and alice already follows victor (so alice is "registered" wherever the
 *      design keeps per-actor state). frank has never touched the contract.
 */
abstract contract ConceptGasBench is Test {
    address internal gAlice = address(0xA11CE); // warm actor used for marginal-cost measurements
    address internal gBob = address(0xB0B); // established target with three seeded followers
    address internal gCarol = address(0xCA801);
    address internal gDave = address(0xDA7E);
    address internal gEve = address(0xE7E);
    address internal gFrank = address(0xF8A2C); // cold actor: zero prior state in every design
    address internal gVictor = address(0x71C708); // target alice pre-follows (unfollow/refollow subject)

    address[] internal gBatchTargets;

    /// @dev Performs "from follows to" through the variant's public write surface (prank inside).
    function _gasFollow(address from, address to) internal virtual;

    /// @dev Performs "from unfollows to" through the variant's public write surface (prank inside).
    function _gasUnfollow(address from, address to) internal virtual;

    /// @dev Performs a single-transaction batch follow through the variant's public write surface.
    function _gasBatchFollow(address from, address[] memory targets) internal virtual;

    /// @dev Call at the end of the variant's `setUp` after deploying the system under test.
    function _seedGraph() internal {
        _gasFollow(gCarol, gBob);
        _gasFollow(gDave, gBob);
        _gasFollow(gEve, gBob);
        _gasFollow(gAlice, gVictor);
        for (uint256 i = 1; i <= 10; i++) {
            gBatchTargets.push(address(uint160(0xBA7C4000 + i)));
        }
    }

    function test_Gas_Follow_ColdActor() public {
        _gasFollow(gFrank, gBob);
    }

    function test_Gas_Follow_WarmActor() public {
        _gasFollow(gAlice, gBob);
    }

    function test_Gas_Unfollow() public {
        _gasUnfollow(gAlice, gVictor);
    }

    function test_Gas_Refollow() public {
        vm.pauseGasMetering();
        _gasUnfollow(gAlice, gVictor);
        vm.resumeGasMetering();
        _gasFollow(gAlice, gVictor);
    }

    function test_Gas_BatchFollow10() public {
        _gasBatchFollow(gAlice, gBatchTargets);
    }
}
