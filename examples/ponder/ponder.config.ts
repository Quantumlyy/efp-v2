import { createConfig } from "ponder";

// Generated from the Foundry artifact — see README.md:
//   out/EFPEdgeFlagsV201.sol/EFPEdgeFlagsV201.json -> abis/EFPEdgeFlagsV201.ts
import { EFPEdgeFlagsV201Abi } from "./abis/EFPEdgeFlagsV201";

export default createConfig({
  chains: {
    base: {
      id: 8453,
      rpc: process.env.PONDER_RPC_URL_8453,
    },
  },
  contracts: {
    EFPEdgeFlagsV201: {
      chain: "base",
      abi: EFPEdgeFlagsV201Abi,
      address: "0x0000000000000000000000000000000000000000", // deployed address
      startBlock: 0, // deployment block
    },
  },
});
