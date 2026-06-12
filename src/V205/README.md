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
- Follow timestamps are **events-only** in this variant: the balance lives in OZ's internal
  `_balances` slot, so unlike V201–V204/V206–V209 there is no free slot to pack a `followedAt`
  into. A dedicated timestamp mapping would cost ~22k gas per follow.

## Reading directly over RPC (no indexer)

All state is point-queryable with plain `eth_call` — and the follow relation itself is just
standard ERC-1155 `balanceOf`, so generic 1155 tooling works without the custom ABI.

```sh
ID_BOB=$(cast call $GRAPH "targetId(address)(uint256)" $BOB)   # = uint256(uint160($BOB))

cast call $GRAPH "balanceOf(address,uint256)(uint256)" $ALICE $ID_BOB    # 1 = following (standard ABI)
cast call $GRAPH "balanceOfBatch(address[],uint256[])(uint256[])" "[$ALICE,$ALICE]" "[$ID_BOB,$ID_CAROL]"
cast call $GRAPH "isFollowing(address,address)(bool)" $ALICE $BOB        # sugar for the balanceOf check
cast call $GRAPH "followerCount(address)(uint256)" $BOB
cast call $GRAPH "followersPage(address,uint256,uint256)(address[],uint256)" $BOB 0 100
```

## Consuming from another contract

Because follow state is a standard ERC-1155 balance, a consumer can gate a write (e.g. a
followers-only mint) with nothing but `IERC1155.balanceOf` — zero EFP-specific code.

```solidity
pragma solidity ^0.8.23;

interface IERC1155 {
    function balanceOf(address account, uint256 id) external view returns (uint256);
}

contract FollowerMint {
    IERC1155 public immutable receipts; // EFPFollowReceiptsV205, used as a plain ERC-1155
    address public immutable creator;

    constructor(IERC1155 receipts_, address creator_) {
        receipts = receipts_;
        creator = creator_;
    }

    function mint() external {
        // Token id for a target is uint256(uint160(target)); holding 1 unit == following.
        require(receipts.balanceOf(msg.sender, uint256(uint160(creator))) == 1, "FollowerMint: followers only");
        // ... mint logic ...
    }
}
```

## Files

- `EFPFollowReceiptsV205.sol` — the whole concept (extends OZ `ERC1155`).
- Tests: `test/V205/EFPFollowReceiptsV205.t.sol` (functional + shared gas bench).
