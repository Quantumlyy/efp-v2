# V202 — Canonical directed-edge registry (dual adjacency arrays)

> Chat design: **"Canonical directed-edge registry with dual adjacency arrays"** — the cleanest
> fully-onchain graph, paying the full storage price.

## Idea

Invert v1's `list -> derived graph` model into `graph edge -> maintained outgoing index +
maintained incoming index`. When Alice follows Bob the transaction atomically mutates Alice's
outbound adjacency *and* Bob's inbound adjacency, so "who follows Bob" is a storage path, not an
indexer reconstruction.

## Storage written per follow

```solidity
edges[from][to]      = Edge{active, outIndex, inIndex, updatedAt}; // 1 packed slot
_following[from].push(to);   // element + length
_followers[to].push(from);   // element + length
```

Unfollow is swap-and-pop on both arrays; the moved entries' positions are repaired through their
`Edge` records, so deletion is O(1) regardless of follower count.

## What you get / don't get onchain

| Query | Onchain? |
|---|---|
| `isFollowing`, `edgeState` | yes |
| `followerCount` / `followingCount` | yes (array lengths) |
| `followerAt` / `followingAt` / `followersPage` / `followingPage` | yes |
| Chronologically stable ordering under churn | **no** — swap-and-pop reorders (see V208) |

## Chat gas expectation vs. baseline

Simple follow **95k–130k** (~1.7x–2.3x v1), batch marginal **65k–85k/op** (~2.5x–3.4x v1),
swap-and-pop unfollow **70k–110k gross**. Run
`forge test --match-contract EFPEdgeRegistryV202GasBench -vv`.

## Notes

- Raw 20-byte addresses are stored in both arrays — this is the variant V203 improves on by
  compressing vertices to packed `uint64` ids.
- Pagination cursor semantics: `nextCursor == 0` means exhausted.
- The chat's verdict: "architecturally clean, gas-expensive"; pick it when reverse enumeration by
  contracts is a hard requirement and simplicity beats gas.

## Files

- `EFPEdgeRegistryV202.sol` — the whole concept in one contract.
- Tests: `test/V202/EFPEdgeRegistryV202.t.sol` (functional + shared gas bench).
