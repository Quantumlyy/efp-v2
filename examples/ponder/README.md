# Ponder indexer example for `EFPEdgeFlagsV201`

A minimal, illustrative [Ponder](https://ponder.sh) app showing how V201's
"enumeration is the indexer's job" design works in practice. The contract only
stores point-queryable state (one packed edge word + counters); the full
historical graph is reconstructed purely from its three events:

```solidity
event Follow(address indexed follower, address indexed target);
event Unfollow(address indexed follower, address indexed target);
event EdgeFlagsUpdated(address indexed from, address indexed to, uint256 flags);
```

From those alone the indexer derives:

- the **active follow set** per account (`follows` rows with `active = true`),
- the **current-stint `followedAt`** (restamped on every refollow, mirroring
  the contract's stint-timestamp semantics),
- **`unfollowedAt`** for ended stints,
- the **latest flags word** per directed edge (`edgeFlags` table, with
  `updatedAt` — keep insert-only rows instead if you want full flags history).

## Scaffolding this for real

This example is intentionally not a runnable workspace (no `package.json`,
no ABI file). To build the real thing:

1. `npm create ponder@latest` (or `pnpm create ponder`) and pick an EVM chain.
2. Build the contracts at the repo root with `forge build`, then copy the ABI
   from the Foundry artifact `out/EFPEdgeFlagsV201.sol/EFPEdgeFlagsV201.json`
   (the `.abi` field) into `abis/EFPEdgeFlagsV201.ts` as a
   `export const EFPEdgeFlagsV201Abi = [...] as const;` array.
3. Drop in the three files from this directory (`ponder.config.ts`,
   `ponder.schema.ts`, `src/index.ts`), set the deployed `address` and
   `startBlock`, export `PONDER_RPC_URL_8453`, and run `ponder dev`.

## Files

| File               | Purpose                                              |
| ------------------ | ---------------------------------------------------- |
| `ponder.config.ts` | One chain (Base) + the `EFPEdgeFlagsV201` contract.   |
| `ponder.schema.ts` | `follows` and `edgeFlags` tables.                     |
| `src/index.ts`     | Three event handlers reconstructing the edge state.   |

> Note: this directory is illustrative only and is not wired into the Foundry
> build or CI of this repo.
