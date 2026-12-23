import type { SortLesson, ThreadSummary, SortCategory } from "../shared/types";
import { gmailTab } from "./categories";
import type { Ask, Db, Stmt } from "./db";
import { askOne } from "./db";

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
  stmt: db.prepare("SELECT * FROM lessons ORDER BY created_at DESC LIMIT ?").bind(limit),
  read: (rows) => rows.map(rowToLesson),
});

/** What the person said about this very thread. */
export const lessonOn = (db: Db, threadId: string): Ask<Lesson | null> => ({
  stmt: db.prepare("SELECT * FROM lessons WHERE thread_id = ?").bind(threadId),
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
    .prepare("INSERT OR REPLACE INTO lessons (thread_id, created_at, category, from_name, from_email, subject, gmail_tab) VALUES (?, ?, ?, ?, ?, ?, ?)")
    .bind(l.threadId, l.createdAt, l.category, l.fromName, l.fromEmail, l.subject, l.gmailTab);

export const forgettingLesson = (db: Db, threadId: string): Stmt => db.prepare("DELETE FROM lessons WHERE thread_id = ?").bind(threadId);

const domain = (email: string) => email.slice(email.lastIndexOf("@") + 1);

/** The lessons to show the AI with an email: those from its sender first, then from its domain, then the newest. */
export function lessonsAbout(lessons: Lesson[], fromEmail: string): Lesson[] {
  const from = fromEmail.toLowerCase();
  const closeness = (l: Lesson) => (l.fromEmail === from ? 2 : domain(l.fromEmail) === domain(from) ? 1 : 0);
  return [...lessons].sort((a, b) => closeness(b) - closeness(a) || b.createdAt - a.createdAt).slice(0, SHOWN);
}
