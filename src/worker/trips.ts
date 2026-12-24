import type { Booking, BookingUpdate, ThreadSummary } from "../shared/types";
import { checkInUrl, flightStatusUrl } from "./airlines";
import { AIRPORTS } from "./airports";
import { plusDays } from "./packages";
import { clockAt, type Leg, type TripNotice } from "./trip-reader";

// Puts together what every email said about each booking (trip-reader.ts), and the bookings into trips.

export interface DatedTripNotice extends TripNotice {
  threadId: string;
  date: number;
}

const HOUR = 3_600_000;
const DAY = 24 * HOUR;
/** How far back emails are looked at: airlines sell seats about eleven months ahead. */
export const TRIP_NOTICE_DAYS = 400;
/** How long each stays once it's over. */
const STAYS_ON = { flight: 6 * HOUR, train: 3 * HOUR, stay: 3 * HOUR, ride: 2 * HOUR };
/** A cancelled one stays with its stamp on for a day, so it doesn't just vanish. */
const CANCELED_FOR = DAY;

interface Item extends Leg {
  id: string;
  code: string | null;
  wasTime: string | null;
  status: Booking["status"];
  heardAt: number;
  updates: (Omit<BookingUpdate, "thread"> & { threadId: string })[];
}

const plain = (name: string) => name.toLowerCase().replace(/[^\p{L}\p{N}]/gu, "");
const travels = (leg: Leg) => leg.kind === "flight" || leg.kind === "train";
const place = (leg: Leg, end: "from" | "to") => leg[end]?.code ?? plain(leg[end]?.name ?? "");
const sameRoute = (a: Leg, b: Leg) => place(a, "from") === place(b, "from") && place(a, "to") === place(b, "to");
const overlap = (a: Leg, b: Leg) => a.day < (b.endDay ?? b.day) && b.day < (a.endDay ?? a.day);

/** The same booking, said again. */
function same(item: Item, leg: Leg, code: string | null): boolean {
  if (item.kind !== leg.kind) return false;
  if (travels(leg)) return item.number === leg.number && item.day === leg.day && place(item, "from") === place(leg, "from");
  if (leg.kind === "ride") return item.day === leg.day && item.company === leg.company && (item.time === leg.time || (code !== null && code === item.code) || (leg.from !== null && leg.from.name === item.from?.name));
  if (code && item.code) return code === item.code;
  // A cancellation can give only the days.
  return leg.company ? plain(item.company) === plain(leg.company) && overlap(item, leg) : item.day === leg.day && item.endDay === leg.endDay;
}

function itemsFrom(notices: DatedTripNotice[]): Item[] {
  let items: Item[] = [];
  const step = (item: Item, what: BookingUpdate["what"], n: DatedTripNotice) => {
    item.updates.push({ what, at: n.date, day: item.day, time: item.time, threadId: n.threadId });
    item.heardAt = n.date;
  };
  const tell = (item: Item, leg: Leg | null, n: DatedTripNotice) => {
    if (n.what === "canceled") {
      if (item.status !== "canceled") step(item, "canceled", n);
      item.status = "canceled";
      return;
    }
    const before = { ...item };
    if (leg) {
      const { kind: _, company, ...said } = leg;
      Object.assign(item, Object.fromEntries(Object.entries(said).filter(([, value]) => value !== null)), company ? { company } : {}, n.code ? { code: n.code } : {});
    }
    const moved = item.day !== before.day || item.time !== before.time;
    const differs = moved || (["number", "seat", "terminal", "gate"] as const).some((key) => before[key] !== null && item[key] !== before[key]);
    if (n.what === "delayed") {
      item.wasTime = moved && item.day === before.day ? (before.wasTime ?? before.time) : before.wasTime;
      item.status = "delayed";
      if (moved || before.status !== "delayed") step(item, "delayed", n);
      return;
    }
    if (moved || before.status === "canceled") Object.assign(item, { wasTime: null, status: "booked" });
    if (n.what === "checkin" && !item.updates.some((u) => u.what === "checkin")) step(item, "checkin", n);
    else if (differs || before.status === "canceled") step(item, before.status === "canceled" ? "booked" : "changed", n);
  };

  for (const n of notices) {
    // What has already left isn't news any more, and a code can be used again.
    const ahead = items.filter((item) => Date.parse(item.endDay ?? item.day) >= n.date - 2 * DAY);
    if (n.late) {
      const { number, time } = n.late;
      const late = ahead.filter((item) => item.number === number && Math.abs(clockAt(item.day, item.time, zoneAt(item) ?? "UTC") - n.date) < 2 * DAY)[0];
      if (late) tell(late, { ...late, time, ...laterBy(late, time) }, n);
      continue;
    }
    if (!n.legs.length) {
      for (const item of ahead) if (n.code && item.code === n.code) tell(item, null, n);
      continue;
    }
    const left = new Set(n.legs);
    const told = new Set<Item>();
    const match = (fits: (item: Item, leg: Leg) => boolean) => {
      for (const leg of [...left]) {
        const item = ahead.find((i) => !told.has(i) && i.kind === leg.kind && fits(i, leg));
        if (!item) continue;
        tell(item, leg, n);
        told.add(item);
        left.delete(leg);
      }
    };
    match((item, leg) => same(item, leg, n.code));
    if (n.what === "canceled") continue;
    // Then what moved: first the same route at another time, then whatever took its place.
    const sameCode = (item: Item) => n.code !== null && item.code === n.code;
    if (n.code) match((item, leg) => sameCode(item) && sameRoute(item, leg) && item.status !== "canceled");
    if (n.what === "changed") {
      match((item, leg) => sameCode(item) && item.status !== "canceled" && travels(leg));
      // A new itinerary lists the whole of it, so what it leaves out is gone.
      items = items.filter((item) => !(ahead.includes(item) && sameCode(item) && travels(item) && !told.has(item) && Date.parse(item.day) > n.date));
    }
    for (const leg of left) {
      const item: Item = { ...leg, id: [leg.kind, n.code ?? plain(leg.company), leg.number ?? "", leg.day, leg.time ?? ""].join(":"), code: n.code, wasTime: null, status: n.what === "delayed" ? "delayed" : "booked", heardAt: n.date, updates: [] };
      step(item, n.what, n);
      items.push(item);
    }
  }
  return items;
}

const minutes = (time: string) => Number(time.slice(0, 2)) * 60 + Number(time.slice(3));

/** The arrival of a flight that leaves later than it was going to. */
function laterBy(item: Item, time: string): Partial<Leg> {
  if (!item.time || !item.endTime || !item.endDay) return {};
  // Past midnight it leaves the day after.
  const moved = (minutes(time) - minutes(item.time) + 1440) % 1440;
  const ends = minutes(item.endTime) + moved;
  const clock = `${String(Math.floor((ends % 1440) / 60)).padStart(2, "0")}:${String(ends % 60).padStart(2, "0")}`;
  return { day: time < item.time ? plusDays(item.day, 1) : item.day, endDay: ends >= 1440 ? plusDays(item.endDay, 1) : item.endDay, endTime: clock };
}

const zoneAt = (leg: Leg, end: "from" | "to" = "from") => AIRPORTS.get(leg[end]?.code ?? "")?.zone;

interface Timed extends Item {
  starts: number;
  ends: number;
}

/** When each is anywhere. A hotel's clock is the one where the last flight before it landed. */
function timed(items: Item[], zone: string): Timed[] {
  const flights = items.filter((i) => i.kind === "flight" && i.status !== "canceled").sort((a, b) => a.day.localeCompare(b.day) || (a.time ?? "").localeCompare(b.time ?? ""));
  const clock = (item: Item) => {
    const landed = flights.filter((f) => (f.endDay ?? f.day) <= item.day && f.day >= plusDays(item.day, -30)).at(-1);
    return zoneAt(item) ?? zoneAt(item, "to") ?? (landed ? zoneAt(landed, "to") : undefined) ?? zone;
  };
  return items
    .map((item) => {
      const here = clock(item);
      const there = item.kind === "flight" ? (zoneAt(item, "to") ?? here) : here;
      const starts = clockAt(item.day, item.time ?? (item.kind === "stay" ? "15:00" : "12:00"), here);
      const ends = item.endDay ? clockAt(item.endDay, item.endTime ?? (item.kind === "stay" ? "11:00" : "23:59"), there) : starts + HOUR;
      return { ...item, starts, ends: Math.max(starts, ends) };
    })
    .sort((a, b) => a.starts - b.starts || a.ends - b.ends);
}

/** Airports that serve one city, so a trip that leaves from one and comes back to another is over. */
const CITIES = ["JFK LGA EWR", "ORD MDW", "SFO OAK SJC", "LAX BUR SNA LGB ONT", "DCA IAD BWI", "DFW DAL", "IAH HOU", "MIA FLL PBI", "LHR LGW STN LTN LCY", "CDG ORY", "HND NRT"];
const cityOf = (leg: Leg, end: "from" | "to") => {
  const at = place(leg, end);
  return CITIES.find((codes) => at && codes.split(" ").includes(at)) ?? at;
};

interface Trip {
  items: Timed[];
  home: string | null;
  /** Where the last flight or train went. */
  at: string | null;
  ends: number;
  over: boolean;
}

const JOINS = 2 * DAY;
/** While you're away, what comes next belongs to the trip even after a while. */
const AWAY = 14 * DAY;
const LONG_AWAY = 30 * DAY;

/** Bookings that belong to one trip: they follow on from each other, until you're home again. */
function tripsOf(items: Timed[]): Trip[] {
  const trips: Trip[] = [];
  for (const item of items) {
    const last = trips.at(-1);
    const leavesFrom = travels(item) ? cityOf(item, "from") : null;
    const follows =
      last &&
      (last.over
        ? // The ride home from the airport.
          item.kind === "ride" && item.starts - last.ends < 8 * HOUR
        : item.starts <= last.ends + JOINS ||
          (last.at !== null &&
            leavesFrom !== last.home &&
            item.starts <= last.ends + (leavesFrom && cityOf(item, "to") === last.home ? LONG_AWAY : AWAY)));
    const trip: Trip = follows ? last : { items: [], home: null, at: null, ends: 0, over: false };
    if (!follows) trips.push(trip);
    trip.items.push(item);
    trip.ends = Math.max(trip.ends, item.ends);
    if (travels(item) && item.status !== "canceled") {
      trip.home ??= leavesFrom;
      trip.at = cityOf(item, "to");
      trip.over = trip.at === trip.home;
    }
  }
  return trips;
}

/** Where a trip goes: the place you're in longest. */
function nameOf(trip: Trip): string {
  const going = trip.items.filter((i) => i.status !== "canceled");
  const all = going.length ? going : trip.items;
  const legs = all.filter(travels);
  const away = legs
    .map((leg, i) => ({ name: leg.to?.name ?? "", home: cityOf(leg, "to") === trip.home, stays: (legs[i + 1]?.starts ?? Infinity) - leg.ends }))
    .filter((l) => !l.home && l.name)
    .sort((a, b) => b.stays - a.stays)[0];
  const stay = all.find((i) => i.kind === "stay");
  return away?.name || stay?.to?.name || stay?.company || all.find((i) => i.to?.name)?.to?.name.split(",")[0] || all[0]!.company;
}

/** What's booked and not over, soonest first. Emails must come oldest first. */
export function bookingsFrom(notices: DatedTripNotice[], threads: Map<string, ThreadSummary>, zone: string, now = Date.now()): Booking[] {
  // Old trips are only worth the time while something may still come of them.
  const recent = itemsFrom(notices).filter((item) => Date.parse(item.endDay ?? item.day) >= now - 40 * DAY);
  const current = (item: Timed) => (item.status === "canceled" ? now < item.heardAt + CANCELED_FOR : now < item.ends + STAYS_ON[item.kind]);
  return tripsOf(timed(recent, zone)).flatMap((trip) => {
    const shown = trip.items.filter((item) => current(item) && item.updates.some((u) => threads.has(u.threadId)));
    if (!shown.length) return [];
    const summary = { name: nameOf(trip), start: trip.items[0]!.day, end: trip.items.map((i) => i.endDay ?? i.day).sort().at(-1)! };
    return shown.map(({ heardAt: _, updates, ...item }): Booking => ({
      ...item,
      statusUrl: item.kind === "flight" ? flightStatusUrl(item.number) : null,
      checkInUrl: item.kind === "flight" ? checkInUrl(item.number) : null,
      trip: summary,
      thread: threads.get(updates.filter((u) => threads.has(u.threadId)).at(-1)!.threadId)!,
      updates: updates.map(({ threadId, ...u }) => ({ ...u, thread: threads.get(threadId) ?? null })),
    }));
  });
}
