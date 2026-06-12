# V206 — Generic namespaced graph kernel

> Chat design: **"Generic graph kernel / namespaced edges"** — "genericity is cheap if packed;
> arbitrary global tag indexes are not". The chat's pick "if the ambition is 'EFP becomes the
> canonical onchain relationship graph', not just easier-to-query follows".

## Idea

Stop hardcoding "follow protocol" storage. The primitive becomes
`edge = (namespace, fromVertex, toVertex, data)` over `bytes32` vertices, and EFP follow is just
one namespace. v1's special-cased string tags (`block`, `mute`, `top8`) become first-class
namespaces with normal semantics; any app can add its own relationship layer without new
infrastructure.

## The cost lever: promoted vs. unpromoted namespaces

| | Promoted (`FOLLOW`, `BLOCK`, `MUTE`, `TOP8`) | Unpromoted (any other `bytes32`) |
|---|---|---|
| `hasEdge` / `edgeData` point query | yes | yes |
| in/out degrees + enumeration | yes (dual adjacency indexes) | **no** (events only) |
| Write cost | full graph-registry class | one payload slot + event |

This is the chat's storage-blowup defense: arbitrary user-defined relationships never get global
indexes unless explicitly promoted (fixed at compile time here; governable in production).

## Semantics

- `setEdge` is an **upsert** — payload updates on an existing edge touch only the data slot.
  The `follow` sugar layers the strict duplicate check on top, matching the other variants.
- Writers are always authorized as their own address-vertex; non-address vertices (ENS nodes,
  NFTs, DIDs) would need a controller registry — the `bytes32` surface leaves room for that.
- No cap on TOP8 here: bounded-set policy belongs to a policy layer above the kernel.
- `followedAt` is **self-asserted**: the generic `setEdge` upsert can write any nonzero payload
  over the caller's own FOLLOW edges (forging or rewriting their timestamps). Inbound data about
  *other* accounts cannot be touched. Use V201/V202 where consumers need protocol-stamped times.
- The address sugar assumes address vertices. `setEdge` happily stores a non-address `bytes32`
  in a promoted namespace, after which `followingAt` reverts on that entry — self-grief only
  (inbound from-vertices are always real addresses), but generic writers should know.

## Chat gas expectation vs. baseline

Packed-namespace point writes: base graph **+1%–5%**. Promoted namespaces with full reverse
indexes: same class as the dual-array graph (V202) plus the namespace mapping dimension; the
chat warns separate indexed namespaces cost **+40k–80k per additional indexed relationship**.
Run `forge test --match-contract EFPGraphKernelV206GasBench -vv`.

## Reading directly over RPC (no indexer)

Every edge is a point-queryable storage slot, so all of the state below is readable with a plain
`eth_call` — no indexer required (only unpromoted-namespace *enumeration* needs events).

```sh
NS=$(cast keccak "FOLLOW")  # namespaces are keccak256 labels (NS_FOLLOW etc.)
# vertices are bytes32; for addresses that's just the left-padded address —
# the kernel exposes the encoding as a pure helper:
ALICE_V=$(cast call $GRAPH "addressVertex(address)(bytes32)" $ALICE)
BOB_V=$(cast call $GRAPH "addressVertex(address)(bytes32)" $BOB)

# generic kernel query — works for ANY namespace, promoted or not
cast call $GRAPH "hasEdge(bytes32,bytes32,bytes32)(bool)" $NS $ALICE_V $BOB_V

# address sugar over NS_FOLLOW
cast call $GRAPH "isFollowing(address,address)(bool)" $ALICE $BOB
cast call $GRAPH "followerCount(address)(uint256)" $BOB
cast call $GRAPH "followingAt(address,uint256)(address)" $ALICE 0   # promoted-only enumeration
cast call $GRAPH "followedAt(address,address)(uint256)" $ALICE $BOB # IS the FOLLOW edge payload
```

`followedAt` is not a separate index: the FOLLOW payload *is* the follow timestamp, so the
timestamp view is a free read of `edgeData`.

## Consuming from another contract

A contract can gate a write (mint, claim, vote) on graph state — including edges in its **own
unpromoted namespace**, which is exactly why the kernel is useful to third parties: app-specific
relationships need no new infrastructure, just a `setEdge` and a `hasEdge`.

```solidity
interface IEFPGraphKernelV206 {
    function hasEdge(bytes32 namespace, bytes32 from, bytes32 to) external view returns (bool);
}

/// @notice Mints only for accounts the guild has endorsed in the app's own
///         (unpromoted) namespace — cheap point writes, no kernel changes.
contract GuildBadge {
    bytes32 private constant NS_GUILD = keccak256("GUILD_MEMBER");
    IEFPGraphKernelV206 public immutable graph;
    address public immutable guild;

    constructor(IEFPGraphKernelV206 graph_, address guild_) {
        graph = graph_;
        guild = guild_;
    }

    function mintBadge() external {
        bytes32 from = bytes32(uint256(uint160(guild))); // address-vertex encoding
        bytes32 to = bytes32(uint256(uint160(msg.sender)));
        require(graph.hasEdge(NS_GUILD, from, to), "GuildBadge: not endorsed by guild");
        // ... mint logic
    }
}
```

## Files

- `EFPGraphKernelV206.sol` — the whole concept in one contract.
- Tests: `test/V206/EFPGraphKernelV206.t.sol` (functional + shared gas bench).
