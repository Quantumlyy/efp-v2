# V207 — ENS-style registry/resolver split

> Chat design: **"ENS-style registry/resolver split, but for social graph state"** — "good ABI
> abstraction, not a gas solution".

## Idea

Borrow ENS's architectural separation: a registry is the durable address apps integrate, and the
graph state lives behind a resolver interface (`IEFPGraphResolverV207`). Reads about an account
route through *that account's* chosen resolver (canonical by default); writes flow through the
registry into the canonical resolver it deployed. Storage strategies can then evolve — sharded
resolvers, zk/private resolvers, bridged L2 resolvers — without consumers changing a line.

## Architecture

```
writes:  user -> EFPResolverRegistryV207.follow() -> EFPCanonicalResolverV207.recordFollow()
reads:   consumer -> registry.followerCount(bob) -> resolverFor(bob).followerCount(bob)
truth:   consumer -> registry.canonicalResolver().followerCount(bob)   // bypass custom resolvers
```

Routing rule: outbound claims (`isFollowing(from, to)`, `followingCount`) are answered by
`from`'s resolver; inbound queries (`followerCount`, `followerAt`) by the target's resolver.

## What you get / don't get onchain

| Property | |
|---|---|
| Stable consumer ABI + per-account resolver extensibility | yes |
| Canonical enumerable graph (V202-shape) behind the default resolver | yes |
| Trustless routed reads | **no** — a custom resolver can lie about its own account; canonical truth requires reading the canonical resolver directly (tested with a deliberately lying mock) |
| Cheaper writes | **no** — writes pay registry → resolver call hop |

## Chat gas expectation vs. baseline

Underlying storage model **+5k–15k** per write for the hop, plus a registry lookup + external
call on every routed read. CCIP-read style resolvers are explicitly out of scope for the default:
synchronous contract-to-contract composability requires same-chain stateful resolvers.
Run `forge test --match-contract EFPResolverRegistryV207GasBench -vv`.

## Files

- `IEFPGraphResolverV207.sol` — the stable read interface.
- `EFPCanonicalResolverV207.sol` — registry-gated canonical graph (V202 storage shape).
- `EFPResolverRegistryV207.sol` — write entry point, resolver management, routed reads.
- Tests: `test/V207/EFPResolverRegistryV207.t.sol` (functional + shared gas bench).
