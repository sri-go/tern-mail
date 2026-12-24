import type { ActionRecord, Attachment, BaseMailbox, Draft, DraftAttachment, Label, Mailbox, Message, Section, Split, ThreadSummary } from "../shared/types";
import { parseAddressList, type ParsedMessage } from "./mime";
import { type Notice, noticesIn } from "./packages";
import { type TripNotice, tripNoticeIn } from "./trip-reader";
import { queryWhere } from "./query";
import { cleanMarks } from "./richtext";
import { CATEGORY_LABEL } from "./categories";
import { getSplits, splitWhere } from "./splits";
import { storeUnsubscribe } from "./unsubscribe";

// The minimal slice of D1 that Tern uses, so tests can run against node:sqlite.
export interface Db {
  /** Whose mail this is: every query about mail is for this account alone. */
  readonly account: number;
  prepare(sql: string): Stmt;
  /** Runs them all in one trip, as one transaction. */
  batch(stmts: Stmt[]): Promise<StmtResult[]>;
}
export interface StmtResult {
  results: Record<string, unknown>[];
  meta: { last_row_id?: number; changes?: number };
}
export interface Stmt {
  bind(...values: unknown[]): Stmt;
  first<T = Record<string, unknown>>(): Promise<T | null>;
  all<T = Record<string, unknown>>(): Promise<{ results: T[] }>;
  run(): Promise<{ meta: { last_row_id?: number; changes?: number } }>;
}

type Row = Record<string, unknown>;

/** The account that signs in to Tern. It came first, and it's the one meant when an app or a setting names none. */
export const FIRST_ACCOUNT = 1;

/** The same database, for one account's mail. */
export const forAccount = (db: Omit<Db, "account">, account: number): Db => ({
  account,
  prepare: (sql) => db.prepare(sql),
  batch: (stmts) => db.batch(stmts),
});

/**
 * The condition that keeps a query to this account's rows. Every query on threads, messages, labels,
 * actions, drafts, lessons, replies and senders needs it, and the tests' database refuses one without it.
 */
export function ours(db: Db, table?: string): string {
  if (!Number.isSafeInteger(db.account)) throw new Error("Not an account");
  return `${table ? `${table}.` : ""}account_id = ${db.account}`;
}

/**
 * A question for the database and how to read its answer. The database can be a continent away, so
 * what a request waits for is the number of trips: `ask` takes several questions on one.
 */
export interface Ask<T> {
  stmt: Stmt;
  read(rows: Row[]): T;
}

export async function ask<A extends Ask<unknown>[]>(db: Db, ...asks: A): Promise<{ [K in keyof A]: A[K] extends Ask<infer T> ? T : never }> {
  const answers = asks.length === 1 ? [await asks[0]!.stmt.all()] : await db.batch(asks.map((a) => a.stmt));
  return asks.map((a, i) => a.read(answers[i]!.results as Row[])) as never;
}

/** The one answer to one question. */
export const askOne = async <T>(db: Db, a: Ask<T>): Promise<T> => (await ask(db, a))[0];

export const json = <T>(v: unknown, fallback: T): T => {
  try {
    return typeof v === "string" ? (JSON.parse(v) as T) : fallback;
  } catch {
    return fallback;
  }
};

export const SNOOZE_LABEL_NAME = "Tern/Snoozed";

/**
 * What `rowToThread` reads. A thread with one participant and mail you sent has only your own emails,
 * so its sender says nothing: who the last of them went to does.
 */
export const THREAD_COLUMNS = `*, CASE WHEN label_ids LIKE '%"SENT"%' AND json_array_length(participants) = 1
  THEN (SELECT to_addrs FROM messages WHERE thread_id = threads.id AND account_id = threads.account_id ORDER BY date DESC LIMIT 1) END AS sent_to`;

export function rowToThread(r: Row): ThreadSummary {
  return {
    id: String(r.id),
    subject: String(r.subject ?? ""),
    snippet: String(r.snippet ?? ""),
    fromName: String(r.from_name ?? ""),
    fromEmail: String(r.from_email ?? ""),
    participants: json<string[]>(r.participants, []),
    lastMessageAt: Number(r.last_message_at ?? 0),
    messageCount: Number(r.message_count ?? 0),
    labels: json<string[]>(r.label_ids, []),
    unread: Boolean(r.unread),
    starred: Boolean(r.starred),
    inInbox: Boolean(r.in_inbox),
    snoozedUntil: r.snoozed_until == null ? null : Number(r.snoozed_until),
    sentTo: parseAddressList(String(r.sent_to ?? "")).map((a) => a.name || a.email),
  };
}

export function rowToMessage(r: Row): Message {
  return {
    id: String(r.id),
    threadId: String(r.thread_id),
    attachments: r.attachments == null ? null : json<Attachment[]>(r.attachments, []),
    fromName: String(r.from_name ?? ""),
    fromEmail: String(r.from_email ?? ""),
    to: String(r.to_addrs ?? ""),
    cc: String(r.cc_addrs ?? ""),
    bcc: String(r.bcc_addrs ?? ""),
    replyTo: String(r.reply_to ?? ""),
    subject: String(r.subject ?? ""),
    date: Number(r.date ?? 0),
    snippet: String(r.snippet ?? ""),
    bodyText: String(r.body_text ?? ""),
    bodyHtml: String(r.body_html ?? ""),
    messageIdHeader: String(r.message_id_header ?? ""),
    referencesHeader: String(r.references_header ?? ""),
    readStatus: r.open_count == null ? null : { opens: Number(r.open_count), firstOpenedAt: (r.first_opened_at as number | null) ?? null, lastOpenedAt: (r.last_opened_at as number | null) ?? null },
  };
}

export function rowToAction(r: Row): ActionRecord {
  return {
    id: Number(r.id),
    createdAt: Number(r.created_at),
    actor: r.actor as ActionRecord["actor"],
    kind: r.kind as ActionRecord["kind"],
    threadId: r.thread_id == null ? null : String(r.thread_id),
    threadSubject: r.thread_subject == null ? null : String(r.thread_subject),
    params: json<Record<string, unknown>>(r.params, {}),
    reason: String(r.reason ?? ""),
    canUndo: r.undo != null && r.undone_at == null,
    undoneAt: r.undone_at == null ? null : Number(r.undone_at),
  };
}

export function rowToDraft(r: Row, attachments: DraftAttachment[] = []): Draft {
  const body = String(r.body ?? "");
  return {
    id: Number(r.id),
    createdAt: Number(r.created_at),
    updatedAt: Number(r.updated_at),
    createdBy: r.created_by as Draft["createdBy"],
    threadId: r.thread_id == null ? null : String(r.thread_id),
    threadSubject: r.thread_subject == null ? null : String(r.thread_subject),
    inReplyToMessageId: r.in_reply_to_message_id == null ? null : String(r.in_reply_to_message_id),
    to: String(r.to_addrs ?? ""),
    cc: String(r.cc_addrs ?? ""),
    bcc: String(r.bcc_addrs ?? ""),
    subject: String(r.subject ?? ""),
    body,
    marks: cleanMarks(body, json<unknown>(r.marks, [])),
    signature: Boolean(r.signature ?? 1),
    reason: String(r.reason ?? ""),
    status: r.status as Draft["status"],
    forwardOfMessageId: r.forward_message_id == null ? null : String(r.forward_message_id),
    attachments,
    sendAt: r.send_at == null ? null : Number(r.send_at),
    sendError: r.send_error == null ? null : String(r.send_error),
  };
}

// ---------- threads ----------

export const MAILBOX_WHERE: Record<BaseMailbox, string> = {
  inbox: "in_inbox = 1",
  starred: "starred = 1",
  snoozed: "snoozed_until IS NOT NULL",
  sent: "label_ids LIKE '%\"SENT\"%'",
  all: "label_ids NOT LIKE '%\"TRASH\"%' AND label_ids NOT LIKE '%\"SPAM\"%'",
};

export interface ListOptions {
  mailbox?: Mailbox;
  query?: string;
  unreadOnly?: boolean;
  limit?: number;
  before?: number;
  /** Only threads with mail since then. */
  since?: number;
}

export async function listThreads(db: Db, opts: ListOptions): Promise<ThreadSummary[]> {
  return askOne(db, threadsIn(db, opts, opts.mailbox?.startsWith("split:") ? await getSplits(db) : []));
}

/** One mailbox's list. `splits` are the person's, which a split's own list depends on. */
export function threadsIn(db: Db, opts: ListOptions, splits: Split[]): Ask<ThreadSummary[]> {
  const box = opts.mailbox ?? "inbox";
  const where: string[] = [ours(db)];
  const binds: unknown[] = [];
  if (box.startsWith("label:")) {
    // Like a split, a label's list is mail to clear: what you mark done leaves it and keeps its label.
    where.push(`label_ids LIKE ? AND ${MAILBOX_WHERE.inbox}`);
    binds.push(`%${JSON.stringify(box.slice(6))}%`);
  } else if (box.startsWith("split:")) {
    // A split that no longer exists (an app that hasn't caught up) shows nothing rather than the wrong mail.
    const split = splitWhere(splits, box.slice(6)) ?? { sql: "0", binds: [] };
    where.push(split.sql);
    binds.push(...split.binds);
  } else {
    where.push(MAILBOX_WHERE[box as BaseMailbox] ?? MAILBOX_WHERE.inbox);
  }
  if (opts.unreadOnly) where.push("unread = 1");
  if (opts.before) {
    where.push("last_message_at < ?");
    binds.push(opts.before);
  }
  if (opts.since) {
    where.push("last_message_at >= ?");
    binds.push(opts.since);
  }
  if (opts.query?.trim()) {
    const found = queryWhere(db, opts.query);
    where.push(found.sql);
    binds.push(...found.binds);
  }
  const order = opts.mailbox === "snoozed" ? "snoozed_until ASC" : "last_message_at DESC";
  const limit = Math.min(Math.max(opts.limit ?? 50, 1), 1000);
  const sql = `SELECT ${THREAD_COLUMNS} FROM threads WHERE ${where.join(" AND ")} ORDER BY ${order} LIMIT ${limit}`;
  return { stmt: db.prepare(sql).bind(...binds), read: (rows) => rows.map(rowToThread) };
}

export const threadRow = (db: Db, id: string): Ask<ThreadSummary | null> => ({
  stmt: db.prepare(`SELECT ${THREAD_COLUMNS} FROM threads WHERE id = ? AND ${ours(db)}`).bind(id),
  read: ([r]) => (r ? rowToThread(r) : null),
});

export const getThreadRow = (db: Db, id: string): Promise<ThreadSummary | null> => askOne(db, threadRow(db, id));

/** The stored threads among these ids, in no particular order. D1 binds at most 100 values a query. */
export async function getThreadRows(db: Db, ids: string[]): Promise<ThreadSummary[]> {
  const found: ThreadSummary[] = [];
  for (let i = 0; i < ids.length; i += 100) {
    const chunk = ids.slice(i, i + 100);
    const { results } = await db.prepare(`SELECT ${THREAD_COLUMNS} FROM threads WHERE id IN (${chunk.map(() => "?").join(",")}) AND ${ours(db)}`).bind(...chunk).all();
    found.push(...results.map(rowToThread));
  }
  return found;
}

/** A thread's emails in full. Their HTML can run to hundreds of KB, so ask for `messageHeads` when that's enough. */
export const messagesIn = (db: Db, threadId: string): Ask<Message[]> => ({
  stmt: db
    .prepare(
      `SELECT m.*, o.open_count, o.first_opened_at, o.last_opened_at FROM messages m LEFT JOIN opens o ON o.message_id = m.id
       WHERE m.thread_id = ? AND ${ours(db, "m")} ORDER BY m.date ASC`,
    )
    .bind(threadId),
  read: (rows) => rows.map(rowToMessage),
});

export const getMessages = (db: Db, threadId: string): Promise<Message[]> => askOne(db, messagesIn(db, threadId));

export type MessageHead = Pick<Message, "id" | "fromName" | "fromEmail" | "to" | "cc" | "replyTo" | "subject" | "date">;

/** Who wrote each email in a thread and to whom, without what they wrote. */
export const messageHeads = (db: Db, threadId: string): Ask<MessageHead[]> => ({
  stmt: db.prepare(`SELECT id, from_name, from_email, to_addrs, cc_addrs, reply_to, subject, date FROM messages WHERE thread_id = ? AND ${ours(db)} ORDER BY date ASC`).bind(threadId),
  read: (rows) => rows.map(rowToMessage),
});

/** What tells one state of a thread's emails from another: Gmail never edits an email in place. */
export interface MessageMark {
  id: string;
  /** Stored before Tern kept attachments, so they're still to be looked up. */
  incomplete: boolean;
  opens: [count: number, last: number] | null;
}

export const messageMarks = (db: Db, threadId: string): Ask<MessageMark[]> => ({
  stmt: db
    .prepare(
      `SELECT m.id, m.attachments IS NULL AS incomplete, o.open_count, o.last_opened_at
       FROM messages m LEFT JOIN opens o ON o.message_id = m.id WHERE m.thread_id = ? AND ${ours(db, "m")} ORDER BY m.date ASC`,
    )
    .bind(threadId),
  read: (rows) =>
    rows.map((r) => ({
      id: String(r.id),
      incomplete: Boolean(r.incomplete),
      opens: r.open_count == null ? null : [Number(r.open_count), Number(r.last_opened_at ?? 0)],
    })),
});

export function flagsFromLabels(labels: string[]) {
  return {
    unread: labels.includes("UNREAD") ? 1 : 0,
    starred: labels.includes("STARRED") ? 1 : 0,
    in_inbox: labels.includes("INBOX") ? 1 : 0,
  };
}

/** Writes a whole thread (all its messages) as Gmail reports it, replacing what was stored. */
export async function upsertThread(db: Db, threadId: string, messages: ParsedMessage[], snoozedUntil: number | null) {
  if (!messages.length) {
    await db.prepare(`DELETE FROM threads WHERE id = ? AND ${ours(db)}`).bind(threadId).run();
    return;
  }
  const sorted = [...messages].sort((a, b) => a.date - b.date);
  const last = sorted[sorted.length - 1]!;
  const first = sorted[0]!;
  const labels = [...new Set(sorted.flatMap((m) => m.labelIds))];
  // Gmail marks a thread unread if any message is unread.
  const flags = flagsFromLabels(labels);
  const lastIncoming = [...sorted].reverse().find((m) => !m.labelIds.includes("SENT")) ?? last;
  const participants = [...new Set(sorted.map((m) => m.fromName || m.fromEmail).filter(Boolean))];
  const stmts: Stmt[] = [
    // A message that wasn't here before, from either side, has the sorter look at the thread again.
    db
      .prepare(
        `UPDATE threads SET sorted_at = NULL WHERE id = ? AND ${ours(db)} AND sorted_at IS NOT NULL
         AND EXISTS (SELECT 1 FROM json_each(?) WHERE value NOT IN (SELECT id FROM messages WHERE thread_id = ?))`,
      )
      .bind(threadId, JSON.stringify(sorted.filter((m) => !m.labelIds.includes("DRAFT")).map((m) => m.id)), threadId),
    db
      .prepare(
        `INSERT INTO threads (id, subject, snippet, from_name, from_email, participants, last_message_at, message_count, label_ids, unread, starred, in_inbox, snoozed_until, account_id)
         VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ${db.account})
         ON CONFLICT (id) DO UPDATE SET subject = excluded.subject, snippet = excluded.snippet, from_name = excluded.from_name,
           from_email = excluded.from_email, participants = excluded.participants, last_message_at = excluded.last_message_at,
           message_count = excluded.message_count, label_ids = excluded.label_ids, unread = excluded.unread,
           starred = excluded.starred, in_inbox = excluded.in_inbox, snoozed_until = excluded.snoozed_until
           WHERE threads.account_id = excluded.account_id`,
      )
      .bind(
        threadId,
        first.subject,
        last.snippet,
        lastIncoming.fromName,
        lastIncoming.fromEmail,
        JSON.stringify(participants),
        last.date,
        sorted.length,
        JSON.stringify(labels),
        flags.unread,
        flags.starred,
        flags.in_inbox,
        snoozedUntil,
      ),
    db.prepare(`DELETE FROM messages WHERE thread_id = ? AND ${ours(db)}`).bind(threadId),
    ...sorted.map((m) =>
      db
        .prepare(
          `INSERT INTO messages (id, thread_id, from_name, from_email, to_addrs, cc_addrs, reply_to, subject, date, snippet, body_text, body_html, message_id_header, references_header, label_ids, attachments, bcc_addrs, unsubscribe, account_id)
           VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ${db.account})`,
        )
        .bind(
          m.id,
          threadId,
          m.fromName,
          m.fromEmail,
          m.to,
          m.cc,
          m.replyTo,
          m.subject,
          m.date,
          m.snippet,
          m.bodyText,
          m.bodyHtml,
          m.messageIdHeader,
          m.referencesHeader,
          JSON.stringify(m.labelIds),
          JSON.stringify(m.attachments),
          m.bcc,
          m.unsubscribe === undefined ? null : storeUnsubscribe(m.unsubscribe),
        ),
    ),
    // Deleting the messages above took their old notices along.
    ...sorted.flatMap((m) => [...packageNotices(db, m, noticesIn(m)), ...tripNotices(db, m, tripNoticeIn(m))]),
  ];
  await db.batch(stmts);
}

/** Stores what an email said about packages (see packages.ts). */
export const packageNotices = (db: Db, m: Pick<ParsedMessage, "id" | "threadId" | "date">, notices: Notice[]): Stmt[] =>
  notices.map((n, seq) =>
    db
      .prepare(
        `INSERT OR REPLACE INTO package_notices (message_id, seq, thread_id, date, status, store, carrier, tracking, order_number, due, hours, place, account_id)
         VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ${db.account})`,
      )
      .bind(m.id, seq, m.threadId, m.date, n.status, n.store, n.carrier, n.tracking, n.order, n.due, n.hours, n.place),
  );

/** Stores what an email said about a trip (see trip-reader.ts). */
export const tripNotices = (db: Db, m: Pick<ParsedMessage, "id" | "threadId" | "date">, notice: TripNotice | null): Stmt[] =>
  notice
    ? [
        db
          .prepare(`INSERT OR REPLACE INTO trip_notices (message_id, thread_id, date, notice, account_id) VALUES (?, ?, ?, ?, ${db.account})`)
          .bind(m.id, m.threadId, m.date, JSON.stringify(notice)),
      ]
    : [];

/**
 * Applies a label change to a thread and answers with its new row. It changes the labels that are
 * stored when it runs, not ones read earlier, so it can't undo a change that came in between. Its
 * messages keep the labels Gmail last reported, so a change doesn't rewrite every message in the thread.
 */
export function relabel(db: Db, threadId: string, add: string[], remove: string[], snoozedUntil?: number | null): Ask<ThreadSummary | null> {
  const set = [
    `label_ids = (SELECT json_group_array(value) FROM (
       SELECT value FROM json_each(threads.label_ids) WHERE value NOT IN (SELECT value FROM json_each(?1))
       UNION ALL SELECT value FROM json_each(?2) WHERE value NOT IN (SELECT value FROM json_each(threads.label_ids))))`,
  ];
  for (const [label, column] of [["UNREAD", "unread"], ["STARRED", "starred"], ["INBOX", "in_inbox"]] as const) {
    if (add.includes(label)) set.push(`${column} = 1`);
    else if (remove.includes(label)) set.push(`${column} = 0`);
  }
  if (snoozedUntil !== undefined) set.push("snoozed_until = ?4");
  const binds = [JSON.stringify(remove), JSON.stringify(add), threadId, ...(snoozedUntil !== undefined ? [snoozedUntil] : [])];
  return {
    stmt: db.prepare(`UPDATE threads SET ${set.join(", ")} WHERE id = ?3 AND ${ours(db)} RETURNING ${THREAD_COLUMNS}`).bind(...binds),
    read: ([r]) => (r ? rowToThread(r) : null),
  };
}

/**
 * The sections a phone swipes between: Inbox and Starred, then up to four labels, those with mail
 * in the inbox before the rest, then Snoozed when anything is snoozed. A label counts its mail in
 * the inbox, which can be none: the apps still need its name.
 *
 * With `split`, the inbox is divided into tabs and every email in it already has one, so labels count
 * nothing: the iPhone leaves an empty label out, and no email shows under both a tab and a label.
 */
export const listSections = async (db: Db, split = false): Promise<Section[]> => askOne(db, sectionsFrom(db, await listLabels(db), split));

export function sectionsFrom(db: Db, all: Label[], split = false): Ask<Section[]> {
  // Only the sorter's own labels: labels from other mail apps would crowd the sections.
  const sorted = new Set<string>(Object.values(CATEGORY_LABEL));
  const labels = all.filter((l) => l.type === "user" && sorted.has(l.name));
  // Every count in one pass over the threads, instead of a query (and a scan) for each.
  const sum = (where: string, as: string) => `COALESCE(SUM(CASE WHEN ${where} THEN 1 ELSE 0 END), 0) AS ${as}`;
  // How many, and how many of them are unread.
  const both = (where: string, as: string) => [sum(where, as), sum(`(${where}) AND unread = 1`, `${as}_unread`)];
  const columns = [
    ...both(MAILBOX_WHERE.inbox, "inbox"),
    ...both(MAILBOX_WHERE.starred, "starred"),
    ...both(MAILBOX_WHERE.snoozed, "snoozed"),
    ...labels.flatMap((_, i) => [
      ...both(`label_ids LIKE ?${i + 1} AND ${MAILBOX_WHERE.inbox}`, `l${i}`),
      sum(`label_ids LIKE ?${i + 1} AND ${MAILBOX_WHERE.all}`, `all${i}`),
    ]),
  ];
  return {
    stmt: db.prepare(`SELECT ${columns.join(", ")} FROM threads WHERE ${ours(db)}`).bind(...labels.map((l) => `%${JSON.stringify(l.id)}%`)),
    read: ([n = {}]) => {
      const count = (key: string) => Number(n[key] ?? 0);
      const counts = (key: string) => ({ count: count(key), unread: count(`${key}_unread`) });
      const sections: Section[] = [
        { id: "inbox", name: "Inbox", ...counts("inbox") },
        { id: "starred", name: "Starred", ...counts("starred") },
      ];
      const found = labels.map((l, i) => ({ id: `label:${l.id}` as Mailbox, name: l.name, ...counts(`l${i}`), all: count(`all${i}`) }));
      const picked = found
        .filter((s) => s.all > 0)
        .sort((a, b) => Number(b.count > 0) - Number(a.count > 0) || b.all - a.all)
        .slice(0, 4)
        // By all their mail, so they keep their places while you clear them.
        .sort((a, b) => b.all - a.all);
      sections.push(...picked.map(({ id, name, count, unread }) => ({ id, name, count: split ? 0 : count, unread: split ? 0 : unread })));
      if (count("snoozed") > 0) sections.push({ id: "snoozed", name: "Snoozed", ...counts("snoozed") });
      return sections;
    },
  };
}

// ---------- labels ----------

export const allLabels = (db: Db): Ask<Label[]> => ({
  stmt: db.prepare(`SELECT * FROM labels WHERE ${ours(db)} ORDER BY type DESC, name ASC`),
  read: (rows) => rows.map((r) => ({ id: String(r.id), name: String(r.name), type: r.type === "system" ? "system" : "user" })),
});

export const listLabels = (db: Db): Promise<Label[]> => askOne(db, allLabels(db));

/** Superhuman's labels that aren't inside its [Superhuman] folder. */
const SUPERHUMAN_LABELS = new Set(["[Superhuman]", "[SH - AutoArchived]", "[News]", "Respond", "Waiting"]);

/**
 * Labels another mail app keeps for itself. They stay in Gmail and on the mail, and a split that
 * uses one still does, but Tern doesn't show them: Superhuman's, which the person asked to hide.
 */
export function isHiddenLabel(name: string): boolean {
  return SUPERHUMAN_LABELS.has(name) || name.startsWith("[Superhuman]/");
}

/** The labels to show or offer. For looking a label up, use `listLabels`, which has them all. */
export async function listShownLabels(db: Db): Promise<Label[]> {
  return (await listLabels(db)).filter((l) => !isHiddenLabel(l.name));
}

export async function upsertLabel(db: Db, label: Label) {
  await db
    .prepare(`INSERT INTO labels (id, name, type, account_id) VALUES (?, ?, ?, ${db.account}) ON CONFLICT (account_id, id) DO UPDATE SET name = excluded.name, type = excluded.type`)
    .bind(label.id, label.name, label.type)
    .run();
}

// ---------- settings ----------

/** Each account has its own settings, from its signature to how far sync got. The first account's are stored under their plain names. */
export const settingKey = (db: Db, key: string): string => (db.account === FIRST_ACCOUNT ? key : `${settingPrefix(db)}${key}`);

/** What the names of an added account's settings start with. */
export const settingPrefix = (db: Db): string => `account:${db.account}:`;

export async function getSetting(db: Db, key: string): Promise<string | null> {
  const r = await db.prepare("SELECT value FROM settings WHERE key = ?").bind(settingKey(db, key)).first<{ value: string }>();
  return r?.value ?? null;
}

/** Several settings at once, by key. One that was never set is missing. */
export const settingsFor = (db: Db, ...keys: string[]): Ask<Record<string, string | undefined>> => ({
  stmt: db.prepare(`SELECT key, value FROM settings WHERE key IN (${keys.map(() => "?").join(", ")})`).bind(...keys.map((k) => settingKey(db, k))),
  read: (rows) => {
    const found = new Map(rows.map((r) => [String(r.key), String(r.value)]));
    return Object.fromEntries(keys.map((k) => [k, found.get(settingKey(db, k))]));
  },
});

/** Stores a setting. One that already has this value isn't written again. */
export const storing = (db: Db, key: string, value: string): Stmt =>
  db
    .prepare("INSERT INTO settings (key, value) VALUES (?, ?) ON CONFLICT (key) DO UPDATE SET value = excluded.value WHERE value != excluded.value")
    .bind(settingKey(db, key), value);

export async function setSetting(db: Db, key: string, value: string) {
  await storing(db, key, value).run();
}

// ---------- account ----------

export interface AccountRow {
  id: number;
  email: string;
  refresh_token: string | null;
  access_token: string | null;
  access_expires_at: number | null;
  history_id: string | null;
  last_sync_at: number | null;
  last_sync_error: string | null;
}

export const accountRow = (db: Db): Ask<AccountRow | null> => ({
  stmt: db.prepare("SELECT * FROM account WHERE id = ?").bind(db.account),
  read: ([r]) => (r as unknown as AccountRow | undefined) ?? null,
});

export const getAccount = (db: Db): Promise<AccountRow | null> => askOne(db, accountRow(db));
