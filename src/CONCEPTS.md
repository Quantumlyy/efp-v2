# EFP V2 storage concepts (V201–V209)

Nine isolated, individually testable storage architectures for an EFP V2 social graph. Each
lives in its own `src/V2xx/` directory with a matching `test/V2xx/` suite, implements the same
core write surface (`follow` / `unfollow` / `batchFollow` / `batchUnfollow`), and plugs into a
shared gas-benchmark harness so they can be compared against each other and against a v1-style
append-only baseline. Numbers `V210–V299` are reserved for future concepts.

Sources: the ChatGPT "EFP V2 Onchain Revamp" exploration (architecture + gas-cost analysis) and
the Figma call sketches (registry routing to per-account stores with `int`/`ext` sides and
❌-flagged entries → V209).

## Concept map

| Dir | Contract(s) | Chat design | Chat verdict |
|---|---|---|---|
| V201 | `EFPEdgeFlagsV201` | Stateful-lite edge mapping ("Ambition A") | best practical V2 |
| V202 | `EFPEdgeRegistryV202` | Dual adjacency arrays | clean but costly |
| V203 | `EFPCompressedGraphV203` | Compressed vertex-ID graph ("Ambition B") | best full graph |
| V204 | `EFPShardedGraphV204` + `EFPInboundShardV204` | Target-sharded inbound stores | scale, not gas |
| V205 | `EFPFollowReceiptsV205` | Soulbound ERC-1155 follow receipts | credential model |
| V206 | `EFPGraphKernelV206` | Generic namespaced graph kernel | cheap if packed |
| V207 | `EFPResolverRegistryV207` + canonical resolver | ENS-style registry/resolver split | ABI abstraction, not gas |
| V208 | `EFPChunkedIndexV208` | Chunked append-only reverse index + bitmap | best deletion profile |
| V209 | `EFPCellRegistryV209` + `EFPAccountCellV209` | Actor-owned state cells (Figma sketches) | UX architecture |

## What each gives other contracts onchain

| | `isFollowing` | counts | reverse enumeration | ordering under churn | extras |
|---|---|---|---|---|---|
| Baseline (v1 ops log) | – | – | – | – | cheapest writes |
| V201 | ✓ | raw + effective (v1 defs) | – (events) | n/a | block/mute/top8 flags, `relation()` |
| V202 | ✓ | ✓ | ✓ paged | unstable (swap-and-pop) | edge timestamps |
| V203 | ✓ | ✓ | ✓ paged | unstable | compact ids, future record types |
| V204 | ✓ | ✓ | ✓ paged (via shard) | unstable | per-target shard isolation |
| V205 | ✓ (`balanceOf`) | follower ✓ / following count only | ✓ paged | unstable | standard ERC-1155 ABI |
| V206 | ✓ | ✓ (promoted ns) | ✓ (promoted ns) | unstable | arbitrary namespaces, payloads |
| V207 | ✓ routed | ✓ routed | ✓ | unstable | per-account resolver override |
| V208 | ✓ | active ✓ | ✓ paged (holey) | **chronological, stable** | permanent history |
| V209 | ✓ | raw + visible | ✓ (`incomingAt`) | unstable | target-side incoming blocks |

## Measured gas (forge, shared scenarios)

`forge test --match-test test_Gas -vv` — identical scenario shapes via
`test/concepts/ConceptGasBench.sol`. Figures include ~21k transaction base + constant harness
overhead, so compare *relatively*. Unfollow figures are gross (forge does not model EIP-3529
refunds); Refollow runs in a same-transaction warm-slot regime.

| Variant | Follow (cold actor) | Follow (warm actor) | Unfollow | Refollow | Batch ×10 fresh targets |
|---|---:|---:|---:|---:|---:|
| Baseline v1-style log | 64,542 | 47,469 | 47,491¹ | 32,567¹ | 320,421 |
| V201 edge flags | 66,487 | 49,414 | 21,533 | 3,644 | 531,675 |
| V202 dual arrays | 110,976 | 93,903 | 30,367 | 4,196 | 976,594 |
| V203 compressed ids | 147,479² | 64,089 | 33,651 | 4,424 | 1,281,319² |
| V204 sharded inbound | 141,165 | 124,092 | 40,798 | 5,627 | 1,251,797 |
| V205 ERC-1155 receipts | 113,998 | 96,925 | 32,127 | 6,613 | 987,031 |
| V206 graph kernel | 155,990 | 138,917 | 38,587 | 4,847 | 1,426,660 |
| V207 registry/resolver | 114,475 | 97,402 | 33,071 | 4,995 | 992,388 |
| V208 chunked bitmap | 97,734 | 80,661 | 22,320 | 2,838 | 1,186,396 |
| V209 account cells | 1,248,199³ | 135,024 | 49,755 | 6,932 | 12,474,849³ |

¹ The baseline's "unfollow"/"refollow" are appended ops — the log never shrinks.
² Includes one-time vertex-id assignment for fresh accounts; the warm column shows the packed
  uint64-array marginal that makes V203 the cheapest enumerable graph.
³ Includes full `new`-deployment of account cells for first-touch accounts (the batch row
  deploys ten target cells). A production build would use CREATE2 minimal-proxy clones.

Headline reads: V201 tracks the v1 baseline within ~2k while adding point queries, v1-definition
counts and cheap unfollows; V203 beats raw-address arrays by ~30k/follow at steady state; V208
has the cheapest deletion/refollow profile of the enumerable designs, plus stable ordering.

## How these concepts deviate from v1 — read before judging parity

The concepts deliberately follow the chat's clean-slate brief ("do not constrain yourself with
the existing architecture"), so several v1 mechanisms are intentionally absent or transformed.
Each is a *protocol decision V2 has to make consciously*, not an accident:

1. **Account model, not list model.** v1's unit is a List (NFT in the registry + slot in a
   ListRecords contract + List Storage Location blob); the social graph is derived from Primary
   Lists only, joined through AccountMetadata's `primary-list` key and the slot's `user` role.
   Every concept here binds `msg.sender` directly as the graph actor: no slots, no list NFTs, no
   primary-list indirection, no multiple lists per account. The Figma sketches do show multiple
   cells per account (`EFP - a1`, `EFP - a2`); V209 implements one primary cell and leaves
   multi-cell to a follow-up concept.
2. **No Owner/Manager/User role split.** In v1 the transaction sender is the *Manager*, who may
   differ from the *User* the list represents (delegated management, hot-wallet managers,
   apps writing on your behalf). The chat's designs drop this too (`follow(target)` by sender).
   A delegation/operator layer is orthogonal to the storage question being benchmarked and
   would wrap any of these variants the same way — a candidate for its own V21x concept.
3. **Followers/Following definitions.** v1: counts exclude records tagged `block`/`mute`, and
   the rule lives in the indexer. V201 now implements those exact definitions onchain
   (`effectiveFollowerCount`/`effectiveFollowingCount`, packed beside the raw tallies at no
   extra slot cost). The other variants expose raw set sizes; the same exclusion layer could be
   added to any of them identically, so it is demonstrated once where it is cheapest.
4. **Tags: strings → typed state.** v1 tags are arbitrary UTF-8 strings on list records,
   validated and interpreted offchain. The concepts promote the three semantic tags to
   first-class state (flags in V201, namespaces in V206, target-side policy in V209) and
   *enforce* their rules onchain — which is the entire point of a stateful V2. Arbitrary custom
   tags survive only in V206 as unpromoted namespaces (point-query + events, no global indexes),
   per the chat's storage-blowup warning.
5. **top8 is hard-capped here, soft in v1.** v1 allows unlimited `top8` tags and asks UIs to
   show the 8 most recent; V201 enforces `MAX_TOP8 = 8` onchain (the chat's proposal). Pick one
   for V2 — they are different products.
6. **Block/mute precedence.** v1's "block takes precedence over mute" is an app-display rule.
   Both flags coexist here and both equally exclude an edge from effective counts (which matches
   v1's counting behavior); display precedence stays a client concern.
7. **V209's incoming-block is *new*, not a v1 port.** v1 has no target-side controls at all —
   block/mute are tags the *follower* sets on their own records. The ❌ entries in the Figma
   sketches give targets moderation over their inbound list (raw vs visible follower counts).
   Closest v1 analogue: none.
8. **Single canonical chain.** v1 spreads ListRecords across L1/Base/OP via List Storage
   Locations, which is exactly what makes synchronous contract reads impossible. All concepts
   assume one canonical execution environment per the chat's recommendation; bridging/mirroring
   is a secondary access layer, not the definition of the graph.
9. **No Ownable/Pausable/emergency surface.** v1 contracts are all pausable behind the multisig.
   Concepts omit the admin layer so storage costs stay comparable; production hardening adds it
   back (and the baseline replica likewise simplifies v1's string-keyed `manager` metadata auth
   to an address mapping — making the baseline slightly *cheaper* than real v1, i.e. the
   comparison is conservative against the new designs).
10. **Versioned byte encodings → native types.** v1's ListOp/ListRecord envelopes exist to admit
    future record types (ENS names, NFTs, DIDs…). Concepts use native `address` params; the
    vertex indirection in V203/V206 (`uint64` ids / `bytes32` vertices) is the stateful-world
    answer to the same requirement.

## Running things

```sh
forge test --match-path "test/V201/*" -vv        # one concept
forge test --match-test test_Gas -vv             # all benches, comparable rows
forge test --match-contract BaselineListOps -vv  # v1-style baseline only
```

Scenario shapes live in `test/concepts/ConceptGasBench.sol`: cold actor → established target,
warm actor marginal follow, unfollow, same-tx refollow, and a 10-target batch (targets are all
fresh accounts, which is why batch marginals exceed the chat's shared-actor estimates).
