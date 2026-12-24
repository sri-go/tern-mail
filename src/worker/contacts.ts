import type { Contact } from "../shared/types";
import type { Db } from "./db";
import { getAccount, ours } from "./db";
import { parseAddressList } from "./mime";

/** How far back to look, and how many people the apps keep for completing addresses. */
const MESSAGES = 3000;
const MAX_CONTACTS = 1000;
const HALF_LIFE_MS = 90 * 24 * 60 * 60 * 1000;
/** Senders nobody writes back to. */
const AUTOMATED = /^(no[-_.]?reply|do[-_.]?not[-_.]?reply|mailer-daemon|postmaster|bounces?)\b|[-_.+]no[-_.]?reply@/i;

/**
 * Everyone in Tern's copy of the mail, for completing addresses. People you've written to come
 * first, most and latest first; then everyone else, by when they last turned up.
 */
export async function listContacts(db: Db, now = Date.now()): Promise<Contact[]> {
  const me = ((await getAccount(db))?.email ?? "").toLowerCase();
  // Bcc is stored after the body, so it's read only from your own mail, the only mail that has it.
  const { results } = await db
    .prepare(
      `SELECT from_name, from_email, to_addrs, cc_addrs, date, CASE WHEN from_email = ? THEN bcc_addrs ELSE '' END AS bcc
       FROM messages WHERE ${ours(db)} ORDER BY date DESC LIMIT ${MESSAGES}`,
    )
    .bind(me)
    .all<{ from_name: string; from_email: string; to_addrs: string; cc_addrs: string; date: number; bcc: string }>();
  const people = new Map<string, { name: string; ownName: boolean; wrote: number; lastSeen: number }>();
  const meet = (email: string, name: string, date: number, own: boolean) => {
    if (!email.includes("@") || AUTOMATED.test(email)) return undefined;
    let p = people.get(email);
    if (!p) people.set(email, (p = { name: "", ownName: false, wrote: 0, lastSeen: date }));
    // What someone calls themselves beats what others have them down as.
    if (name && name.toLowerCase() !== email && (!p.name || (own && !p.ownName))) {
      p.name = name;
      p.ownName = own;
    }
    return p;
  };
  for (const m of results) {
    const mine = m.from_email.toLowerCase() === me;
    if (!mine) meet(m.from_email.toLowerCase(), m.from_name, m.date, true);
    for (const a of parseAddressList([m.to_addrs, m.cc_addrs, m.bcc].filter(Boolean).join(", "))) {
      const p = meet(a.email, a.name, m.date, false);
      if (p && mine) p.wrote += 0.5 ** (Math.max(0, now - m.date) / HALF_LIFE_MS);
    }
  }
  return [...people]
    .sort(([, a], [, b]) => b.wrote - a.wrote || b.lastSeen - a.lastSeen)
    .slice(0, MAX_CONTACTS)
    .map(([email, p]) => ({ name: p.name, email }));
}
