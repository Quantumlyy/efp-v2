import { onchainTable } from "ponder";

// One row per directed edge that has ever carried FLAG_FOLLOW.
// `id` is "<follower>-<target>"; `followedAt` is the *current* stint start
// (restamped on refollow), matching the contract's followedAt() semantics.
export const follows = onchainTable("follows", (t) => ({
  id: t.text().primaryKey(),
  follower: t.hex().notNull(),
  target: t.hex().notNull(),
  active: t.boolean().notNull(),
  followedAt: t.bigint().notNull(),
  unfollowedAt: t.bigint(), // null while the stint is active
}));

// Latest flags word per directed edge (from EdgeFlagsUpdated).
export const edgeFlags = onchainTable("edgeFlags", (t) => ({
  id: t.text().primaryKey(), // "<from>-<to>"
  flags: t.bigint().notNull(),
  updatedAt: t.bigint().notNull(),
}));
