import type { Db } from "./db";
import { getSetting, setSetting } from "./db";

// One Worker run at a time for work that must not overlap. The schedule, every Gmail push and
// the apps' pull-to-refresh all start a sync, often within the same second; two at once fetch the
// same threads twice and can overwrite each other's queue of threads still to fetch.

/** How long a run may hold its turn. A run that dies without giving it back blocks others this long. */
export const LEASE_MS = 90_000;
/** The run itself, then at most one more for whatever arrived while it worked. */
const MAX_ROUNDS = 2;

const leaseKey = (name: string) => `lease:${name}`;
const againKey = (name: string) => `lease_again:${name}`;

/** Takes the turn if nobody holds it (or the holder's time ran out). Returns the lease, or null. */
async function acquire(db: Db, name: string, now: number): Promise<string | null> {
  const until = String(now + LEASE_MS);
  const res = await db
    .prepare(
      "INSERT INTO settings (key, value) VALUES (?, ?) ON CONFLICT (key) DO UPDATE SET value = excluded.value WHERE CAST(settings.value AS INTEGER) <= ?",
    )
    .bind(leaseKey(name), until, now)
    .run();
  return res.meta.changes ? until : null;
}

/** Gives the turn back, unless it ran out and someone else has taken it since. */
async function release(db: Db, name: string, lease: string) {
  await db.prepare("UPDATE settings SET value = '0' WHERE key = ? AND value = ?").bind(leaseKey(name), lease).run();
}

/**
 * Runs `work` unless another Worker run is already doing it. A caller that finds it busy leaves
 * word instead, and the run that holds the turn goes round once more when it finishes, so whatever
 * brought the second caller here (new mail, say) is still picked up within seconds.
 * `work` gets the round number, 0 then 1. Returns whether this caller ran it at all.
 */
export async function exclusively(db: Db, name: string, work: (round: number) => Promise<void>, clock: () => number = Date.now): Promise<boolean> {
  let ran = false;
  for (let round = 0; round < MAX_ROUNDS; round++) {
    let lease = await acquire(db, name, clock());
    if (!lease) {
      await setSetting(db, againKey(name), "1");
      // Look once more: the holder may have finished just before the word was left.
      lease = await acquire(db, name, clock());
      if (!lease) return ran;
    }
    try {
      // Anything that asked before this point is covered by the round about to start.
      await db.prepare("UPDATE settings SET value = '' WHERE key = ? AND value != ''").bind(againKey(name)).run();
      await work(round);
      ran = true;
    } finally {
      await release(db, name, lease);
    }
    if (!(await getSetting(db, againKey(name)))) break;
  }
  return ran;
}
