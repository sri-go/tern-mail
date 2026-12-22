import type { Db } from "./db";
import { getAccount, getSetting, getThreadRow, getThreadRows, listLabels, setSetting, SNOOZE_LABEL_NAME, upsertLabel, upsertThread } from "./db";
import type { Env } from "./env";
import { GmailClient, GmailError } from "./gmail";
import { parseGmailMessage, type ParsedMessage } from "./mime";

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
async function writeQueue(db: Db, ids: string[], stored: string | null) {
  const next = JSON.stringify([...new Set(ids)]);
  if (next !== (stored ?? "[]")) await setSetting(db, QUEUE_KEY, next);
}

/** Thread ids matching a Gmail search, newest first, up to `max` (500 a page, Gmail's largest). */
async function listThreadIds(gmail: GmailClient, q: string, max: number): Promise<string[]> {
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

/** Fetches one thread from Gmail and stores it, keeping a local snooze unless new mail arrived. */
/** Stores Gmail's copy of a thread. Returns whether anything stored changed, so a label change
 * Tern already made (and applied locally) doesn't rewrite the thread or wake the apps again. */
export async function refreshThread(gmail: GmailClient, db: Db, threadId: string): Promise<boolean> {
  let thread;
  try {
    thread = await gmail.getThread(threadId);
  } catch (err) {
    if (err instanceof GmailError && err.status === 404) {
      const gone = await db.prepare("DELETE FROM threads WHERE id = ?").bind(threadId).run();
      return (gone.meta?.changes ?? 1) > 0;
    }
    throw err;
  }
  const messages = (thread.messages ?? []).map(parseGmailMessage);
  const existing = await getThreadRow(db, threadId);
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
  if (existing && snoozedUntil === existing.snoozedUntil && (await unchanged(db, threadId, messages, existing.labels))) {
    return false;
  }
  await upsertThread(db, threadId, messages, snoozedUntil);
  return true;
}

/** Same messages (Gmail never edits a message in place; a changed draft gets a new id) and the
 * same thread labels as stored. */
async function unchanged(db: Db, threadId: string, messages: ParsedMessage[], storedLabels: string[]) {
  const labels = new Set(messages.flatMap((m) => m.labelIds));
  if (labels.size !== new Set(storedLabels).size || storedLabels.some((l) => !labels.has(l))) return false;
  const stored = await db.prepare("SELECT id, attachments IS NULL AS incomplete FROM messages WHERE thread_id = ?").bind(threadId).all<{ id: string; incomplete: number }>();
  // Stored before Tern kept attachments, so there is something new to write.
  if (stored.results.some((r) => r.incomplete)) return false;
  const ids = new Set(stored.results.map((r) => r.id));
  return ids.size === messages.length && messages.every((m) => ids.has(m.id));
}

/** Set once every stored email has its list of attachments. */
const ATTACHMENTS_FILLED_KEY = "attachments_filled_v1";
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
      `SELECT id FROM threads WHERE EXISTS (SELECT 1 FROM messages m WHERE m.thread_id = threads.id AND m.attachments IS NULL)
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
  const account = await getAccount(db);
  if (!account?.refresh_token) return { queued: 0, fetched: 0, remaining: 0, fullResync: false };

  const stored = await getSetting(db, QUEUE_KEY);
  let queue = parseQueue(stored);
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
      await db.prepare("UPDATE account SET history_id = ? WHERE id = 1").bind(profile.historyId).run();
      await setSetting(db, CATCH_UP_KEY, "1");
    } else {
      let pageToken: string | undefined;
      let latest = account.history_id;
      let pages = 0;
      try {
        do {
          const page = await gmail.listHistory(account.history_id, pageToken);
          for (const h of page.history ?? []) {
            const touched = [
              ...(h.messages ?? []),
              ...(h.messagesAdded ?? []).map((x) => x.message),
              ...(h.messagesDeleted ?? []).map((x) => x.message),
              ...(h.labelsAdded ?? []).map((x) => x.message),
              ...(h.labelsRemoved ?? []).map((x) => x.message),
            ];
            queue.push(...touched.map((m) => m.threadId));
          }
          if (page.historyId) latest = page.historyId;
          pageToken = page.nextPageToken;
          pages++;
        } while (pageToken && pages < 5);
      } catch (err) {
        // Gmail forgets history after about a week; start over from a fresh list.
        if (err instanceof GmailError && err.status === 404) {
          await db.prepare("UPDATE account SET history_id = NULL WHERE id = 1").run();
          return syncGmail(env, db, gmail, maxThreads);
        }
        throw err;
      }
      if (latest !== account.history_id) {
        await db.prepare("UPDATE account SET history_id = ? WHERE id = 1").bind(latest).run();
      }

      // Accounts first synced with a 200-thread cap can be missing older inbox and starred
      // threads. Queue those once, ahead of everything else.
      if (!(await getSetting(db, CATCH_UP_KEY))) {
        const ids = await listThreadIds(gmail, PRIORITY_QUERY, PRIORITY_MAX_THREADS);
        const known = new Set((await getThreadRows(db, ids)).map((t) => t.id));
        queue = [...ids.filter((id) => !known.has(id)), ...queue];
        await setSetting(db, CATCH_UP_KEY, "1");
      }
    }

    queue = [...new Set(queue)];
    const batch = queue.slice(0, Math.max(0, Math.min(maxThreads, THREADS_PER_RUN)));
    let changed = 0;
    for (let i = 0; i < batch.length; i += 5) {
      const results = await Promise.all(batch.slice(i, i + 5).map((id) => refreshThread(gmail, db, id)));
      changed += results.filter(Boolean).length;
    }
    queue = queue.slice(batch.length);
    await writeQueue(db, queue, stored);
    if (changed) await setSetting(db, MAIL_CHANGED_KEY, String(Date.now()));
    await db.prepare("UPDATE account SET last_sync_at = ?, last_sync_error = NULL WHERE id = 1").bind(Date.now()).run();
    return { queued: queue.length - before + batch.length, fetched: batch.length, remaining: queue.length, fullResync };
  } catch (err) {
    await writeQueue(db, queue, stored);
    await db
      .prepare("UPDATE account SET last_sync_error = ? WHERE id = 1")
      .bind(err instanceof Error ? err.message.slice(0, 500) : String(err))
      .run();
    throw err;
  }
}
