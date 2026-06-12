// SPDX-License-Identifier: MIT
pragma solidity ^0.8.23;

import {EFPEdgeFlagsV201} from "@efp/v2/V201/EFPEdgeFlagsV201.sol";
import {EFPEdgeFlagsV201Asm} from "@efp/v2/V201/EFPEdgeFlagsV201Asm.sol";

import {EFPEdgeFlagsV201GasBench, EFPEdgeFlagsV201Test} from "./EFPEdgeFlagsV201.t.sol";

/// @title EFPEdgeFlagsV201AsmTest
/// @notice Runs the complete V201 unit suite against the assembly twin. The twin's ABI, events
///         and revert strings are byte-identical to the reference, so the suite applies through
///         a plain interface cast — any behavioral drift in the assembly fails a reference test.
contract EFPEdgeFlagsV201AsmTest is EFPEdgeFlagsV201Test {
    function setUp() public override {
        graph = EFPEdgeFlagsV201(address(new EFPEdgeFlagsV201Asm()));
    }
}

/// @title EFPEdgeFlagsV201AsmGasBench
/// @notice Shared concept gas scenarios over {EFPEdgeFlagsV201Asm} — compare directly against
///         the EFPEdgeFlagsV201GasBench rows to read the assembly delta.
contract EFPEdgeFlagsV201AsmGasBench is EFPEdgeFlagsV201GasBench {
    function setUp() public override {
        graph = EFPEdgeFlagsV201(address(new EFPEdgeFlagsV201Asm()));
        _seedGraph();
    }
}
