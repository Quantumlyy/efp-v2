# V201 — Stateful-lite edge mapping

> Chat design: **"Stateful-lite edge mapping, no onchain follower arrays"** — the recommended
> "Ambition A" core ("smart contracts can query relationship state").

## Idea

Make the directed edge the canonical state object, but store only the *minimum* that makes point
queries true onchain: one packed flags word per `from -> to` pair plus per-account counters.
No adjacency arrays exist anywhere, so writes stay closest to v1's append-only cost while other
contracts gain synchronous `isFollowing` / `isMutual` / `isBlocked` / count queries.

## Storage written per follow

```solidity
edgeFlags[from][to]    |= FLAG_FOLLOW;          // 1 slot (new edges: zero -> nonzero)
_followingCounts[from]  Counts{raw, effective}   // 1 slot (both tallies packed)
_followerCounts[to]     Counts{raw, effective}   // 1 slot (both tallies packed)
```

Block / mute / top8 are bits in the same flags word — adding them to an existing edge is a
single warm SSTORE plus the packed-counter repair.

## Counts: raw vs effective (v1 semantics)

v1 defines **Followers**/**Following** as excluding records tagged `block` or `mute` — a rule v1
enforces in indexers. Here it is contract state: `effectiveFollowerCount` / 
`effectiveFollowingCount` implement exactly that definition (flag flips on a followed edge move
the effective tally; raw keeps the underlying edge). Both tallies pack into one slot per account
per direction, so the v1-faithful behavior costs no additional storage slots.

## What you get / don't get onchain

| Query | Onchain? |
|---|---|
| `isFollowing(a, b)`, `isMutual(a, b)`, `isBlocked`, `isMuted`, `isTop8` | yes |
| `followerCount` / `followingCount` (raw) | yes |
| `effectiveFollowerCount` / `effectiveFollowingCount` (v1 Followers/Following) | yes |
| `relation(a, b)` — both directions packed in one word | yes |
| `followersOf(b)[i]` / enumeration / pagination | **no — events + indexer only** |

## Chat gas expectation vs. baseline

Simple follow **55k–80k** (~1.0x–1.4x v1 single op), batch marginal **35k–50k/op**
(~1.3x–2.0x v1 batch). Run `forge test --match-contract EFPEdgeFlagsV201GasBench -vv` to compare
against `BaselineListOpsGasBench`.

## Notes

- `relation(a, b)` is the primitive the chat ranked most important for consuming contracts:
  bits 0..127 = `a -> b` flags, bits 128..255 = `b -> a` flags.
- Top8 is a **hard** onchain cap (`MAX_TOP8 = 8`) per the chat's proposal; v1's `top8` tag is
  soft — unbounded onchain, with UIs showing the 8 most recent. Deliberate divergence.
- v1's "block takes precedence over mute" is an app-display rule; both flags can coexist here
  and both equally exclude the edge from effective counts (matching v1's count behavior).
- Double-follow and unfollow-without-edge revert so counters can never drift.

## Reading directly over RPC (no indexer)

Every point query and count is plain contract state, readable with a single `eth_call` — no
indexer required (enumeration is the one exception; see the table above).

```sh
GRAPH=0x...   # EFPEdgeFlagsV201 deployment

# Point query: does ALICE follow BOB? (raw, ignores block/mute)
cast call $GRAPH "isFollowing(address,address)(bool)" $ALICE $BOB

# Counts: raw vs v1-definition effective
cast call $GRAPH "followerCount(address)(uint256)" $BOB
cast call $GRAPH "effectiveFollowerCount(address)(uint256)" $BOB

# Since when does ALICE follow BOB? (unix timestamp of the current stint, 0 if not following)
cast call $GRAPH "followedAt(address,address)(uint256)" $ALICE $BOB

# Both directions in one word: bits 0..127 = ALICE->BOB flags, bits 128..255 = BOB->ALICE
cast call $GRAPH "relation(address,address)(uint256)" $ALICE $BOB
```

There is no `followersOf(b)[i]`-style enumeration call — reconstruct follower lists from the
`Follow` / `Unfollow` events (indexer territory by design).

## Consuming from another contract

The point queries make follow-gated write functions a one-call check — `relation(a, b)` answers
both directions of a pair in a single staticcall.

```solidity
interface IEFPEdgeFlagsV201 {
    function relation(address a, address b) external view returns (uint256);
}

contract MutualGate {
    uint256 private constant FLAG_FOLLOW = 1 << 0;

    IEFPEdgeFlagsV201 public immutable graph;

    constructor(IEFPEdgeFlagsV201 graph_) {
        graph = graph_;
    }

    /// @notice Only mutual follows may interact: caller->host in the low 128 bits,
    ///         host->caller in the high 128 bits, FOLLOW required in both.
    function interact(address host) external {
        uint256 rel = graph.relation(msg.sender, host);
        require(rel & FLAG_FOLLOW != 0, "MutualGate: not following host");
        require((rel >> 128) & FLAG_FOLLOW != 0, "MutualGate: host not following back");
        // ... gated action ...
    }
}
```

## Assembly twin: how much does hand-written Yul actually buy?

`EFPEdgeFlagsV201Asm.sol` is a drop-in twin of the reference — same ABI, events, revert
strings and storage layout — with the hot write paths rewritten in inline assembly:

1. **One keccak chain per edge touch.** Solidity re-derives the nested `_edges[from][to]` slot
   on every access (a follow reads then writes the edge = 4 hashes); the twin derives the slot
   once and threads it through read, write and event.
2. **Fused counter updates.** `raw` and `effective` share one packed `Counts` slot, so both
   tallies move with a single `SLOAD`/`add`/`SSTORE` of `1 | (1 << 128)` instead of two masked
   read-modify-write rounds against the same slot.
3. **Direct `LOG3`** over scratch space for the three events.

Measured on the shared bench scenarios (`forge test --match-path "test/V201/*" --match-test
test_Gas`), reference vs. twin:

| Scenario | ref (opt. off) | asm (opt. off) | Δ | ref (opt. on¹) | asm (opt. on¹) | Δ |
|---|---:|---:|---:|---:|---:|---:|
| Follow (cold actor) | 66,560 | 64,721 | −1,839 | 64,848 | 64,005 | −843 |
| Follow (warm actor) | 49,487 | 47,648 | −1,839 | 47,758 | 46,915 | −843 |
| Unfollow | 21,576 | 20,124 | −1,452 | 20,227 | 19,576 | −651 |
| Refollow | 3,703 | 2,232 | −1,471 | 2,301 | 1,627 | −674 |
| Batch ×10 | 532,493 | 514,103 | −18,390 | 517,261 | 508,831 | −8,430 |

¹ `FOUNDRY_OPTIMIZER=true FOUNDRY_OPTIMIZER_RUNS=10000` (the repo's default profile compiles
with the optimizer off).

Receipt-style (`--isolate`, refunds applied, optimizer off): warm follow 70,703 → 68,864 net,
unfollow 37,185 → 36,096 net.

**Verdict:** storage dominates this design — a fresh follow pays ~22k+ for its three slot
writes and ~21k transaction base, so assembly's ceiling was always the arithmetic around those.
At production optimizer settings the honest win is **~843 gas per follow (~1.8% of the bench
figure)** and ~650 per unfollow; over half of the optimizer-off delta is recovered by simply
turning the optimizer on for the plain-Solidity reference. The packing decisions (flags +
timestamp in the edge word, raw + effective in one Counts slot) were the real gas lever, and
the reference already has them. Assembly is worth carrying only for a frozen, audit-heavy final
core; if adopted, the equivalence harness below is the safety contract that comes with it.

## Security harness for the assembly twin

The twin's risk is silent divergence, so all three test layers pin it to the reference:

- **Inherited unit suite** — `test/V201/EFPEdgeFlagsV201Asm.t.sol` reruns every reference unit
  test (events, revert strings, flag transitions) against the twin through the reference's own
  type.
- **Differential fuzz** — `test/fuzz/EFPEdgeFlagsV201Differential.t.sol` replays random
  operation sequences (including zero-target/self-target/double-follow revert picks) against
  both contracts with byte-identical calldata and asserts identical success flags, returndata
  (revert payloads included), log streams, and full observable state.
- **Lockstep invariants** — `test/fuzz/EFPEdgeFlagsV201Invariant.t.sol` drives both contracts
  through a stateful handler with ghost bookkeeping and checks the properties this design
  actually risks: counters always equal a full recount of the edge matrix (raw, effective,
  follower, following, top8), `effective ≤ raw`, the top8 cap, stint timestamps existing iff
  the FOLLOW flag does, and `relation` packing consistency — on the reference too, so the
  Solidity contract gets the same drift protection.

```sh
forge test --match-path "test/fuzz/*"                      # differential + invariants
forge test --match-contract EFPEdgeFlagsV201AsmTest        # inherited unit suite
```

## Files

- `EFPEdgeFlagsV201.sol` — the whole concept in one contract.
- `EFPEdgeFlagsV201Asm.sol` — assembly-optimized drop-in twin (gas exploration; see above).
- Tests: `test/V201/EFPEdgeFlagsV201.t.sol` (functional + shared gas bench),
  `test/V201/EFPEdgeFlagsV201Asm.t.sol` (same suite over the twin),
  `test/fuzz/EFPEdgeFlagsV201Differential.t.sol` + `test/fuzz/EFPEdgeFlagsV201Invariant.t.sol`
  (equivalence + bookkeeping safety net).
