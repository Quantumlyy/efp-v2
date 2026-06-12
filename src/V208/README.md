# V208 — Chunked append-only reverse index with active bitmap

> Chat design: **"Chunked append-only reverse index with active bitmap"** — "good for large
> accounts and churn; not the cheapest initial write".

## Idea

Treat a target's follower set as an append-only log plus an activity bitmap, instead of a dense
array. First-ever follow appends a permanent log entry and sets its bit; unfollow clears the bit
(no element moves, no index repair); refollow re-sets the same bit, keeping the follower's
original chronological position. This is the deletion-profile inverse of V202's swap-and-pop.

## Storage written per operation

```solidity
// first follow:                       // unfollow:            // refollow:
_followerLog[to][seq] = from;          bitmap bit clear        bitmap bit set (warm slot)
positionOf[to][from]  = seq + 1;       counters--              counters++
bitmap bit set; cursor++; counters++
```

256 followers share one bitmap word, so churn on an established account mostly hits warm,
nonzero slots.

## What you get / don't get onchain

| Query | Onchain? |
|---|---|
| `isFollowing`, `followerCount` (active), `followingCount` | yes |
| Chronological, history-preserving follower log (`followerAtSeq`, `isActiveAt`) | yes |
| `followersPage` | yes — but **holey**: `limit` bounds the scan window, pages may return fewer entries |
| Outbound enumeration | no — outbound is V201-style count + events (this concept isolates the inbound design) |

## Chat gas expectation vs. baseline

Follow **80k–115k** class, batch marginal **50k–70k/op**, unfollow **35k–65k gross** with the
best stability for huge accounts (no array surgery, ever). Run
`forge test --match-contract EFPChunkedIndexV208GasBench -vv` and compare the
`Unfollow`/`Refollow` rows against V202/V203.

## Notes

- Page consumers must treat `limit` as a gas bound, not a result-size promise, and keep paging
  until `nextCursor == 0`. Optional compaction (the chat mentions it) is deliberately omitted.
- `positionOf` is permanent: one log slot per (target, follower) pair for all time, which is what
  makes refollow nearly free and keeps history queryable.

## Files

- `EFPChunkedIndexV208.sol` — the whole concept in one contract.
- Tests: `test/V208/EFPChunkedIndexV208.t.sol` (functional + shared gas bench).
