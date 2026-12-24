import type { Cleanup, CleanupMail, CleanupSender, SenderDecision } from "../shared/types";
import { CATEGORY_LABEL } from "./categories";
import type { Ask, Db } from "./db";
import { ask, askOne, json, ours, setSetting, settingsFor, storing } from "./db";
import type { Env } from "./env";
import { type GmailClient, GmailError } from "./gmail";
import * as mailbox from "./mailbox";
import { MailboxError } from "./mailbox";
import type { MailProvider } from "./provider";
import { searchMail } from "./search";
import { parseSorterSettings, SORTER_KEY } from "./sorter";
import { MAIL_CHANGED_KEY } from "./sync";
import { readUnsubscribe, storeUnsubscribe, type Unsubscribe } from "./unsubscribe";

/**
 * Finds the senders whose mail is never opened, and keeps their mail out of the inbox. It goes by what
 * Gmail knows: how many emails a sender's list sent in six months, and how many are still unread. No AI
 * is asked, and nobody outside Google hears of it until the person unsubscribes.
 *
 * Unsubscribing can't be undone, so it's only ever the person's to do (`mailbox.decideSender`). With
 * "Clean up by itself" on, as it is until turned off, Tern does archive new mail from senders whose emails they opened none of,
 * which they can undo in Review.
 */

export const CLEANUP_KEY = "cleanup";
/** When to look for senders again. */
export const CLEANUP_NEXT_KEY = "cleanup_next";

const DAY = 86_400_000;
/** How far back a sender is judged by, as Gmail's search puts it. */
const WINDOW = "newer_than:180d";
/** Who is looked at: senders with unopened mail this recent. */
const RECENT_DAYS = 60;
/** Fewer than this says nothing about a sender. */
const MIN_RECEIVED = 3;
const RECOUNT_AFTER = 3 * DAY;
const LOOK_EVERY = DAY / 8;
export const SENDERS_PER_RUN = 5;
/** What looking at one sender can ask of Gmail. */
export const CALLS_PER_SENDER = 3;
const ARCHIVES_PER_RUN = 15;
/** How long a sender may take to stop. The law in the US gives them ten business days. */
const GRACE = 14 * DAY;

/** Skipped at least half the time. Tern only suggests these; what it archives by itself is from those never opened. */
const suggested = (s: string) =>
  `${s}.decision IS NULL AND ${s}.is_list = 1 AND ${s}.worth = 0 AND ${s}.received >= ${MIN_RECEIVED} AND ${s}.unopened * 2 >= ${s}.received`;

/** Mail to leave alone whoever it's from, by the sorter's label on it. */
const MATTERS = [CATEGORY_LABEL.needs_reply, CATEGORY_LABEL.travel, CATEGORY_LABEL.receipts];
const matters = (db: Db, t: string) =>
  `EXISTS (SELECT 1 FROM json_each(${t}.label_ids) j JOIN labels l ON l.id = j.value AND ${ours(db, "l")} WHERE l.name IN (${MATTERS.map((n) => `'${n}'`).join(", ")}))`;

/** Mail cleaning up leaves where it is, whoever it's from. */
const spared = (db: Db, t: string) =>
  `(${t}.starred = 1 OR ${t}.snoozed_until IS NOT NULL OR ${t}.label_ids LIKE '%"SENT"%' OR ${matters(db, t)})`;
/** How a thread's latest email says to leave its list: '' when it's from none, null when Tern hasn't noted it. */
const listOf = (db: Db, t: string) => `(SELECT m.unsubscribe FROM messages m WHERE m.thread_id = ${t}.id AND ${ours(db, "m")} ORDER BY m.date DESC LIMIT 1)`;

/** On until it's turned off. `since` is when it was last turned on, as mail from before that isn't new. */
export const parseCleanup = (stored: string | undefined | null): { auto: boolean; since: number } => {
  const { auto = true, since = 0 } = json<{ auto?: boolean; since?: number }>(stored, {});
  return { auto, since };
};

export async function setCleanupAuto(db: Db, auto: boolean) {
  const now = parseCleanup((await askOne(db, settingsFor(db, CLEANUP_KEY)))[CLEANUP_KEY]);
  if (now.auto !== auto) await setSetting(db, CLEANUP_KEY, JSON.stringify({ auto, since: Date.now() }));
}

/** Whether it's time to look for senders, by CLEANUP_NEXT_KEY. */
export const cleanupDue = (next: string | undefined, now = Date.now()): boolean => Number(next ?? 0) <= now;

// ---------- finding them ----------

const NO_MATCH = { received: 0, unopened: 0 };
const NOBODY = { ...NO_MATCH, name: "", isList: false };

/** Quotes or spaces would make it another search. */
const searchable = (email: string) => /^[^\s"'(){}<>\\]+@[^\s"'(){}<>\\]+$/.test(email);

/** Six months of a sender's mail, by Gmail's count. */
async function countAtGmail(gmail: GmailClient, email: string) {
  if (!searchable(email)) return NO_MATCH;
  const count = async (q: string) => ((await gmail.listThreads(q, 500)).threads ?? []).length;
  const [received, unopened] = await Promise.all([count(`from:${email} ${WINDOW}`), count(`from:${email} is:unread ${WINDOW}`)]);
  // Mail that came between the two.
  return { received: Math.max(received, unopened), unopened };
}

const countHere = async (db: Db, email: string) =>
  (await db.prepare(`SELECT COUNT(*) AS received, COALESCE(SUM(unread), 0) AS unopened FROM threads WHERE ${ours(db)} AND from_email = ?`).bind(email).first<typeof NO_MATCH>()) ?? NO_MATCH;

/**
 * Looks at a few senders with unopened mail, those not looked at yet first. Without Gmail, as in the
 * demo, it goes by Tern's own copy. Returns how many it looked at.
 */
export async function countSenders(db: Db, gmail: GmailClient | null, max = SENDERS_PER_RUN, now = Date.now()): Promise<number> {
  if (max <= 0) return 0;
  const { results: due } = await db
    .prepare(
      `SELECT t.from_email AS email, MAX(t.last_message_at) AS latest, MAX(s.counted_at) AS counted
       FROM threads t LEFT JOIN senders s ON s.account_id = t.account_id AND s.email = t.from_email
       WHERE ${ours(db, "t")} AND t.last_message_at >= ? AND t.from_email LIKE '%@%' AND s.decision IS NULL
         AND t.label_ids NOT LIKE '%"SENT"%' AND t.label_ids NOT LIKE '%"TRASH"%' AND t.label_ids NOT LIKE '%"SPAM"%'
       GROUP BY t.from_email
       HAVING SUM(t.unread) > 0 AND (counted IS NULL OR (counted < ? AND latest > counted))
       ORDER BY counted IS NOT NULL, latest DESC LIMIT ?`,
    )
    .bind(now - RECENT_DAYS * DAY, now - RECOUNT_AFTER, max + 1)
    .all<{ email: string }>();
  const before = due.length ? await askOne(db, suggestionCount(db)) : 0;
  const looking = due.slice(0, max);
  for (const { email } of looking) {
    const found = await lookAt(db, gmail, email).catch((err) => {
      // An email that's gone from Gmail, or a sender it can't search for. Any other trouble is Gmail's, so the rest waits too.
      if (err instanceof GmailError && (err.status === 404 || err.status === 400)) return NOBODY;
      throw err;
    });
    await storeSender(db, email, found, now);
  }
  const after = due.length ? await askOne(db, suggestionCount(db)) : 0;
  await db.batch([
    storing(db, CLEANUP_NEXT_KEY, String(due.length > max ? now : now + LOOK_EVERY)),
    // Has open apps ask again.
    ...(after !== before ? [storing(db, MAIL_CHANGED_KEY, String(Date.now()))] : []),
  ]);
  return looking.length;
}

async function lookAt(db: Db, gmail: GmailClient | null, email: string): Promise<typeof NOBODY> {
  const latest = await db
    .prepare(`SELECT id, from_name AS name, unsubscribe FROM messages WHERE ${ours(db)} AND from_email = ? ORDER BY date DESC LIMIT 1`)
    .bind(email)
    .first<{ id: string; name: string; unsubscribe: string | null }>();
  if (!latest) return NOBODY;
  let stored = latest.unsubscribe;
  if (stored === null) {
    stored = gmail ? storeUnsubscribe(readUnsubscribe(await gmail.listHeaders(latest.id))) : "";
    await db.prepare(`UPDATE messages SET unsubscribe = ? WHERE id = ? AND ${ours(db)}`).bind(stored, latest.id).run();
  }
  // Mail that isn't from a list, such as a security alert, is never cleaned up, so it isn't counted either.
  const counts = !stored ? NO_MATCH : gmail ? await countAtGmail(gmail, email) : await countHere(db, email);
  return { ...counts, name: latest.name, isList: Boolean(stored) };
}

async function storeSender(db: Db, email: string, s: typeof NOBODY, now: number) {
  await db
    .prepare(
      `INSERT INTO senders (account_id, email, name, is_list, worth, received, unopened, counted_at, found_at)
       SELECT ${db.account}, ?1, ?2, ?3,
         EXISTS (SELECT 1 FROM threads t WHERE ${ours(db, "t")} AND t.from_email = ?1 AND (t.starred = 1 OR ${matters(db, "t")}))
         OR EXISTS (SELECT 1 FROM messages m WHERE ${ours(db, "m")} AND m.label_ids LIKE '%"SENT"%' AND instr(lower(m.to_addrs || ' ' || m.cc_addrs), ?1) > 0)
         OR EXISTS (SELECT 1 FROM package_notices p JOIN messages m ON m.id = p.message_id WHERE ${ours(db, "p")} AND m.from_email = ?1)
         OR EXISTS (SELECT 1 FROM trip_notices n JOIN messages m ON m.id = n.message_id WHERE ${ours(db, "n")} AND m.from_email = ?1),
         ?4, ?5, ?6, ?6
       WHERE true
       ON CONFLICT (account_id, email) DO UPDATE SET name = excluded.name, is_list = excluded.is_list, worth = excluded.worth,
         received = excluded.received, unopened = excluded.unopened, counted_at = excluded.counted_at`,
    )
    .bind(email, s.name.slice(0, 200), s.isList ? 1 : 0, s.received, s.unopened, now)
    .run();
}

// ---------- keeping their mail out of the inbox ----------

/** Whether there's anyone whose mail may have to be kept out, which on a new account there isn't. */
export const cleans = (db: Db) =>
  `EXISTS (SELECT 1 FROM senders WHERE ${ours(db)} AND (decision IN ('archive', 'unsubscribed') OR (${suggested("senders")} AND unopened = received)))`;

/**
 * Archives new list mail from senders the person is done with, and, with `auto`, from those they never
 * open, but then only what came after Tern first looked at the sender: what was in the inbox stays. Not a
 * receipt or anything else that matters, nor an email that isn't from the list: a shop you left still has
 * to be able to say your order is late. `only` is a sender the person decided on just now, whose mail goes
 * at once, read or not. Returns the log's ids.
 */
export async function sweep(db: Db, provider: MailProvider, opts: { only?: string } = {}): Promise<number[]> {
  const stored = await askOne(db, settingsFor(db, CLEANUP_KEY, SORTER_KEY));
  const { auto, since } = parseCleanup(stored[CLEANUP_KEY]);
  const sorting = parseSorterSettings(stored[SORTER_KEY]).enabled;
  const { results } = await db
    .prepare(
      `SELECT t.id, s.email, s.name, s.decision, s.received FROM threads t JOIN senders s ON s.account_id = t.account_id AND s.email = t.from_email
       WHERE ${ours(db, "t")} AND t.in_inbox = 1 AND NOT ${spared(db, "t")}
         AND (t.cleaned_at IS NULL OR t.cleaned_at < t.last_message_at)
         AND COALESCE(${listOf(db, "t")}, ?1) != ''
         AND ${
           opts.only !== undefined
             ? "s.email = ?2 AND s.decision IN ('archive', 'unsubscribed')"
             : // The sorter goes first, as its labels say what matters, but it isn't waited for forever.
               `t.unread = 1 ${sorting ? "AND (t.sorted_at IS NOT NULL OR t.last_message_at < ?2)" : "AND ?2 IS NOT NULL"}
                AND (s.decision IN ('archive', 'unsubscribed')${auto ? ` OR (${suggested("s")} AND s.unopened = s.received AND t.last_message_at > MAX(s.found_at, ${since}))` : ""})`
         }
       ORDER BY t.last_message_at DESC LIMIT ${ARCHIVES_PER_RUN}`,
    )
    // Mail from before Tern noted lists counts as from one only when the person has just asked.
    .bind(opts.only !== undefined ? "unknown" : "", opts.only ?? Date.now() - DAY / 24)
    .all<{ id: string; email: string; name: string; decision: SenderDecision | null; received: number }>();
  const ids: number[] = [];
  for (const t of results) {
    const who = t.name || t.email;
    const ctx: mailbox.Ctx = t.decision
      ? { db, provider, actor: "human", reason: t.decision === "unsubscribed" ? `Cleanup: you unsubscribed from ${who}` : `Cleanup: mail from ${who} skips your inbox` }
      : { db, provider, actor: "agent", sorter: true, reason: `Cleanup: you opened none of ${who}'s last ${t.received} emails` };
    const { actionId } = await mailbox.archive(ctx, t.id);
    if (actionId !== null) ids.push(actionId);
    await db.batch([
      db.prepare(`UPDATE threads SET cleaned_at = last_message_at WHERE id = ? AND ${ours(db)}`).bind(t.id),
      db.prepare(`UPDATE senders SET archived = archived + 1, archived_at = ? WHERE ${ours(db)} AND email = ?`).bind(Date.now(), t.email),
    ]);
  }
  return ids;
}

// ---------- showing them ----------

export const suggestionCount = (db: Db): Ask<number> => ({
  stmt: db.prepare(`SELECT COUNT(*) AS n FROM senders WHERE ${ours(db)} AND ${suggested("senders")}`),
  read: ([r]) => Number(r?.n ?? 0),
});

/** The latest way a sender gave to leave their list: each email can carry its own. */
const WAY = (db: Db) =>
  `(SELECT m.unsubscribe FROM messages m WHERE ${ours(db, "m")} AND m.from_email = s.email AND m.unsubscribe != '' ORDER BY m.date DESC LIMIT 1) AS way`;

export async function unsubscribeWay(db: Db, email: string): Promise<Unsubscribe | null> {
  const row = await db.prepare(`SELECT ${WAY(db)} FROM senders s WHERE ${ours(db, "s")} AND s.email = ?`).bind(email).first<{ way: string | null }>();
  return json<Unsubscribe | null>(row?.way, null);
}

function rowToSender(r: Record<string, unknown>): CleanupSender {
  const way = json<Unsubscribe | null>(r.way, null);
  const decidedAt = r.decided_at == null ? null : Number(r.decided_at);
  return {
    email: String(r.email),
    name: String(r.name),
    received: Number(r.received),
    unopened: Number(r.unopened),
    canUnsubscribe: way?.oneClick ?? false,
    page: way && !way.oneClick ? way.url : null,
    decision: (r.decision as SenderDecision | null) ?? null,
    archived: Number(r.archived),
    stillSending: r.decision === "unsubscribed" && decidedAt !== null && Number(r.archived_at ?? 0) > decidedAt + GRACE,
  };
}

const MAIL_SHOWN = 50;

/**
 * A sender's latest emails, to look through before deciding about them, and which of those Tern would have
 * left in the inbox. Gmail finds the ones from before Tern kept a copy.
 */
export async function mailFrom(env: Env, db: Db, email: string, gmail?: GmailClient): Promise<CleanupMail> {
  const known = await db.prepare(`SELECT 1 AS n FROM senders WHERE ${ours(db)} AND email = ?`).bind(email).first();
  if (!known || !searchable(email)) throw new MailboxError("Tern doesn't know that sender.", 404);
  // Someone else may have written last in a thread they started, and then it isn't theirs to hide.
  const threads = (await searchMail(env, db, `from:${email} ${WINDOW}`, MAIL_SHOWN, gmail)).filter((t) => t.fromEmail === email);
  const { results } = await db
    .prepare(`SELECT t.id FROM threads t WHERE ${ours(db, "t")} AND t.id IN (SELECT value FROM json_each(?)) AND (${spared(db, "t")} OR ${listOf(db, "t")} = '')`)
    .bind(JSON.stringify(threads.map((t) => t.id)))
    .all<{ id: string }>();
  return { threads, spared: results.map((r) => r.id) };
}

export async function readCleanup(db: Db): Promise<Cleanup> {
  const senders = (where: string, order: string, limit: number): Ask<CleanupSender[]> => ({
    stmt: db.prepare(`SELECT s.*, ${WAY(db)} FROM senders s WHERE ${ours(db, "s")} AND ${where} ORDER BY ${order} LIMIT ${limit}`),
    read: (rows) => rows.map(rowToSender),
  });
  const [settings, suggestions, decided] = await ask(
    db,
    settingsFor(db, CLEANUP_KEY, CLEANUP_NEXT_KEY),
    senders(suggested("s"), "s.received = s.unopened DESC, s.received DESC, s.email", 200),
    senders("s.decision IS NOT NULL", "s.decided_at DESC, s.email", 200),
  );
  return {
    auto: parseCleanup(settings[CLEANUP_KEY]).auto,
    // The first look goes through every sender, a few at a time, and is done when the next one is hours off.
    looking: cleanupDue(settings[CLEANUP_NEXT_KEY]),
    suggestions,
    decided,
  };
}
