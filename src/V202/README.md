# V202 — Canonical directed-edge registry (dual adjacency arrays)

> Chat design: **"Canonical directed-edge registry with dual adjacency arrays"** — the cleanest
> fully-onchain graph, paying the full storage price.

## Idea

Invert v1's `list -> derived graph` model into `graph edge -> maintained outgoing index +
maintained incoming index`. When Alice follows Bob the transaction atomically mutates Alice's
outbound adjacency *and* Bob's inbound adjacency, so "who follows Bob" is a storage path, not an
indexer reconstruction.

## Storage written per follow

```solidity
edges[from][to]      = Edge{active, outIndex, inIndex, updatedAt}; // 1 packed slot
_following[from].push(to);   // element + length
_followers[to].push(from);   // element + length
```

Unfollow is swap-and-pop on both arrays; the moved entries' positions are repaired through their
`Edge` records, so deletion is O(1) regardless of follower count.

## What you get / don't get onchain

| Query | Onchain? |
|---|---|
| `isFollowing`, `edgeState` | yes |
| `followerCount` / `followingCount` | yes (array lengths) |
| `followerAt` / `followingAt` / `followersPage` / `followingPage` | yes |
| Chronologically stable ordering under churn | **no** — swap-and-pop reorders (see V208) |

## Chat gas expectation vs. baseline

Simple follow **95k–130k** (~1.7x–2.3x v1), batch marginal **65k–85k/op** (~2.5x–3.4x v1),
swap-and-pop unfollow **70k–110k gross**. Run
`forge test --match-contract EFPEdgeRegistryV202GasBench -vv`.

## Notes

- Raw 20-byte addresses are stored in both arrays — this is the variant V203 improves on by
  compressing vertices to packed `uint64` ids.
- Pagination cursor semantics: `nextCursor == 0` means exhausted.
- The chat's verdict: "architecturally clean, gas-expensive"; pick it when reverse enumeration by
  contracts is a hard requirement and simplicity beats gas.

## Reading directly over RPC (no indexer)

Every query in the table above is plain contract state, so a bare `eth_call` (no indexer, no
event scan) answers it point-blank.

```sh
# Does Alice follow Bob?
cast call $GRAPH "isFollowing(address,address)(bool)" $ALICE $BOB

# Degree counts — just array lengths
cast call $GRAPH "followerCount(address)(uint256)" $BOB
cast call $GRAPH "followingCount(address)(uint256)" $ALICE

# When did the current follow stint start? (0 when not following)
cast call $GRAPH "followedAt(address,address)(uint256)" $ALICE $BOB

# Enumerate Bob's followers, 100 at a time; nextCursor == 0 means exhausted
cast call $GRAPH "followersPage(address,uint256,uint256)(address[],uint256)" $BOB 0 100
```

## Consuming from another contract

Because reverse adjacency is real storage, a contract can gate a write path (e.g. an allowlist
mint) on live follow state with two static calls and no oracle.

```solidity
interface IEFPEdgeRegistryV202 {
    function isFollowing(address from, address to) external view returns (bool);
    function followerCount(address account) external view returns (uint256);
}

contract FollowerGatedMint {
    IEFPEdgeRegistryV202 public immutable graph;
    address public immutable creator;

    constructor(IEFPEdgeRegistryV202 graph_, address creator_) {
        graph = graph_;
        creator = creator_;
    }

    /// @notice Mint is open to the creator's followers once the creator has 100+ followers.
    function mint() external {
        require(graph.followerCount(creator) >= 100, "FollowerGatedMint: too early");
        require(graph.isFollowing(msg.sender, creator), "FollowerGatedMint: not a follower");
        // ... mint logic ...
    }
}
```

## Files

- `EFPEdgeRegistryV202.sol` — the whole concept in one contract.
- Tests: `test/V202/EFPEdgeRegistryV202.t.sol` (functional + shared gas bench).
