# V206 — Generic namespaced graph kernel

> Chat design: **"Generic graph kernel / namespaced edges"** — "genericity is cheap if packed;
> arbitrary global tag indexes are not". The chat's pick "if the ambition is 'EFP becomes the
> canonical onchain relationship graph', not just easier-to-query follows".

## Idea

Stop hardcoding "follow protocol" storage. The primitive becomes
`edge = (namespace, fromVertex, toVertex, data)` over `bytes32` vertices, and EFP follow is just
one namespace. v1's special-cased string tags (`block`, `mute`, `top8`) become first-class
namespaces with normal semantics; any app can add its own relationship layer without new
infrastructure.

## The cost lever: promoted vs. unpromoted namespaces

| | Promoted (`FOLLOW`, `BLOCK`, `MUTE`, `TOP8`) | Unpromoted (any other `bytes32`) |
|---|---|---|
| `hasEdge` / `edgeData` point query | yes | yes |
| in/out degrees + enumeration | yes (dual adjacency indexes) | **no** (events only) |
| Write cost | full graph-registry class | one payload slot + event |

This is the chat's storage-blowup defense: arbitrary user-defined relationships never get global
indexes unless explicitly promoted (fixed at compile time here; governable in production).

## Semantics

- `setEdge` is an **upsert** — payload updates on an existing edge touch only the data slot.
  The `follow` sugar layers the strict duplicate check on top, matching the other variants.
- Writers are always authorized as their own address-vertex; non-address vertices (ENS nodes,
  NFTs, DIDs) would need a controller registry — the `bytes32` surface leaves room for that.
- No cap on TOP8 here: bounded-set policy belongs to a policy layer above the kernel.

## Chat gas expectation vs. baseline

Packed-namespace point writes: base graph **+1%–5%**. Promoted namespaces with full reverse
indexes: same class as the dual-array graph (V202) plus the namespace mapping dimension; the
chat warns separate indexed namespaces cost **+40k–80k per additional indexed relationship**.
Run `forge test --match-contract EFPGraphKernelV206GasBench -vv`.

## Files

- `EFPGraphKernelV206.sol` — the whole concept in one contract.
- Tests: `test/V206/EFPGraphKernelV206.t.sol` (functional + shared gas bench).
