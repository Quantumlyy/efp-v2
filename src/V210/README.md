# V210 — Delegation registry (RBAC) + gasless prior approval

> Not from the ChatGPT exploration — the first variant added outside it. V210 implements the
> delegation layer the v1 protocol expressed as its **Manager/User role split** (a designated key
> writes list ops on the owner's behalf), generalized into scoped onchain roles, plus a gasless
> onboarding flow modeled on the ethcomments
> ["gasless transaction with prior approval"](https://docs.ethcomments.xyz/post-comment-flows#3-gasless-transaction-with-prior-approval)
> pattern.

## Idea

Split authorization out of the graph into a standalone registry. Accounts grant operators (apps,
hot wallets, session keys, backends) a **role bitmap** — `ROLE_FOLLOW` (1), `ROLE_UNFOLLOW` (2),
`ROLE_FLAGS` (4) — and the graph exposes a `*For(account, ...)` entry point next to every self
entry point: `followFor`, `unfollowFor`, `batchFollowFor`, `batchUnfollowFor`, `setBlockedFor`,
`setMutedFor`. Each delegated write asks the registry `hasRoles(account, msg.sender, role)`; the
account itself always passes (`operator == account` short-circuits), so the self path needs no
grant. Roles are scoped per action: a FOLLOW-only operator cannot unfollow, and block/mute sit
behind their own `ROLE_FLAGS`. Graph events carry the executing operator so indexers can
attribute delegated writes.

## The gasless flow

The user never needs ETH — they sign exactly one approval and the app does the rest:

1. **User signs offchain** — an EIP-712
   `GrantRoles(address account, address operator, uint256 roles, uint256 nonce, uint256 deadline)`
   message over the registry's domain. A signature costs nothing; no transaction, no gas, no ETH.
2. **Anyone submits, anyone pays** — the app or a relayer calls
   `grantRolesBySig(account, operator, roles, deadline, signature)` and pays the gas. The
   registry checks the deadline, recovers the signer against `account`, and ORs `roles` onto the
   operator's bitmap.
3. **The operator acts directly thereafter** — `followFor`, `batchFollowFor`, `setBlockedFor`,
   etc., paying gas itself on every write. No further signatures: the prior approval is standing
   state in the registry until revoked.

Replay and staleness are handled at the approval, not per action: **sequential nonces**
(consumed by every `*BySig` call) make each signed message single-use — resubmitting reverts,
and a failed submission rolls the nonce back so queued approvals can't be bricked — while the
**deadline** bounds how long a signed-but-unsubmitted message stays valid.

Exit paths mirror the gasless symmetry (added after adversarial review):

- `revokeRoles` — direct, immediate, costs the account gas. **Does not** invalidate
  signed-but-unsubmitted approvals: an old signature would simply re-grant on submission.
- `revokeRolesBySig` — the gasless counterpart, so an ETH-less account can cut off a misbehaving
  operator through *any* relayer (suppression isn't achievable on a permissionless chain).
- `invalidateNonce` — burns the current nonce, cancelling every outstanding signed message. The
  first-class escape hatch for an approval you signed but regret before it lands.

Two scope notes: `hasRoles` treats an **empty role bitmap as authorizing nobody** except the
account itself (consumers computing bitmaps dynamically must never default to zero ⇒ allowed),
and verification is **ECDSA-only** — smart-contract wallets (ERC-1271/Safe/4337) must use the
direct, gas-paying entry points. Apps onboarding several operators for one user should serialize
the signing: two messages signed at the same sequential nonce are mutually exclusive.

## What it costs

One external `hasRoles` staticcall per delegated write — ~3.7k gas on the cold path (2.6k cold
account access + ~1.1k execution), amortized to a **single** check per batch transaction. Run
`forge test --match-contract EFPDelegatedGraphV210GasBench -vv` against
`EFPEdgeFlagsV201GasBench` (the V210 bench routes every scenario through the `*For` surface, so
each write pays the staticcall):

| Scenario | V210 (`*For` path) | V201 | overhead |
|---|---|---|---|
| Follow, cold actor | 70,256 | 66,560 | +3,696 |
| Follow, warm actor | 53,183 | 49,487 | +3,696 |
| Unfollow | 24,579 | 21,576 | +3,003 |
| Batch follow ×10 | 524,536 | 532,493 | **−7,957** |

Storage is a deliberately slim V201-style graph — one packed flags word per edge plus raw
counters — so the delegation overhead is easy to read in the delta. Two caveats: the bench's
account-as-own-operator path short-circuits before reading `rolesOf`, so a true third-party
operator pays one more cold SLOAD (~2.1k); and the slim graph omits V201's effective-count /
timestamp layer, which is why the ten-op batch lands *under* V201. The pattern composes with any
other concept graph — each would expose the same `*For` surface and consult the same registry.

## Reading directly over RPC (no indexer)

Both contracts are plain state, readable with single `eth_call`s — including everything an
offchain signer needs to build the `GrantRoles` digest.

```sh
DELEGATION=0x...   # EFPDelegationRegistryV210 deployment
GRAPH=0x...        # EFPDelegatedGraphV210 deployment

# Which roles has ALICE granted APP? (bitmap: 1 = FOLLOW, 2 = UNFOLLOW, 4 = FLAGS)
cast call $DELEGATION "rolesOf(address,address)(uint256)" $ALICE $APP

# Would the graph accept the write? (true for ALICE herself, or any operator holding the bits)
cast call $DELEGATION "hasRoles(address,address,uint256)(bool)" $ALICE $APP 1

# Next approval nonce to sign over (sequential; consumed by grantRolesBySig)
cast call $DELEGATION "nonces(address)(uint256)" $ALICE

# EIP-712 domain separator for building the GrantRoles digest offchain
cast call $DELEGATION "DOMAIN_SEPARATOR()(bytes32)"

# The graph reads like V201: point queries and raw counts
cast call $GRAPH "isFollowing(address,address)(bool)" $ALICE $BOB
cast call $GRAPH "followerCount(address)(uint256)" $BOB
```

Enumeration stays events-plus-indexer territory, as in V201 — and here the `Follow` / `Unfollow`
/ `EdgeFlagsUpdated` events also name the operator that executed each write.

## Consuming from another contract

An app's onchain relay is just another operator: users grant roles to the *contract's* address
(gaslessly, via `grantRolesBySig`), and the contract checks `hasRoles` before doing work the
graph would revert on anyway.

```solidity
interface IEFPDelegationRegistryV210 {
    function hasRoles(address account, address operator, uint256 roles) external view returns (bool);
}

interface IEFPDelegatedGraphV210 {
    function followFor(address account, address target) external;
}

contract FollowRelay {
    uint256 private constant ROLE_FOLLOW = 1 << 0;

    IEFPDelegationRegistryV210 public immutable delegation;
    IEFPDelegatedGraphV210 public immutable graph;

    constructor(IEFPDelegationRegistryV210 delegation_, IEFPDelegatedGraphV210 graph_) {
        delegation = delegation_;
        graph = graph_;
    }

    /// @notice Follows `target` on behalf of `account`. This contract must hold ROLE_FOLLOW
    ///         from `account` — the cheap pre-check fails fast before any queued work.
    function relayFollow(address account, address target) external {
        require(delegation.hasRoles(account, address(this), ROLE_FOLLOW), "FollowRelay: not approved");
        graph.followFor(account, target);
    }
}
```

A read-side gate works exactly as in V201 — `isFollowing` / `isBlocked` / `isMuted` are one
staticcall each on the graph.

## Files

- `EFPDelegationRegistryV210.sol` — roles bitmap, EIP-712 `grantRolesBySig`/`revokeRolesBySig`,
  `invalidateNonce`, `hasRoles`.
- `EFPDelegatedGraphV210.sol` — slim V201-style graph with the delegated `*For` write surface.
- Tests: `test/V210/EFPDelegationV210.t.sol` (role scoping, gasless flow end-to-end, shared gas
  bench).
