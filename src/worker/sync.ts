import type { Db } from "./db";
import { getAccount, getSetting, getThreadRow, listLabels, setSetting, SNOOZE_LABEL_NAME, upsertLabel, upsertThread } from "./db";
import type { Env } from "./env";
import { GmailClient, GmailError } from "./gmail";
import { parseGmailMessage } from "./mime";

/**
 * Cloudflare limits how many outbound requests one Worker run can make, so sync works
 * through a queue of thread ids, a few dozen per run, and picks up where it left off.
 */
export const THREADS_PER_RUN = 35;
const INITIAL_QUERY = "in:inbox OR is:starred OR newer_than:14d";
const INITIAL_MAX_THREADS = 200;
const QUEUE_KEY = "sync_queue";

async function readQueue(db: Db): Promise<string[]> {
  const raw = await getSetting(db, QUEUE_KEY);
  try {
    return raw ? (JSON.parse(raw) as string[]) : [];
  } catch {
    return [];
  }
}

async function writeQueue(db: Db, ids: string[]) {
  await setSetting(db, QUEUE_KEY, JSON.stringify([...new Set(ids)]));
}

export async function syncLabels(gmail: GmailClient, db: Db) {
  for (const l of await gmail.listLabels()) {
    await upsertLabel(db, { id: l.id, name: l.name, type: l.type === "system" ? "system" : "user" });
  }
}

/** Fetches one thread from Gmail and stores it, keeping a local snooze unless new mail arrived. */
export async function refreshThread(gmail: GmailClient, db: Db, threadId: string) {
  let thread;
  try {
    thread = await gmail.getThread(threadId);
  } catch (err) {
    if (err instanceof GmailError && err.status === 404) {
      await db.prepare("DELETE FROM threads WHERE id = ?").bind(threadId).run();
      return;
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
  await upsertThread(db, threadId, messages, snoozedUntil);
}

export interface SyncResult {
  queued: number;
  fetched: number;
  remaining: number;
  fullResync: boolean;
}

export async function syncGmail(env: Env, db: Db, gmail = new GmailClient(env, db)): Promise<SyncResult> {
  const account = await getAccount(db);
  if (!account?.refresh_token) return { queued: 0, fetched: 0, remaining: 0, fullResync: false };

  let queue = await readQueue(db);
  let fullResync = false;
  const before = queue.length;

  try {
    if (!account.history_id) {
      fullResync = true;
      const profile = await gmail.profile();
      await syncLabels(gmail, db);
      let pageToken: string | undefined;
      const ids: string[] = [];
      do {
        const page = await gmail.listThreads(INITIAL_QUERY, 100, pageToken);
        ids.push(...(page.threads ?? []).map((t) => t.id));
        pageToken = page.nextPageToken;
      } while (pageToken && ids.length < INITIAL_MAX_THREADS);
      queue = [...queue, ...ids];
      await db.prepare("UPDATE account SET history_id = ? WHERE id = 1").bind(profile.historyId).run();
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
          return syncGmail(env, db, gmail);
        }
        throw err;
      }
      await db.prepare("UPDATE account SET history_id = ? WHERE id = 1").bind(latest).run();
    }

    queue = [...new Set(queue)];
    const batch = queue.slice(0, THREADS_PER_RUN);
    for (let i = 0; i < batch.length; i += 5) {
      await Promise.all(batch.slice(i, i + 5).map((id) => refreshThread(gmail, db, id)));
    }
    queue = queue.slice(batch.length);
    await writeQueue(db, queue);
    await db.prepare("UPDATE account SET last_sync_at = ?, last_sync_error = NULL WHERE id = 1").bind(Date.now()).run();
    return { queued: queue.length - before + batch.length, fetched: batch.length, remaining: queue.length, fullResync };
  } catch (err) {
    await writeQueue(db, queue);
    await db
      .prepare("UPDATE account SET last_sync_error = ? WHERE id = 1")
      .bind(err instanceof Error ? err.message.slice(0, 500) : String(err))
      .run();
    throw err;
  }
}
