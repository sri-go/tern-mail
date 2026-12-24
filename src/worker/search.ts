import type { ThreadSummary } from "../shared/types";
import type { Db } from "./db";
import { getAccount, getThreadRows, listThreads } from "./db";
import type { Env } from "./env";
import { isDemo } from "./env";
import { GmailClient } from "./gmail";
import { MailboxError } from "./mailbox";
import { parseQuery } from "./query";
import { refreshThread } from "./sync";

/** How many threads one search may copy in from Gmail, to stay within Cloudflare's per-request limits. */
export const GMAIL_FETCH_PER_SEARCH = 15;

/**
 * Searches Tern's copy of your mail and Gmail together. Gmail covers mail Tern never synced and the
 * few operators that Tern's copy can't answer (query.ts). Threads Gmail finds that Tern lacks are
 * fetched and stored, so they open like any other. If Gmail can't be reached, the local results
 * still come back, unless only Gmail could have answered.
 */
export async function searchMail(env: Env, db: Db, query: string, limit: number, gmail?: GmailClient): Promise<ThreadSummary[]> {
  const searchLocal = () => listThreads(db, { mailbox: "all", query, limit });
  const account = isDemo(env) ? null : await getAccount(db);
  if (!account?.refresh_token) return searchLocal();

  // Gmail looks while Tern reads its own copy, so a search waits for the slower one, not for both.
  const client = gmail ?? new GmailClient(env, db);
  client.use(account);
  const listing = client.listThreads(query, Math.min(limit, 50));
  listing.catch(() => {}); // handled below; this keeps an early failure from going unhandled
  const local = await searchLocal();

  let remote: ThreadSummary[];
  try {
    const ids = ((await listing).threads ?? []).map((t) => t.id);
    remote = await bringIn(client, db, ids, GMAIL_FETCH_PER_SEARCH);
  } catch (err) {
    const { unsupported } = parseQuery(query);
    if (unsupported.length) throw new MailboxError(`Gmail didn't answer, and only Gmail can search by ${unsupported.join(", ")}`, 503);
    console.warn("Gmail search failed; showing local results", err);
    return local;
  }

  const byId = new Map([...local, ...remote].map((t) => [t.id, t]));
  return [...byId.values()].sort((a, b) => b.lastMessageAt - a.lastMessageAt).slice(0, limit);
}

/** The threads with these ids that Tern has, after fetching up to `max` that it lacks. */
export async function bringIn(gmail: GmailClient, db: Db, ids: string[], max: number): Promise<ThreadSummary[]> {
  const stored = await getThreadRows(db, ids);
  const known = new Set(stored.map((t) => t.id));
  const missing = ids.filter((id) => !known.has(id)).slice(0, max);
  for (let i = 0; i < missing.length; i += 5) {
    await Promise.all(missing.slice(i, i + 5).map((id) => refreshThread(gmail, db, id)));
  }
  return [...stored, ...(await getThreadRows(db, missing))];
}
