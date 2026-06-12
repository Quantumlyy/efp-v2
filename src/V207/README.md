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

## Reading directly over RPC (no indexer)

All state is point-queryable with plain `eth_call` — routed reads via the registry, canonical
truth via the canonical resolver it deployed.

```sh
# routed reads — answered by each account's chosen resolver (may be a custom one)
cast call $REGISTRY "isFollowing(address,address)(bool)" $ALICE $BOB
cast call $REGISTRY "followerCount(address)(uint256)" $BOB
cast call $REGISTRY "followingCount(address)(uint256)" $ALICE
cast call $REGISTRY "followingAt(address,uint256)(address)" $ALICE 0

# canonical truth — fetch the canonical resolver, then bypass routing entirely
CANONICAL=$(cast call $REGISTRY "canonicalResolver()(address)")
cast call $CANONICAL "isFollowing(address,address)(bool)" $ALICE $BOB
cast call $CANONICAL "followedAt(address,address)(uint256)" $ALICE $BOB
```

## Consuming from another contract

Gate a write function (e.g. a follower-only mint) on follow state: code against
`IEFPGraphResolverV207`, but resolve the **canonical** resolver for security-relevant checks —
routed reads go through the target account's chosen resolver, which can lie.

```solidity
interface IEFPGraphResolverV207 {
    function isFollowing(address from, address to) external view returns (bool);
}

interface IEFPResolverRegistryV207 {
    function canonicalResolver() external view returns (IEFPGraphResolverV207);
}

contract FollowerGatedMint {
    IEFPGraphResolverV207 public immutable canonical;
    address public immutable creator;

    constructor(IEFPResolverRegistryV207 registry, address creator_) {
        // Pin the canonical resolver: registry.isFollowing() routes through custom resolvers.
        canonical = registry.canonicalResolver();
        creator = creator_;
    }

    function mint() external {
        require(canonical.isFollowing(msg.sender, creator), "FollowerGatedMint: not a follower");
        // ... mint logic
    }
}
```

## Files

- `IEFPGraphResolverV207.sol` — the stable read interface.
- `EFPCanonicalResolverV207.sol` — registry-gated canonical graph (V202 storage shape).
- `EFPResolverRegistryV207.sol` — write entry point, resolver management, routed reads.
- Tests: `test/V207/EFPResolverRegistryV207.t.sol` (functional + shared gas bench).
