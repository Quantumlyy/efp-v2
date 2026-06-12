# V209 — Actor-owned state cells with mandatory reverse writes

> Chat design: **"Actor-owned state cells with mandatory reverse-index writes"** — "UX
> architecture, not core gas architecture". This is also the architecture in the Figma call
> sketches: `a -> Reg -> EFP-a1` cylinders with `int`/`ext` tables and ❌-flagged entries.

## Idea

Every account owns a storage cell (deployed lazily by the registry). A follow is a mandatory
dual write performed by the registry in one transaction: the outgoing edge (`ext` side, `→0xb`)
lands in the follower's cell, the incoming edge (`int` side, `←0xa`) lands in the target's cell.
Because the registry is the only graph writer, `out(a, b) == in(b, a)` can never diverge — the
chat's fragmentation warning applies only to designs where cells accept writes from anyone.

The actor-owned part is *policy*: a cell's account can flag incoming peers as blocked (the
`❌0xv` entry). The flag hides the edge from visible-follower views and counts without deleting
the peer's follow, applies preemptively to future follows, and survives unfollow/refollow.

## Storage / calls per follow (steady state)

```solidity
registry -> fromCell.addOutgoing(to)   // ext: element + length + index slot
registry -> toCell.addIncoming(from)   // int: element + length + index slot (+ visible count)
```

First touch of an account additionally deploys its cell — by far the dominant bootstrap cost
(see the `Follow_ColdActor` and `BatchFollow10` bench rows, where targets are all fresh).
A production build would use CREATE2 minimal-proxy clones to cut that; plain `new` keeps the
concept readable.

## What you get / don't get onchain

| Query | Onchain? |
|---|---|
| `isFollowing`, raw + visible follower counts, `followerAt`/`followingAt` | yes |
| Per-account policy (incoming blocks) enforced by the owner's own cell | yes |
| Per-account storage isolation (cells can be reasoned about / migrated independently) | yes |
| Cheap account bootstrap | **no** — one contract deployment per new account |

## Chat gas expectation vs. baseline

As an authorization wrapper over a canonical graph: base graph **+10k–30k**. As genuinely
independent account-owned + protocol-owned state (this flavor): **120k–200k+ (2x–4x v1)** at
steady state, plus cell deployment on first touch. The chat positions this as the smart-account
UX path (session keys, delegated managers, sponsored follows), not a gas play. Run
`forge test --match-contract EFPCellRegistryV209GasBench -vv`.

## Notes

- The Figma sketches show multiple cells per account (`EFP - a1`, `EFP - a2`) and other consumers
  (`Bookmarks`) pointing at the same cells; this concept implements one primary cell per account
  and leaves multi-list cells / extra namespaces to a follow-up (V206 covers namespacing).
- `ensureCell` is permissionless: anyone may pay to deploy any account's cell, since graph writes
  stay registry-gated and policy stays account-gated.

## Files

- `EFPCellRegistryV209.sol` — single write entry point, lazy cell deployment, routed views.
- `EFPAccountCellV209.sol` — per-account ext/int storage + incoming-block policy.
- Tests: `test/V209/EFPCellRegistryV209.t.sol` (functional + shared gas bench).
