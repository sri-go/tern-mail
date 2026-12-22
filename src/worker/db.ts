import type { ActionRecord, Attachment, BaseMailbox, Draft, DraftAttachment, Label, Mailbox, Message, Section, ThreadSummary } from "../shared/types";
import type { ParsedMessage } from "./mime";
import { cleanMarks } from "./richtext";
import { CATEGORY_LABEL } from "./sorter";
import { getSplits, splitWhere } from "./splits";

// The minimal slice of D1 that Tern uses, so tests can run against node:sqlite.
export interface Db {
  prepare(sql: string): Stmt;
  batch(stmts: Stmt[]): Promise<unknown[]>;
}
export interface Stmt {
  bind(...values: unknown[]): Stmt;
  first<T = Record<string, unknown>>(): Promise<T | null>;
  all<T = Record<string, unknown>>(): Promise<{ results: T[] }>;
  run(): Promise<{ meta: { last_row_id?: number; changes?: number } }>;
}

type Row = Record<string, unknown>;

const json = <T>(v: unknown, fallback: T): T => {
  try {
    return typeof v === "string" ? (JSON.parse(v) as T) : fallback;
  } catch {
    return fallback;
  }
};

export const SNOOZE_LABEL_NAME = "Tern/Snoozed";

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

const MAILBOX_WHERE: Record<BaseMailbox, string> = {
  inbox: "in_inbox = 1",
  starred: "starred = 1",
  snoozed: "snoozed_until IS NOT NULL",
  sent: "label_ids LIKE '%\"SENT\"%'",
  all: "label_ids NOT LIKE '%\"TRASH\"%' AND label_ids NOT LIKE '%\"SPAM\"%'",
};

export async function listThreads(
  db: Db,
  opts: { mailbox?: Mailbox; query?: string; unreadOnly?: boolean; limit?: number; before?: number },
): Promise<ThreadSummary[]> {
  const box = opts.mailbox ?? "inbox";
  const where: string[] = [];
  const binds: unknown[] = [];
  if (box.startsWith("label:")) {
    where.push(`label_ids LIKE ? AND ${MAILBOX_WHERE.all}`);
    binds.push(`%${JSON.stringify(box.slice(6))}%`);
  } else if (box.startsWith("split:")) {
    // A split that no longer exists (an app that hasn't caught up) shows nothing rather than the wrong mail.
    const split = splitWhere(await getSplits(db), box.slice(6)) ?? { sql: "0", binds: [] };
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
  if (opts.query?.trim()) {
    // Each word must appear in the subject, sender, snippet or a message body.
    for (const word of opts.query.trim().split(/\s+/).slice(0, 8)) {
      const like = `%${word.replace(/[%_]/g, "")}%`;
      where.push(
        "(subject LIKE ? OR from_name LIKE ? OR from_email LIKE ? OR snippet LIKE ? OR id IN (SELECT thread_id FROM messages WHERE body_text LIKE ? OR to_addrs LIKE ?))",
      );
      binds.push(like, like, like, like, like, like);
    }
  }
  const order = opts.mailbox === "snoozed" ? "snoozed_until ASC" : "last_message_at DESC";
  const limit = Math.min(Math.max(opts.limit ?? 50, 1), 200);
  const sql = `SELECT * FROM threads WHERE ${where.join(" AND ")} ORDER BY ${order} LIMIT ${limit}`;
  const { results } = await db.prepare(sql).bind(...binds).all();
  return results.map(rowToThread);
}

export async function getThreadRow(db: Db, id: string): Promise<ThreadSummary | null> {
  const r = await db.prepare("SELECT * FROM threads WHERE id = ?").bind(id).first();
  return r ? rowToThread(r) : null;
}

/** The stored threads among these ids, in no particular order. D1 binds at most 100 values a query. */
export async function getThreadRows(db: Db, ids: string[]): Promise<ThreadSummary[]> {
  const found: ThreadSummary[] = [];
  for (let i = 0; i < ids.length; i += 100) {
    const chunk = ids.slice(i, i + 100);
    const { results } = await db.prepare(`SELECT * FROM threads WHERE id IN (${chunk.map(() => "?").join(",")})`).bind(...chunk).all();
    found.push(...results.map(rowToThread));
  }
  return found;
}

export async function getMessages(db: Db, threadId: string): Promise<Message[]> {
  const { results } = await db
    .prepare(
      "SELECT m.*, o.open_count, o.first_opened_at, o.last_opened_at FROM messages m LEFT JOIN opens o ON o.message_id = m.id WHERE m.thread_id = ? ORDER BY m.date ASC",
    )
    .bind(threadId).all();
  return results.map(rowToMessage);
}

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
    await db.prepare("DELETE FROM threads WHERE id = ?").bind(threadId).run();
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
        `UPDATE threads SET sorted_at = NULL WHERE id = ? AND sorted_at IS NOT NULL
         AND EXISTS (SELECT 1 FROM json_each(?) WHERE value NOT IN (SELECT id FROM messages WHERE thread_id = ?))`,
      )
      .bind(threadId, JSON.stringify(sorted.filter((m) => !m.labelIds.includes("DRAFT")).map((m) => m.id)), threadId),
    db
      .prepare(
        `INSERT INTO threads (id, subject, snippet, from_name, from_email, participants, last_message_at, message_count, label_ids, unread, starred, in_inbox, snoozed_until)
         VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
         ON CONFLICT (id) DO UPDATE SET subject = excluded.subject, snippet = excluded.snippet, from_name = excluded.from_name,
           from_email = excluded.from_email, participants = excluded.participants, last_message_at = excluded.last_message_at,
           message_count = excluded.message_count, label_ids = excluded.label_ids, unread = excluded.unread,
           starred = excluded.starred, in_inbox = excluded.in_inbox, snoozed_until = excluded.snoozed_until`,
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
    db.prepare("DELETE FROM messages WHERE thread_id = ?").bind(threadId),
    ...sorted.map((m) =>
      db
        .prepare(
          `INSERT INTO messages (id, thread_id, from_name, from_email, to_addrs, cc_addrs, reply_to, subject, date, snippet, body_text, body_html, message_id_header, references_header, label_ids, attachments, bcc_addrs)
           VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)`,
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
        ),
    ),
  ];
  await db.batch(stmts);
}

/**
 * Applies a label change locally to a thread. Its messages keep the labels Gmail last reported:
 * nothing reads those, so a change doesn't rewrite every message in the thread.
 */
export async function applyLabelsLocally(db: Db, threadId: string, add: string[], remove: string[]) {
  const thread = await getThreadRow(db, threadId);
  if (!thread) return;
  const next = [...new Set([...thread.labels.filter((l) => !remove.includes(l)), ...add])];
  const flags = flagsFromLabels(next);
  await db
    .prepare("UPDATE threads SET label_ids = ?, unread = ?, starred = ?, in_inbox = ? WHERE id = ?")
    .bind(JSON.stringify(next), flags.unread, flags.starred, flags.in_inbox, threadId)
    .run();
}

/**
 * The sections a phone swipes between: Inbox and Starred, then the labels with the most
 * mail, then Snoozed when anything is snoozed.
 */
export async function listSections(db: Db): Promise<Section[]> {
  // Only the sorter's own labels: labels from other mail apps would crowd the sections.
  const sorted = new Set<string>(Object.values(CATEGORY_LABEL));
  const labels = (await listLabels(db)).filter((l) => l.type === "user" && sorted.has(l.name));
  // Every count in one pass over the threads, instead of a query (and a scan) for each.
  const sum = (where: string, as: string) => `COALESCE(SUM(CASE WHEN ${where} THEN 1 ELSE 0 END), 0) AS ${as}`;
  const columns = [
    sum(MAILBOX_WHERE.inbox, "inbox"),
    sum(MAILBOX_WHERE.starred, "starred"),
    sum(MAILBOX_WHERE.snoozed, "snoozed"),
    ...labels.map((_, i) => sum(`label_ids LIKE ? AND ${MAILBOX_WHERE.all}`, `l${i}`)),
  ];
  const n =
    (await db
      .prepare(`SELECT ${columns.join(", ")} FROM threads`)
      .bind(...labels.map((l) => `%${JSON.stringify(l.id)}%`))
      .first<Record<string, number>>()) ?? {};
  const count = (key: string) => Number(n[key] ?? 0);
  const sections: Section[] = [
    { id: "inbox", name: "Inbox", count: count("inbox") },
    { id: "starred", name: "Starred", count: count("starred") },
  ];
  const withCounts = labels.map((l, i) => ({ id: `label:${l.id}` as Mailbox, name: l.name, count: count(`l${i}`) }));
  sections.push(...withCounts.filter((s) => s.count > 0).sort((a, b) => b.count - a.count).slice(0, 4));
  if (count("snoozed") > 0) sections.push({ id: "snoozed", name: "Snoozed", count: count("snoozed") });
  return sections;
}

// ---------- labels ----------

export async function listLabels(db: Db): Promise<Label[]> {
  const { results } = await db.prepare("SELECT * FROM labels ORDER BY type DESC, name ASC").all();
  return results.map((r) => ({ id: String(r.id), name: String(r.name), type: r.type === "system" ? "system" : "user" }));
}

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
    .prepare("INSERT INTO labels (id, name, type) VALUES (?, ?, ?) ON CONFLICT (id) DO UPDATE SET name = excluded.name, type = excluded.type")
    .bind(label.id, label.name, label.type)
    .run();
}

// ---------- settings ----------

export async function getSetting(db: Db, key: string): Promise<string | null> {
  const r = await db.prepare("SELECT value FROM settings WHERE key = ?").bind(key).first<{ value: string }>();
  return r?.value ?? null;
}

export async function setSetting(db: Db, key: string, value: string) {
  await db
    .prepare("INSERT INTO settings (key, value) VALUES (?, ?) ON CONFLICT (key) DO UPDATE SET value = excluded.value")
    .bind(key, value)
    .run();
}

// ---------- account ----------

export interface AccountRow {
  email: string;
  refresh_token: string | null;
  access_token: string | null;
  access_expires_at: number | null;
  history_id: string | null;
  last_sync_at: number | null;
  last_sync_error: string | null;
}

export async function getAccount(db: Db): Promise<AccountRow | null> {
  return db.prepare("SELECT * FROM account WHERE id = 1").first<AccountRow>();
}
