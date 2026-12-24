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

/** A D1-shaped wrapper over node:sqlite, with Tern's migration applied. */
export function makeDb(): Db {
  const sqlite = new DatabaseSync(":memory:");
  sqlite.exec("PRAGMA foreign_keys = ON;");
  sqlite.exec(migration);
  sqlite.exec(sorterMigration);
  sqlite.exec(readStatusMigration);
  sqlite.exec(attachmentsMigration);
  sqlite.exec(sendLaterMigration);
  sqlite.exec(ownAddressesMigration);
  sqlite.exec(composeMigration);
  sqlite.exec(fasterListsMigration);
  sqlite.exec(sorterLogMigration);
  sqlite.exec(lessonsMigration);
  sqlite.exec(repliesMigration);
  sqlite.exec(packagesMigration);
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
    prepare: (sql) => make(sql),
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
