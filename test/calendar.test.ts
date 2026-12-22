import { afterEach, describe, expect, it, vi } from "vitest";
import type { ActionRecord, CalendarReply, InvitationReply } from "../src/shared/types";
import { CALENDAR_SCOPES, matchInvite, parseInvite, readCalendar, readInvitation, saveGrantedScopes } from "../src/worker/calendar";
import type { Db } from "../src/worker/db";
import type { Env } from "../src/worker/env";
import { GmailClient } from "../src/worker/gmail";
import { challengeFor, request, signedInApp } from "./api";
import * as mailbox from "../src/worker/mailbox";
import { GmailProvider } from "../src/worker/provider";
import { makeDb } from "./sqlite-db";

const GMAIL = "https://www.googleapis.com/auth/gmail.modify";
const CALENDAR_SCOPE = CALENDAR_SCOPES.join(" ");
const READ_ONLY = CALENDAR_SCOPES[0]!;
const FROM = Date.parse("2026-12-20T05:00:00Z"); // a Sunday midnight in New York
const TO = FROM + 7 * 86_400_000;

const json = (body: unknown, status = 200) => new Response(JSON.stringify(body), { status, headers: { "content-type": "application/json" } });

async function connected(answer: (url: URL, init?: RequestInit) => Response) {
  const db = makeDb() as unknown as Db;
  await db.prepare("INSERT INTO account (id, email, refresh_token, access_token, access_expires_at) VALUES (1, 'you@example.com', 'rt', 'at', ?)").bind(Date.now() + 3_600_000).run();
  await saveGrantedScopes(db, `openid ${GMAIL} ${CALENDAR_SCOPE}`);
  const env = { GOOGLE_CLIENT_ID: "12345-abc.apps.googleusercontent.com" } as Env;
  const asked: URL[] = [];
  const client = new GmailClient(env, db, (async (input: RequestInfo | URL, init?: RequestInit) => {
    const url = new URL(String(input));
    asked.push(url);
    return url.hostname === "oauth2.googleapis.com" ? json({ error: "invalid_grant" }, 400) : answer(url, init);
  }) as typeof fetch);
  return { db, env, client, asked, read: () => readCalendar(env, db, FROM, TO, client) };
}

const lists = {
  items: [
    { id: "team@group.calendar.google.com", summary: "Team", backgroundColor: "#0b8043", selected: true },
    { id: "you@example.com", summary: "you@example.com", summaryOverride: "Me", backgroundColor: "#3f51b5", primary: true },
    { id: "holidays", summary: "Holidays" },
  ],
};

describe("reading Google Calendar", () => {
  it("merges the calendars you have ticked, in order, and leaves the rest alone", async () => {
    const c = await connected((url) => {
      if (url.pathname.endsWith("/calendarList")) return json(lists);
      if (url.pathname.includes("team%40")) return json({ items: [{ id: "b", summary: "Launch", start: { dateTime: "2026-12-22T15:00:00-05:00" }, end: { dateTime: "2026-12-22T16:00:00-05:00" } }] });
      if (url.searchParams.get("pageToken")) return json({ items: [{ id: "trip", summary: "Trip", start: { date: "2026-12-24" }, end: { date: "2026-12-27" } }] });
      return json({
        nextPageToken: "2",
        items: [
          {
            id: "a",
            iCalUID: "a@google.com",
            summary: "Review",
            start: { dateTime: "2026-12-22T14:00:00-05:00" },
            end: { dateTime: "2026-12-22T15:00:00-05:00" },
            hangoutLink: "https://meet.google.com/abc",
            htmlLink: "javascript:alert(1)",
            organizer: { email: "leo@example.org" },
            attendees: [{ email: "you@example.com", self: true, responseStatus: "tentative" }, { email: "leo@example.org", displayName: "Leo", responseStatus: "accepted" }, { email: "room@example.org", resource: true }],
          },
          { id: "home", eventType: "workingLocation", summary: "Home", start: { date: "2026-12-22" }, end: { date: "2026-12-23" } },
          { id: "early", summary: "Last week", start: { dateTime: "2026-12-19T20:00:00-05:00" }, end: { dateTime: "2026-12-19T21:00:00-05:00" } },
        ],
      });
    });
    const reply = await c.read();
    expect(reply.status).toBe("connected");
    expect(reply.events.map((e) => [e.title, e.calendar])).toEqual([["Review", "Me"], ["Launch", "Team"], ["Trip", "Me"]]);
    const review = reply.events[0]!;
    expect(review).toMatchObject({ start: Date.parse("2026-12-22T19:00:00Z"), meetUrl: "https://meet.google.com/abc", url: null, organizer: "leo@example.org", myResponse: "tentative", color: "#3f51b5", uid: "a@google.com" });
    expect(review.guests.map((g) => g.email)).toEqual(["you@example.com", "leo@example.org"]);
    expect(reply.events[2]).toMatchObject({ start: null, startDate: "2026-12-24", endDate: "2026-12-27", myResponse: null });
    expect(c.asked.some((u) => u.pathname.includes("holidays"))).toBe(false);
  });

  it("names a calendar Google wouldn't read and still shows the others", async () => {
    const c = await connected((url) => (url.pathname.endsWith("/calendarList") ? json(lists) : url.pathname.includes("team") ? json({ error: "no" }, 404) : json({ items: [] })));
    expect(await c.read()).toMatchObject({ status: "connected", unavailable: ["Team"] });
  });

  it("says when the Calendar API is off, with the page that turns it on", async () => {
    const c = await connected(() => json({ error: { code: 403, message: "x".repeat(400), errors: [{ reason: "accessNotConfigured" }] } }, 403));
    expect(await c.read()).toMatchObject({ status: "api_off", setupUrl: "https://console.cloud.google.com/apis/library/calendar-json.googleapis.com?project=12345" });
  });

  it("asks to connect again when the permission or the sign-in is gone", async () => {
    const lacking = await connected(() => json({ error: { code: 403, errors: [{ reason: "insufficientPermissions" }] } }, 403));
    expect((await lacking.read()).status).toBe("not_connected");
    const expired = await connected(() => json({}, 401));
    expect((await expired.read()).status).toBe("not_connected");
  });

  it("never asks Google before the person has connected it", async () => {
    const c = await connected(() => json(lists));
    await saveGrantedScopes(c.db, `openid ${GMAIL}`);
    expect((await c.read()).status).toBe("not_connected");
    expect(c.asked).toEqual([]);
  });
});

describe("connecting the calendar", () => {
  afterEach(() => vi.unstubAllGlobals());

  const setup = () => ({ DB: makeDb(), ALLOWED_EMAIL: "you@example.com", GOOGLE_CLIENT_ID: "id", GOOGLE_CLIENT_SECRET: "s" }) as Record<string, unknown>;

  /** Starts a sign-in and returns the permissions it asks for; `grant` finishes it with these. */
  async function signIn(env: Record<string, unknown>, query: string, grant: string) {
    const start = await request(env, `/auth/login?app=${await challengeFor("v")}${query}`);
    const google = new URL(start.headers.get("location")!);
    const claims = btoa(JSON.stringify({ email: "you@example.com", email_verified: true }));
    vi.stubGlobal("fetch", async () => json({ access_token: "at", refresh_token: "rt", expires_in: 3600, id_token: `h.${claims}.s`, scope: grant }));
    const cookie = start.headers.getSetCookie().map((c) => c.split(";")[0]).join("; ");
    const done = await request(env, `/auth/callback?code=c&state=${google.searchParams.get("state")}`, { headers: { cookie } });
    return { asked: google.searchParams.get("scope")!.split(" "), done };
  }

  it("leaves a mail sign-in as it was, and asks for the calendar only once it's wanted", async () => {
    const env = setup();
    const mail = await signIn(env, "", `openid ${GMAIL}`);
    expect(mail.asked).toEqual(["openid", "email", GMAIL]);
    expect(mail.done.headers.get("location")).toMatch(/^tern:\/\/signed-in/);

    expect((await signIn(env, "&calendar=1", `openid ${GMAIL} ${CALENDAR_SCOPE}`)).asked).toEqual(expect.arrayContaining(CALENDAR_SCOPES));
    // From then on a plain sign-in keeps it.
    expect((await signIn(env, "", `openid ${GMAIL} ${CALENDAR_SCOPE}`)).asked).toEqual(expect.arrayContaining(CALENDAR_SCOPES));
  });

  it("keeps mail working when the calendar box is left unticked", async () => {
    const env = setup();
    const { done } = await signIn(env, "&calendar=1", `openid ${GMAIL}`);
    expect(done.headers.get("location")).toMatch(/^tern:\/\/signed-in/);
    expect((await signIn(env, "", `openid ${GMAIL}`)).asked).not.toContain(READ_ONLY);
  });
});

describe("GET /api/calendar", () => {
  it("serves the demo's made-up week on the person's own days", async () => {
    const { call } = await signedInApp();
    const reply = await call<CalendarReply>(`/api/calendar?from=${FROM}&to=${TO}`);
    expect(reply.status).toBe("connected");
    const dinner = reply.events.find((e) => e.title === "Dinner with Maya")!;
    expect(new Date(dinner.start!).toISOString()).toBe("2026-12-25T00:30:00.000Z"); // Thursday 7:30 PM in New York
    expect(reply.events.find((e) => e.title === "Farmers' market")).toMatchObject({ startDate: "2026-12-26", endDate: "2026-12-27" });
    expect(reply.events.find((e) => e.title === "Stay at Harbor Hotel")).toMatchObject({ startDate: "2026-12-22", endDate: "2026-12-25" });
  });

  it("refuses a range that isn't one, or is too long", async () => {
    const { call } = await signedInApp();
    await expect(call(`/api/calendar?from=${TO}&to=${FROM}`)).rejects.toThrow("400");
    await expect(call(`/api/calendar?from=${FROM}&to=${FROM + 90 * 86_400_000}`)).rejects.toThrow("400");
    await expect(call("/api/calendar")).rejects.toThrow("400");
  });
});

const ics = (lines: string[]) => ["BEGIN:VCALENDAR", "METHOD:REQUEST", "BEGIN:VTIMEZONE", "TZID:X", "END:VTIMEZONE", "BEGIN:VEVENT", ...lines, "END:VEVENT", "END:VCALENDAR", ""].join("\r\n");
const asFile = (text: string) => Response.json({ size: text.length, data: btoa(text) });

describe("reading an invitation's calendar file", () => {
  it("finds the event's id across folded lines", () => {
    expect(parseInvite(ics(["SUMMARY:UID:not this", "UID:abc", " def@google.com"]))).toEqual({ uid: "abcdef@google.com", recurrenceId: null });
    expect(parseInvite(ics(["UID:a", "RECURRENCE-ID;TZID=America/New_York:20261223T110000"]))).toEqual({ uid: "a", recurrenceId: "20261223T110000" });
  });

  it("leaves out replies, cancellations and files with no event", () => {
    expect(parseInvite(ics(["UID:a"]).replace("REQUEST", "REPLY"))).toBeNull();
    expect(parseInvite(ics(["UID:a"]).replace("REQUEST", "CANCEL"))).toBeNull();
    expect(parseInvite("hello")).toBeNull();
  });

  it("tells one of a repeating event from the whole series", () => {
    const series = { id: "s", recurrence: ["RRULE:FREQ=WEEKLY"] };
    const one = (id: string, dateTime: string) => ({ id, recurringEventId: "s", originalStartTime: { dateTime } });
    const items = [one("a", "2026-12-16T11:00:00-05:00"), one("b", "2026-12-23T11:00:00-05:00"), series];
    const pick = (recurrenceId: string | null) => matchInvite(items, { uid: "u", recurrenceId })?.id;
    expect(pick(null)).toBe("s");
    expect(pick("20261223T160000Z")).toBe("b");
    expect(pick("20261216T110000")).toBe("a");
    // Two could be meant and neither fits: better none than the wrong one.
    expect(pick("20261230T110000")).toBeUndefined();
  });
});

describe("answering an invitation", () => {
  const invited = (mine = "needsAction", organizer: object = { email: "leo@example.org" }) => ({
    id: "ev",
    summary: "Review",
    start: { dateTime: "2026-12-22T14:00:00-05:00" },
    end: { dateTime: "2026-12-22T15:00:00-05:00" },
    organizer,
    attendees: [{ email: "leo@example.org", responseStatus: "accepted" }, { email: "you@example.com", self: true, responseStatus: mine }],
  });

  /** A Google that keeps your answer, and the bodies it was sent. */
  async function google(event = invited()) {
    const sent: { url: URL; body: { attendeesOmitted: boolean; attendees: { email: string; responseStatus: string }[] } }[] = [];
    const c = await connected((url, init) => {
      if (init?.method === "PATCH") {
        const body = JSON.parse(String(init.body));
        sent.push({ url, body });
        event.attendees[1]!.responseStatus = body.attendees[0].responseStatus;
        return json(event);
      }
      if (url.pathname.endsWith("/calendarList/primary")) return json({ id: "you@example.com", summary: "Me", primary: true });
      if (url.pathname.endsWith("/events")) return json({ items: url.searchParams.get("iCalUID") === "u1" ? [event] : [] });
      return json(event);
    });
    const ctx = (actor: "human" | "agent"): mailbox.Ctx => ({ db: c.db, provider: new GmailProvider(c.client, c.db), actor });
    return { ...c, sent, ctx };
  }

  it("shows the event the email is for, as it stands on your calendar", async () => {
    const g = await google();
    const found = await readInvitation(g.env, g.db, asFile(ics(["UID:u1"])), g.client);
    expect(found).toMatchObject({ status: "found", canAnswer: true, event: { id: "you@example.com/ev", title: "Review", answerable: true, myResponse: "needsAction" } });
    expect((await readInvitation(g.env, g.db, asFile(ics(["UID:other"])), g.client)).status).toBe("missing");
    await saveGrantedScopes(g.db, `openid ${GMAIL} ${READ_ONLY}`);
    expect((await readInvitation(g.env, g.db, asFile(ics(["UID:u1"])), g.client)).canAnswer).toBe(false);
    await saveGrantedScopes(g.db, `openid ${GMAIL}`);
    expect((await readInvitation(g.env, g.db, asFile(ics(["UID:u1"])), g.client)).status).toBe("not_connected");
  });

  it("sends only your own entry, logs it, and undo puts the last answer back", async () => {
    const g = await google(invited("tentative"));
    const { actionId } = await mailbox.answerInvitation(g.ctx("human"), "you@example.com/ev", "accepted", null);
    expect(g.sent[0]!.url.pathname).toMatch(/\/calendars\/primary\/events\/ev$/);
    expect(g.sent[0]!.url.searchParams.get("sendUpdates")).toBe("all");
    expect(g.sent[0]!.body).toMatchObject({ attendeesOmitted: true, attendees: [{ email: "you@example.com", responseStatus: "accepted" }] });
    expect(g.sent[0]!.body.attendees).toHaveLength(1);
    // The same answer again sends nothing.
    expect(await mailbox.answerInvitation(g.ctx("human"), "you@example.com/ev", "accepted", null)).toEqual({ actionId: null, changed: false });
    await mailbox.undoAction(g.ctx("human"), actionId!);
    expect(g.sent.map((s) => s.body.attendees[0]!.responseStatus)).toEqual(["accepted", "tentative"]);
    // Agents can read the log, so the event isn't named in it.
    expect(JSON.stringify(await mailbox.listActions(g.db, {}))).not.toContain("Review");
  });

  it("is never an agent's to give or take back", async () => {
    const g = await google();
    await expect(mailbox.answerInvitation(g.ctx("agent"), "you@example.com/ev", "accepted", null)).rejects.toThrow("Only you");
    const { actionId } = await mailbox.answerInvitation(g.ctx("human"), "you@example.com/ev", "declined", null);
    await expect(mailbox.undoAction(g.ctx("agent"), actionId!)).rejects.toThrow("Only you");
    expect(g.sent).toHaveLength(1);
  });

  it("refuses your own events and answers that aren't one", async () => {
    const own = await google(invited("accepted", { email: "you@example.com", self: true }));
    await expect(mailbox.answerInvitation(own.ctx("human"), "you@example.com/ev", "declined", null)).rejects.toThrow("isn't an invitation");
    await expect(mailbox.answerInvitation(own.ctx("human"), "you@example.com/ev", "needsAction", null)).rejects.toThrow("yes, maybe or no");
    expect(own.sent).toEqual([]);
  });

  it("works from the demo's invitation email, and shows in the calendar", async () => {
    const { call } = await signedInApp();
    const read = () => call<InvitationReply>("/api/messages/demo-recruiter-0/invitation");
    const { event } = await read();
    expect(event).toMatchObject({ title: "Fernhill intro call", myResponse: "needsAction", answerable: true });
    const { actionId } = await call<{ actionId: number }>("/api/calendar/answer", { body: { event: event!.id, response: "accepted", threadId: "demo-recruiter" } });
    expect((await read()).event!.myResponse).toBe("accepted");
    expect((await call<ActionRecord[]>("/api/actions"))[0]).toMatchObject({ kind: "answer_invitation", actor: "human", threadId: "demo-recruiter", canUndo: true });
    await call(`/api/actions/${actionId}/undo`, { method: "POST" });
    expect((await read()).event!.myResponse).toBe("needsAction");
    await expect(call("/api/messages/demo-dinner-0/invitation")).rejects.toThrow("404");
  });
});
