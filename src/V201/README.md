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
edgeFlags[from][to]   |= FLAG_FOLLOW;  // 1 slot (new edges: zero -> nonzero)
followingCount[from]  += 1;            // 1 slot
followerCount[to]     += 1;            // 1 slot
```

Block / mute / top8 are bits in the same flags word — adding them to an existing edge is a single
warm SSTORE. Raw counts ignore block/mute on purpose; effective visibility is derived per-pair.

## What you get / don't get onchain

| Query | Onchain? |
|---|---|
| `isFollowing(a, b)`, `isMutual(a, b)`, `isBlocked`, `isMuted`, `isTop8` | yes |
| `followerCount(b)`, `followingCount(a)` | yes |
| `relation(a, b)` — both directions packed in one word | yes |
| `followersOf(b)[i]` / enumeration / pagination | **no — events + indexer only** |

## Chat gas expectation vs. baseline

Simple follow **55k–80k** (~1.0x–1.4x v1 single op), batch marginal **35k–50k/op**
(~1.3x–2.0x v1 batch). Run `forge test --match-contract EFPEdgeFlagsV201GasBench -vv` to compare
against `BaselineListOpsGasBench`.

## Notes

- `relation(a, b)` is the primitive the chat ranked most important for consuming contracts:
  bits 0..127 = `a -> b` flags, bits 128..255 = `b -> a` flags.
- Top8 is a capped flag (`MAX_TOP8 = 8`) rather than a v1-style string tag; it is independent of
  FOLLOW (setting/unsetting follow never touches it), which diverges from v1's record-attached
  tags deliberately — the chat recommends splitting these concerns into layers.
- Double-follow and unfollow-without-edge revert so counters can never drift.

## Files

- `EFPEdgeFlagsV201.sol` — the whole concept in one contract.
- Tests: `test/V201/EFPEdgeFlagsV201.t.sol` (functional + shared gas bench).
