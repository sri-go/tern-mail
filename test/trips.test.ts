import { describe, expect, it } from "vitest";
import type { Home, ThreadSummary } from "../src/shared/types";
import { AIRPORTS, airportNamed } from "../src/worker/airports";
import { type Db, getSetting, relabel, upsertThread } from "../src/worker/db";
import type { Env } from "../src/worker/env";
import { GmailClient } from "../src/worker/gmail";
import type { ParsedMessage } from "../src/worker/mime";
import { READ_ALL } from "../src/worker/older-mail";
import { findOlderTrips, readOlderTrips, TRIP_QUERY, TRIPS_FOUND_KEY, TRIPS_READ_KEY } from "../src/worker/trip-list";
import { clockAt, tripNoticeIn } from "../src/worker/trip-reader";
import { bookingsFrom, type DatedTripNotice } from "../src/worker/trips";
import { signedInApp } from "./api";
import { fakeGmail, gmailThread } from "./fake-gmail";
import { makeDb } from "./sqlite-db";

// Every trip here is made up. The emails have the shapes airlines, hotels and ride apps send.

type Mail = Parameters<typeof tripNoticeIn>[0];

const mail = (from: string, sent: string, subject: string, body: string, more: Partial<Mail> = {}): Mail => {
  const [, fromName, fromEmail] = /^(.*) <(.*)>$/.exec(from)!;
  return { fromName: fromName!, fromEmail: fromEmail!, subject, date: Date.parse(sent), snippet: body.replace(/\s+/g, " ").slice(0, 140), labelIds: ["INBOX"], bodyText: body, bodyHtml: "", ...more };
};
const read = (m: Mail) => tripNoticeIn(m)!;
/** A flight in one line. */
const line = (m: Mail) => read(m).legs.map((l) => `${l.number} ${l.from?.code ?? l.from?.name}-${l.to?.code ?? l.to?.name} ${l.day} ${l.time} ${l.endDay} ${l.endTime}`);

const AMERICAN = "American Airlines <no-reply@info.example.com>";
const american = (sent = "2027-01-05T15:00:00Z") =>
  mail(
    AMERICAN,
    sent,
    "Your trip confirmation (JFK - LIS)",
    `Here's your itinerary
Confirmation code: QWERT2
Sunday, February 14, 2027
JFK
New York Kennedy
7:10 PM
AA 0258
Operated by Envoy Air as American Eagle
LIS
Lisbon
7:05 AM
Seat: 22F, 22D
Class: Economy (N)
Sunday, February 21, 2027
LIS
Lisbon
11:45 AM
AA 259
JFK
New York Kennedy
2:50 PM
Seat: 23A, 23B
Class: Economy (N)`,
  );

describe("flights", () => {
  it("reads airports, then a time, then the number", () => {
    const n = read(american());
    expect(n).toMatchObject({ what: "booked", code: "QWERT2" });
    expect(line(american())).toEqual(["AA 258 JFK-LIS 2027-02-14 19:10 2027-02-15 07:05", "AA 259 LIS-JFK 2027-02-21 11:45 2027-02-21 14:50"]);
    expect(n.legs[0]).toMatchObject({ company: "American", seat: "22D, 22F", from: { code: "JFK", name: "New York" }, to: { code: "LIS", name: "Lisbon" } });
    expect(n.legs[1]!.seat).toBe("23A, 23B");
  });

  it("reads a table with the departure and the arrival side by side", () => {
    const html = `<style>p{}</style><table><tr><td>Confirmation Number:</td></tr><tr><td>ZXCVB7</td></tr>
      <tr><td>Flight 1 of 2 UA1967</td><td>Class: United Economy (K)</td></tr>
      <tr><td>Tue, Mar 09, 2027</td><td>Tue, Mar 09, 2027</td></tr><tr><td>01:10 PM</td><td>02:53 PM</td></tr>
      <tr><td>New York, NY, US (LGA)</td><td>Chicago, IL, US (ORD)</td></tr>
      <tr><td>Flight 2 of 2 UA404</td><td>Class: United Economy (K)</td></tr>
      <tr><td>Fri, Mar 12, 2027</td><td>Sat, Mar 13, 2027</td></tr><tr><td>09:30 PM</td><td>12:41 AM</td></tr>
      <tr><td>Chicago, IL, US (ORD)</td><td>New York, NY, US (LGA)</td></tr></table>
      <table><tr><td>Traveler</td></tr><tr><td>eTicket number: 0160000000000</td><td>Seats: LGA-ORD 35D<br>ORD-LGA 21C</td></tr></table>`;
    const m = mail("United Airlines <receipts@united.example.com>", "2027-02-01T12:00:00Z", "eTicket Itinerary and Receipt for Confirmation ZXCVB7", "", { bodyHtml: html });
    expect(line(m)).toEqual(["UA 1967 LGA-ORD 2027-03-09 13:10 2027-03-09 14:53", "UA 404 ORD-LGA 2027-03-12 21:30 2027-03-13 00:41"]);
    expect(read(m).code).toBe("ZXCVB7");
    expect(read(m).legs.map((l) => l.seat)).toEqual(["35D", "21C"]);
  });

  it("reads one that prints only cities, and days without a year", () => {
    const m = mail(
      "Delta Air Lines <receipt@delta.example.com>",
      "2026-11-20T12:00:00Z",
      "Your Flight Receipt - JANE DOE 10DEC26",
      `Confirmation Number
GHJKL4
FLIGHT SEAT
DELTA 5623 Select Seat
Thu, 10DEC DEPART ARRIVE
DELTA 5623*
Delta Main (U)
NYC-LAGUARDIA
10:15AM
NASHVILLE
12:03PM
Mon, 14DEC DEPART ARRIVE
DELTA 5624
Delta Main (U)
NASHVILLE
6:15PM
NYC-LAGUARDIA
9:40PM
Thu 10 Dec 2026 LGA-BNA`,
    );
    expect(line(m)).toEqual(["DL 5623 LGA-BNA 2026-12-10 10:15 2026-12-10 12:03", "DL 5624 BNA-LGA 2026-12-14 18:15 2026-12-14 21:40"]);
    expect(read(m).code).toBe("GHJKL4");
  });

  it("reads one that says only Flight and a number", () => {
    const m = mail(
      "JetBlue Reservations <no-reply@jetblue.example.com>",
      "2027-05-01T12:00:00Z",
      "JetBlue booking confirmation for JANE DOE - MNBVC8",
      `Your confirmation code is
MNBVC8
ORD
JFK
JetBlue
Flight
0906
Sun, Jun 6
10:45am
Terminal: 2
-
Sun, Jun 6
2:17pm
Terminal: 5
Travelers
Chicago ORD New York JFK
Flight #: 0906
Seat: 24C`,
    );
    expect(line(m)).toEqual(["B6 906 ORD-JFK 2027-06-06 10:45 2027-06-06 14:17"]);
    expect(read(m)).toMatchObject({ code: "MNBVC8", legs: [{ seat: "24C", terminal: "2" }] });
  });

  it("reads one with the number first and the airports beside their times", () => {
    const m = mail(
      "Southwest Airlines <no-reply@southwest.example.com>",
      "2027-01-10T12:00:00Z",
      "You're going to Columbus on 03/07 (PLMKO9)!",
      `Confirmation # *PLMKO9*
BNA - CMH | 19F - Standard
Flight: Sunday, 03/07/2027
FLIGHT # WN #4927
DEPARTS BNA 03:55PM Nashville
ARRIVES CMH 06:15PM Columbus`,
    );
    expect(line(m)).toEqual(["WN 4927 BNA-CMH 2027-03-07 15:55 2027-03-07 18:15"]);
    expect(read(m)).toMatchObject({ code: "PLMKO9", legs: [{ seat: "19F" }] });
  });

  it("reads a delay with its new time and gate", () => {
    const m = mail(
      AMERICAN,
      "2027-02-14T20:00:00Z",
      "Your flight to Lisbon - Delayed",
      `Flight 258 to LIS is delayed
Confirmation code: QWERT2
The new departure time is 8:25 p.m.
DELAYED
Sunday, February 14, 2027
JFK
New York Kennedy
8:25 PM
AA 258
Terminal: 8
Gate: 14
LIS
Lisbon
8:20 AM
Terminal: --
Gate: B25`,
    );
    expect(read(m)).toMatchObject({ what: "delayed", code: "QWERT2", legs: [{ number: "AA 258", time: "20:25", terminal: "8", gate: "14", endDay: "2027-02-15" }] });
  });

  it("reads a delay that gives only the flight and the time", () => {
    const m = mail(AMERICAN, "2027-02-14T20:00:00Z", "AA 258 is delayed", "Flight AA 258 is running late.\nNew departure time: 8:25 PM");
    expect(read(m)).toMatchObject({ what: "delayed", legs: [], late: { number: "AA 258", time: "20:25" } });
  });

  it("knows when a flight lands across the date line", () => {
    const m = (from: string, a: string, to: string, b: string) => line(mail(AMERICAN, "2027-01-05T15:00:00Z", "Your trip confirmation", `Feb 14, 2027\n${from}\n${a}\nAA 26\n${to}\n${b}`))[0];
    expect(m("HND", "11:55 PM", "HNL", "11:50 AM")).toContain("2027-02-14 11:50");
    expect(m("LAX", "10:30 PM", "SYD", "8:30 AM")).toContain("2027-02-16 08:30");
  });
});

const HOTEL = `Your reservation for Tuesday Feb 16, 2027 has been confirmed.
Confirmation #
8100000001
----------
HARBOR LIGHT HOTEL
----------
12 Example Street,
Portland,
ME,
04101
US
+1 555 0100
Tuesday
Feb
16 Check In:
4:00 PM
2
Nights
Thursday
Feb
18 Check Out:
11:00 AM`;

describe("stays and rides", () => {
  it("reads a hotel", () => {
    expect(read(mail("Harbor Light <stay@hotel.example.com>", "2027-01-05T15:00:00Z", "Your Feb-16-2027 Confirmation #8100000001", HOTEL))).toMatchObject({
      what: "booked",
      code: "8100000001",
      legs: [{ kind: "stay", company: "Harbor Light Hotel", day: "2027-02-16", time: "16:00", endDay: "2027-02-18", endTime: "11:00", address: "12 Example Street, Portland, ME 04101", to: { name: "Portland" } }],
    });
  });

  it("reads one with the days above the labels", () => {
    const m = mail(
      "Inn Reservations <stay@inn.example.com>",
      "2027-05-01T15:00:00Z",
      "Your Reservation Confirmation #40000001 at Pine Inn Example Falls",
      `Confirmation #40000001
Pine Inn Example Falls
Address:
200 Example Road,
Example Falls, NY14301 United States
Front Desk: 1-555-555-0100
Dates
14 Jun 2027
-
15 Jun 2027
Check in 3 pm
Check out 11 am`,
    );
    expect(read(m)).toMatchObject({ code: "40000001", legs: [{ company: "Pine Inn Example Falls", day: "2027-06-14", endDay: "2027-06-15", time: "15:00", endTime: "11:00" }] });
  });

  const HOME = "Airbnb <automated@airbnb.example.com>";
  it("reads a home, and its cancellation by the days alone", () => {
    const m = mail(
      HOME,
      "2027-04-01T15:00:00Z",
      "Confirmed: Your reservation for May 28 – Jun 1",
      `You're all set for Duluth
Sunny loft by the lake
Entire home/apt hosted by Sam
Check-in Checkout
Fri, May 28 Tue, Jun 1
After 4:00 PM By 11:00 AM
ADDRESS
1 Example Avenue, Duluth, MN 55802, USA
Confirmation code: HMEXAMPLE1`,
    );
    expect(read(m)).toMatchObject({ legs: [{ company: "Sunny loft by the lake", day: "2027-05-28", endDay: "2027-06-01", time: "16:00", endTime: "11:00", to: { name: "Duluth" } }] });
    const canceled = mail(HOME, "2027-04-03T15:00:00Z", "Airbnb Reservation Canceled", "RESERVATION CANCELED\nSunny loft by the lake\nMay 28 – Jun 1\n1 adult");
    expect(read(canceled)).toMatchObject({ what: "canceled", legs: [{ kind: "stay", day: "2027-05-28", endDay: "2027-06-01" }] });
  });

  it("reads a ride booked ahead", () => {
    const m = mail(
      "Uber Reservations <noreply@uber.com>",
      "2027-02-12T15:00:00Z",
      "Reservation confirmed for Sunday, February 14",
      "Your ride is reserved\nPickup is at 4:15pm from 9 Example Street, Brooklyn, NY. You can cancel for free.\nDropoff at Terminal 8, John F. Kennedy International Airport (JFK), Queens, NY\n",
    );
    expect(read(m).legs[0]).toMatchObject({ kind: "ride", day: "2027-02-14", time: "16:15", to: { code: "JFK" } });
  });

  it("reads the markup some senders add, which is the only way it knows trains", () => {
    const ld = (o: unknown) => `<html><body><script type="application/ld+json">${JSON.stringify(o)}</script><p>Your trip</p></body></html>`;
    const train = {
      "@context": "http://schema.org",
      "@type": "TrainReservation",
      reservationNumber: "ab12cd",
      reservationStatus: "http://schema.org/Confirmed",
      reservationFor: { "@type": "TrainTrip", trainNumber: "2150", trainCompany: { name: "Coast Rail" }, departureStation: { name: "New York Penn" }, departureTime: "2027-03-04T07:00:00-05:00", arrivalStation: { name: "Boston South" }, arrivalTime: "2027-03-04T10:42:00-05:00" },
      reservedTicket: { ticketedSeat: { seatNumber: "14A", seatSection: "4" } },
    };
    const m = mail("Coast Rail <tickets@rail.example.com>", "2027-02-12T15:00:00Z", "Your booking", "", { bodyHtml: ld([train]) });
    expect(read(m)).toMatchObject({ what: "booked", code: "AB12CD", legs: [{ kind: "train", company: "Coast Rail", number: "2150", time: "07:00", endTime: "10:42", seat: "Car 4, 14A", to: { name: "Boston South" } }] });
    expect(tripNoticeIn({ ...m, bodyHtml: '<script type="application/ld+json">{oops</script>' })).toBeNull();
  });
});

describe("what isn't a trip", () => {
  const nothing = (subject: string, body: string, more: Partial<Mail> = {}) => expect(tripNoticeIn(mail("Someone <a@shop.example.com>", "2027-02-12T15:00:00Z", subject, body, more)), subject).toBeNull();
  it("is left out", () => {
    nothing("Your table is booked", "Reservation confirmed\nTrattoria Example\nFriday, February 19, 2027\n7:30 PM\nConfirmation code: 12345678");
    nothing("Check in on your rewards", "You have 400 points. Check in now and check out our new flight of teas on Feb 20, 2027.");
    nothing("Your security code", "Confirmation code: 482913");
    nothing("Appointment reservation", "Your visit is on 03/01/2027 at 10:20 AM. Check in at window 4. Confirmation number 99887766");
    nothing("Fares from $59", "BNA to CMH from $59. Book by Mar 1, 2027", { labelIds: ["INBOX", "CATEGORY_PROMOTIONS"] });
  });
  it("is one you sent, forwarded, or threw away", () => {
    expect(tripNoticeIn({ ...american(), subject: "Fwd: Your trip confirmation" })).toBeNull();
    for (const label of ["SENT", "DRAFT", "SPAM", "TRASH"]) expect(tripNoticeIn({ ...american(), labelIds: [label] })).toBeNull();
  });
  it("is a receipt after the trip", () => {
    expect(tripNoticeIn(american("2027-03-05T15:00:00Z"))).toBeNull();
  });
});

describe("airports", () => {
  it("has a real time zone for each", () => {
    for (const zone of new Set([...AIRPORTS.values()].map((a) => a.zone))) expect(() => clockAt("2027-02-14", "12:00", zone), zone).not.toThrow();
    expect(AIRPORTS.size).toBeGreaterThan(1500);
    expect([airportNamed("NYC-LAGUARDIA"), airportNamed("NASHVILLE, TN"), airportNamed("Nowhere")]).toEqual(["LGA", "BNA", null]);
  });
  it("gives the time a clock there shows", () => {
    expect(new Date(clockAt("2027-02-14", "19:10", "America/New_York")).toISOString()).toBe("2027-02-15T00:10:00.000Z");
    // The day the clocks go forward.
    expect(new Date(clockAt("2027-03-14", "03:30", "America/New_York")).toISOString()).toBe("2027-03-14T07:30:00.000Z");
  });
});

const NOW = Date.parse("2027-02-10T12:00:00Z");
let threads = 0;
const dated = (m: Mail): DatedTripNotice => ({ ...read(m), date: m.date, threadId: `t${threads++}` });
const list = (mails: Mail[], now = NOW, trashed: number[] = []) => {
  threads = 0;
  const notices = mails.map(dated);
  const kept = new Map(notices.filter((_, i) => !trashed.includes(i)).map((n) => [n.threadId, { id: n.threadId } as ThreadSummary]));
  return bookingsFrom(notices, kept, "America/New_York", now);
};
const hotel = (subject = "Your Feb-16-2027 Confirmation #8100000001", sent = "2027-01-06T15:00:00Z") => mail("Harbor Light <stay@hotel.example.com>", sent, subject, HOTEL);
const again = (from: RegExp | string, to: string, sent: string, subject: string) => ({ ...american(sent), subject, bodyText: american().bodyText.replace(from, to), snippet: "" });

describe("the bookings", () => {
  it("come in order, as one trip named after where you're going", () => {
    const all = list([american(), hotel()]);
    expect(all.map((b) => [b.kind, b.day, b.status])).toEqual([["flight", "2027-02-14", "booked"], ["stay", "2027-02-16", "booked"], ["flight", "2027-02-21", "booked"]]);
    expect(new Set(all.map((b) => JSON.stringify(b.trip)))).toEqual(new Set([JSON.stringify({ name: "Lisbon", start: "2027-02-14", end: "2027-02-21" })]));
    expect(all[0]).toMatchObject({
      starts: Date.parse("2027-02-15T00:10:00Z"),
      ends: Date.parse("2027-02-15T07:05:00Z"),
      statusUrl: "https://www.flightaware.com/live/flight/AAL258",
      checkInUrl: "https://www.aa.com/",
      updates: [{ what: "booked", day: "2027-02-14", time: "19:10", thread: { id: "t0" } }],
    });
  });

  it("aren't repeated when an email says the same again", () => {
    const all = list([american(), american("2027-01-20T15:00:00Z")]);
    expect(all).toHaveLength(2);
    expect(all[0]!.updates).toHaveLength(1);
  });

  it("move when the airline changes them", () => {
    const [out] = list([american(), again(/7:10 PM/, "6:30 PM", "2027-01-20T15:00:00Z", "Your trip has changed")]);
    expect(out).toMatchObject({ time: "18:30", status: "booked", wasTime: null, updates: [{ what: "booked", time: "19:10" }, { what: "changed", time: "18:30" }] });
  });

  it("make way for the flight that replaces them", () => {
    const moved = again(/Sunday, February 14, 2027([\s\S]*?)7:10 PM\nAA 0258/, "Monday, February 15, 2027$19:20 PM\nAA 300", "2027-01-20T15:00:00Z", "Your new itinerary: change confirmed");
    const all = list([american(), moved]);
    expect(all.map((b) => `${b.number} ${b.day}`)).toEqual(["AA 300 2027-02-15", "AA 259 2027-02-21"]);
    expect(all[0]!.updates.map((u) => u.what)).toEqual(["booked", "changed"]);
  });

  it("show a delay beside the old time", () => {
    const late = mail(AMERICAN, "2027-02-14T20:00:00Z", "AA 258 is delayed", "Flight AA 258 is running late.\nNew departure time: 8:25 PM");
    const [out] = list([american(), late], Date.parse("2027-02-14T21:00:00Z"));
    expect(out).toMatchObject({ status: "delayed", wasTime: "19:10", time: "20:25", endTime: "08:20", endDay: "2027-02-15" });
    expect(out!.updates.map((u) => u.what)).toEqual(["booked", "delayed"]);
  });

  it("say once that it's time to check in", () => {
    const checkin = again("", "", "2027-02-10T10:00:00Z", "It's time to check in for your trip");
    const [out] = list([american(), checkin, { ...checkin, date: checkin.date + 1 }]);
    expect(out!.updates.map((u) => u.what)).toEqual(["booked", "checkin"]);
  });

  it("keep a cancelled one for a day", () => {
    const canceled = mail(AMERICAN, "2027-02-10T10:00:00Z", "Your trip has been canceled", "Confirmation code: QWERT2\nWe've canceled your trip.");
    expect(list([american(), hotel(), canceled]).map((b) => b.status)).toEqual(["canceled", "booked", "canceled"]);
    expect(list([american(), hotel(), canceled], NOW + 2 * 86_400_000).map((b) => b.kind)).toEqual(["stay"]);
  });

  it("go once they're over", () => {
    const at = (time: string) => list([american(), hotel()], Date.parse(time)).map((b) => b.kind);
    expect(at("2027-02-15T12:00:00Z")).toEqual(["flight", "stay", "flight"]);
    expect(at("2027-02-15T14:00:00Z")).toEqual(["stay", "flight"]);
    expect(at("2027-02-23T14:00:00Z")).toEqual([]);
  });

  it("go when every email about them is in the trash", () => {
    expect(list([american(), hotel()], NOW, [0]).map((b) => b.kind)).toEqual(["stay"]);
  });

  it("start another trip once you've been home", () => {
    const later = mail(AMERICAN, "2027-01-08T15:00:00Z", "Your trip confirmation", "Confirmation code: ASDFG3\nFriday, March 5, 2027\nLGA\n1:40 PM\nAA 4660\nBNA\n3:25 PM");
    expect(list([american(), later]).map((b) => b.trip.name)).toEqual(["Lisbon", "Lisbon", "Nashville"]);
  });
});

describe("the trips in the apps", () => {
  it("come with everything else on the first screen", async () => {
    const { env, call } = await signedInApp();
    const { bookings } = await call<Home>("/api/home?zone=America/New_York");
    expect(bookings.map((b) => [b.kind, b.company, b.status, b.to?.name])).toEqual([
      ["flight", "TAP Air Portugal", "delayed", "Lisbon"],
      ["ride", "Kestrel Cars", "booked", "Casa do Farol"],
      ["stay", "Casa do Farol", "booked", expect.anything()],
      ["flight", "TAP Air Portugal", "booked", "New York"],
    ]);
    expect(bookings[0]).toMatchObject({ wasTime: "19:10", time: "19:55", gate: "12", trip: { name: "Lisbon" }, updates: [{ what: "booked" }, { what: "delayed", thread: { id: "demo-flight-late" } }] });
    await relabel(env.DB as Db, "demo-hotel", ["TRASH"], []).stmt.run();
    expect((await call<Home>("/api/home")).bookings.map((b) => b.kind)).toEqual(["flight", "ride", "flight"]);
  });

  const stored = (id: string, m: Mail): ParsedMessage => ({ id, threadId: id, to: "", cc: "", bcc: "", replyTo: "", messageIdHeader: "", referencesHeader: "", attachments: [], ...m });

  it("are read once from mail stored before Tern knew about them", async () => {
    const db: Db = makeDb();
    const soon = (n: number) => new Date(Date.now() + n * 86_400_000).toLocaleDateString("en-US", { month: "long", day: "numeric", year: "numeric", timeZone: "UTC" });
    const booking = `Confirmation code: QWERT2\n${soon(9)}\nJFK\n7:10 PM\nAA 258\nLIS\n7:05 AM`;
    for (let i = 0; i < 20; i++) await upsertThread(db, `m${i}`, [stored(`m${i}`, mail(AMERICAN, new Date(Date.now() - i * 3_600_000).toISOString(), "Your trip confirmation", booking))], null);
    const count = async () => (await db.prepare("SELECT COUNT(*) AS n FROM trip_notices").first<{ n: number }>())!.n;
    expect(await count()).toBe(20);
    await db.prepare("DELETE FROM trip_notices").run();
    for (let i = 0; i < 3; i++) await readOlderTrips(db);
    expect([await count(), await getSetting(db, TRIPS_READ_KEY)]).toEqual([20, READ_ALL]);
    // An email that's gone takes what it said along.
    await upsertThread(db, "m0", [], null);
    expect(await count()).toBe(19);
  });

  it("booked before Tern had the mail are looked for once in Gmail", async () => {
    const db: Db = makeDb();
    await db.prepare("INSERT INTO account (id, email, refresh_token, access_token, access_expires_at) VALUES (1, 'you@example.com', 'rt', 'at', ?)").bind(Date.now() + 3_600_000).run();
    const ids = Array.from({ length: 13 }, (_, i) => `t${i}`);
    await upsertThread(db, "t0", [stored("t0", american())], null);
    const { impl, calls } = fakeGmail({ threads: Object.fromEntries(ids.map((id) => [id, gmailThread(id, ["Label_1"], "Your trip confirmation")])), search: { [TRIP_QUERY]: ids } });
    const client = new GmailClient({ GOOGLE_CLIENT_ID: "id", GOOGLE_CLIENT_SECRET: "s" } as Env, db, impl);
    expect(await findOlderTrips(db, client, 0)).toBe(0);
    expect(calls).toEqual([]);
    // One was already here.
    expect(await findOlderTrips(db, client, 35)).toBe(10);
    expect(await findOlderTrips(db, client, 35)).toBe(2);
    expect(await getSetting(db, TRIPS_FOUND_KEY)).toBe(READ_ALL);
    expect(await findOlderTrips(db, client, 35)).toBe(0);
    expect(calls.filter((c) => /threads$/.test(c))).toHaveLength(1);
    expect(await db.prepare("SELECT COUNT(*) AS n FROM threads").first()).toEqual({ n: 13 });
  });
});
