import type { SortLesson, ThreadSummary, SortCategory } from "../shared/types";
import { gmailTab } from "./categories";
import type { Ask, Db, Stmt } from "./db";
import { askOne, ours } from "./db";

/**
 * What the person taught the sorter: each time they change an email's category in Tern, who wrote it,
 * its subject and the category they chose. The sorter shows the AI those that bear on the email it's
 * asking about. Only the person teaches it. An agent's labels don't count, so mail that talks an agent
 * into something can't change how later mail is sorted.
 */
export interface Lesson extends SortLesson {
  gmailTab: string | null;
}

/** The most the sorter reads, newest first. */
const KEPT = 500;
/** The most it shows the AI with one email. */
const SHOWN = 20;

const rowToLesson = (r: Record<string, unknown>): Lesson => ({
  threadId: String(r.thread_id),
  createdAt: Number(r.created_at),
  category: String(r.category) as SortCategory,
  fromName: String(r.from_name),
  fromEmail: String(r.from_email),
  subject: String(r.subject),
  gmailTab: r.gmail_tab == null ? null : String(r.gmail_tab),
});

export const lessonsFor = (db: Db, limit = KEPT): Ask<Lesson[]> => ({
  stmt: db.prepare(`SELECT * FROM lessons WHERE ${ours(db)} ORDER BY created_at DESC LIMIT ?`).bind(limit),
  read: (rows) => rows.map(rowToLesson),
});

/** What the person said about this very thread. */
export const lessonOn = (db: Db, threadId: string): Ask<Lesson | null> => ({
  stmt: db.prepare(`SELECT * FROM lessons WHERE thread_id = ? AND ${ours(db)}`).bind(threadId),
  read: ([r]) => (r ? rowToLesson(r) : null),
});

export const getLessons = (db: Db): Promise<Lesson[]> => askOne(db, lessonsFor(db));

export const lessonFrom = (thread: ThreadSummary, category: SortCategory): Lesson => ({
  threadId: thread.id,
  createdAt: Date.now(),
  category,
  fromName: thread.fromName.slice(0, 100),
  fromEmail: thread.fromEmail.toLowerCase(),
  subject: thread.subject.slice(0, 200),
  gmailTab: gmailTab(thread.labels),
});

export const savingLesson = (db: Db, l: Lesson): Stmt =>
  db
    .prepare(`INSERT OR REPLACE INTO lessons (thread_id, created_at, category, from_name, from_email, subject, gmail_tab, account_id) VALUES (?, ?, ?, ?, ?, ?, ?, ${db.account})`)
    .bind(l.threadId, l.createdAt, l.category, l.fromName, l.fromEmail, l.subject, l.gmailTab);

export const forgettingLesson = (db: Db, threadId: string): Stmt => db.prepare(`DELETE FROM lessons WHERE thread_id = ? AND ${ours(db)}`).bind(threadId);

/** Where anyone can have an address, so two addresses there say nothing about each other. */
const SHARED = new Set(["gmail.com", "googlemail.com", "icloud.com", "me.com", "outlook.com", "hotmail.com", "live.com", "msn.com", "yahoo.com", "aol.com", "proton.me", "protonmail.com"]);

/** Whose mail it is: shop.com for deals@news.shop.com, and the whole address where many share a domain. */
export function owner(email: string): string {
  const parts = email.slice(email.lastIndexOf("@") + 1).split(".");
  // shop.co.uk has three parts to its name.
  const name = parts.slice(parts.length > 2 && parts.at(-1)!.length === 2 && parts.at(-2)!.length <= 3 ? -3 : -2).join(".");
  return SHARED.has(name) ? email : name;
}

/**
 * The lessons to show the AI with an email: those from its sender, then from others at the same place.
 * Not the rest. Shown those, the AI drew rules from them and moved mail they had nothing to do with,
 * and this way no sender or subject goes to an AI company with somebody else's mail.
 */
export function lessonsAbout(lessons: Lesson[], fromEmail: string): Lesson[] {
  const from = fromEmail.toLowerCase();
  const same = (l: Lesson) => Number(l.fromEmail === from);
  return lessons
    .filter((l) => owner(l.fromEmail) === owner(from))
    .sort((a, b) => same(b) - same(a) || b.createdAt - a.createdAt)
    .slice(0, SHOWN);
}
