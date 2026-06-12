# V205 — Non-transferable ERC-1155 follow receipts

> Chat design: **"Non-transferable edge receipt tokens"** — "good for 'follow as credential',
> not cheaper for full social graph enumeration".

## Idea

Model each target as an ERC-1155 token id (`uint256(uint160(target))`). `balanceOf(follower,
targetId) == 1` *is* the follow relationship: follow mints one unit, unfollow burns it, and the
token is soulbound (transfers and approvals revert). Every ERC-1155-aware wallet, indexer, or
contract can do membership checks — including batched ones via `balanceOfBatch` — with zero
EFP-specific integration.

## Storage written per follow

```solidity
_balances[id][follower] = 1;              // OZ ERC-1155 balance slot
_followers[to].push(from);                // holder list: element + length
_followerIndexPlus1[to][from] = n;        // removal bookkeeping
followingCount[from] += 1;
// + TransferSingle and Follow events
```

The holder list is the "+ inbound holder list" flavor from the chat — ERC-1155 alone has **no**
holder enumeration. Drop the list and writes get much cheaper, but `followersOf(b)[i]` disappears
(receipts become a pure point-query credential).

## What you get / don't get onchain

| Query | Onchain? |
|---|---|
| `isFollowing` (= `balanceOf == 1`), `balanceOfBatch` | yes, standard ABI |
| `followerCount` / `followerAt` / `followersPage` | yes (custom holder index) |
| `followingCount` | yes (counter only — no outbound enumeration) |
| Transferable/approvable tokens | **no — deliberately soulbound** |

## Chat gas expectation vs. baseline

Balance-only flavor **50k–75k**; with the inbound holder list (this implementation) **85k–120k**.
Run `forge test --match-contract EFPFollowReceiptsV205GasBench -vv`. `batchFollow` uses a single
`_mintBatch` (one `TransferBatch` event) per the standard's batching affordance.

## Notes

- Receiver hooks: ERC-1155 mints to *contracts* require `onERC1155Received` — smart-account
  followers must implement the receiver interface. That is standard friction this model accepts.
- The chat's caveat applies: tokenizing the relationship makes follows feel like assets, which is
  conceptually noisy for a social primitive.

## Files

- `EFPFollowReceiptsV205.sol` — the whole concept (extends OZ `ERC1155`).
- Tests: `test/V205/EFPFollowReceiptsV205.t.sol` (functional + shared gas bench).
