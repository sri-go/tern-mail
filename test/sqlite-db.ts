const { DatabaseSync } = process.getBuiltinModule("node:sqlite") as typeof import("node:sqlite");
import type { Db, Stmt } from "../src/worker/db";
import migration from "../migrations/0001_init.sql?raw";
import sorterMigration from "../migrations/0002_sorter.sql?raw";
import readStatusMigration from "../migrations/0003_read_status.sql?raw";
import attachmentsMigration from "../migrations/0004_attachments.sql?raw";
import sendLaterMigration from "../migrations/0005_send_later.sql?raw";
import ownAddressesMigration from "../migrations/0006_own_addresses.sql?raw";
import composeMigration from "../migrations/0007_compose_basics.sql?raw";
import fasterListsMigration from "../migrations/0008_faster_lists.sql?raw";
import sorterLogMigration from "../migrations/0009_sorter_log.sql?raw";
import lessonsMigration from "../migrations/0010_lessons.sql?raw";
import repliesMigration from "../migrations/0011_replies.sql?raw";
import packagesMigration from "../migrations/0012_packages.sql?raw";
import accountsMigration from "../migrations/0013_accounts.sql?raw";
import cleanupMigration from "../migrations/0014_cleanup.sql?raw";
import tripsMigration from "../migrations/0015_trips.sql?raw";

export const MIGRATIONS = [
  migration,
  sorterMigration,
  readStatusMigration,
  attachmentsMigration,
  sendLaterMigration,
  ownAddressesMigration,
  composeMigration,
  fasterListsMigration,
  sorterLogMigration,
  lessonsMigration,
  repliesMigration,
  packagesMigration,
  accountsMigration,
  cleanupMigration,
  tripsMigration,
];

/** Tables that hold every account's rows. */
const SHARED = /\b(FROM|JOIN|INTO|UPDATE)\s+(threads|messages|labels|actions|drafts|lessons|replies|package_notices|trip_notices|senders)\b/i;

/** Refuses a query of Tern's own that would reach every account's mail. */
function checkAccount(sql: string) {
  if (!SHARED.test(sql) || sql.includes("account_id")) return;
  // Who asked: the first caller that isn't this file. Tests may look at anything.
  const caller = new Error().stack!.split("\n").slice(1).find((line) => !line.includes("sqlite-db.ts") && !line.includes("forAccount") && !line.includes("Object.prepare"));
  if (caller?.includes("/src/worker/")) throw new Error(`This query isn't kept to one account (see \`ours\` in db.ts): ${sql}`);
}

/** A D1-shaped wrapper over node:sqlite, with Tern's migrations applied, or only some of them. */
export function makeDb(migrations = MIGRATIONS): Db & { exec(sql: string): void } {
  const sqlite = new DatabaseSync(":memory:");
  sqlite.exec("PRAGMA foreign_keys = ON;");
  for (const sql of migrations) sqlite.exec(sql);
  const norm = (v: unknown) => (typeof v === "boolean" ? (v ? 1 : 0) : v === undefined ? null : v);
  const runSync = (sql: string, values: unknown[]) => {
    const stmt = sqlite.prepare(sql);
    // Like D1, a batch answers with rows for a SELECT or a RETURNING.
    if (stmt.columns().length) return { results: stmt.all(...(values as never[])) as Record<string, unknown>[], meta: {} };
    const r = stmt.run(...(values as never[]));
    return { results: [], meta: { last_row_id: Number(r.lastInsertRowid), changes: Number(r.changes) } };
  };
  const make = (sql: string, values: unknown[] = []): Stmt & { sql: string; values: unknown[] } => ({
    sql,
    values,
    bind: (...vals: unknown[]) => make(sql, vals.map(norm)),
    first: async <T>() => (sqlite.prepare(sql).get(...(values as never[])) as T) ?? null,
    all: async <T>() => ({ results: sqlite.prepare(sql).all(...(values as never[])) as T[] }),
    run: async () => runSync(sql, values),
  });
  return {
    account: 1,
    exec: (sql) => sqlite.exec(sql),
    prepare: (sql) => {
      checkAccount(sql);
      return make(sql);
    },
    batch: async (stmts) => {
      sqlite.exec("BEGIN");
      try {
        const out = [];
        // Runs without awaiting, so concurrent batches can't interleave inside a transaction.
        for (const s of stmts as (Stmt & { sql: string; values: unknown[] })[]) out.push(runSync(s.sql, s.values));
        sqlite.exec("COMMIT");
        return out;
      } catch (e) {
        sqlite.exec("ROLLBACK");
        throw e;
      }
    },
  };
}
