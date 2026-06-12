import { ponder } from "ponder:registry";
import { edgeFlags, follows } from "ponder:schema";

// event Follow(address indexed follower, address indexed target);
ponder.on("EFPEdgeFlagsV201:Follow", async ({ event, context }) => {
  const { follower, target } = event.args;
  await context.db
    .insert(follows)
    .values({
      id: `${follower}-${target}`,
      follower,
      target,
      active: true,
      followedAt: event.block.timestamp,
      unfollowedAt: null,
    })
    // Refollow: restamp the stint, like the contract's edge word does.
    .onConflictDoUpdate({
      active: true,
      followedAt: event.block.timestamp,
      unfollowedAt: null,
    });
});

// event Unfollow(address indexed follower, address indexed target);
ponder.on("EFPEdgeFlagsV201:Unfollow", async ({ event, context }) => {
  // Row always exists: the contract requires FLAG_FOLLOW before Unfollow.
  await context.db
    .update(follows, { id: `${event.args.follower}-${event.args.target}` })
    .set({ active: false, unfollowedAt: event.block.timestamp });
});

// event EdgeFlagsUpdated(address indexed from, address indexed to, uint256 flags);
ponder.on("EFPEdgeFlagsV201:EdgeFlagsUpdated", async ({ event, context }) => {
  const { from, to, flags } = event.args;
  await context.db
    .insert(edgeFlags)
    .values({ id: `${from}-${to}`, flags, updatedAt: event.block.timestamp })
    .onConflictDoUpdate({ flags, updatedAt: event.block.timestamp });
});
