import type { Db, Stmt } from "./db";
import { getSetting, json, ours, storing } from "./db";
import type { ParsedMessage } from "./mime";
import { MAIL_CHANGED_KEY } from "./sync";

// Mail stored before Tern learned to read something out of it, read again a little at a time.

export type StoredMail = Pick<ParsedMessage, "id" | "threadId" | "date" | "subject" | "snippet" | "fromName" | "fromEmail" | "bodyText" | "bodyHtml" | "labelIds">;

/** What the setting holds once all of it has been read. Until then it's the date and id of the last email. */
export const READ_ALL = "all";
/** Looking at an email's subject is quick, and reading its HTML isn't. */
const LOOKS_PER_RUN = 300;
const READS_PER_RUN = 15;

export interface Reading {
  /** The setting that says how far it has got. */
  key: string;
  since: number;
  /** Whether an email may be one of these, going by its subject and first words. */
  may(m: Pick<StoredMail, "subject" | "snippet" | "bodyText">): boolean;
  /** What to store about it. */
  read(m: StoredMail): Stmt[];
}

/** Newest first, and some each time the schedule runs. Returns how much there was to store. */
export async function readOlder(db: Db, { key, since, may, read }: Reading): Promise<number> {
  const at = await getSetting(db, key);
  if (at === READ_ALL) return 0;
  const [date, id] = json<[number, string]>(at, [Number.MAX_SAFE_INTEGER, ""]);
  const { results: heads } = await db
    .prepare(
      `SELECT id, date, subject, snippet, substr(body_text, 1, 600) AS start FROM messages
       WHERE ${ours(db)} AND (date, id) < (?, ?) AND date >= ? ORDER BY date DESC, id DESC LIMIT ?`,
    )
    .bind(date, id, since, LOOKS_PER_RUN)
    .all<{ id: string; date: number; subject: string; snippet: string; start: string }>();
  const likely = heads.filter((m) => may({ subject: m.subject, snippet: m.snippet, bodyText: m.start }));
  const reading = likely.slice(0, READS_PER_RUN);
  // Stops at the last one read when there are more than one run can read.
  const reached = likely.length > reading.length ? reading.at(-1)! : heads.at(-1);
  const { results: mail } = await db
    .prepare(
      `SELECT id, thread_id AS threadId, date, subject, snippet, from_name AS fromName, from_email AS fromEmail, body_text AS bodyText, body_html AS bodyHtml, label_ids AS labels
       FROM messages WHERE ${ours(db)} AND id IN (SELECT value FROM json_each(?))`,
    )
    .bind(JSON.stringify(reading.map((m) => m.id)))
    .all<Omit<StoredMail, "labelIds"> & { labels: string }>();
  const found = mail.flatMap((m) => read({ ...m, labelIds: json<string[]>(m.labels, []) }));
  const done = !reached || (heads.length < LOOKS_PER_RUN && reached === heads.at(-1));
  await db.batch([
    ...found,
    storing(db, key, done ? READ_ALL : JSON.stringify([reached.date, reached.id])),
    // Has open apps ask again.
    ...(found.length ? [storing(db, MAIL_CHANGED_KEY, String(Date.now()))] : []),
  ]);
  return found.length;
}
