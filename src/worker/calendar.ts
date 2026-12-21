import type { CalendarEvent, CalendarReply, CalendarResponse } from "../shared/types";
import type { Db } from "./db";
import { getSetting, setSetting } from "./db";
import { demoCalendar } from "./demo";
import type { Env } from "./env";
import { isDemo } from "./env";
import { GmailClient, GmailError } from "./gmail";

// The person's Google Calendar, read-only and fetched live: nothing is stored, so there is nothing to
// sync. It has its own Google permission, asked for only once the person connects their calendar, so
// a Tern used for mail alone never asks for it and its sign-in never depends on it.

const API = "https://www.googleapis.com/calendar/v3";
export const CALENDAR_SCOPE = "https://www.googleapis.com/auth/calendar.readonly";
/** What Google allowed at the last sign-in. */
const SCOPES_KEY = "google_scopes";

const DAY = 86_400_000;
/** The longest stretch one request can ask for: a month's grid of weeks. */
export const MAX_DAYS = 42;
/** Each calendar is at least one request, and Cloudflare limits how many one run can make. */
const MAX_CALENDARS = 25;
/** Google can split even a short list over pages. */
const MAX_PAGES = 5;

const EVENT_FIELDS =
  "nextPageToken,items(id,status,summary,description,location,start,end,hangoutLink,conferenceData(entryPoints(entryPointType,uri)),htmlLink,eventType,organizer(email,displayName),attendees(email,displayName,self,resource,responseStatus))";

export async function saveGrantedScopes(db: Db, scope: string) {
  await setSetting(db, SCOPES_KEY, scope);
}

/** Whether the person has connected their calendar. Later sign-ins then ask for it again, as each one replaces the last. */
export async function calendarAllowed(db: Db): Promise<boolean> {
  return ((await getSetting(db, SCOPES_KEY)) ?? "").split(" ").includes(CALENDAR_SCOPE);
}

interface GoogleCalendar {
  id: string;
  summary?: string;
  summaryOverride?: string;
  backgroundColor?: string;
  selected?: boolean;
  primary?: boolean;
}

interface GoogleTime {
  dateTime?: string;
  date?: string;
}

export interface GoogleEvent {
  id: string;
  status?: string;
  summary?: string;
  description?: string;
  location?: string;
  start?: GoogleTime;
  end?: GoogleTime;
  hangoutLink?: string;
  conferenceData?: { entryPoints?: { entryPointType?: string; uri?: string }[] };
  htmlLink?: string;
  eventType?: string;
  organizer?: { email?: string; displayName?: string };
  attendees?: { email?: string; displayName?: string; self?: boolean; resource?: boolean; responseStatus?: string }[];
}

/** Events between two times, across the calendars ticked in Google Calendar. All-day events a day either side can come too: only the app knows which day it is where the person is. */
export async function readCalendar(env: Env, db: Db, from: number, to: number, client = new GmailClient(env, db)): Promise<CalendarReply> {
  if (isDemo(env)) return reply("connected", { events: demoCalendar(from, to) });
  if (!(await calendarAllowed(db))) return reply("not_connected");
  try {
    const listed = await pages<GoogleCalendar>(client, "/users/me/calendarList", { maxResults: "250" });
    const calendars = listed
      .filter((c) => c.selected || c.primary)
      .sort((a, b) => Number(b.primary ?? false) - Number(a.primary ?? false));
    const asked = calendars.slice(0, MAX_CALENDARS);
    const range = { timeMin: new Date(from - DAY).toISOString(), timeMax: new Date(to + DAY).toISOString() };
    const answers = await Promise.allSettled(
      asked.map((c) =>
        pages<GoogleEvent>(client, `/calendars/${encodeURIComponent(c.id)}/events`, { ...range, singleEvents: "true", maxResults: "2500", fields: EVENT_FIELDS }),
      ),
    );
    const failures = answers.filter((a) => a.status === "rejected");
    if (failures.length && failures.length === answers.length) throw failures[0]!.reason;
    const events: CalendarEvent[] = [];
    const unavailable = calendars.slice(MAX_CALENDARS).map(nameOf);
    answers.forEach((answer, i) => {
      const calendar = asked[i]!;
      if (answer.status === "rejected") {
        console.error("reading a calendar failed", answer.reason);
        unavailable.push(nameOf(calendar));
        return;
      }
      for (const item of answer.value) {
        const event = toEvent(item, calendar);
        if (event && (event.start === null || (event.start < to && (event.end ?? event.start) >= from))) events.push(event);
      }
    });
    return reply("connected", { events: events.sort((a, b) => startOf(a) - startOf(b)), unavailable });
  } catch (err) {
    if (!(err instanceof GmailError)) throw err;
    // Signing in again through "Connect" also mends a sign-in that Google has expired.
    if (err.status === 401 || (err.status === 403 && /insufficientPermissions|ACCESS_TOKEN_SCOPE_INSUFFICIENT/.test(err.detail))) return reply("not_connected");
    if (err.status === 403 && /accessNotConfigured|SERVICE_DISABLED/.test(err.detail)) return reply("api_off", { setupUrl: setupUrl(env) });
    throw err;
  }
}

function reply(status: CalendarReply["status"], rest: Partial<CalendarReply> = {}): CalendarReply {
  return { status, events: [], unavailable: [], setupUrl: null, ...rest };
}

async function pages<T>(client: GmailClient, path: string, params: Record<string, string>): Promise<T[]> {
  const items: T[] = [];
  let pageToken: string | undefined;
  for (let page = 0; page < MAX_PAGES; page++) {
    const query = new URLSearchParams(pageToken ? { ...params, pageToken } : params);
    const res = await client.read<{ items?: T[]; nextPageToken?: string }>(API, `${path}?${query}`);
    items.push(...(res.items ?? []));
    pageToken = res.nextPageToken;
    if (!pageToken) return items;
  }
  throw new Error(`${path.split("/")[1]} has more pages than Tern reads`);
}

const nameOf = (c: GoogleCalendar) => c.summaryOverride || c.summary || c.id;

const startOf = (e: CalendarEvent) => e.start ?? Date.parse(e.startDate!);

/** The Calendar API's page in the console, for the project the client id belongs to: its number comes first in the id. */
function setupUrl(env: Env): string {
  const project = env.GOOGLE_CLIENT_ID?.match(/^\d+/)?.[0];
  return `https://console.cloud.google.com/apis/library/calendar-json.googleapis.com${project ? `?project=${project}` : ""}`;
}

/** Event links come from whoever made the event, so only web addresses pass. */
function https(url: string | undefined): string | null {
  try {
    return url && new URL(url).protocol === "https:" ? url : null;
  } catch {
    return null;
  }
}

const RESPONSES: CalendarResponse[] = ["accepted", "declined", "tentative", "needsAction"];
const responseOf = (value: string | undefined): CalendarResponse => RESPONSES.find((r) => r === value) ?? "needsAction";

export function toEvent(item: GoogleEvent, calendar: GoogleCalendar): CalendarEvent | null {
  // Working locations are all-day notes about where you are, not something to attend.
  if (item.status === "cancelled" || item.eventType === "workingLocation") return null;
  const allDay = Boolean(item.start?.date && item.end?.date);
  const start = Date.parse(item.start?.dateTime ?? "");
  const end = Date.parse(item.end?.dateTime ?? "");
  if (!allDay && (Number.isNaN(start) || Number.isNaN(end))) return null;
  const people = (item.attendees ?? []).filter((a) => !a.resource);
  const me = people.find((a) => a.self);
  return {
    id: `${calendar.id}/${item.id}`,
    // Google leaves the title out of events you may only see as busy.
    title: item.summary?.trim() || "Busy",
    start: allDay ? null : start,
    end: allDay ? null : end,
    startDate: allDay ? item.start!.date! : null,
    endDate: allDay ? item.end!.date! : null,
    location: item.location ?? "",
    description: item.description ?? "",
    meetUrl: https(item.conferenceData?.entryPoints?.find((p) => p.entryPointType === "video")?.uri) ?? https(item.hangoutLink),
    url: https(item.htmlLink),
    organizer: item.organizer?.displayName || item.organizer?.email || "",
    guests: people.map((a) => ({ name: a.displayName ?? "", email: a.email ?? "", response: responseOf(a.responseStatus), self: Boolean(a.self) })),
    myResponse: me ? responseOf(me.responseStatus) : null,
    calendar: nameOf(calendar),
    color: /^#[0-9a-f]{6}$/i.test(calendar.backgroundColor ?? "") ? calendar.backgroundColor! : "#4285f4",
  };
}
