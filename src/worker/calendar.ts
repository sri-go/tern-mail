import type { CalendarEvent, CalendarReply, CalendarResponse, InvitationReply } from "../shared/types";
import type { Db } from "./db";
import { getSetting, setSetting } from "./db";
import { demoAnswers, demoCalendar, demoInvitation } from "./demo";
import type { Env } from "./env";
import { isDemo } from "./env";
import { GmailClient, GmailError } from "./gmail";
import { base64UrlToBytes } from "./mime";

// The person's Google Calendar, fetched live: nothing is stored, so there is nothing to sync. The one
// thing Tern changes in it is the person's own answer to an invitation, through `answerInvitation` in
// mailbox.ts. It has its own Google permissions, asked for only once the person connects their calendar,
// so a Tern used for mail alone never asks for them and its sign-in never depends on them.

const API = "https://www.googleapis.com/calendar/v3";
const READ_SCOPE = "https://www.googleapis.com/auth/calendar.readonly";
/** The narrowest permission that lets an invitation be answered: events on the person's own calendars. */
const ANSWER_SCOPE = "https://www.googleapis.com/auth/calendar.events.owned";
export const CALENDAR_SCOPES = [READ_SCOPE, ANSWER_SCOPE];
/** What Google allowed at the last sign-in. */
const SCOPES_KEY = "google_scopes";

const DAY = 86_400_000;
/** The longest stretch one request can ask for: a month's six weeks, and the hour when clocks go back. */
export const MAX_DAYS = 43;
/** Each calendar is at least one request, and Cloudflare limits how many one run can make. */
const MAX_CALENDARS = 25;
/** Google can split even a short list over pages. */
const MAX_PAGES = 5;

const EVENT_FIELDS =
  "nextPageToken,items(id,iCalUID,status,summary,description,location,start,end,hangoutLink,conferenceData(entryPoints(entryPointType,uri)),htmlLink,eventType,recurrence,recurringEventId,originalStartTime,organizer(email,displayName,self),attendees(email,displayName,self,resource,responseStatus))";

export async function saveGrantedScopes(db: Db, scope: string) {
  await setSetting(db, SCOPES_KEY, scope);
}

/** Whether the person has connected their calendar. Later sign-ins then ask for it again, as each one replaces the last. */
export async function calendarAllowed(db: Db): Promise<boolean> {
  return (await granted(db)).includes(READ_SCOPE);
}

async function granted(db: Db): Promise<string[]> {
  return ((await getSetting(db, SCOPES_KEY)) ?? "").split(" ");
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
  iCalUID?: string;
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
  recurrence?: string[];
  recurringEventId?: string;
  originalStartTime?: GoogleTime;
  organizer?: { email?: string; displayName?: string; self?: boolean };
  attendees?: { email?: string; displayName?: string; self?: boolean; resource?: boolean; responseStatus?: string }[];
}

/** Events between two times, across the calendars ticked in Google Calendar. All-day events a day either side can come too: only the app knows which day it is where the person is. */
export async function readCalendar(env: Env, db: Db, from: number, to: number, client = new GmailClient(env, db)): Promise<CalendarReply> {
  if (isDemo(env)) return reply("connected", { events: demoCalendar(from, to, await demoAnswers(db)), canAnswer: true });
  const scopes = await granted(db);
  if (!scopes.includes(READ_SCOPE)) return reply("not_connected");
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
    return reply("connected", { events: events.sort((a, b) => startOf(a) - startOf(b)), unavailable, canAnswer: scopes.includes(ANSWER_SCOPE) });
  } catch (err) {
    const status = refusal(err);
    return reply(status, { setupUrl: status === "api_off" ? setupUrl(env) : null });
  }
}

/** What the person has to do about Google's refusal. Anything else that went wrong is thrown on. */
function refusal(err: unknown): "not_connected" | "api_off" {
  if (!(err instanceof GmailError)) throw err;
  // Signing in again through "Connect" also mends a sign-in that Google has expired.
  if (err.status === 401 || lacksPermission(err)) return "not_connected";
  if (err.status === 403 && /accessNotConfigured|SERVICE_DISABLED/.test(err.detail)) return "api_off";
  throw err;
}

const lacksPermission = (err: GmailError) => err.status === 403 && /insufficientPermissions|ACCESS_TOKEN_SCOPE_INSUFFICIENT/.test(err.detail);

function reply(status: CalendarReply["status"], rest: Partial<CalendarReply> = {}): CalendarReply {
  return { status, events: [], canAnswer: false, unavailable: [], setupUrl: null, ...rest };
}

async function pages<T>(client: GmailClient, path: string, params: Record<string, string>): Promise<T[]> {
  const items: T[] = [];
  let pageToken: string | undefined;
  for (let page = 0; page < MAX_PAGES; page++) {
    const query = new URLSearchParams(pageToken ? { ...params, pageToken } : params);
    const res = await client.call<{ items?: T[]; nextPageToken?: string }>(API, `${path}?${query}`);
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
    // On someone else's shared calendar, "self" is them. On an event you organize, there's no one to answer.
    answerable: Boolean(calendar.primary && me && !item.organizer?.self),
    seriesId: item.recurringEventId ? `${calendar.id}/${item.recurringEventId}` : null,
    repeats: Boolean(item.recurrence?.length),
    calendar: nameOf(calendar),
    uid: item.iCalUID ?? null,
    color: /^#[0-9a-f]{6}$/i.test(calendar.backgroundColor ?? "") ? calendar.backgroundColor! : "#4285f4",
  };
}

// ---------- invitations ----------

/** What an email's calendar file (iCalendar, RFC 5545) says about the event it's for. */
export interface Invite {
  uid: string;
  /** For one of a repeating event: when that one was first due to start, as written in the file. */
  recurrenceId: string | null;
}

/** The invitation in a calendar file, or null if it's another kind, such as a reply or a cancellation. */
export function parseInvite(ics: string): Invite | null {
  // Long lines are folded: a line that starts with a space carries on the one before.
  const text = ics.replace(/\r?\n[ \t]/g, "");
  if (!/^METHOD:REQUEST\s*$/im.test(text)) return null;
  const event = text.match(/^BEGIN:VEVENT\s*$([\s\S]*?)^END:VEVENT\s*$/im)?.[1] ?? "";
  const value = (name: string) => event.match(new RegExp(`^${name}(?:;[^:\\r\\n]*)?:(.*)$`, "im"))?.[1]?.trim();
  const uid = value("UID")?.replace(/\\([\\,;])/g, "$1");
  return uid ? { uid, recurrenceId: value("RECURRENCE-ID") ?? null } : null;
}

/** Picks the event an invitation means out of those that share its UID: the whole series, or one of it. */
export function matchInvite(items: GoogleEvent[], invite: Invite): GoogleEvent | null {
  if (!invite.recurrenceId) return items.find((i) => !i.recurringEventId) ?? items[0] ?? null;
  const ones = items.filter((i) => i.recurringEventId);
  const digits = (s: string) => s.replace(/[-:]/g, "").slice(0, 15);
  const wanted = invite.recurrenceId;
  const match = ones.find((i) => {
    const { dateTime, date } = i.originalStartTime ?? {};
    if (date) return digits(date) === wanted.slice(0, 8);
    if (!dateTime) return false;
    return wanted.endsWith("Z") ? digits(new Date(dateTime).toISOString()) === digits(wanted) : digits(dateTime) === digits(wanted);
  });
  // The file can name its time zone in ways Google doesn't, but with one candidate there's no doubt.
  return match ?? (ones.length === 1 ? ones[0]! : null);
}

/** The event an email's calendar file invites the person to, as it stands on their calendar now. `file` is Gmail's JSON for it. */
export async function readInvitation(env: Env, db: Db, file: Response, client = new GmailClient(env, db)): Promise<InvitationReply> {
  const answer = (status: InvitationReply["status"], rest: Partial<InvitationReply> = {}): InvitationReply => ({ status, event: null, canAnswer: false, setupUrl: null, ...rest });
  const { data } = (await file.json()) as { data?: string };
  const invite = parseInvite(new TextDecoder().decode(base64UrlToBytes(data ?? "")));
  if (!invite) return answer("none");
  if (isDemo(env)) return answer("found", { event: demoInvitation(await demoAnswers(db)), canAnswer: true });
  const scopes = await granted(db);
  if (!scopes.includes(READ_SCOPE)) return answer("not_connected");
  try {
    const [calendar, items] = await Promise.all([
      client.call<GoogleCalendar>(API, "/users/me/calendarList/primary"),
      pages<GoogleEvent>(client, "/calendars/primary/events", { iCalUID: invite.uid, fields: EVENT_FIELDS }),
    ]);
    const item = matchInvite(items.filter((i) => i.status !== "cancelled"), invite);
    const event = item && toEvent(item, { ...calendar, primary: true });
    return event ? answer("found", { event, canAnswer: scopes.includes(ANSWER_SCOPE) }) : answer("missing");
  } catch (err) {
    const status = refusal(err);
    return answer(status, { setupUrl: status === "api_off" ? setupUrl(env) : null });
  }
}

/** Why an answer couldn't be given, in words for the person. */
export class AnswerError extends Error {}

/**
 * Sets the person's own answer on an event on their calendar, which tells its organizer, and returns
 * the answer it replaces. Only `answerInvitation` in mailbox.ts calls this, for a person and never an agent.
 */
export async function setAnswer(client: GmailClient, eventId: string, response: CalendarResponse): Promise<CalendarResponse> {
  const path = `/calendars/primary/events/${encodeURIComponent(eventId.slice(eventId.lastIndexOf("/") + 1))}`;
  try {
    const event = await client.call<GoogleEvent>(API, path);
    const me = event.attendees?.find((a) => a.self);
    // On an event you organize, sending only your own entry could drop the other guests.
    if (!me || event.organizer?.self) throw new AnswerError("That event isn't an invitation to you.");
    const before = responseOf(me.responseStatus);
    if (before !== response) {
      // attendeesOmitted says the rest of the guests are left as they are.
      const body = JSON.stringify({ attendeesOmitted: true, attendees: [{ ...me, responseStatus: response }] });
      await client.call(API, `${path}?sendUpdates=all`, { method: "PATCH", body });
    }
    return before;
  } catch (err) {
    if (err instanceof GmailError && lacksPermission(err)) throw new AnswerError("Google hasn't let Tern answer invitations yet. Connect your calendar again to allow it.");
    if (err instanceof GmailError && (err.status === 404 || err.status === 410)) throw new AnswerError("That event is no longer on your calendar.");
    throw err;
  }
}
