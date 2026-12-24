import type { Carrier, PackageStatus, ThreadSummary } from "../shared/types";
import type { Ask, Db } from "./db";
import { getSetting, json, MAILBOX_WHERE, ours, packageNotices, rowToThread, storing, THREAD_COLUMNS } from "./db";
import type { DatedNotice } from "./packages";
import { mayShip, NOTICE_DAYS, noticesIn } from "./packages";
import { MAIL_CHANGED_KEY } from "./sync";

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
        status: r.status as PackageStatus,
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

/** How far back stored mail has been read for packages: the date and id of the last email, or `READ_ALL`. */
export const PACKAGES_READ_KEY = "packages_read_v1";
export const READ_ALL = "all";
/** Looking at an email's subject is quick, and reading its HTML isn't. */
const LOOKS_PER_RUN = 300;
const READS_PER_RUN = 15;

/** Reads the packages out of mail stored before Tern did that, newest first and some each time the schedule runs. */
export async function readOlderPackages(db: Db): Promise<number> {
  const at = await getSetting(db, PACKAGES_READ_KEY);
  if (at === READ_ALL) return 0;
  const [date, id] = json<[number, string]>(at, [Number.MAX_SAFE_INTEGER, ""]);
  const { results: heads } = await db
    .prepare(
      `SELECT id, date, subject, snippet, substr(body_text, 1, 600) AS start FROM messages
       WHERE ${ours(db)} AND (date, id) < (?, ?) AND date >= ? ORDER BY date DESC, id DESC LIMIT ?`,
    )
    .bind(date, id, since(), LOOKS_PER_RUN)
    .all<{ id: string; date: number; subject: string; snippet: string; start: string }>();
  const likely = heads.filter((m) => mayShip({ subject: m.subject, snippet: m.snippet, bodyText: m.start }));
  const reading = likely.slice(0, READS_PER_RUN);
  // Stops at the last one read when there are more than one run can read.
  const reached = likely.length > reading.length ? reading.at(-1)! : heads.at(-1);
  const { results: mail } = await db
    .prepare(
      `SELECT id, thread_id AS threadId, date, subject, snippet, from_name AS fromName, from_email AS fromEmail, body_text AS bodyText, body_html AS bodyHtml, label_ids AS labels
       FROM messages WHERE ${ours(db)} AND id IN (SELECT value FROM json_each(?))`,
    )
    .bind(JSON.stringify(reading.map((m) => m.id)))
    .all<{ id: string; threadId: string; date: number; subject: string; snippet: string; fromName: string; fromEmail: string; bodyText: string; bodyHtml: string; labels: string }>();
  const found = mail.flatMap((m) => packageNotices(db, m, noticesIn({ ...m, labelIds: json<string[]>(m.labels, []) })));
  const done = !reached || (heads.length < LOOKS_PER_RUN && reached === heads.at(-1));
  await db.batch([
    ...found,
    storing(db, PACKAGES_READ_KEY, done ? READ_ALL : JSON.stringify([reached.date, reached.id])),
    // Has open apps ask again.
    ...(found.length ? [storing(db, MAIL_CHANGED_KEY, String(Date.now()))] : []),
  ]);
  return found.length;
}
