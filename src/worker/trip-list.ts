import type { ThreadSummary } from "../shared/types";
import type { Ask, Db } from "./db";
import { getAccount, getSetting, getThreadRows, json, MAILBOX_WHERE, ours, rowToThread, setSetting, THREAD_COLUMNS, tripNotices } from "./db";
import type { GmailClient } from "./gmail";
import { READ_ALL, readOlder } from "./older-mail";
import { listThreadIds, MAIL_CHANGED_KEY, refreshThread } from "./sync";
import { mayTrip, tripNoticeIn, type TripNotice } from "./trip-reader";
import { type DatedTripNotice, TRIP_NOTICE_DAYS } from "./trips";

// Where the notices in trip-reader.ts are kept, and how trips booked before Tern had the mail are found.

const since = () => Date.now() - TRIP_NOTICE_DAYS * 86_400_000;

/** Every notice that can still matter, oldest first. */
export const tripNoticesSince = (db: Db): Ask<DatedTripNotice[]> => ({
  stmt: db.prepare(`SELECT thread_id, date, notice FROM trip_notices WHERE ${ours(db)} AND date >= ? ORDER BY date, message_id`).bind(since()),
  read: (rows) => rows.map((r) => ({ ...(JSON.parse(String(r.notice)) as TripNotice), threadId: String(r.thread_id), date: Number(r.date) })),
});

/** The emails those came from, unless they've been put in the trash. */
export const tripThreads = (db: Db): Ask<Map<string, ThreadSummary>> => ({
  stmt: db
    .prepare(`SELECT ${THREAD_COLUMNS} FROM threads WHERE id IN (SELECT thread_id FROM trip_notices WHERE ${ours(db)} AND date >= ?) AND ${ours(db)} AND ${MAILBOX_WHERE.all}`)
    .bind(since()),
  read: (rows) => new Map(rows.map((r) => [String(r.id), rowToThread(r)])),
});

/** Raise the number when the rules change, so stored mail is read again. */
export const TRIPS_READ_KEY = "trips_read_v1";

/** Reads the trips out of mail stored before Tern did that. */
export const readOlderTrips = (db: Db): Promise<number> =>
  readOlder(db, { key: TRIPS_READ_KEY, since: since(), may: mayTrip, read: (m) => tripNotices(db, m, tripNoticeIn(m)) });

/** The threads still to fetch from the search below, or `READ_ALL`. */
export const TRIPS_FOUND_KEY = "trips_found_v1";

/** Trips are booked months ahead, and Tern holds little mail older than two weeks. */
export const TRIP_QUERY =
  "newer_than:330d -in:sent -in:chats -category:promotions -category:social {" +
  [
    "itinerary",
    "eticket",
    '"e-ticket"',
    '"flight receipt"',
    '"trip confirmation"',
    '"flight confirmation"',
    '"booking confirmation"',
    '"reservation confirmed"',
    '"reservation confirmation"',
    '"hotel confirmation"',
    '"your confirmation"',
    '"confirmed: your"',
    '"you\'re going to"',
    '"change is confirmed"',
    '"trip cancellation"',
    '"flight canceled"',
    '"reservation canceled"',
  ]
    .map((words) => `subject:${words}`)
    .join(" ") +
  "}";
const MAX_THREADS = 100;
/** Gmail allows about 50 whole threads a minute, and people and sync come first. */
const FETCHES_PER_RUN = 10;

/**
 * Looks once in Gmail for trips booked before Tern had the mail, and stores those emails like any
 * other, newest first and a few each time the schedule runs. Returns how many it fetched.
 */
export async function findOlderTrips(db: Db, gmail: GmailClient, maxThreads: number): Promise<number> {
  const limit = Math.min(maxThreads, FETCHES_PER_RUN);
  const left = await getSetting(db, TRIPS_FOUND_KEY);
  if (limit <= 0 || left === READ_ALL || !(await getAccount(db))?.refresh_token) return 0;
  let queue: string[];
  if (left == null) {
    const ids = await listThreadIds(gmail, TRIP_QUERY, MAX_THREADS);
    // What Tern already has is read where it is.
    const known = new Set((await getThreadRows(db, ids)).map((t) => t.id));
    queue = ids.filter((id) => !known.has(id));
  } else queue = json<string[]>(left, []);
  const now = queue.slice(0, limit);
  for (const id of now) await refreshThread(gmail, db, id);
  queue = queue.slice(limit);
  await setSetting(db, TRIPS_FOUND_KEY, queue.length ? JSON.stringify(queue) : READ_ALL);
  if (now.length) await setSetting(db, MAIL_CHANGED_KEY, String(Date.now()));
  return now.length;
}
