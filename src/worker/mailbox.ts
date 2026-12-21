import type { ActionKind, ActionRecord, Actor, Draft, Label } from "../shared/types";
import type { Db } from "./db";
import {
  applyLabelsLocally,
  getAccount,
  getMessages,
  getThreadRow,
  listLabels,
  rowToAction,
  rowToDraft,
  SNOOZE_LABEL_NAME,
} from "./db";
import { parseAddressList, formatAddress, replySubject } from "./mime";
import { GmailError } from "./gmail";
import type { MailProvider } from "./provider";
import { attachMessage, readStatusEnabled, startTracking, stopTracking } from "./readstatus";

/**
 * Every change to the mailbox goes through here, whoever makes it. Each one is logged
 * with the actor, a reason and the exact inverse, so the person can undo any of it.
 */
export interface Ctx {
  db: Db;
  provider: MailProvider;
  actor: Actor;
  reason?: string;
  /** The Worker's public address. Sent mail carries a read-status pixel only when this is set. */
  origin?: string;
}

export class MailboxError extends Error {
  constructor(
    message: string,
    readonly status = 400,
  ) {
    super(message);
  }
}

type UndoSpec =
  | { type: "labels"; add: string[]; remove: string[]; snoozedUntil?: number | null }
  | { type: "discard_draft"; draftId: number }
  | { type: "cancel_send"; draftId: number };

const PROTECTED_LABELS = new Set(["TRASH", "SPAM", "SENT", "DRAFT", "CHAT"]);

async function record(
  ctx: Ctx,
  kind: ActionKind,
  threadId: string | null,
  params: Record<string, unknown>,
  undo: UndoSpec | null,
): Promise<number> {
  const res = await ctx.db
    .prepare("INSERT INTO actions (created_at, actor, kind, thread_id, params, reason, undo) VALUES (?, ?, ?, ?, ?, ?, ?)")
    .bind(Date.now(), ctx.actor, kind, threadId, JSON.stringify(params), (ctx.reason ?? "").slice(0, 500), undo ? JSON.stringify(undo) : null)
    .run();
  return Number(res.meta.last_row_id ?? 0);
}

async function requireThread(db: Db, threadId: string) {
  const thread = await getThreadRow(db, threadId);
  if (!thread) throw new MailboxError(`No thread with id ${threadId}`, 404);
  return thread;
}

export interface ChangeResult {
  actionId: number | null;
  changed: boolean;
}

/** Adds and removes label ids, logging only what actually changed. */
async function changeLabels(
  ctx: Ctx,
  kind: ActionKind,
  threadId: string,
  add: string[],
  remove: string[],
  params: Record<string, unknown> = {},
  snooze?: { before: number | null; after: number | null },
): Promise<ChangeResult> {
  const thread = await requireThread(ctx.db, threadId);
  const toAdd = add.filter((l) => !thread.labels.includes(l));
  const toRemove = remove.filter((l) => thread.labels.includes(l));
  const snoozeChanged = snooze !== undefined && snooze.before !== snooze.after;
  if (!toAdd.length && !toRemove.length && !snoozeChanged) return { actionId: null, changed: false };
  if (toAdd.length || toRemove.length) {
    await ctx.provider.modifyThread(threadId, toAdd, toRemove);
    await applyLabelsLocally(ctx.db, threadId, toAdd, toRemove);
  }
  if (snooze !== undefined) {
    await ctx.db.prepare("UPDATE threads SET snoozed_until = ? WHERE id = ?").bind(snooze.after, threadId).run();
  }
  const undo: UndoSpec = { type: "labels", add: toRemove, remove: toAdd };
  if (snooze !== undefined) undo.snoozedUntil = snooze.before;
  const actionId = await record(ctx, kind, threadId, params, undo);
  return { actionId, changed: true };
}

export const archive = (ctx: Ctx, threadId: string) => changeLabels(ctx, "archive", threadId, [], ["INBOX"]);
export const unarchive = (ctx: Ctx, threadId: string) => changeLabels(ctx, "unarchive", threadId, ["INBOX"], []);
export const markRead = (ctx: Ctx, threadId: string, read: boolean) =>
  read ? changeLabels(ctx, "mark_read", threadId, [], ["UNREAD"]) : changeLabels(ctx, "mark_unread", threadId, ["UNREAD"], []);
export const star = (ctx: Ctx, threadId: string, on: boolean) =>
  on ? changeLabels(ctx, "star", threadId, ["STARRED"], []) : changeLabels(ctx, "unstar", threadId, [], ["STARRED"]);

async function resolveLabel(ctx: Ctx, nameOrId: string, createIfMissing: boolean): Promise<Label | null> {
  const wanted = nameOrId.trim();
  if (!wanted) return null;
  const labels = await listLabels(ctx.db);
  const found = labels.find((l) => l.id === wanted || l.name.toLowerCase() === wanted.toLowerCase());
  if (found) return found;
  if (!createIfMissing) return null;
  return ctx.provider.createLabel(wanted);
}

export async function label(ctx: Ctx, threadId: string, addNames: string[], removeNames: string[]): Promise<ChangeResult> {
  await requireThread(ctx.db, threadId);
  const add: string[] = [];
  const remove: string[] = [];
  for (const name of addNames) {
    const l = await resolveLabel(ctx, name, true);
    if (l && PROTECTED_LABELS.has(l.id)) throw new MailboxError(`The ${l.name} label can't be set from here.`);
    if (l) add.push(l.id);
  }
  for (const name of removeNames) {
    const l = await resolveLabel(ctx, name, false);
    if (l && PROTECTED_LABELS.has(l.id)) throw new MailboxError(`The ${l.name} label can't be changed from here.`);
    if (l) remove.push(l.id);
  }
  return changeLabels(ctx, "label", threadId, add, remove, { add: addNames, remove: removeNames });
}

async function snoozeLabelId(ctx: Ctx): Promise<string> {
  const l = await resolveLabel(ctx, SNOOZE_LABEL_NAME, true);
  return l!.id;
}

export async function snooze(ctx: Ctx, threadId: string, until: number): Promise<ChangeResult> {
  if (!Number.isFinite(until) || until <= Date.now()) throw new MailboxError("Snooze time must be in the future.");
  const thread = await requireThread(ctx.db, threadId);
  const labelId = await snoozeLabelId(ctx);
  return changeLabels(ctx, "snooze", threadId, [labelId], ["INBOX"], { until: new Date(until).toISOString() }, {
    before: thread.snoozedUntil,
    after: until,
  });
}

export async function unsnooze(ctx: Ctx, threadId: string): Promise<ChangeResult> {
  const thread = await requireThread(ctx.db, threadId);
  const labelId = await snoozeLabelId(ctx);
  return changeLabels(ctx, "unsnooze", threadId, ["INBOX", "UNREAD"], [labelId], {}, { before: thread.snoozedUntil, after: null });
}

/** Brings back every thread whose snooze has run out. */
export async function wakeSnoozed(db: Db, provider: MailProvider): Promise<number> {
  const { results } = await db
    .prepare("SELECT id FROM threads WHERE snoozed_until IS NOT NULL AND snoozed_until <= ? LIMIT 25")
    .bind(Date.now())
    .all<{ id: string }>();
  for (const r of results) await unsnooze({ db, provider, actor: "human", reason: "Snooze ended" }, r.id);
  return results.length;
}

// ---------- actions log ----------

export async function listActions(db: Db, opts: { limit?: number; actor?: Actor } = {}): Promise<ActionRecord[]> {
  const limit = Math.min(Math.max(opts.limit ?? 50, 1), 200);
  const where = opts.actor ? "WHERE a.actor = ?" : "";
  const stmt = db.prepare(
    `SELECT a.*, t.subject AS thread_subject FROM actions a LEFT JOIN threads t ON t.id = a.thread_id ${where} ORDER BY a.id DESC LIMIT ${limit}`,
  );
  const { results } = await (opts.actor ? stmt.bind(opts.actor) : stmt).all();
  return results.map(rowToAction);
}

export async function undoAction(ctx: Ctx, actionId: number): Promise<void> {
  const row = await ctx.db.prepare("SELECT * FROM actions WHERE id = ?").bind(actionId).first();
  if (!row) throw new MailboxError(`No action with id ${actionId}`, 404);
  if (row.undone_at != null) throw new MailboxError("That action was already undone.");
  if (row.undo == null) throw new MailboxError("That action can't be undone.");
  const spec = JSON.parse(String(row.undo)) as UndoSpec;
  if (spec.type === "labels") {
    const threadId = String(row.thread_id);
    const thread = await requireThread(ctx.db, threadId);
    const add = spec.add.filter((l) => !thread.labels.includes(l));
    const remove = spec.remove.filter((l) => thread.labels.includes(l));
    if (add.length || remove.length) {
      await ctx.provider.modifyThread(threadId, add, remove);
      await applyLabelsLocally(ctx.db, threadId, add, remove);
    }
    if (spec.snoozedUntil !== undefined) {
      await ctx.db.prepare("UPDATE threads SET snoozed_until = ? WHERE id = ?").bind(spec.snoozedUntil, threadId).run();
    }
  } else if (spec.type === "cancel_send") {
    await cancelSend(ctx, spec.draftId);
  } else {
    const draft = await getDraft(ctx.db, spec.draftId);
    if (draft?.status === "pending" && draft.sendAt !== null) throw new MailboxError("That draft is scheduled to send. Cancel the send first.", 409);
    await ctx.db
      .prepare("UPDATE drafts SET status = 'discarded', updated_at = ? WHERE id = ? AND status = 'pending' AND send_at IS NULL")
      .bind(Date.now(), spec.draftId)
      .run();
  }
  await ctx.db.prepare("UPDATE actions SET undone_at = ? WHERE id = ?").bind(Date.now(), actionId).run();
}

// ---------- drafts ----------

const DRAFT_SELECT = "SELECT d.*, t.subject AS thread_subject FROM drafts d LEFT JOIN threads t ON t.id = d.thread_id";

const DRAFT_LISTS = {
  pending: "d.status = 'pending' AND d.send_at IS NULL ORDER BY d.id DESC",
  /** Held for Undo Send or waiting for its Send Later time, next to go first. */
  scheduled: "d.status = 'pending' AND d.send_at IS NOT NULL ORDER BY d.send_at, d.id",
  sent: "d.status = 'sent' ORDER BY d.id DESC",
  discarded: "d.status = 'discarded' ORDER BY d.id DESC",
};
export type DraftList = keyof typeof DRAFT_LISTS;
export const isDraftList = (s: string | undefined): s is DraftList => s !== undefined && Object.hasOwn(DRAFT_LISTS, s);

export async function listDrafts(db: Db, list: DraftList = "pending", limit = 50): Promise<Draft[]> {
  const { results } = await db
    .prepare(`${DRAFT_SELECT} WHERE ${DRAFT_LISTS[list]} LIMIT ?`)
    .bind(Math.min(Math.max(limit, 1), 200))
    .all();
  return results.map(rowToDraft);
}

export async function getDraft(db: Db, id: number): Promise<Draft | null> {
  const r = await db.prepare(`${DRAFT_SELECT} WHERE d.id = ?`).bind(id).first();
  return r ? rowToDraft(r) : null;
}

export interface DraftInput {
  threadId?: string | null;
  to?: string;
  cc?: string;
  subject?: string;
  body: string;
  replyAll?: boolean;
}

/** Works out who a reply goes to: the last person who wrote, plus everyone else for reply-all. */
export async function replyRecipients(db: Db, threadId: string, replyAll: boolean) {
  const account = await getAccount(db);
  const me = (account?.email ?? "").toLowerCase();
  const messages = await getMessages(db, threadId);
  if (!messages.length) throw new MailboxError(`No messages in thread ${threadId}`, 404);
  const last = [...messages].reverse().find((m) => m.fromEmail.toLowerCase() !== me) ?? messages[messages.length - 1]!;
  const fromMe = last.fromEmail.toLowerCase() === me;
  const primary = fromMe ? parseAddressList(last.to) : parseAddressList(last.replyTo || formatAddress({ name: last.fromName, email: last.fromEmail }));
  const seen = new Set<string>([me, ...primary.map((a) => a.email)]);
  const cc = replyAll
    ? [...parseAddressList(last.to), ...parseAddressList(last.cc)].filter((a) => {
        if (seen.has(a.email)) return false;
        seen.add(a.email);
        return true;
      })
    : [];
  return {
    to: primary.map(formatAddress).join(", "),
    cc: cc.map(formatAddress).join(", "),
    subject: replySubject(messages[0]!.subject),
    inReplyTo: last.id,
  };
}

export async function createDraft(ctx: Ctx, input: DraftInput): Promise<Draft> {
  if (!input.body?.trim()) throw new MailboxError("A draft needs a body.");
  let to = input.to ?? "";
  let cc = input.cc ?? "";
  let subject = input.subject ?? "";
  let inReplyTo: string | null = null;
  if (input.threadId) {
    await requireThread(ctx.db, input.threadId);
    const r = await replyRecipients(ctx.db, input.threadId, Boolean(input.replyAll));
    to = input.to?.trim() ? input.to : r.to;
    cc = input.cc?.trim() ? input.cc : r.cc;
    subject = input.subject?.trim() ? input.subject : r.subject;
    inReplyTo = r.inReplyTo;
  }
  if (!parseAddressList(to).length) throw new MailboxError("A draft needs at least one recipient.");
  const t = Date.now();
  const res = await ctx.db
    .prepare(
      "INSERT INTO drafts (created_at, updated_at, created_by, thread_id, in_reply_to_message_id, to_addrs, cc_addrs, subject, body, reason) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)",
    )
    .bind(t, t, ctx.actor, input.threadId ?? null, inReplyTo, to, cc, subject, input.body, (ctx.reason ?? "").slice(0, 500))
    .run();
  const draftId = Number(res.meta.last_row_id);
  await record(ctx, "draft", input.threadId ?? null, { draftId, to, subject }, { type: "discard_draft", draftId });
  return (await getDraft(ctx.db, draftId))!;
}

export async function updateDraft(ctx: Ctx, id: number, patch: Partial<Pick<Draft, "to" | "cc" | "subject" | "body">>) {
  const draft = await getDraft(ctx.db, id);
  if (!draft) throw new MailboxError(`No draft with id ${id}`, 404);
  if (draft.status !== "pending") throw new MailboxError("Only drafts waiting for review can be edited.");
  const res = await ctx.db
    .prepare(
      "UPDATE drafts SET to_addrs = ?, cc_addrs = ?, subject = ?, body = ?, send_error = NULL, updated_at = ? WHERE id = ? AND status = 'pending' AND send_at IS NULL",
    )
    .bind(patch.to ?? draft.to, patch.cc ?? draft.cc, patch.subject ?? draft.subject, patch.body ?? draft.body, Date.now(), id)
    .run();
  if (!res.meta.changes) throw new MailboxError("That message is scheduled to send. Cancel the send to change it.", 409);
  return (await getDraft(ctx.db, id))!;
}

/** Once a draft is sent or discarded, its "drafted" and "scheduled" entries in the log have nothing left to undo. */
async function closeDraftUndo(db: Db, draftId: number, kinds: ActionKind[] = ["draft", "schedule_send"]) {
  await db
    .prepare(`UPDATE actions SET undo = NULL WHERE kind IN (${kinds.map(() => "?").join(", ")}) AND undone_at IS NULL AND json_extract(params, '$.draftId') = ?`)
    .bind(...kinds, draftId)
    .run();
}

export async function discardDraft(ctx: Ctx, id: number) {
  const draft = await getDraft(ctx.db, id);
  if (!draft) throw new MailboxError(`No draft with id ${id}`, 404);
  const res = await ctx.db
    .prepare("UPDATE drafts SET status = 'discarded', updated_at = ? WHERE id = ? AND status = 'pending' AND send_at IS NULL")
    .bind(Date.now(), id)
    .run();
  if (!res.meta.changes) throw new MailboxError("That draft is no longer waiting for review.");
  await closeDraftUndo(ctx.db, id);
  await record(ctx, "discard_draft", draft.threadId, { draftId: id }, null);
}

// ---------- sending ----------

/** Only a person can send, now or later; agents can only propose drafts. */
function requireHuman(ctx: Ctx) {
  if (ctx.actor !== "human") throw new MailboxError("Only you can send mail. Agents can draft it for your review.", 403);
}

async function requireSendable(db: Db, id: number): Promise<Draft> {
  const draft = await getDraft(db, id);
  if (!draft) throw new MailboxError(`No draft with id ${id}`, 404);
  if (draft.status !== "pending") throw new MailboxError("That draft was already sent or discarded.");
  if (!parseAddressList(draft.to).length) throw new MailboxError("The draft has no valid recipient.");
  return draft;
}

/** Sends a draft right away, including one that was being held. */
export async function sendDraft(ctx: Ctx, id: number): Promise<{ messageId: string; threadId: string }> {
  requireHuman(ctx);
  await requireSendable(ctx.db, id);
  const sent = await deliver(ctx, id);
  if (!sent) throw new MailboxError("That draft is already being sent.");
  return sent;
}

const MAX_SEND_LATER_MS = 366 * 24 * 60 * 60 * 1000;

/**
 * Sends a draft at `at`: in a few seconds for Undo Send, or whenever the person picked for Send
 * Later. The Worker does it by itself (see sendDue), and undoing the logged action takes it back.
 */
export async function scheduleSend(ctx: Ctx, id: number, at: number): Promise<{ actionId: number; sendAt: number }> {
  requireHuman(ctx);
  if (!Number.isFinite(at) || at <= Date.now()) throw new MailboxError("The time to send must be in the future.");
  if (at > Date.now() + MAX_SEND_LATER_MS) throw new MailboxError("Pick a time within the next year.");
  const draft = await requireSendable(ctx.db, id);
  const res = await ctx.db
    .prepare(
      "UPDATE drafts SET send_at = ?, send_origin = ?, send_error = NULL, updated_at = ? WHERE id = ? AND status = 'pending' AND send_at IS NULL",
    )
    .bind(Math.round(at), ctx.origin ?? null, Date.now(), id)
    .run();
  if (!res.meta.changes) throw new MailboxError("That draft is already on its way.", 409);
  const params = { draftId: id, to: draft.to, subject: draft.subject, sendAt: new Date(at).toISOString() };
  const actionId = await record(ctx, "schedule_send", draft.threadId, params, { type: "cancel_send", draftId: id });
  return { actionId, sendAt: Math.round(at) };
}

/** Takes back a held or scheduled message, which returns to the review queue as a draft. */
export async function cancelSend(ctx: Ctx, id: number): Promise<Draft> {
  requireHuman(ctx);
  const res = await ctx.db
    .prepare("UPDATE drafts SET send_at = NULL, updated_at = ? WHERE id = ? AND status = 'pending' AND send_at IS NOT NULL")
    .bind(Date.now(), id)
    .run();
  if (!res.meta.changes) throw new MailboxError("It's too late to take that back. It has already been sent.", 409);
  await ctx.db
    .prepare("UPDATE actions SET undone_at = ? WHERE kind = 'schedule_send' AND undone_at IS NULL AND undo IS NOT NULL AND json_extract(params, '$.draftId') = ?")
    .bind(Date.now(), id)
    .run();
  return (await getDraft(ctx.db, id))!;
}

/** How long a scheduled message keeps being tried while Gmail says it's busy. */
const RETRY_FOR_MS = 30 * 60 * 1000;
/** Gmail said to try again later, so the message certainly wasn't sent. */
const isBusy = (err: unknown) => err instanceof GmailError && (err.status === 429 || err.status === 503);

const MAYBE_SENT = "Sending was interrupted, so this may have gone out. Check Sent before you send it again.";

function sendErrorText(err: unknown): string {
  // A clear refusal means nothing went out. A dropped connection or a crash at Gmail's end could mean either.
  const refused = err instanceof MailboxError || (err instanceof GmailError && (err.status < 500 || isBusy(err)));
  return refused ? `Not sent. ${(err as Error).message}`.slice(0, 500) : MAYBE_SENT;
}

/**
 * Hands one draft to Gmail. The draft is claimed first, so however many runs try at once only one
 * sends it; the others get null. With `dueBy`, only a draft that is due by then is claimed, so one
 * taken back or moved in the meantime stays put.
 */
async function deliver(ctx: Ctx, id: number, dueBy?: number): Promise<{ messageId: string; threadId: string } | null> {
  const claim = ctx.db.prepare(
    `UPDATE drafts SET status = 'sent', send_error = NULL, updated_at = ? WHERE id = ? AND status = 'pending'${dueBy === undefined ? "" : " AND send_at <= ?"}`,
  );
  const claimed = await (dueBy === undefined ? claim.bind(Date.now(), id) : claim.bind(Date.now(), id, dueBy)).run();
  if (!claimed.meta.changes) return null;
  // Read after the claim: nothing can edit the draft from here on.
  const draft = (await getDraft(ctx.db, id))!;
  let tracking: Awaited<ReturnType<typeof startTracking>> | null = null;
  let sent: { messageId: string; threadId: string };
  try {
    if (!parseAddressList(draft.to).length) throw new MailboxError("The draft has no valid recipient.");
    const account = await getAccount(ctx.db);
    if (!account) throw new MailboxError("No account is connected.", 409);
    let inReplyTo: string | undefined;
    let references: string | undefined;
    if (draft.threadId && draft.inReplyToMessageId) {
      const parent = (await getMessages(ctx.db, draft.threadId)).find((m) => m.id === draft.inReplyToMessageId);
      if (parent?.messageIdHeader) {
        inReplyTo = parent.messageIdHeader;
        references = [parent.referencesHeader, parent.messageIdHeader].filter(Boolean).join(" ");
      }
    }
    tracking = ctx.origin && (await readStatusEnabled(ctx.db)) ? await startTracking(ctx.db, ctx.origin) : null;
    sent = await ctx.provider.send(
      { from: account.email, to: draft.to, cc: draft.cc, subject: draft.subject, body: draft.body, inReplyTo, references, pixelUrl: tracking?.pixelUrl },
      draft.threadId,
    );
  } catch (err) {
    const retry = dueBy !== undefined && draft.sendAt !== null && isBusy(err) && dueBy - draft.sendAt < RETRY_FOR_MS;
    if (retry) {
      await ctx.db.prepare("UPDATE drafts SET status = 'pending', updated_at = ? WHERE id = ?").bind(Date.now(), id).run();
    } else {
      await returnToReview(ctx, draft, sendErrorText(err), dueBy !== undefined);
    }
    if (tracking) await stopTracking(ctx.db, tracking.token);
    throw err;
  }
  // It's out: nothing below may put the draft back.
  await ctx.db.prepare("UPDATE drafts SET sent_message_id = ? WHERE id = ?").bind(sent.messageId, id).run();
  if (tracking) await attachMessage(ctx.db, tracking.token, sent.messageId);
  await closeDraftUndo(ctx.db, id);
  await record(ctx, "send", sent.threadId, { draftId: id, to: draft.to, subject: draft.subject }, null);
  return sent;
}

/** Puts a message that didn't go out back in the review queue, saying why. Logged when nobody was there to see it fail. */
async function returnToReview(ctx: Ctx, draft: Draft, why: string, log: boolean) {
  await ctx.db
    .prepare("UPDATE drafts SET status = 'pending', send_at = NULL, send_error = ?, updated_at = ? WHERE id = ?")
    .bind(why, Date.now(), draft.id)
    .run();
  await closeDraftUndo(ctx.db, draft.id, ["schedule_send"]);
  if (log) await record({ ...ctx, reason: why }, "send_failed", draft.threadId, { draftId: draft.id, to: draft.to, subject: draft.subject }, null);
}

/** How many messages one run sends. Each takes two Gmail requests, and Cloudflare caps those per run. */
const SENDS_PER_RUN = 5;
/** A send that hasn't finished after this long was cut off. */
const STUCK_MS = 5 * 60 * 1000;

/**
 * Sends the held and scheduled mail that is due. Only a person can schedule a send (scheduleSend
 * refuses anyone else), so this carries out what they already asked for. Returns how many it tried.
 */
export async function sendDue(db: Db, provider: MailProvider, now = Date.now()): Promise<number> {
  const ctx: Ctx = { db, provider, actor: "human" };
  // A run that died between claiming a draft and hearing from Gmail leaves it marked sent with no message.
  const stuck = await db
    .prepare("SELECT id FROM drafts WHERE status = 'sent' AND sent_message_id IS NULL AND send_at IS NOT NULL AND updated_at < ? LIMIT 5")
    .bind(now - STUCK_MS)
    .all<{ id: number }>();
  for (const { id } of stuck.results) await returnToReview(ctx, (await getDraft(db, id))!, MAYBE_SENT, true);

  const { results } = await db
    .prepare("SELECT id, send_origin FROM drafts WHERE status = 'pending' AND send_at <= ? ORDER BY send_at LIMIT ?")
    .bind(now, SENDS_PER_RUN)
    .all<{ id: number; send_origin: string | null }>();
  for (const { id, send_origin } of results) {
    // One that fails is already back in review (or waiting to be tried again); the rest still go.
    await deliver({ ...ctx, origin: send_origin ?? undefined }, id, now).catch((err) => console.error(`scheduled send of draft ${id} failed`, err));
  }
  return results.length;
}
