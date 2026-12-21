import { afterEach, describe, expect, it, vi } from "vitest";
import type { CalendarReply } from "../src/shared/types";
import { CALENDAR_SCOPE, readCalendar, saveGrantedScopes } from "../src/worker/calendar";
import type { Db } from "../src/worker/db";
import type { Env } from "../src/worker/env";
import { GmailClient } from "../src/worker/gmail";
import { challengeFor, request, signedInApp } from "./api";
import { makeDb } from "./sqlite-db";

const GMAIL = "https://www.googleapis.com/auth/gmail.modify";
const FROM = Date.parse("2026-12-20T05:00:00Z"); // a Sunday midnight in New York
const TO = FROM + 7 * 86_400_000;

const json = (body: unknown, status = 200) => new Response(JSON.stringify(body), { status, headers: { "content-type": "application/json" } });

async function connected(answer: (url: URL) => Response) {
  const db = makeDb() as unknown as Db;
  await db.prepare("INSERT INTO account (id, email, refresh_token, access_token, access_expires_at) VALUES (1, 'you@example.com', 'rt', 'at', ?)").bind(Date.now() + 3_600_000).run();
  await saveGrantedScopes(db, `openid ${GMAIL} ${CALENDAR_SCOPE}`);
  const env = { GOOGLE_CLIENT_ID: "12345-abc.apps.googleusercontent.com" } as Env;
  const asked: URL[] = [];
  const client = new GmailClient(env, db, (async (input: RequestInfo | URL) => {
    const url = new URL(String(input));
    asked.push(url);
    return url.hostname === "oauth2.googleapis.com" ? json({ error: "invalid_grant" }, 400) : answer(url);
  }) as typeof fetch);
  return { db, asked, read: () => readCalendar(env, db, FROM, TO, client) };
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
    expect(review).toMatchObject({ start: Date.parse("2026-12-22T19:00:00Z"), meetUrl: "https://meet.google.com/abc", url: null, organizer: "leo@example.org", myResponse: "tentative", color: "#3f51b5" });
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

    expect((await signIn(env, "&calendar=1", `openid ${GMAIL} ${CALENDAR_SCOPE}`)).asked).toContain(CALENDAR_SCOPE);
    // From then on a plain sign-in keeps it.
    expect((await signIn(env, "", `openid ${GMAIL} ${CALENDAR_SCOPE}`)).asked).toContain(CALENDAR_SCOPE);
  });

  it("keeps mail working when the calendar box is left unticked", async () => {
    const env = setup();
    const { done } = await signIn(env, "&calendar=1", `openid ${GMAIL}`);
    expect(done.headers.get("location")).toMatch(/^tern:\/\/signed-in/);
    expect((await signIn(env, "", `openid ${GMAIL}`)).asked).not.toContain(CALENDAR_SCOPE);
  });
});

describe("GET /api/calendar", () => {
  it("serves the demo's made-up week on the person's own days", async () => {
    const { call } = await signedInApp();
    const reply = await call<CalendarReply>(`/api/calendar?from=${FROM}&to=${TO}`);
    expect(reply.status).toBe("connected");
    const dinner = reply.events.find((e) => e.title === "Dinner with Maya")!;
    expect(new Date(dinner.start!).toISOString()).toBe("2026-12-25T00:30:00.000Z"); // Thursday 7:30 PM in New York
    expect(reply.events.find((e) => e.startDate)).toMatchObject({ startDate: "2026-12-26", endDate: "2026-12-27" });
  });

  it("refuses a range that isn't one, or is too long", async () => {
    const { call } = await signedInApp();
    await expect(call(`/api/calendar?from=${TO}&to=${FROM}`)).rejects.toThrow("400");
    await expect(call(`/api/calendar?from=${FROM}&to=${FROM + 90 * 86_400_000}`)).rejects.toThrow("400");
    await expect(call("/api/calendar")).rejects.toThrow("400");
  });
});
