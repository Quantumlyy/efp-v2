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
registry -> fromCell.addOutgoing(to)   // ext: element + length + packed index/since slot
registry -> toCell.addIncoming(from)   // int: element + length + packed index/since slot (+ visible count)
```

First touch of an account additionally deploys its cell — by far the dominant bootstrap cost
(see the `Follow_ColdActor` and `BatchFollow10` bench rows, where targets are all fresh).
A production build would use CREATE2 minimal-proxy clones to cut that; plain `new` keeps the
concept readable.

## What you get / don't get onchain

| Query | Onchain? |
|---|---|
| `isFollowing`, raw + visible follower counts, `followerAt`/`followingAt` | yes |
| `followedAt(from, to)` / cell `outgoingSince`/`incomingSince` timestamps | yes |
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
- `ensureCell` is permissionless: anyone may pay to deploy any account's cell, since graph and
  policy writes are both registry-gated, and the registry only accepts policy from the cell's
  own account.
- Position entries pack the adjacency index (low 128 bits) and the edge's since-timestamp into
  one slot per peer, so "followed since" — `followedAt(from, to)` on the registry,
  `outgoingSince`/`incomingSince` on cells — costs no extra storage per follow.
- Policy writes go through the registry only: `setIncomingBlocked(peer, blocked)` lazily deploys
  the caller's cell, applies the flag there, and mirrors real changes as
  `IncomingBlockSet(account, peer, blocked)` at the static registry address. Cells reject direct
  policy calls (even from their own account), which makes the registry stream **complete** — no
  path can change visibility without a registry log — and change-detection in the cell makes it
  **minimal** (idempotent no-ops emit nothing anywhere).

## Reading directly over RPC (no indexer)

All graph state is point-queryable with plain `eth_call` — the registry routes reads into the
per-account cells, so one static address answers everything except cell-native views like
`incomingSince`.

```sh
# point query: does ALICE follow BOB?
cast call $GRAPH "isFollowing(address,address)(bool)" $ALICE $BOB

# counts: raw vs. moderated (visible excludes peers BOB has flagged as blocked)
cast call $GRAPH "followerCount(address)(uint256)" $BOB
cast call $GRAPH "visibleFollowerCount(address)(uint256)" $BOB

# enumeration (raw incoming set; order unstable under churn, may include blocked peers)
cast call $GRAPH "followerAt(address,uint256)(address)" $BOB 0

# when the follow started (0 when not following)
cast call $GRAPH "followedAt(address,address)(uint256)" $ALICE $BOB

# querying a cell directly: resolve it first, then read the int side
CELL=$(cast call $GRAPH "cellOf(address)(address)" $BOB)
cast call $CELL "incomingSince(address)(uint256)" $ALICE
```

## Consuming from another contract

Follow state can gate writes in other contracts — e.g. a claim only open to a creator's
followers — and should use `isVisibleFollower` rather than raw `isFollowing` so the target's
moderation (incoming-block flags) is respected.

```solidity
interface IEFPCellRegistryV209 {
    function isVisibleFollower(address from, address to) external view returns (bool);
}

contract FollowerDrop {
    IEFPCellRegistryV209 public immutable graph;
    address public immutable creator;
    mapping(address claimer => bool) public claimed;

    constructor(IEFPCellRegistryV209 graph_, address creator_) {
        graph = graph_;
        creator = creator_;
    }

    function claim() external {
        require(graph.isVisibleFollower(msg.sender, creator), "FollowerDrop: not a visible follower");
        require(!claimed[msg.sender], "FollowerDrop: already claimed");
        claimed[msg.sender] = true;
        // mint / unlock here
    }
}
```

## Files

- `EFPCellRegistryV209.sol` — single write entry point, lazy cell deployment, routed views.
- `EFPAccountCellV209.sol` — per-account ext/int storage + incoming-block policy.
- Tests: `test/V209/EFPCellRegistryV209.t.sol` (functional + shared gas bench).
