import type { ActionKind, ActionRecord, Actor, AddedEvent, CalendarResponse, Draft, DraftAttachment, Label, Message, SenderDecision, SortCategory, ThreadSummary } from "../shared/types";
import { CalendarError, checkNewEvent } from "./calendar";
import { CATEGORIES, CATEGORY_LABEL } from "./categories";
import { unsubscribeWay } from "./cleanup";
import type { Ask, Db, Stmt } from "./db";
import {
  accountRow,
  allLabels,
  ask,
  askOne,
  getAccount,
  getThreadRow,
  isHiddenLabel,
  messageHeads,
  ours,
  relabel,
  rowToAction,
  rowToDraft,
  rowToMessage,
  rowToThread,
  settingsFor,
  SNOOZE_LABEL_NAME,
  THREAD_COLUMNS,
  threadRow,
} from "./db";
import { GmailError } from "./gmail";
import type { Lesson } from "./lessons";
import { forgettingLesson, lessonFrom, lessonOn, savingLesson } from "./lessons";
import type { OutgoingAttachment } from "./mime";
import { forwardBody, parseAddressList, formatAddress, replySubject, wrapBase64 } from "./mime";
import { cleanMarks, isRich, richTextToHtml } from "./richtext";
import { getSignature } from "./signature";
import { parseSplits, SPLITS_KEY } from "./splits";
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
  /** Set only by Tern itself, its sorter and reply writer, never from what an agent sends: Review leaves out what is only its housekeeping. */
  sorter?: true;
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
  /** `lesson` is what the sorter had been taught about the thread before; left out when that didn't change. */
  | { type: "labels"; add: string[]; remove: string[]; snoozedUntil?: number | null; lesson?: Lesson | null }
  | { type: "discard_draft"; draftId: number }
  | { type: "cancel_send"; draftId: number }
  | { type: "answer"; eventId: string; response: CalendarResponse }
  | { type: "remove_event"; eventId: string }
  | { type: "sender"; email: string; decision: SenderDecision | null; decidedAt: number | null };

const PROTECTED_LABELS = new Set(["TRASH", "SPAM", "SENT", "DRAFT", "CHAT"]);

function logEntry(ctx: Ctx, kind: ActionKind, threadId: string | null, params: Record<string, unknown>, undo: UndoSpec | null): Stmt {
  return ctx.db
    .prepare(`INSERT INTO actions (created_at, actor, kind, thread_id, params, reason, undo, by_sorter, account_id) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ${ctx.db.account})`)
    .bind(Date.now(), ctx.actor, kind, threadId, JSON.stringify(params), (ctx.reason ?? "").slice(0, 500), undo ? JSON.stringify(undo) : null, ctx.sorter ? 1 : 0);
}

async function record(ctx: Ctx, kind: ActionKind, threadId: string | null, params: Record<string, unknown>, undo: UndoSpec | null): Promise<number> {
  const res = await logEntry(ctx, kind, threadId, params, undo).run();
  return Number(res.meta.last_row_id ?? 0);
}

function found(thread: ThreadSummary | null, threadId: string): ThreadSummary {
  if (!thread) throw new MailboxError(`No thread with id ${threadId}`, 404);
  return thread;
}

const requireThread = async (db: Db, threadId: string) => found(await getThreadRow(db, threadId), threadId);

export interface ChangeResult {
  actionId: number | null;
  changed: boolean;
}

/** What a change did, and the thread as it is now. */
export interface ThreadChange extends ChangeResult {
  thread: ThreadSummary;
}

/**
 * Adds and removes label ids on a thread, as it was just read, logging only what actually changed.
 * Gmail hears first. Then the thread and the log change together, so neither can be without the other.
 */
async function changeLabels(
  ctx: Ctx,
  kind: ActionKind,
  thread: ThreadSummary,
  add: string[],
  remove: string[],
  params: Record<string, unknown> = {},
  snoozeUntil?: number | null,
  lesson?: { now: Lesson; before: Lesson | null },
): Promise<ThreadChange> {
  const toAdd = add.filter((l) => !thread.labels.includes(l));
  const toRemove = remove.filter((l) => thread.labels.includes(l));
  const labelsChange = toAdd.length > 0 || toRemove.length > 0;
  if (!labelsChange && (snoozeUntil === undefined || snoozeUntil === thread.snoozedUntil)) return { actionId: null, changed: false, thread };
  if (labelsChange) await ctx.provider.modifyThread(thread.id, toAdd, toRemove);
  const undo: UndoSpec = { type: "labels", add: toRemove, remove: toAdd };
  if (snoozeUntil !== undefined) undo.snoozedUntil = thread.snoozedUntil;
  if (lesson) undo.lesson = lesson.before;
  const change = relabel(ctx.db, thread.id, toAdd, toRemove, snoozeUntil);
  const taught = lesson ? [savingLesson(ctx.db, lesson.now)] : [];
  const [row, entry] = await ctx.db.batch([change.stmt, logEntry(ctx, kind, thread.id, params, undo), ...taught]);
  return { actionId: Number(entry!.meta.last_row_id ?? 0), changed: true, thread: change.read(row!.results) ?? thread };
}

/** Reads the thread while the connection to Gmail gets ready, then changes its labels. */
async function change(ctx: Ctx, kind: ActionKind, threadId: string, add: string[], remove: string[]): Promise<ThreadChange> {
  ctx.provider.prepare();
  return changeLabels(ctx, kind, await requireThread(ctx.db, threadId), add, remove);
}

export const archive = (ctx: Ctx, threadId: string) => change(ctx, "archive", threadId, [], ["INBOX"]);
export const unarchive = (ctx: Ctx, threadId: string) => change(ctx, "unarchive", threadId, ["INBOX"], []);
export const markRead = (ctx: Ctx, threadId: string, read: boolean) =>
  read ? change(ctx, "mark_read", threadId, [], ["UNREAD"]) : change(ctx, "mark_unread", threadId, ["UNREAD"], []);
export const star = (ctx: Ctx, threadId: string, on: boolean) =>
  on ? change(ctx, "star", threadId, ["STARRED"], []) : change(ctx, "unstar", threadId, [], ["STARRED"]);

/** A thread and every label, for a change that goes by label names. */
async function threadAndLabels(ctx: Ctx, threadId: string): Promise<[ThreadSummary, Label[]]> {
  ctx.provider.prepare();
  const [thread, labels] = await ask(ctx.db, threadRow(ctx.db, threadId), allLabels(ctx.db));
  return [found(thread, threadId), labels];
}

const findLabel = (labels: Label[], nameOrId: string) => {
  const wanted = nameOrId.trim();
  return labels.find((l) => l.id === wanted || l.name.toLowerCase() === wanted.toLowerCase());
};

export async function label(ctx: Ctx, threadId: string, addNames: string[], removeNames: string[]): Promise<ThreadChange> {
  const [thread, labels] = await threadAndLabels(ctx, threadId);
  const add: string[] = [];
  const remove: string[] = [];
  for (const name of addNames.filter((n) => n.trim())) {
    let l = findLabel(labels, name);
    if (l && PROTECTED_LABELS.has(l.id)) throw new MailboxError(`The ${l.name} label can't be set from here.`);
    if (!l) labels.push((l = await ctx.provider.createLabel(name.trim())));
    add.push(l.id);
  }
  for (const name of removeNames) {
    const l = findLabel(labels, name);
    if (l && PROTECTED_LABELS.has(l.id)) throw new MailboxError(`The ${l.name} label can't be changed from here.`);
    if (l) remove.push(l.id);
  }
  return changeLabels(ctx, "label", thread, add, remove, { add: addNames, remove: removeNames });
}

/**
 * Moves a thread to one of the sorter's categories, or out of them all, and teaches the sorter to do
 * the same with later mail like it. Only for the person: an agent has `label`, which teaches nothing.
 */
export async function categorize(ctx: Ctx, threadId: string, category: string): Promise<ThreadChange> {
  if (ctx.actor !== "human") throw new MailboxError("Only you can teach the sorter.", 403);
  const chosen = CATEGORIES.find((c) => c === category);
  if (!chosen) throw new MailboxError("Tern doesn't have that category.");
  ctx.provider.prepare();
  const [row, labels, settings, before] = await ask(
    ctx.db,
    threadRow(ctx.db, threadId),
    allLabels(ctx.db),
    settingsFor(ctx.db, SPLITS_KEY),
    lessonOn(ctx.db, threadId),
  );
  const thread = found(row, threadId);
  const idOf = (c: SortCategory) => (c === "other" ? undefined : findLabel(labels, CATEGORY_LABEL[c])?.id);
  const add = chosen === "other" ? null : (idOf(chosen) ?? (await ctx.provider.createLabel(CATEGORY_LABEL[chosen])).id);
  // A split can also hold mail by a label from another app that Tern hides. Left on, it would keep the thread in that tab.
  const hidden = new Set(labels.filter((l) => isHiddenLabel(l.name)).map((l) => l.id));
  const splits = parseSplits(settings[SPLITS_KEY]).filter((s) => !add || !s.labels.includes(add));
  const remove = [
    ...CATEGORIES.flatMap((c) => (c === chosen ? [] : (idOf(c) ?? []))),
    ...splits.flatMap((s) => s.labels.filter((l) => hidden.has(l))),
  ];
  const now = lessonFrom(thread, chosen);
  const change = await changeLabels(ctx, "label", thread, add ? [add] : [], remove, { category: chosen }, undefined, { now, before });
  // The person has sorted it, so the sorter needn't.
  if (change.changed) await ctx.db.prepare(`UPDATE threads SET sorted_at = ? WHERE id = ? AND ${ours(ctx.db)}`).bind(now.createdAt, threadId).run();
  return change;
}

const snoozeLabelId = async (ctx: Ctx, labels: Label[]) => (findLabel(labels, SNOOZE_LABEL_NAME) ?? (await ctx.provider.createLabel(SNOOZE_LABEL_NAME))).id;

export async function snooze(ctx: Ctx, threadId: string, until: number): Promise<ThreadChange> {
  if (!Number.isFinite(until) || until <= Date.now()) throw new MailboxError("Snooze time must be in the future.");
  const [thread, labels] = await threadAndLabels(ctx, threadId);
  return changeLabels(ctx, "snooze", thread, [await snoozeLabelId(ctx, labels)], ["INBOX"], { until: new Date(until).toISOString() }, until);
}

export async function unsnooze(ctx: Ctx, threadId: string): Promise<ThreadChange> {
  const [thread, labels] = await threadAndLabels(ctx, threadId);
  return changeLabels(ctx, "unsnooze", thread, ["INBOX", "UNREAD"], [await snoozeLabelId(ctx, labels)], {}, null);
}

/** Brings back every thread whose snooze has run out. */
export async function wakeSnoozed(db: Db, provider: MailProvider): Promise<number> {
  const { results } = await db
    .prepare(`SELECT id FROM threads WHERE ${ours(db)} AND snoozed_until IS NOT NULL AND snoozed_until <= ? LIMIT 25`)
    .bind(Date.now())
    .all<{ id: string }>();
  for (const r of results) await unsnooze({ db, provider, actor: "human", reason: "Snooze ended" }, r.id);
  return results.length;
}

// ---------- actions log ----------

export const listActions = (db: Db, opts: { limit?: number; actor?: Actor } = {}): Promise<ActionRecord[]> => askOne(db, actionsBy(db, opts));

/**
 * What agents did, for the person to look over in Review: not the labels the sorter puts on, which
 * are only filing, nor the replies Tern drafts, which wait in Review themselves. Those stay in the
 * log, and mail Clean Up archives by itself does show.
 */
export function actionsToReview(db: Db, limit?: number): Ask<ActionRecord[]> {
  return actionsBy(db, { limit, actor: "agent", and: "NOT (a.by_sorter = 1 AND a.kind IN ('label', 'draft', 'discard_draft'))" });
}

export function actionsBy(db: Db, opts: { limit?: number; actor?: Actor; and?: string } = {}): Ask<ActionRecord[]> {
  const limit = Math.min(Math.max(opts.limit ?? 50, 1), 200);
  const where = [ours(db, "a"), opts.actor && "a.actor = ?", opts.and].filter(Boolean).join(" AND ");
  const stmt = db.prepare(
    `SELECT a.*, t.subject AS thread_subject FROM actions a LEFT JOIN threads t ON t.id = a.thread_id WHERE ${where} ORDER BY a.id DESC LIMIT ${limit}`,
  );
  return { stmt: opts.actor ? stmt.bind(opts.actor) : stmt, read: (rows) => rows.map(rowToAction) };
}

export async function undoAction(ctx: Ctx, actionId: number): Promise<void> {
  ctx.provider.prepare();
  const [row, thread] = await ask(
    ctx.db,
    { stmt: ctx.db.prepare(`SELECT * FROM actions WHERE id = ? AND ${ours(ctx.db)}`).bind(actionId), read: ([r]) => r },
    {
      stmt: ctx.db.prepare(`SELECT ${THREAD_COLUMNS} FROM threads WHERE id = (SELECT thread_id FROM actions WHERE id = ?) AND ${ours(ctx.db)}`).bind(actionId),
      read: ([r]) => (r ? rowToThread(r) : null),
    },
  );
  if (!row) throw new MailboxError(`No action with id ${actionId}`, 404);
  if (row.undone_at != null) throw new MailboxError("That action was already undone.");
  if (row.undo == null) throw new MailboxError("That action can't be undone.");
  const spec = JSON.parse(String(row.undo)) as UndoSpec;
  const undone = ctx.db.prepare(`UPDATE actions SET undone_at = ? WHERE id = ? AND ${ours(ctx.db)}`).bind(Date.now(), actionId);
  if (spec.type === "labels") {
    const { id, labels } = found(thread, String(row.thread_id));
    const add = spec.add.filter((l) => !labels.includes(l));
    const remove = spec.remove.filter((l) => labels.includes(l));
    if (add.length || remove.length) await ctx.provider.modifyThread(id, add, remove);
    const unlearn = spec.lesson === undefined ? [] : [spec.lesson ? savingLesson(ctx.db, spec.lesson) : forgettingLesson(ctx.db, id)];
    await ctx.db.batch([relabel(ctx.db, id, add, remove, spec.snoozedUntil).stmt, undone, ...unlearn]);
    return;
  } else if (spec.type === "cancel_send") {
    await cancelSend(ctx, spec.draftId);
  } else if (spec.type === "answer") {
    await giveAnswer(ctx, spec.eventId, spec.response);
  } else if (spec.type === "sender") {
    await decided(ctx.db, spec.email, spec.decision, spec.decidedAt).run();
  } else if (spec.type === "remove_event") {
    await changingCalendar(ctx, "Only you can change your calendar.", () => ctx.provider.removeEvent(spec.eventId));
  } else {
    const draft = await getDraft(ctx.db, spec.draftId);
    if (draft?.status === "pending" && draft.sendAt !== null) throw new MailboxError("That draft is scheduled to send. Cancel the send first.", 409);
    const res = await ctx.db
      .prepare(`UPDATE drafts SET status = 'discarded', updated_at = ? WHERE id = ? AND ${ours(ctx.db)} AND status = 'pending' AND send_at IS NULL`)
      .bind(Date.now(), spec.draftId)
      .run();
    if (res.meta.changes) await dropAttachments(ctx.db, spec.draftId);
  }
  await undone.run();
}

// ---------- senders ----------

const decided = (db: Db, email: string, decision: SenderDecision | null, at: number | null): Stmt =>
  db.prepare(`UPDATE senders SET decision = ?, decided_at = ? WHERE email = ? AND ${ours(db)}`).bind(decision, at, email);

/**
 * What to do with a sender's mail from now on; null goes back to not having decided. Unsubscribing tells
 * the sender, so like sending mail it's only ever the person's to do, and nothing here can take it back.
 */
export async function decideSender(ctx: Ctx, email: string, decision: SenderDecision | null): Promise<ChangeResult> {
  if (ctx.actor !== "human") throw new MailboxError("Only you can decide about a sender.", 403);
  const row = await ctx.db
    .prepare(`SELECT name, decision, decided_at FROM senders WHERE email = ? AND ${ours(ctx.db)}`)
    .bind(email)
    .first<{ name: string; decision: SenderDecision | null; decided_at: number | null }>();
  if (!row) throw new MailboxError("Tern doesn't know that sender.", 404);
  if (row.decision === decision) return { actionId: null, changed: false };
  const leaving = decision === "unsubscribed";
  if (leaving) {
    const way = await unsubscribeWay(ctx.db, email);
    const who = row.name || email;
    if (!way?.oneClick || !way.url) throw new MailboxError(`${who} doesn't take unsubscribes from an app.`, 409);
    if (!(await ctx.provider.unsubscribe(way.url))) throw new MailboxError(`${who} didn't accept the unsubscribe. You can auto-archive their mail instead.`, 409);
  }
  const undo: UndoSpec | null = leaving ? null : { type: "sender", email, decision: row.decision, decidedAt: row.decided_at };
  const [, entry] = await ctx.db.batch([
    decided(ctx.db, email, decision, decision && Date.now()),
    logEntry(ctx, leaving ? "unsubscribe" : "sender", null, { email, name: row.name, decision }, undo),
  ]);
  return { actionId: Number(entry!.meta.last_row_id ?? 0), changed: true };
}

// ---------- the calendar ----------

const ANSWERS: CalendarResponse[] = ["accepted", "tentative", "declined"];

/** The calendar is only ever the person's to change; an agent gets `refusal`. */
async function changingCalendar<T>(ctx: Ctx, refusal: string, change: () => Promise<T>): Promise<T> {
  if (ctx.actor !== "human") throw new MailboxError(refusal, 403);
  try {
    return await change();
  } catch (err) {
    if (err instanceof CalendarError) throw new MailboxError(err.message, 409);
    throw err;
  }
}

/** An answer goes out to the event's organizer, so like sending mail it's only ever the person's to give. */
const giveAnswer = (ctx: Ctx, eventId: string, response: CalendarResponse): Promise<CalendarResponse> =>
  changingCalendar(ctx, "Only you can answer invitations.", () => ctx.provider.answer(eventId, response));

/** Answers an invitation, from its email (`threadId`) or from the calendar. */
export async function answerInvitation(ctx: Ctx, eventId: string, response: string, threadId: string | null): Promise<ChangeResult> {
  const answer = ANSWERS.find((a) => a === response);
  if (!eventId || !answer) throw new MailboxError("Answer yes, maybe or no.");
  const before = await giveAnswer(ctx, eventId, answer);
  if (before === answer) return { actionId: null, changed: false };
  // Agents can read this log but not the calendar, so it doesn't say which event it was.
  const actionId = await record(ctx, "answer_invitation", threadId, { response: answer }, { type: "answer", eventId, response: before });
  return { actionId, changed: true };
}

/** Adds an event to one of the person's calendars. `asked` is as the app sent it. */
export async function addEvent(ctx: Ctx, asked: object): Promise<AddedEvent> {
  const event = await changingCalendar(ctx, "Only you can add events.", async () => ctx.provider.addEvent(checkNewEvent(asked)));
  const undo: UndoSpec = { type: "remove_event", eventId: event.id };
  // Asked again because the first answer got lost: it's the same event, so it's in the log once.
  const logged = await ctx.db
    .prepare(`SELECT id FROM actions WHERE ${ours(ctx.db)} AND kind = 'add_event' AND undo = ? AND undone_at IS NULL`)
    .bind(JSON.stringify(undo))
    .first<{ id: number }>();
  // As with answers, the log agents can read doesn't say what the event is.
  return { event, actionId: logged?.id ?? (await record(ctx, "add_event", null, {}, undo)) };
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
  const [drafts, files] = await ask(db, ...draftsIn(db, list, limit));
  return drafts(files);
}

type DraftFiles = Map<number, DraftAttachment[]>;

/** One list of drafts, which its second question's answer, their files, completes. */
export function draftsIn(db: Db, list: DraftList, limit = 50): [Ask<(files: DraftFiles) => Draft[]>, Ask<DraftFiles>] {
  const max = Math.min(Math.max(limit, 1), 200);
  return [
    {
      stmt: db.prepare(`${DRAFT_SELECT} WHERE ${ours(db, "d")} AND ${DRAFT_LISTS[list]} LIMIT ?`).bind(max),
      read: (rows) => (files) => rows.map((r) => rowToDraft(r, files.get(Number(r.id)))),
    },
    filesOf(db, `SELECT id FROM (SELECT d.id FROM drafts d WHERE ${ours(db, "d")} AND ${DRAFT_LISTS[list]} LIMIT ?)`, max),
  ];
}

export async function getDraft(db: Db, id: number): Promise<Draft | null> {
  const [draft, files] = await ask(db, { stmt: db.prepare(`${DRAFT_SELECT} WHERE d.id = ? AND ${ours(db, "d")}`).bind(id), read: ([r]) => r }, filesOf(db, "?", id));
  return draft ? rowToDraft(draft, files.get(id)) : null;
}

export interface DraftInput {
  threadId?: string | null;
  to?: string;
  cc?: string;
  bcc?: string;
  subject?: string;
  body: string;
  marks?: unknown;
  signature?: boolean;
  replyAll?: boolean;
  /** The id of an email in the thread to pass on below the body. */
  forwardOf?: string | null;
  /** The id of the email in the thread that a reply answers, when it isn't the newest. */
  answering?: string | null;
}

/**
 * Works out who a reply goes to: the last person who wrote, plus everyone else for reply-all.
 * `answering` names an earlier email to answer instead. One that has since gone counts as not named.
 */
export async function replyRecipients(db: Db, threadId: string, replyAll: boolean, answering?: string | null) {
  const [account, messages] = await ask(db, accountRow(db), messageHeads(db, threadId));
  const me = (account?.email ?? "").toLowerCase();
  if (!messages.length) throw new MailboxError(`No messages in thread ${threadId}`, 404);
  const last =
    (answering && messages.find((m) => m.id === answering)) ||
    ([...messages].reverse().find((m) => m.fromEmail.toLowerCase() !== me) ?? messages[messages.length - 1]!);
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
  // The person's drafts are saved as they type, so they can be unfinished. An agent's go to
  // review, so they have to be ready to send.
  const typing = ctx.actor === "human";
  if (!typing && !input.body?.trim()) throw new MailboxError("A draft needs a body.");
  if (input.forwardOf && !input.threadId) throw new MailboxError("A forward needs the thread its email is in.");
  let to = input.to ?? "";
  let cc = input.cc ?? "";
  let subject = input.subject ?? "";
  let inReplyTo: string | null = null;
  if (input.threadId) {
    const [r] = await Promise.all([
      replyRecipients(ctx.db, input.threadId, Boolean(input.replyAll), input.answering),
      requireThread(ctx.db, input.threadId),
      input.forwardOf ? requireMessage(ctx.db, input.threadId, input.forwardOf, "id") : null,
    ]);
    if (input.forwardOf) {
      inReplyTo = input.forwardOf;
    } else {
      // What the person typed stands, even a field they emptied.
      const pick = (given: string | undefined, fallback: string) => (given !== undefined && (typing || given.trim()) ? given : fallback);
      to = pick(input.to, r.to);
      cc = pick(input.cc, r.cc);
      subject = pick(input.subject, r.subject);
      inReplyTo = r.inReplyTo;
    }
  }
  if (!typing && !parseAddressList(to).length) throw new MailboxError("A draft needs at least one recipient.");
  // Agents can't add hidden recipients.
  const bcc = typing ? (input.bcc ?? "") : "";
  const body = input.body ?? "";
  const t = Date.now();
  const res = await ctx.db
    .prepare(
      `INSERT INTO drafts (created_at, updated_at, created_by, thread_id, in_reply_to_message_id, to_addrs, cc_addrs, bcc_addrs, subject, body, marks, signature, reason, forward_message_id, account_id) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ${ctx.db.account})`,
    )
    .bind(
      t, t, ctx.actor, input.threadId ?? null, inReplyTo, to, cc, bcc, subject, body,
      JSON.stringify(cleanMarks(body, input.marks)), input.signature === false ? 0 : 1,
      (ctx.reason ?? "").slice(0, 500), input.forwardOf ?? null,
    )
    .run();
  const draftId = Number(res.meta.last_row_id);
  const [draft] = await Promise.all([
    getDraft(ctx.db, draftId),
    record(ctx, "draft", input.threadId ?? null, { draftId, to, subject }, { type: "discard_draft", draftId }),
  ]);
  return draft!;
}

async function requireEditable(db: Db, id: number): Promise<Draft> {
  const draft = await getDraft(db, id);
  if (!draft) throw new MailboxError(`No draft with id ${id}`, 404);
  if (draft.status !== "pending") throw new MailboxError("That draft was already sent or discarded.");
  if (draft.sendAt !== null) throw new MailboxError("That message is scheduled to send. Cancel the send to change it.", 409);
  return draft;
}

/** The email a draft forwards, with only these columns filled in. */
async function requireMessage(db: Db, threadId: string, messageId: string, columns = "*"): Promise<Message> {
  const row = await db.prepare(`SELECT ${columns} FROM messages WHERE id = ? AND thread_id = ? AND ${ours(db)}`).bind(messageId, threadId).first();
  if (!row) throw new MailboxError("The email you're forwarding is no longer in this thread.", 404);
  return rowToMessage(row);
}

export async function updateDraft(ctx: Ctx, id: number, patch: Partial<Pick<Draft, "to" | "cc" | "bcc" | "subject" | "body" | "signature">> & { marks?: unknown }) {
  const draft = await requireEditable(ctx.db, id);
  const body = patch.body ?? draft.body;
  // An app from before rich text changes the words without the marks, which would then sit on the wrong ones.
  const marks = patch.marks !== undefined ? cleanMarks(body, patch.marks) : body === draft.body ? draft.marks : [];
  const res = await ctx.db
    .prepare(
      `UPDATE drafts SET to_addrs = ?, cc_addrs = ?, bcc_addrs = ?, subject = ?, body = ?, marks = ?, signature = ?, send_error = NULL, updated_at = ? WHERE id = ? AND ${ours(ctx.db)} AND status = 'pending' AND send_at IS NULL`,
    )
    .bind(
      patch.to ?? draft.to, patch.cc ?? draft.cc, patch.bcc ?? draft.bcc, patch.subject ?? draft.subject, body,
      JSON.stringify(marks), (patch.signature ?? draft.signature) ? 1 : 0, Date.now(), id,
    )
    .run();
  if (!res.meta.changes) throw new MailboxError("That message is scheduled to send. Cancel the send to change it.", 409);
  return (await getDraft(ctx.db, id))!;
}

/**
 * Once a draft is sent or discarded, its "drafted" and "scheduled" entries in the log have nothing
 * left to undo. They are never older than the draft, so only the log since then is read, by its date index.
 */
async function closeDraftUndo(db: Db, draftId: number, kinds: ActionKind[] = ["draft", "schedule_send"]) {
  await db
    .prepare(
      `UPDATE actions SET undo = NULL WHERE ${ours(db)} AND created_at >= (SELECT created_at FROM drafts WHERE id = ?)
       AND kind IN (${kinds.map(() => "?").join(", ")}) AND undone_at IS NULL AND json_extract(params, '$.draftId') = ?`,
    )
    .bind(draftId, ...kinds, draftId)
    .run();
}

export async function discardDraft(ctx: Ctx, id: number) {
  const draft = await getDraft(ctx.db, id);
  if (!draft) throw new MailboxError(`No draft with id ${id}`, 404);
  const res = await ctx.db
    .prepare(`UPDATE drafts SET status = 'discarded', updated_at = ? WHERE id = ? AND ${ours(ctx.db)} AND status = 'pending' AND send_at IS NULL`)
    .bind(Date.now(), id)
    .run();
  if (!res.meta.changes) throw new MailboxError("That draft is no longer waiting for review.");
  await closeDraftUndo(ctx.db, id);
  await dropAttachments(ctx.db, id);
  await record(ctx, "discard_draft", draft.threadId, { draftId: id }, null);
}

// ---------- files on a draft ----------

/** The most a draft can carry. Gmail's own limit is 25 MB; a Worker has to hold the whole message to send it. */
export const MAX_ATTACHMENT_BYTES = 20 * 1024 * 1024;
/** The most one piece can hold, so that as wrapped base64 it fits in a D1 row (2 MB). */
export const MAX_CHUNK_BYTES = 1_200_000;

/** The files on the drafts that `ids`, some SQL, picks out. */
const filesOf = (db: Db, ids: string, ...binds: unknown[]): Ask<DraftFiles> => ({
  stmt: db
    .prepare(
      `SELECT a.*, (SELECT COALESCE(SUM(c.bytes), 0) FROM draft_attachment_chunks c WHERE c.attachment_id = a.id) AS received
       FROM draft_attachments a WHERE a.draft_id IN (${ids}) ORDER BY a.id`,
    )
    .bind(...binds),
  read: (rows) => {
    const files: DraftFiles = new Map();
    for (const r of rows) {
      const file: DraftAttachment = {
        id: Number(r.id),
        filename: String(r.filename),
        mimeType: String(r.mime_type),
        size: Number(r.size),
        contentId: r.content_id == null ? null : String(r.content_id),
        uploaded: Number(r.received) === Number(r.size),
      };
      const draftId = Number(r.draft_id);
      files.set(draftId, [...(files.get(draftId) ?? []), file]);
    }
    return files;
  },
});

async function dropAttachments(db: Db, draftId: number) {
  await db.batch([
    db.prepare("DELETE FROM draft_attachment_chunks WHERE attachment_id IN (SELECT id FROM draft_attachments WHERE draft_id = ?)").bind(draftId),
    db.prepare("DELETE FROM draft_attachments WHERE draft_id = ?").bind(draftId),
  ]);
}

function requireHuman(ctx: Ctx) {
  if (ctx.actor !== "human") throw new MailboxError("Only you can attach files.", 403);
}

/** Puts a file on a draft. Its contents follow in pieces, through `addChunk`. */
export async function addAttachment(
  ctx: Ctx,
  draftId: number,
  file: { filename?: string; mimeType?: string; size?: number; contentId?: string | null },
): Promise<DraftAttachment> {
  requireHuman(ctx);
  const draft = await requireEditable(ctx.db, draftId);
  const size = Number(file.size);
  if (!Number.isInteger(size) || size < 0) throw new MailboxError("An attachment needs its size.");
  if (draft.attachments.reduce((n, a) => n + a.size, size) > MAX_ATTACHMENT_BYTES) {
    throw new MailboxError("Attachments can add up to 20 MB on one email.", 413);
  }
  const filename = file.filename?.trim().slice(0, 255) || "Untitled";
  const mimeType = file.mimeType?.trim() || "application/octet-stream";
  const res = await ctx.db
    .prepare("INSERT INTO draft_attachments (draft_id, filename, mime_type, size, content_id) VALUES (?, ?, ?, ?, ?)")
    .bind(draftId, filename, mimeType, size, file.contentId || null)
    .run();
  return { id: Number(res.meta.last_row_id), filename, mimeType, size, contentId: file.contentId || null, uploaded: size === 0 };
}

/** Stores one piece of a file, as base64. Sending the same piece again replaces it. */
export async function addChunk(ctx: Ctx, draftId: number, attachmentId: number, seq: number, base64: string) {
  requireHuman(ctx);
  const draft = await requireEditable(ctx.db, draftId);
  const file = draft.attachments.find((a) => a.id === attachmentId);
  if (!file) throw new MailboxError("That file is no longer on the draft.", 404);
  if (!Number.isInteger(seq) || seq < 0) throw new MailboxError("Bad piece number.");
  if (!base64 || base64.length % 4 !== 0 || !/^[A-Za-z0-9+/]+={0,2}$/.test(base64)) throw new MailboxError("A piece has to be base64.");
  const bytes = (base64.length / 4) * 3 - (base64.endsWith("==") ? 2 : base64.endsWith("=") ? 1 : 0);
  if (bytes > MAX_CHUNK_BYTES) throw new MailboxError("That piece is too big.", 413);
  const others = await ctx.db
    .prepare("SELECT COALESCE(SUM(bytes), 0) AS n FROM draft_attachment_chunks WHERE attachment_id = ? AND seq != ?")
    .bind(attachmentId, seq)
    .first<{ n: number }>();
  const received = Number(others?.n ?? 0) + bytes;
  if (received > file.size) throw new MailboxError("The file is bigger than it said it was.");
  // Padding ends base64, so only the piece that completes the file can have it.
  if (base64.endsWith("=") && received !== file.size) throw new MailboxError("Only a file's last piece can have padding.");
  await ctx.db
    .prepare("INSERT INTO draft_attachment_chunks (attachment_id, seq, bytes, data) VALUES (?, ?, ?, ?) ON CONFLICT (attachment_id, seq) DO UPDATE SET bytes = excluded.bytes, data = excluded.data")
    .bind(attachmentId, seq, bytes, wrapBase64(base64))
    .run();
  return { uploaded: received === file.size };
}

export async function removeAttachment(ctx: Ctx, draftId: number, attachmentId: number) {
  requireHuman(ctx);
  await requireEditable(ctx.db, draftId);
  await ctx.db.batch([
    ctx.db.prepare("DELETE FROM draft_attachment_chunks WHERE attachment_id = (SELECT id FROM draft_attachments WHERE id = ? AND draft_id = ?)").bind(attachmentId, draftId),
    ctx.db.prepare("DELETE FROM draft_attachments WHERE id = ? AND draft_id = ?").bind(attachmentId, draftId),
  ]);
}

/** The draft's files with their contents, read a piece at a time so no one query gets too big. */
async function loadAttachments(db: Db, draft: Draft): Promise<OutgoingAttachment[]> {
  const out: OutgoingAttachment[] = [];
  for (const a of draft.attachments) {
    const chunks: string[] = [];
    for (let after = -1; ; ) {
      const piece = await db
        .prepare("SELECT seq, data FROM draft_attachment_chunks WHERE attachment_id = ? AND seq > ? ORDER BY seq LIMIT 1")
        .bind(a.id, after)
        .first<{ seq: number; data: string }>();
      if (!piece) break;
      chunks.push(piece.data);
      after = piece.seq;
    }
    out.push({ filename: a.filename, mimeType: a.mimeType, contentId: a.contentId, chunks });
  }
  return out;
}

// ---------- sending ----------

/** Only a person can send, now or later; agents can only propose drafts. */
function requireSender(ctx: Ctx) {
  if (ctx.actor !== "human") throw new MailboxError("Only you can send mail. Agents can draft it for your review.", 403);
}

/** Anyone it goes to: a message can be all Bcc. */
const hasRecipient = (draft: Draft) => [draft.to, draft.cc, draft.bcc].some((list) => parseAddressList(list).length > 0);

function requireUploaded(draft: Draft) {
  const partial = draft.attachments.find((a) => !a.uploaded);
  if (partial) throw new MailboxError(`"${partial.filename}" didn't finish uploading. Remove it or attach it again, then send.`);
}

/** Blanks in a text, such as [day]. */
export const blanksIn = (text: string) => text.match(/\[[^[\]\n]{1,80}\]/g) ?? [];

/** A reply Tern wrote can have blanks for what only the person knows. It mustn't go out with one still in it. */
async function requireFilledIn(db: Db, draft: Draft) {
  const blanks = draft.threadId ? blanksIn(draft.body) : [];
  if (!blanks.length) return;
  const { results } = await db.prepare(`SELECT body FROM replies WHERE thread_id = ? AND ${ours(db)}`).bind(draft.threadId).all<{ body: string }>();
  const left = blanks.find((b) => results.some((r) => r.body.includes(b)));
  if (left) throw new MailboxError(`There's still a blank to fill in: ${left}`);
}

async function requireSendable(db: Db, id: number): Promise<Draft> {
  const draft = await getDraft(db, id);
  if (!draft) throw new MailboxError(`No draft with id ${id}`, 404);
  if (draft.status !== "pending") throw new MailboxError("That draft was already sent or discarded.");
  if (!hasRecipient(draft)) throw new MailboxError("The draft has no valid recipient.");
  requireUploaded(draft);
  await requireFilledIn(db, draft);
  return draft;
}

/** Sends a draft right away, including one that was being held. */
export async function sendDraft(ctx: Ctx, id: number): Promise<{ messageId: string; threadId: string }> {
  requireSender(ctx);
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
  requireSender(ctx);
  if (!Number.isFinite(at) || at <= Date.now()) throw new MailboxError("The time to send must be in the future.");
  if (at > Date.now() + MAX_SEND_LATER_MS) throw new MailboxError("Pick a time within the next year.");
  const draft = await requireSendable(ctx.db, id);
  const res = await ctx.db
    .prepare(
      `UPDATE drafts SET send_at = ?, send_origin = ?, send_error = NULL, updated_at = ? WHERE id = ? AND ${ours(ctx.db)} AND status = 'pending' AND send_at IS NULL`,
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
  requireSender(ctx);
  const res = await ctx.db
    .prepare(`UPDATE drafts SET send_at = NULL, updated_at = ? WHERE id = ? AND ${ours(ctx.db)} AND status = 'pending' AND send_at IS NOT NULL`)
    .bind(Date.now(), id)
    .run();
  if (!res.meta.changes) throw new MailboxError("It's too late to take that back. It has already been sent.", 409);
  await ctx.db
    .prepare(
      `UPDATE actions SET undone_at = ? WHERE ${ours(ctx.db)} AND created_at >= (SELECT created_at FROM drafts WHERE id = ?)
       AND kind = 'schedule_send' AND undone_at IS NULL AND undo IS NOT NULL AND json_extract(params, '$.draftId') = ?`,
    )
    .bind(Date.now(), id, id)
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

/** What goes out: the person's words, their signature, then the email being forwarded, if any. */
async function outgoingBody(db: Db, draft: Draft): Promise<{ body: string; html?: string }> {
  const written = { text: draft.body, marks: draft.marks };
  const signature = draft.signature ? await getSignature(db) : null;
  let body = written.text;
  let html = richTextToHtml(written);
  if (signature?.text) {
    // Without the blank lines at the end of what was written, so the gap is always the same.
    const text = body.trimEnd();
    body = text ? `${text}\n\n${signature.text}` : signature.text;
    html = `${text ? `${richTextToHtml({ text, marks: written.marks })}<br>` : ""}${richTextToHtml(signature)}`;
  }
  if (draft.forwardOfMessageId && draft.threadId) {
    return forwardBody(body, html, await requireMessage(db, draft.threadId, draft.forwardOfMessageId));
  }
  return isRich(written) || (signature && isRich(signature)) ? { body, html } : { body };
}

/**
 * Hands one draft to Gmail. The draft is claimed first, so however many runs try at once only one
 * sends it; the others get null. With `dueBy`, only a draft that is due by then is claimed, so one
 * taken back or moved in the meantime stays put.
 */
async function deliver(ctx: Ctx, id: number, dueBy?: number): Promise<{ messageId: string; threadId: string } | null> {
  const claim = ctx.db.prepare(
    `UPDATE drafts SET status = 'sent', send_error = NULL, updated_at = ? WHERE id = ? AND ${ours(ctx.db)} AND status = 'pending'${dueBy === undefined ? "" : " AND send_at <= ?"}`,
  );
  const claimed = await (dueBy === undefined ? claim.bind(Date.now(), id) : claim.bind(Date.now(), id, dueBy)).run();
  if (!claimed.meta.changes) return null;
  // Read after the claim: nothing can edit the draft from here on.
  const draft = (await getDraft(ctx.db, id))!;
  let tracking: Awaited<ReturnType<typeof startTracking>> | null = null;
  let sent: { messageId: string; threadId: string };
  try {
    if (!hasRecipient(draft)) throw new MailboxError("The draft has no valid recipient.");
    requireUploaded(draft);
    const account = await getAccount(ctx.db);
    if (!account) throw new MailboxError("No account is connected.", 409);
    const content = await outgoingBody(ctx.db, draft);
    let inReplyTo: string | undefined;
    let references: string | undefined;
    if (draft.threadId && draft.inReplyToMessageId) {
      const parent = await ctx.db
        .prepare(`SELECT message_id_header AS id, references_header AS refs FROM messages WHERE id = ? AND thread_id = ? AND ${ours(ctx.db)}`)
        .bind(draft.inReplyToMessageId, draft.threadId)
        .first<{ id: string; refs: string }>();
      if (parent?.id) {
        inReplyTo = parent.id;
        references = [parent.refs, parent.id].filter(Boolean).join(" ");
      }
    }
    const attachments = await loadAttachments(ctx.db, draft);
    tracking = ctx.origin && (await readStatusEnabled(ctx.db)) ? await startTracking(ctx.db, ctx.origin) : null;
    sent = await ctx.provider.send(
      { from: account.email, to: draft.to, cc: draft.cc, bcc: draft.bcc, subject: draft.subject, ...content, inReplyTo, references, pixelUrl: tracking?.pixelUrl, attachments },
      draft.threadId,
    );
  } catch (err) {
    const retry = dueBy !== undefined && draft.sendAt !== null && isBusy(err) && dueBy - draft.sendAt < RETRY_FOR_MS;
    if (retry) {
      await ctx.db.prepare(`UPDATE drafts SET status = 'pending', updated_at = ? WHERE id = ? AND ${ours(ctx.db)}`).bind(Date.now(), id).run();
    } else {
      await returnToReview(ctx, draft, sendErrorText(err), dueBy !== undefined);
    }
    if (tracking) await stopTracking(ctx.db, tracking.token);
    throw err;
  }
  // It's out: nothing below may put the draft back.
  await ctx.db.prepare(`UPDATE drafts SET sent_message_id = ? WHERE id = ? AND ${ours(ctx.db)}`).bind(sent.messageId, id).run();
  if (tracking) await attachMessage(ctx.db, tracking.token, sent.messageId);
  await closeDraftUndo(ctx.db, id);
  await dropAttachments(ctx.db, id);
  await record(ctx, "send", sent.threadId, { draftId: id, to: draft.to, subject: draft.subject }, null);
  return sent;
}

/** Puts a message that didn't go out back in the review queue, saying why. Logged when nobody was there to see it fail. */
async function returnToReview(ctx: Ctx, draft: Draft, why: string, log: boolean) {
  await ctx.db
    .prepare(`UPDATE drafts SET status = 'pending', send_at = NULL, send_error = ?, updated_at = ? WHERE id = ? AND ${ours(ctx.db)}`)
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
  const [stuck, due] = await ask(
    db,
    {
      stmt: db
        .prepare(`SELECT id FROM drafts WHERE ${ours(db)} AND status = 'sent' AND sent_message_id IS NULL AND send_at IS NOT NULL AND updated_at < ? LIMIT 5`)
        .bind(now - STUCK_MS),
      read: (rows) => rows.map((r) => Number(r.id)),
    },
    {
      stmt: db
        .prepare(`SELECT id, send_origin FROM drafts WHERE ${ours(db)} AND status = 'pending' AND send_at <= ? ORDER BY send_at LIMIT ?`)
        .bind(now, SENDS_PER_RUN),
      read: (rows) => rows as { id: number; send_origin: string | null }[],
    },
  );
  for (const id of stuck) await returnToReview(ctx, (await getDraft(db, id))!, MAYBE_SENT, true);

  for (const { id, send_origin } of due) {
    // One that fails is already back in review (or waiting to be tried again); the rest still go.
    await deliver({ ...ctx, origin: send_origin ?? undefined }, id, now).catch((err) => console.error(`scheduled send of draft ${id} failed`, err));
  }
  return due.length;
}
