# V204 — Target-sharded inbound stores

> Chat design: **"Target-sharded inbound stores"** — "useful for scale architecture, not for gas
> minimization".

## Idea

Keep one canonical write entry point (the registry), but split *where inbound state lives*: a
follow writes the follower's outbound edge locally, then routes "add me to the target's follower
set" to a deterministic shard contract (`uint160(target) % SHARD_COUNT`). Popular accounts stop
bloating a single monolithic mapping path, shards can evolve storage strategies independently,
and a hot target could later migrate to a specialized high-capacity shard behind the same
routing surface.

## Storage / calls per follow

```solidity
// registry (local):
_edges[from][to] = Edge{active, outIndex};   // 1 packed slot
_following[from].push(to);                   // element + length

// + external CALL into shardFor(to):
shard._followers[to].push(from);             // element + length
shard._indexPlus1[to][from] = n;             // 1 slot (shard-local removal bookkeeping)
```

## What you get / don't get onchain

| Query | Onchain? |
|---|---|
| `isFollowing`, outbound enumeration | yes (registry) |
| `followerCount` / `followerAt` / `followersPage` | yes (routed to shard, or query shard directly) |
| Cheaper writes than a monolithic graph | **no** — external call + cold account access add ~5k–15k |

## Chat gas expectation vs. baseline

Same storage class as the dual-array graph (V202) **plus +5k–15k per write** for the
cross-contract hop (EIP-2929 cold account access + CALL). Run
`forge test --match-contract EFPShardedGraphV204GasBench -vv` and compare against V202's bench to
see the sharding premium in isolation.

## Notes

- Atomicity: the registry performs both writes in one transaction, so out/in state cannot
  diverge — the chat's warning about graph fragmentation only applies if shards accept writes
  from anyone (here: `onlyRegistry`).
- This concept uses a fixed 8-shard set deployed in the constructor. Lazy per-target CREATE2
  clones are the other flavor the chat mentions ("large one-time cost" per target).
- Shards keep their own `follower -> index` map so swap-and-pop never calls back into the
  registry.

## Reading directly over RPC (no indexer)

All state is point-queryable with plain `eth_call` — registry views route to shards for you, or
you can resolve the shard once and hit it directly.

```sh
# point query + timestamp (registry-local)
cast call $GRAPH "isFollowing(address,address)(bool)" $ALICE $BOB
cast call $GRAPH "followedAt(address,address)(uint256)" $ALICE $BOB

# counts — registry-routed (one extra hop inside the call)
cast call $GRAPH "followingCount(address)(uint256)" $ALICE
cast call $GRAPH "followerCount(address)(uint256)" $BOB

# cheaper inbound reads: resolve Bob's shard once, then query it directly
SHARD=$(cast call $GRAPH "shardFor(address)(address)" $BOB)
cast call $SHARD "followerCount(address)(uint256)" $BOB
cast call $SHARD "followersPage(address,uint256,uint256)(address[],uint256)" $BOB 0 100
```

## Consuming from another contract

A write function can gate on follow state with a single registry call — e.g. only followers of
the project account may mint.

```solidity
interface IEFPShardedGraphV204 {
    function isFollowing(address from, address to) external view returns (bool);
}

contract FollowerGatedMint {
    IEFPShardedGraphV204 public immutable graph;
    address public immutable projectAccount;

    constructor(IEFPShardedGraphV204 graph_, address projectAccount_) {
        graph = graph_;
        projectAccount = projectAccount_;
    }

    function mint() external {
        require(graph.isFollowing(msg.sender, projectAccount), "FollowerGatedMint: not a follower");
        // ... mint logic
    }
}
```

## Files

- `EFPShardedGraphV204.sol` — registry: write entry point, outbound state, routed reads.
- `EFPInboundShardV204.sol` — per-shard follower sets, registry-gated writes.
- Tests: `test/V204/EFPShardedGraphV204.t.sol` (functional + shared gas bench).
