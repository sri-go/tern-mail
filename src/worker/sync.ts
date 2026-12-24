import type { ThreadSummary } from "../shared/types";
import type { Db, Stmt } from "./db";
import {
  accountRow,
  ask,
  getAccount,
  getSetting,
  getThreadRows,
  listLabels,
  ours,
  relabel,
  setSetting,
  settingsFor,
  SNOOZE_LABEL_NAME,
  storing,
  threadRow,
  upsertLabel,
  upsertThread,
} from "./db";
import type { Env } from "./env";
import type { GmailThread } from "./gmail";
import { GmailClient, GmailError } from "./gmail";
import { parseGmailMessage } from "./mime";

/**
 * Cloudflare limits how many outbound requests one Worker run can make, so sync works
 * through a queue of thread ids, a few dozen per run, and picks up where it left off.
 */
export const THREADS_PER_RUN = 35;
/** Everything the Inbox and Starred views need, fetched in full and first. */
export const PRIORITY_QUERY = "in:inbox OR is:starred";
/** Recent mail beyond that, so All mail and search start useful. */
export const RECENT_QUERY = "newer_than:14d";
const PRIORITY_MAX_THREADS = 1000;
const RECENT_MAX_THREADS = 200;
const QUEUE_KEY = "sync_queue";
/** When sync last stored changed mail; the apps watch it through GET /api/changes. */
export const MAIL_CHANGED_KEY = "mail_changed_at";
/** Set once an account synced before inbox and starred mail came first has been caught up. */
const CATCH_UP_KEY = "sync_caught_up_v1";

function parseQueue(raw: string | null): string[] {
  try {
    return raw ? (JSON.parse(raw) as string[]) : [];
  } catch {
    return [];
  }
}

/** Saves the queue, unless it is what `stored` already holds, as on most runs, when no mail came. */
function queueWrite(db: Db, ids: string[], stored: string | undefined): Stmt[] {
  const next = JSON.stringify([...new Set(ids)]);
  return next === (stored ?? "[]") ? [] : [storing(db, QUEUE_KEY, next)];
}

/** Thread ids matching a Gmail search, newest first, up to `max` (500 a page, Gmail's largest). */
export async function listThreadIds(gmail: GmailClient, q: string, max: number): Promise<string[]> {
  const ids: string[] = [];
  let pageToken: string | undefined;
  do {
    const page = await gmail.listThreads(q, Math.min(500, max - ids.length), pageToken);
    ids.push(...(page.threads ?? []).map((t) => t.id));
    pageToken = page.nextPageToken;
  } while (pageToken && ids.length < max);
  return ids.slice(0, max);
}

export async function syncLabels(gmail: GmailClient, db: Db) {
  for (const l of await gmail.listLabels()) {
    await upsertLabel(db, { id: l.id, name: l.name, type: l.type === "system" ? "system" : "user" });
  }
}

/** What's stored of a thread, to tell whether Gmail's copy says anything new. */
interface StoredThread {
  thread: ThreadSummary | null;
  messages: { id: string; labels: string[]; incomplete: boolean }[];
}

async function storedThread(db: Db, threadId: string): Promise<StoredThread> {
  const [thread, messages] = await ask(db, threadRow(db, threadId), {
    stmt: db.prepare(`SELECT id, label_ids, attachments IS NULL AS incomplete FROM messages WHERE thread_id = ? AND ${ours(db)}`).bind(threadId),
    read: (rows) => rows.map((r) => ({ id: String(r.id), labels: JSON.parse(String(r.label_ids)) as string[], incomplete: Boolean(r.incomplete) })),
  });
  return { thread, messages };
}

const sameSet = (a: string[], b: string[]) => {
  const inA = new Set(a);
  return inA.size === new Set(b).size && b.every((x) => inA.has(x));
};

/** Whether these are the emails that are stored. Gmail never edits one in place; a changed draft gets a new id.
 * One stored before Tern kept attachments counts as different, so there is something new to write. */
const sameMessages = (stored: StoredThread, ids: string[]) =>
  !stored.messages.some((m) => m.incomplete) && ids.length === stored.messages.length && sameSet(stored.messages.map((m) => m.id), ids);

/** Gmail's copy of a thread, or null when it's gone from there. */
async function fetchThread(gmail: GmailClient, threadId: string, format?: "minimal"): Promise<GmailThread | null> {
  try {
    return await gmail.getThread(threadId, format);
  } catch (err) {
    if (err instanceof GmailError && err.status === 404) return null;
    throw err;
  }
}

/** Stores Gmail's copy of a thread, keeping a local snooze unless new mail arrived. Returns whether
 * anything stored changed, so a label change Tern already made (and applied locally) doesn't rewrite
 * the thread or wake the apps again. */
export async function refreshThread(gmail: GmailClient, db: Db, threadId: string): Promise<boolean> {
  const [thread, stored] = await Promise.all([fetchThread(gmail, threadId), storedThread(db, threadId)]);
  if (!thread) {
    if (stored.thread) await db.prepare(`DELETE FROM threads WHERE id = ? AND ${ours(db)}`).bind(threadId).run();
    return stored.thread !== null;
  }
  const messages = (thread.messages ?? []).map(parseGmailMessage);
  const existing = stored.thread;
  let snoozedUntil = existing?.snoozedUntil ?? null;
  const labels = new Set(messages.flatMap((m) => m.labelIds));
  if (snoozedUntil && labels.has("INBOX")) {
    // A reply landed in the inbox, so the snooze ends early, the way people expect.
    snoozedUntil = null;
    const snoozeLabel = (await listLabels(db)).find((l) => l.name === SNOOZE_LABEL_NAME);
    if (snoozeLabel && labels.has(snoozeLabel.id)) {
      await gmail.modifyThread(threadId, [], [snoozeLabel.id]);
      for (const m of messages) m.labelIds = m.labelIds.filter((l) => l !== snoozeLabel.id);
    }
  }
  const unchanged =
    existing && snoozedUntil === existing.snoozedUntil && sameSet(existing.labels, messages.flatMap((m) => m.labelIds)) && sameMessages(stored, messages.map((m) => m.id));
  if (unchanged) return false;
  await upsertThread(db, threadId, messages, snoozedUntil);
  return true;
}

/**
 * For a thread that only had labels change: asks Gmail for those alone, not for every email in it
 * again. Falls back to `refreshThread` when there turns out to be more to it.
 */
export async function refreshLabels(gmail: GmailClient, db: Db, threadId: string): Promise<boolean> {
  const [thread, stored] = await Promise.all([fetchThread(gmail, threadId, "minimal"), storedThread(db, threadId)]);
  const messages = (thread?.messages ?? []).map((m) => ({ id: m.id, labels: m.labelIds ?? [] }));
  const labels = [...new Set(messages.flatMap((m) => m.labels))];
  const endsSnooze = stored.thread?.snoozedUntil != null && labels.includes("INBOX");
  if (!thread || !stored.thread || endsSnooze || !sameMessages(stored, messages.map((m) => m.id))) return refreshThread(gmail, db, threadId);
  const before = stored.thread.labels;
  if (sameSet(before, labels)) return false;
  const known = new Map(stored.messages.map((m) => [m.id, m.labels]));
  await db.batch([
    relabel(db, threadId, labels.filter((l) => !before.includes(l)), before.filter((l) => !labels.includes(l))).stmt,
    ...messages
      .filter((m) => !sameSet(known.get(m.id)!, m.labels))
      .map((m) => db.prepare(`UPDATE messages SET label_ids = ? WHERE id = ? AND ${ours(db)}`).bind(JSON.stringify(m.labels), m.id)),
  ]);
  return true;
}

/** Set once every stored email has its list of attachments. */
export const ATTACHMENTS_FILLED_KEY = "attachments_filled_v1";
/** Gmail allows about 50 whole threads a minute, and people and sync come first. */
const FILLS_PER_RUN = 10;

/**
 * Looks up the attachments of mail stored before Tern kept them, newest first and a few threads each
 * time the schedule runs. Until a thread has been looked up, every read of it asks Gmail, and an app
 * that saves a month of mail reads hundreds in a row. Returns how many threads it looked up.
 */
export async function fillAttachments(db: Db, gmail: GmailClient, maxThreads: number): Promise<number> {
  const limit = Math.min(maxThreads, FILLS_PER_RUN);
  if (limit <= 0 || !(await getAccount(db))?.refresh_token || (await getSetting(db, ATTACHMENTS_FILLED_KEY))) return 0;
  const { results } = await db
    .prepare(
      `SELECT id FROM threads WHERE ${ours(db)} AND EXISTS (SELECT 1 FROM messages m WHERE m.thread_id = threads.id AND m.attachments IS NULL)
       ORDER BY last_message_at DESC LIMIT ?`,
    )
    .bind(limit)
    .all<{ id: string }>();
  if (!results.length) await setSetting(db, ATTACHMENTS_FILLED_KEY, "1");
  for (const { id } of results) await refreshThread(gmail, db, id);
  return results.length;
}

export interface SyncResult {
  queued: number;
  fetched: number;
  remaining: number;
  fullResync: boolean;
}

/**
 * One sync run. `maxThreads` is how many threads it may still fetch: less than a full run's worth
 * when an earlier round of the same Worker run has used part of the allowance.
 */
export async function syncGmail(env: Env, db: Db, gmail = new GmailClient(env, db), maxThreads = THREADS_PER_RUN): Promise<SyncResult> {
  const [account, settings] = await ask(db, accountRow(db), settingsFor(db, QUEUE_KEY, CATCH_UP_KEY));
  if (!account?.refresh_token) return { queued: 0, fetched: 0, remaining: 0, fullResync: false };
  gmail.use(account);

  const stored = settings[QUEUE_KEY];
  let queue = parseQueue(stored ?? null);
  /** How far this run followed Gmail's history. It's saved together with the queue, so no change falls between them. */
  let reached: string | null = null;
  const historyId = () => (reached === account.history_id ? null : reached);
  /** Threads that need fetching in full. The others in this run only had their labels changed. */
  const whole = new Set(queue);
  let fullResync = false;
  const before = queue.length;

  try {
    if (!account.history_id) {
      fullResync = true;
      const profile = await gmail.profile();
      await syncLabels(gmail, db);
      // Inbox and starred mail in full first, so those views are complete, then recent mail.
      const priority = await listThreadIds(gmail, PRIORITY_QUERY, PRIORITY_MAX_THREADS);
      const recent = await listThreadIds(gmail, RECENT_QUERY, RECENT_MAX_THREADS);
      queue = [...priority, ...queue, ...recent];
      for (const id of queue) whole.add(id);
      reached = profile.historyId;
      await setSetting(db, CATCH_UP_KEY, "1");
    } else {
      let pageToken: string | undefined;
      let latest = account.history_id;
      let pages = 0;
      try {
        do {
          const page = await gmail.listHistory(account.history_id, pageToken);
          for (const h of page.history ?? []) {
            const relabeled = [...(h.labelsAdded ?? []), ...(h.labelsRemoved ?? [])].map((x) => x.message.threadId);
            const mail = [...(h.messagesAdded ?? []), ...(h.messagesDeleted ?? [])].map((x) => x.message.threadId);
            // `messages` repeats the ones above. Any it alone names changed in a way Gmail doesn't say.
            const named = new Set([...relabeled, ...mail]);
            for (const m of h.messages ?? []) if (!named.has(m.threadId)) mail.push(m.threadId);
            for (const id of mail) whole.add(id);
            queue.push(...mail, ...relabeled);
          }
          if (page.historyId) latest = page.historyId;
          pageToken = page.nextPageToken;
          pages++;
        } while (pageToken && pages < 5);
      } catch (err) {
        // Gmail forgets history after about a week; start over from a fresh list.
        if (err instanceof GmailError && err.status === 404) {
          await db.prepare("UPDATE account SET history_id = NULL WHERE id = ?").bind(db.account).run();
          return syncGmail(env, db, gmail, maxThreads);
        }
        throw err;
      }
      reached = latest;

      // Accounts first synced with a 200-thread cap can be missing older inbox and starred
      // threads. Queue those once, ahead of everything else.
      if (!settings[CATCH_UP_KEY]) {
        const ids = await listThreadIds(gmail, PRIORITY_QUERY, PRIORITY_MAX_THREADS);
        const known = new Set((await getThreadRows(db, ids)).map((t) => t.id));
        const missed = ids.filter((id) => !known.has(id));
        for (const id of missed) whole.add(id);
        queue = [...missed, ...queue];
        await setSetting(db, CATCH_UP_KEY, "1");
      }
    }

    queue = [...new Set(queue)];
    const batch = queue.slice(0, Math.max(0, Math.min(maxThreads, THREADS_PER_RUN)));
    let changed = 0;
    for (let i = 0; i < batch.length; i += 5) {
      const results = await Promise.all(batch.slice(i, i + 5).map((id) => (whole.has(id) ? refreshThread : refreshLabels)(gmail, db, id)));
      changed += results.filter(Boolean).length;
    }
    queue = queue.slice(batch.length);
    await db.batch([
      ...queueWrite(db, queue, stored),
      ...(changed ? [storing(db, MAIL_CHANGED_KEY, String(Date.now()))] : []),
      db.prepare("UPDATE account SET last_sync_at = ?, last_sync_error = NULL, history_id = COALESCE(?, history_id) WHERE id = ?").bind(Date.now(), historyId(), db.account),
    ]);
    return { queued: queue.length - before + batch.length, fetched: batch.length, remaining: queue.length, fullResync };
  } catch (err) {
    await db.batch([
      ...queueWrite(db, queue, stored),
      db
        .prepare("UPDATE account SET last_sync_error = ?, history_id = COALESCE(?, history_id) WHERE id = ?")
        .bind(err instanceof Error ? err.message.slice(0, 500) : String(err), historyId(), db.account),
    ]);
    throw err;
  }
}
