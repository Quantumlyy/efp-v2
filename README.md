# EFP V2 — onchain social-graph concepts

Exploration repo for **Ethereum Follow Protocol v2**: the v2 registry scaffolding
(`EFPListRegistryV2`, `EFPListEntryV2`, ENS reverse records) plus a lab of **ten isolated,
individually benchmarked storage architectures** (`src/V201`–`src/V210`) answering the core V2
question — *what does it cost to make the social graph stateful and queryable by other
contracts, instead of v1's append-only op log reconstructed by indexers?*

Sources: the [ChatGPT "EFP V2 Onchain Revamp" exploration](https://chatgpt.com/share/6a284783-1c68-83ed-b3a5-8397bc4940da)
(designs V201–V209), the Figma call sketches (V209's registry → per-account `int`/`ext` cells),
and the [ethcomments gasless prior-approval flow](https://docs.ethcomments.xyz/post-comment-flows#3-gasless-transaction-with-prior-approval)
(V210). Full capability matrix, methodology, and the **deviations-from-v1** list live in
[`src/CONCEPTS.md`](src/CONCEPTS.md); every concept dir has its own README with RPC-read and
consumer-contract examples.

## The concepts

| Dir | Design | One-line verdict |
|---|---|---|
| [V201](src/V201/) | Stateful-lite edge mapping ("Ambition A") | near-v1 writes + point queries, v1-definition counts, free timestamps |
| [V202](src/V202/) | Dual adjacency arrays | cleanest fully-enumerable graph, pays full storage price |
| [V203](src/V203/) | Compressed vertex-id graph ("Ambition B") | cheapest enumerable steady-state via packed `uint64` ids |
| [V204](src/V204/) | Target-sharded inbound stores | scale/organization play; sharding premium, not savings |
| [V205](src/V205/) | Soulbound ERC-1155 follow receipts | standard-ABI credential; consumers need zero EFP code |
| [V206](src/V206/) | Generic namespaced graph kernel | EFP as one namespace of a relationship primitive |
| [V207](src/V207/) | ENS-style registry/resolver split | ABI stability + per-account resolvers, not gas |
| [V208](src/V208/) | Chunked append-only index + bitmap | cheapest deletes/refollows, stable chronological order |
| [V209](src/V209/) | Actor-owned account cells (Figma) | per-account stores, target-side moderation, costly bootstrap |
| [V210](src/V210/) | Delegation registry + gasless approval | v1's Manager/User split as scoped roles + EIP-712 onboarding |

## Measured gas

Shared scenarios via `test/concepts/ConceptGasBench.sol`, compared against a v1-style
append-only baseline (`test/concepts/BaselineListOps.t.sol`). Two metering modes matter:

**Write costs** — forge default metering (gross, no refunds), includes constant harness overhead;
compare relatively:

| Variant | Follow (cold actor) | Follow (warm) | Unfollow | Refollow | Batch ×10 fresh |
|---|---:|---:|---:|---:|---:|
| Baseline v1-style log | 64,542 | 47,469 | 47,491¹ | 32,567¹ | 320,421 |
| V201 edge flags | 66,560 | 49,487 | 21,576 | 3,703 | 532,493 |
| V202 dual arrays | 110,976 | 93,903 | 30,367 | 4,196 | 976,550 |
| V203 compressed ids | 147,833² | 64,443 | 34,065 | 4,708 | 1,284,838² |
| V204 sharded inbound | 141,519 | 124,446 | 41,212 | 5,910 | 1,255,316 |
| V205 ERC-1155 receipts | 113,998 | 96,925 | 32,127 | 6,613 | 987,031 |
| V206 graph kernel | 155,989 | 138,916 | 38,587 | 4,846 | 1,426,673 |
| V207 registry/resolver | 114,829 | 97,756 | 33,485 | 5,278 | 995,928 |
| V208 chunked bitmap | 97,708 | 80,635 | 22,320 | 2,838 | 1,186,136 |
| V209 account cells | 1,311,038³ | 135,108 | 49,828 | 7,000 | 13,102,214³ |
| V210 delegated graph | 70,256⁴ | 53,183 | 24,579 | 4,657 | 524,536 |
| V201 assembly twin⁵ | 64,721 | 47,648 | 20,124 | 2,232 | 514,103 |

**Real-transaction nets** — `forge test --isolate` (21k intrinsic + EIP-3529 refunds applied,
receipt-style). Refunds are capped at ~⅕ of tx gas, so cheap-gross stays cheap-net; the
baseline's "unfollow" is an *append* and earns nothing:

| Variant | Follow warm (net tx) | Unfollow (net tx) |
|---|---:|---:|
| Baseline v1-style log | 69,177 | 69,211 |
| V201 | 70,703 | **37,185** |
| V202 | 115,119 | 43,778 |
| V203 | 85,659 | 46,551 |
| V204 | 145,662 | 51,911 |
| V205 | 118,141 | 45,098 |
| V206 | 160,132 | 49,943 |
| V207 | 118,972 | 46,116 |
| V208 | 101,851 | **37,743** |
| V209 | 156,324 | 58,374 |
| V210 | 74,563 | 39,595 |
| V201 assembly twin⁵ | 68,864 | 36,096 |

¹ The baseline's unfollow/refollow are appended ops — the log never shrinks, no refunds ever.
² Includes one-time vertex-id assignment for fresh accounts; the warm column is the packed-array
  marginal that makes V203 the cheapest enumerable graph.
³ Includes full cell deployment for first-touch accounts (batch row deploys ten target cells);
  production would use CREATE2 minimal-proxy clones.
⁴ Routed through the delegated `*For` surface, so every write pays the `hasRoles` staticcall.
⁵ Drop-in Yul rewrite of V201's hot paths (`src/V201/EFPEdgeFlagsV201Asm.sol`), pinned to the
  reference by differential + invariant fuzzing in `test/fuzz/`. The delta shrinks to ~843/follow
  with the optimizer on — see `src/V201/README.md` for the honest comparison before drawing
  conclusions from this row.

Every variant also answers **"how long has A followed B"** onchain (`followedAt` /
`firstFollowedAt`), packed into storage the design already paid for — except V205, where the
balance slot belongs to OZ's ERC-1155 and timing stays an event/indexer concern.

## Reading without an indexer

All point queries, counts, timestamps, and (where the design supports it) enumeration are plain
`eth_call`s — each variant README has a copy-paste `cast` block. Taster (V201):

```sh
cast call $GRAPH "isFollowing(address,address)(bool)" $ALICE $BOB
cast call $GRAPH "effectiveFollowerCount(address)(uint256)" $BOB   # v1 Followers definition
cast call $GRAPH "followedAt(address,address)(uint256)" $ALICE $BOB
cast call $GRAPH "relation(address,address)(uint256)" $ALICE $BOB  # both directions, one word
```

Each README also shows **consuming from another contract** — gating a write function on follow
state (mutual-only actions, follower mints, follow-tenure/loyalty gates, visible-follower checks
that respect target-side moderation). A compiled, tested demo lives in
[`test/concepts/FollowGateExample.t.sol`](test/concepts/FollowGateExample.t.sol).

## Indexing the history

Every state transition emits an event from a static address (V209 mirrors per-cell policy
changes at its registry precisely for this). A minimal [Ponder](https://ponder.sh) indexer that
reconstructs follow history — active sets, `followedAt`/`unfollowedAt` from block timestamps,
flag changes — from the V201 event stream lives in [`examples/ponder/`](examples/ponder/)
(illustrative, not wired into the build).

## Delegation & gasless UX

[V210](src/V210/) carries v1's Manager/User split into the stateful world: scoped roles
(`ROLE_FOLLOW` / `ROLE_UNFOLLOW` / `ROLE_FLAGS`) granted to operators, a `*For` write surface on
the graph, and EIP-712 signed approvals so onboarding costs the user nothing — plus gasless
revocation and nonce invalidation as first-class escape hatches.

## Development

```sh
forge build                                   # repo builds warning-light on solc 0.8.28
forge test                                    # ~250 tests across 27 suites
forge test --match-path "test/V203/*" -vv     # one concept
forge test --match-test test_Gas -vv          # comparable bench rows, all variants
forge test --match-test test_Gas --isolate    # receipt-style numbers (refunds applied)
forge fmt                                     # CI enforces fmt --check
```

Layout:

```
src/
  EFPListRegistryV2.sol      # v2 registry scaffolding (sequential ids + storage locations)
  EFPListEntryV2.sol         # registration/bootstrap helper
  V201/ … V210/              # one self-contained concept per dir (contracts + README)
  CONCEPTS.md                # capability matrix, gas methodology, deviations from v1
test/
  V201/ … V210/              # per-concept suites (functional + shared gas bench)
  concepts/                  # bench harness, v1-style baseline, consumer-gate demo
  fuzz/                      # differential + invariant fuzzing (V201 vs its assembly twin)
  halmos/                    # symbolic tests (CI-scoped to the registry)
examples/ponder/             # minimal event indexer sketch
```

`V211+` numbering is reserved for future concepts.
