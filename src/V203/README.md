# V203 — Compressed vertex-ID graph

> Chat design: **"Canonical graph with compressed vertex IDs"** — the recommended "Ambition B"
> architecture ("smart contracts can enumerate followers onchain"), and "probably the best
> full-enumerability design on gas".

## Idea

Identical graph semantics to V202 (canonical edge + dual adjacency + swap-and-pop), but addresses
are interned to sequential `uint64` vertex ids first. Adjacency arrays then store packed ids —
Solidity packs four `uint64`s per storage slot — so pushes 2–4 of every group of four land in an
already-nonzero slot instead of opening a fresh one per 20-byte address.

## Storage written per follow

```solidity
idOf[account] / addressOf[id]            // one-time, first touch only (+ VertexRegistered event)
_edges[fromId][toId] = Edge{...}         // 1 packed slot
_followingIds[fromId].push(toId)         // packed: new slot only every 4th push
_followerIds[toId].push(fromId)          // packed: new slot only every 4th push
```

## What you get / don't get onchain

| Query | Onchain? |
|---|---|
| `isFollowing` | yes |
| counts, `followerAt` / `followingAt`, pages (translated to addresses) | yes |
| Stable ids for indexers (`idOf` / `addressOf`, never reclaimed) | yes |
| Free first interaction | **no** — first touch pays id assignment (~2 extra cold slots) |

## Chat gas expectation vs. baseline

First-touch surcharge **+20k–45k** one-time; follow with both ids assigned **70k–105k**
(~1.3x–1.9x v1); batch marginal **45k–65k/op**. Run
`forge test --match-contract EFPCompressedGraphV203GasBench -vv` — compare `Follow_ColdActor`
(includes id assignment) against `Follow_WarmActor` (pure packed-array marginal).

## Notes

- The id indirection is also an identity abstraction: ENS names / NFTs / DIDs can be interned as
  vertices later without touching adjacency logic (v1 docs already anticipate non-address
  records).
- Same ordering caveat as V202: swap-and-pop makes enumeration order unstable under churn.
- 2^64 ids will not exhaust; ids are never reused so `addressOf` history stays valid.

## Reading directly over RPC (no indexer)

All state is point-queryable with plain `eth_call` — the id indirection is fully translated back
to addresses by the views, and `idOf` / `addressOf` are public for anyone who wants the raw ids.

```sh
# point query (address-based; returns false if either side was never interned)
cast call $GRAPH "isFollowing(address,address)(bool)" $ALICE $BOB

# stint start of the current Alice -> Bob follow (0 when not following)
cast call $GRAPH "followedAt(address,address)(uint256)" $ALICE $BOB

# counts
cast call $GRAPH "followerCount(address)(uint256)" $BOB
cast call $GRAPH "followingCount(address)(uint256)" $ALICE

# enumerate Bob's followers, 50 at a time (nextCursor == 0 means done)
cast call $GRAPH "followersPage(address,uint256,uint256)(address[],uint256)" $BOB 0 50

# raw id translation, if you want to work in vertex-id space directly
cast call $GRAPH "idOf(address)(uint64)" $ALICE      # 0 means "never seen"
cast call $GRAPH "addressOf(uint64)(address)" 1
```

## Consuming from another contract

Any write function can gate on follow state with a single external view call — e.g. only let
followers of a creator mint.

```solidity
interface IEFPCompressedGraphV203 {
    function isFollowing(address from, address to) external view returns (bool);
}

contract FollowerGatedMint {
    IEFPCompressedGraphV203 public immutable graph;
    address public immutable creator;

    constructor(IEFPCompressedGraphV203 graph_, address creator_) {
        graph = graph_;
        creator = creator_;
    }

    function mint() external {
        require(graph.isFollowing(msg.sender, creator), "FollowerGatedMint: not a follower");
        // ... mint logic ...
    }
}
```

## Files

- `EFPCompressedGraphV203.sol` — the whole concept in one contract.
- Tests: `test/V203/EFPCompressedGraphV203.t.sol` (functional + shared gas bench).
