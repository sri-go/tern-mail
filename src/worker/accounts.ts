import { randomToken, sha256 } from "./auth";
import type { Db } from "./db";
import { FIRST_ACCOUNT, forAccount, getAccount, getSetting, ours, setSetting, settingPrefix } from "./db";
import { exclusively } from "./lease";
import { MailboxError } from "./mailbox";

// Tern can hold several Gmail accounts of one person, who switches between them in the apps. Only the
// first one (ALLOWED_EMAIL) signs in to Tern, and a sign-in opens them all. The others are added from an
// app that is signed in, through a link that works once, so nobody else can put an account in this Tern,
// and having the password of an added account doesn't open it.

/** Each takes a share of the requests a scheduled run can make. */
export const MAX_ACCOUNTS = 5;
const LINK_MINUTES = 15;

export const accountIds = async (db: Db): Promise<number[]> =>
  (await db.prepare("SELECT id FROM account ORDER BY id").all<{ id: number }>()).results.map((r) => Number(r.id));

/** The account with this address, or null. */
export async function accountNamed(db: Db, email: string): Promise<number | null> {
  const row = await db.prepare("SELECT id FROM account WHERE lower(email) = ?").bind(email.toLowerCase()).first<{ id: number }>();
  return row ? Number(row.id) : null;
}

/** What a link is for: a new account, or signing in again to the one it names. */
export interface AccountLink {
  account: number | null;
}

const linkKey = async (token: string) => `account_link:${await sha256(token)}`;

/** Makes the link an app opens in a browser to add an account, or to sign in to `account` again. Only its hash is kept. */
export async function makeAccountLink(db: Db, account: number | null): Promise<string> {
  const first = forAccount(db, FIRST_ACCOUNT);
  const ids = await accountIds(first);
  if (account !== null && !ids.includes(account)) throw new MailboxError("That account is no longer in Tern.", 410);
  if (account === null && ids.length >= MAX_ACCOUNTS) throw new MailboxError(`Tern can hold ${MAX_ACCOUNTS} accounts. Remove one to add another.`, 409);
  // Ones that were never used.
  await first
    .prepare("DELETE FROM settings WHERE key LIKE 'account_link:%' AND json_extract(value, '$.expires') < ?")
    .bind(Date.now())
    .run();
  const token = randomToken();
  await setSetting(first, await linkKey(token), JSON.stringify({ account, expires: Date.now() + LINK_MINUTES * 60_000 }));
  return token;
}

/** What this link is for, or null if it's no longer good. `use` ends it. */
export async function readAccountLink(db: Db, token: string, use = false): Promise<AccountLink | null> {
  if (!/^[0-9a-f]{64}$/.test(token)) return null;
  const first = forAccount(db, FIRST_ACCOUNT);
  const key = await linkKey(token);
  const raw = await getSetting(first, key);
  if (!raw) return null;
  // Whoever deletes it is the one who used it.
  if (use && !(await first.prepare("DELETE FROM settings WHERE key = ?").bind(key).run()).meta.changes) return null;
  const { account, expires } = JSON.parse(raw) as AccountLink & { expires: number };
  return expires < Date.now() ? null : { account };
}

/** Stores what Google gave for an account, adding the account if it's new. Returns its id. */
export async function saveAccount(db: Db, email: string, tokens: { refresh_token?: string; access_token: string; expires_in?: number }): Promise<number> {
  await db
    .prepare(
      `INSERT INTO account (email, refresh_token, access_token, access_expires_at) VALUES (?, ?, ?, ?)
       ON CONFLICT (email) DO UPDATE SET refresh_token = COALESCE(excluded.refresh_token, refresh_token),
         access_token = excluded.access_token, access_expires_at = excluded.access_expires_at, last_sync_error = NULL`,
    )
    .bind(email, tokens.refresh_token ?? null, tokens.access_token, Date.now() + (tokens.expires_in ?? 3600) * 1000)
    .run();
  return (await accountNamed(db, email))!;
}

/** Their emails go with them. */
const THREADS_AT_ONCE = 200;

/**
 * Takes an added account out of Tern: its copy of the mail, its drafts, its settings and Google's
 * permission. Nothing in Gmail itself changes. Not for an agent: only the apps' API calls it.
 */
export async function removeAccount(db: Db, fetchImpl: typeof fetch = (input, init) => fetch(input, init)): Promise<void> {
  if (db.account === FIRST_ACCOUNT) throw new MailboxError("This is the account you sign in to Tern with, so it can't be removed.", 409);
  const account = await getAccount(db);
  if (!account) throw new MailboxError("That account is no longer in Tern.", 410);
  // In sync's turn, as a sync still running would put mail back.
  const ran = await exclusively(db, "sync", async (round) => {
    if (round) return;
    await db.batch([
      db.prepare(
        `DELETE FROM draft_attachment_chunks WHERE attachment_id IN
           (SELECT a.id FROM draft_attachments a JOIN drafts d ON d.id = a.draft_id WHERE ${ours(db, "d")})`,
      ),
      db.prepare(`DELETE FROM draft_attachments WHERE draft_id IN (SELECT id FROM drafts WHERE ${ours(db)})`),
      ...["drafts", "actions", "lessons", "replies", "labels", "senders"].map((table) => db.prepare(`DELETE FROM ${table} WHERE ${ours(db)}`)),
      db.prepare(`DELETE FROM opens WHERE message_id IN (SELECT id FROM messages WHERE ${ours(db)})`),
    ]);
    for (;;) {
      const gone = await db.prepare(`DELETE FROM threads WHERE id IN (SELECT id FROM threads WHERE ${ours(db)} LIMIT ${THREADS_AT_ONCE})`).run();
      if (!gone.meta.changes) break;
    }
    // Last, so a removal that was cut off can be asked for again. The settings hold the turn itself.
    await db.batch([
      db.prepare("DELETE FROM account WHERE id = ?").bind(db.account),
      db.prepare("DELETE FROM settings WHERE substr(key, 1, ?) = ?").bind(settingPrefix(db).length, settingPrefix(db)),
    ]);
  });
  if (!ran) throw new MailboxError("Tern is getting this account's mail right now. Try again in a minute.", 409);
  const token = account.refresh_token;
  if (!token) return;
  // It's out of Tern either way. Google also lists it at myaccount.google.com, under third-party access.
  await fetchImpl("https://oauth2.googleapis.com/revoke", {
    method: "POST",
    headers: { "content-type": "application/x-www-form-urlencoded" },
    body: new URLSearchParams({ token }),
  }).catch((err) => console.warn("couldn't give back Google's permission", err));
}
