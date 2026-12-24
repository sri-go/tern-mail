import type { Carrier, ThreadSummary } from "../shared/types";
import type { Ask, Db } from "./db";
import { MAILBOX_WHERE, ours, packageNotices, rowToThread, THREAD_COLUMNS } from "./db";
import { readOlder } from "./older-mail";
import type { DatedNotice } from "./packages";
import { mayShip, NOTICE_DAYS, noticesIn } from "./packages";

// Where the notices in packages.ts are kept.

const since = () => Date.now() - NOTICE_DAYS * 86_400_000;

/** Every notice that can still matter, oldest first. */
export const noticesSince = (db: Db): Ask<DatedNotice[]> => ({
  stmt: db.prepare(`SELECT * FROM package_notices WHERE ${ours(db)} AND date >= ? ORDER BY date, message_id, seq`).bind(since()),
  read: (rows) =>
    rows.map((r) => {
      const text = (key: string) => (r[key] == null ? null : String(r[key]));
      return {
        threadId: String(r.thread_id),
        date: Number(r.date),
        status: r.status as DatedNotice["status"],
        store: String(r.store),
        carrier: text("carrier") as Carrier | null,
        tracking: text("tracking"),
        order: text("order_number"),
        due: text("due"),
        hours: text("hours"),
        place: text("place"),
      };
    }),
});

/** The emails those came from, unless they've been put in the trash. */
export const packageThreads = (db: Db): Ask<Map<string, ThreadSummary>> => ({
  stmt: db
    .prepare(`SELECT ${THREAD_COLUMNS} FROM threads WHERE id IN (SELECT thread_id FROM package_notices WHERE ${ours(db)} AND date >= ?) AND ${ours(db)} AND ${MAILBOX_WHERE.all}`)
    .bind(since()),
  read: (rows) => new Map(rows.map((r) => [String(r.id), rowToThread(r)])),
});

export const PACKAGES_READ_KEY = "packages_read_v2";

/** Reads the packages out of mail stored before Tern did that. */
export const readOlderPackages = (db: Db): Promise<number> =>
  readOlder(db, { key: PACKAGES_READ_KEY, since: since(), may: mayShip, read: (m) => packageNotices(db, m, noticesIn(m)) });
