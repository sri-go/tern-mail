import type { BookingKind, TripPlace } from "../shared/types";
import { AIRLINE_CODES, airlineName, airlineNamed } from "./airlines";
import { airportNamed, AIRPORTS } from "./airports";
import { gmailTab } from "./categories";
import type { ParsedMessage } from "./mime";
import { isoDay, plusDays, shopName, titled, wordsOf } from "./packages";

// Flights, stays and rides, read from the emails that confirm them. Like packages it's all plain rules:
// no AI sees the mail for this, and no airline or travel service is asked. trips.ts puts what the emails
// say together.

/** A booking as one email gives it. Days and times are what the clock there shows. */
export interface Leg {
  kind: BookingKind;
  company: string;
  /** "AA 100". */
  number: string | null;
  from: TripPlace | null;
  to: TripPlace | null;
  day: string;
  time: string | null;
  endDay: string | null;
  endTime: string | null;
  seat: string | null;
  terminal: string | null;
  gate: string | null;
  address: string | null;
}

export interface TripNotice {
  what: "booked" | "changed" | "checkin" | "delayed" | "canceled";
  /** The confirmation code. */
  code: string | null;
  legs: Leg[];
  /** A delay that gives the flight and its new time but not the rest of it. */
  late: { number: string; time: string } | null;
}

type Mail = Pick<ParsedMessage, "fromName" | "fromEmail" | "subject" | "snippet" | "date" | "labelIds" | "bodyText" | "bodyHtml">;

const DAY = 86_400_000;

/** Most mail stops here, before its HTML is read. */
const MAY_TRIP = /flight|itinerary|\be-?ticket|\btrip\b|travel|airline|airways|boarding|reservation|booking|check(ing)?[- ]?in\b|\bhotel\b|\bstay\b|confirmation (code|number|#)|\bpick-?up is at\b|\bconfirmed: your\b|you['’]re going to|\btrain\b/i;
export const mayTrip = (m: Pick<Mail, "subject" | "snippet" | "bodyText">) => MAY_TRIP.test(`${m.subject}\n${m.snippet}\n${m.bodyText.slice(0, 600)}`);

// ---------- days and times ----------

const MONTHS = ["jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep", "oct", "nov", "dec"];
const MONTH = "(?:jan(?:uary)?|feb(?:ruary)?|mar(?:ch)?|apr(?:il)?|may|june?|july?|aug(?:ust)?|sept?(?:ember)?|oct(?:ober)?|nov(?:ember)?|dec(?:ember)?)\\b\\.?";
const WEEKDAY = "(?:sun|mon|tue|wed|thu|fri|sat)(?:day|sday|nesday|rsday|urday|s|r|rs)?\\b\\.?";
const WEEKDAYS = ["sun", "mon", "tue", "wed", "thu", "fri", "sat"];
/** After a day of the month: not the start of a time or of a longer number. */
const DAY_ENDS = "(?:st|nd|rd|th)?(?!\\d|:\\d| ?[ap]\\.?m\\b)";
const DATE = new RegExp(
  `(?<![\\w-])(?:(?<weekday>${WEEKDAY})[,\\s]*)?(?:${[
    "(?<isoYear>20\\d\\d)-(?<isoMonth>\\d\\d)-(?<isoDay>\\d\\d)",
    `(?<month>${MONTH})[\\s-]*(?<day>\\d{1,2})${DAY_ENDS}(?:(?:,\\s*|\\s+|-)(?<year>20\\d\\d)\\b)?`,
    `(?<dayFirst>\\d{1,2})(?:st|nd|rd|th)?[ -]?(?<monthNext>${MONTH.replace("\\b\\.?", "")})(?:(?:[ ,-]{1,2}(?<yearNext>20\\d\\d)|(?<yearShort>\\d\\d))(?![\\d:])|(?![a-z]| ?\\d))`,
    "(?<m>\\d{1,2})/(?<d>\\d{1,2})/(?<y>20\\d\\d|\\d\\d)(?!\\d)",
  ].join("|")})`,
  "gi",
);

const monthOf = (name: string) => MONTHS.indexOf(name.slice(0, 3).toLowerCase()) + 1;

/** The day a month and a day name. Without a year it's the coming one, or the one that falls on that weekday. */
function dayOf(sent: number, month: number, day: number, year?: string, weekday?: string): string | null {
  if (month < 1 || month > 12 || day < 1 || day > 31) return null;
  const at = (y: number) => Date.UTC(y, month - 1, day);
  let time: number | undefined;
  if (year) time = at(Number(year.length === 2 ? `20${year}` : year));
  else {
    const years = [-1, 0, 1].map((n) => at(new Date(sent).getUTCFullYear() + n));
    const near = years.filter((t) => t > sent - 30 * DAY);
    const falls = weekday ? WEEKDAYS.indexOf(weekday.slice(0, 3).toLowerCase()) : -1;
    time = near.find((t) => new Date(t).getUTCDay() === falls) ?? near[0];
  }
  // Nobody books further ahead, so it was some other date.
  return time !== undefined && Math.abs(time - sent) < 400 * DAY ? isoDay(time) : null;
}

interface At {
  at: number;
  end: number;
}
interface Dated extends At {
  day: string;
}

function datesIn(text: string, sent: number): Dated[] {
  return [...text.matchAll(DATE)].flatMap((m) => {
    const g = m.groups!;
    const day = g.isoYear
      ? dayOf(sent, Number(g.isoMonth), Number(g.isoDay), g.isoYear)
      : g.month
        ? dayOf(sent, monthOf(g.month), Number(g.day), g.year, g.weekday)
        : g.monthNext
          ? dayOf(sent, monthOf(g.monthNext), Number(g.dayFirst), g.yearNext ?? g.yearShort, g.weekday)
          : dayOf(sent, Number(g.m), Number(g.d), g.y, g.weekday);
    return day ? [{ day, at: m.index, end: m.index + m[0].length }] : [];
  });
}

interface Timed extends At {
  time: string;
}

function timesIn(text: string): Timed[] {
  const time = (m: RegExpMatchArray, hour: number, minute: string): Timed => ({ time: `${String(hour).padStart(2, "0")}:${minute}`, at: m.index!, end: m.index! + m[0].length });
  const halves = [...text.matchAll(/(?<![\d:])(\d{1,2})(?::(\d\d))? ?([ap])\.?m\b\.?/gi)]
    .filter((m) => Number(m[1]) >= 1 && Number(m[1]) <= 12)
    .map((m) => time(m, (Number(m[1]) % 12) + (m[3]!.toLowerCase() === "p" ? 12 : 0), m[2] ?? "00"));
  if (halves.length) return halves;
  return [...text.matchAll(/(?<![\d:/])([01]?\d|2[0-3]):([0-5]\d)(?![\d:])/g)].map((m) => time(m, Number(m[1]), m[2]!));
}

const offsets = new Map<string, Intl.DateTimeFormat>();
/** When a clock in that zone shows this day and time. */
export function clockAt(day: string, time: string | null, zone: string): number {
  let format = offsets.get(zone);
  if (!format) {
    format = new Intl.DateTimeFormat("en-CA", { timeZone: zone, hourCycle: "h23", year: "numeric", month: "2-digit", day: "2-digit", hour: "2-digit", minute: "2-digit" });
    offsets.set(zone, format);
  }
  const wanted = Date.parse(`${day}T${time ?? "00:00"}:00Z`);
  let at = wanted;
  // Twice, for a day when the clocks change.
  for (let i = 0; i < 2; i++) {
    const p = Object.fromEntries(format.formatToParts(at).map((part) => [part.type, part.value]));
    at += wanted - Date.parse(`${p.year}-${p.month}-${p.day}T${p.hour}:${p.minute}:00Z`);
  }
  return at;
}

// ---------- flights ----------

interface Token extends At {
  type: "A" | "F" | "T";
  value: string;
}

const AIRLINE = AIRLINE_CODES.join("|");
const NUMBERED = new RegExp(`(?<![\\w#])(${AIRLINE})(?:\\s?#\\s?| )?(\\d{1,4})(?![\\d:/.]|\\w| ?[ap]\\.?m\\b)`, "g");
const NAMED = /(?<![\w-])((?:[A-Z][A-Za-z]+ ){0,2}[A-Z][A-Za-z]+),? (?:flight )?#?(\d{2,4})(?![\d:/.,]|\w| ?(?:hours?|hrs|days?|min(?:ute)?s?|years?|times|cities|points|miles|%))/gi;
const BARE = /\bflight(?: ?(?:#|no\.?|number))?:?\s*#?\s*(\d{2,4})(?![\d:/.]|\w| ?of\b)/gi;

const flightNumber = (airline: string, digits: string) => `${airline} ${Number(digits)}`;

/** The flight numbers in a text. `airline` is whose email it is, for one that says only "Flight 123". */
function flightsIn(text: string, airline: string | null): Token[] {
  const found: Token[] = [];
  const add = (m: RegExpMatchArray, code: string | null, digits: string) => {
    const [at, end] = [m.index!, m.index! + m[0].length];
    if (code && Number(digits) && !found.some((f) => f.at < end && at < f.end)) found.push({ type: "F", value: flightNumber(code, digits), at, end });
  };
  for (const m of text.matchAll(NUMBERED)) if (m[2]!.length > 1 || !m[0].includes(" ")) add(m, m[1]!, m[2]!);
  for (const m of text.matchAll(NAMED)) add(m, airlineNamed(m[1]!), m[2]!);
  for (const m of text.matchAll(BARE)) add(m, airline, m[1]!);
  return found.sort((a, b) => a.at - b.at);
}

const SEAT = "\\d{1,2}[A-HJ-L]";

/** Airport codes, only where one is meant: many are words, or states, or initials. */
function airportsIn(text: string, times: Timed[], dates: Dated[]): Token[] {
  const found: Token[] = [];
  let at = 0;
  let coded = false;
  const lines = text.split("\n").map((line) => {
    const start = at;
    at += line.length + 1;
    return { line, start };
  });
  for (const [i, { line, start }] of lines.entries()) {
    const codes: Token[] = [];
    for (const m of line.matchAll(/(?<![A-Za-z0-9])[A-Z]{3}(?![A-Za-z0-9])/g)) {
      const airport = AIRPORTS.get(m[0]);
      const [from, end] = [start + m.index, start + m.index + 3];
      if (!airport || dates.some((d) => d.at < end && from < d.end)) continue;
      const [before, after] = [line.slice(0, m.index), line.slice(m.index + 3)];
      const meant =
        !(before + after).trim() ||
        (/\($/.test(before) && /^[),\s-]/.test(after)) ||
        /\b(departs?|departing|arrives?|arriving|from|depart(ure)?|arrival):? $/i.test(before) ||
        /^ ?(-|–|—|→|>|to) ?[A-Z]{3}\b/.test(after) ||
        /\b[A-Z]{3} ?(-|–|—|→|>|to) ?$/.test(before) ||
        times.some((t) => (t.at >= end && !text.slice(end, t.at).trim()) || (t.end <= from && !text.slice(t.end, from).trim())) ||
        `${before} ${after}`.toLowerCase().includes(airport.city.toLowerCase());
      // "JFK-LAX 12C" only says who sits where.
      const seated = new RegExp(`^ ?(?:(?:-|–|—|→|>|to) ?[A-Z]{3})?[\\s:]{0,3}${SEAT}\\b`).test(text.slice(end, end + 24));
      if (meant && !seated) codes.push({ type: "A", value: m[0], at: from, end });
    }
    // Some airlines print only the city, just above its time.
    if (!codes.length && !coded && line.length < 32) {
      const code = airportNamed(line);
      const next = start + line.length + 1;
      if (code && times.some((t) => t.at === next)) codes.push({ type: "A", value: code, at: start, end: start + line.length });
    }
    if (lines[i]!.line.trim()) coded = codes.length > 0;
    found.push(...codes);
  }
  return found;
}

/** The orders airlines print a flight in: its number, its airports and its times, leaving out the dates. */
const ORDERS = ["ATFAT", "FATAT", "FTTAA", "AAFTT", "ATATF", "FAATT", "AATTF", "FTATA", "TATAF", "AFATT", "TAFTA", "TTAAF"];
const NOT_A_FLIGHT = /\b(board\w*|doors?|origina\w*|check[- ]?in|gate closes?|previous\w*|was)\W*(at|time|by|from)?\W*$/i;
const HOUR = 3_600_000;

/** The flight five tokens make, if they make one. */
function flightFrom(tokens: Token[], dates: Dated[]): (Leg & At & { until: number }) | null {
  const [flight] = tokens.filter((t) => t.type === "F");
  const [from, to] = tokens.filter((t) => t.type === "A");
  const [out, back] = tokens.filter((t) => t.type === "T");
  if (from!.value === to!.value) return null;
  const [at, end] = [tokens[0]!.at, tokens.at(-1)!.end];
  // Two dates side by side are the departure's and the arrival's.
  const own = dates.filter((d) => d.at >= at && d.at < out!.at);
  const date = own[0] ?? leading(dates.filter((d) => d.at < at)) ?? dates.find((d) => d.at >= at && d.at < end) ?? (new Set(dates.map((d) => d.day)).size === 1 ? dates[0] : undefined);
  if (!date) return null;
  const leaves = clockAt(date.day, out!.value, AIRPORTS.get(from!.value)!.zone);
  // The arrival's day is the first that makes it a flight. Over the date line it can be the day before.
  const endDay = [-1, 0, 1, 2]
    .map((n) => plusDays(date.day, n))
    .find((day) => clockAt(day, back!.value, AIRPORTS.get(to!.value)!.zone) - leaves > HOUR / 3);
  if (!endDay || clockAt(endDay, back!.value, AIRPORTS.get(to!.value)!.zone) - leaves > 20 * HOUR) return null;
  const place = (code: string): TripPlace => ({ code, name: AIRPORTS.get(code)!.city });
  return {
    kind: "flight",
    company: airlineName(flight!.value.slice(0, 2))!,
    number: flight!.value,
    from: place(from!.value),
    to: place(to!.value),
    day: date.day,
    time: out!.value,
    endDay,
    endTime: back!.value,
    seat: null,
    terminal: null,
    gate: null,
    address: null,
    at,
    end,
    // Where the arrival's side begins, whose terminal and gate aren't where you leave from.
    until: Math.min(...[to!.at, back!.at].filter((n) => n > out!.at)),
  };
}

/** The last date before a flight, or the first of two that stand side by side. */
function leading(before: Dated[]): Dated | undefined {
  const last = before.at(-1);
  const other = before.at(-2);
  return last && other && last.at - other.end <= 1 ? other : last;
}

export function flightLegs(text: string, sent: number, airline: string | null): Leg[] {
  const dates = datesIn(text, sent);
  const times = timesIn(text);
  const flights = flightsIn(text, airline);
  if (!flights.length || !dates.length) return [];
  const clocks = times
    .filter((t) => !NOT_A_FLIGHT.test(text.slice(Math.max(0, t.at - 30), t.at)))
    .map((t): Token => ({ type: "T", value: t.time, at: t.at, end: t.end }));
  const tokens = [...flights, ...airportsIn(text, times, dates), ...clocks]
    .sort((a, b) => a.at - b.at)
    // A flight's number is often printed twice in a row.
    .filter((t, i, all) => t.type !== "F" || all[i - 1]?.value !== t.value);
  const shape = tokens.map((t) => t.type).join("");
  // An email prints all its flights the same way, so the order that finds most of them is the one it uses.
  let best: ReturnType<typeof flightFrom>[] = [];
  let width = Infinity;
  for (const order of ORDERS) {
    const legs: NonNullable<ReturnType<typeof flightFrom>>[] = [];
    for (let i = shape.indexOf(order); i >= 0; ) {
      const leg = flightFrom(tokens.slice(i, i + order.length), dates);
      if (leg) legs.push(leg);
      i = shape.indexOf(order, i + (leg ? order.length : 1));
    }
    const wide = legs.reduce((sum, leg) => sum + leg.end - leg.at, 0);
    if (legs.length > best.length || (legs.length === best.length && wide < width)) [best, width] = [legs, wide];
  }
  const legs = best as NonNullable<ReturnType<typeof flightFrom>>[];
  const seen = new Map<string, Leg>();
  for (const { at, end: _, until, ...leg } of legs) {
    const key = `${leg.number} ${leg.day} ${leg.from!.code}`;
    if (seen.has(key)) continue;
    const near = text.slice(at, until);
    leg.terminal = /\bterminal:?\s*([A-Z]?\d{1,2}[A-Z]?|[A-Z])\b/i.exec(near)?.[1]?.toUpperCase() ?? null;
    leg.gate = /\bgate:?\s*([A-Z]?\d{1,3}[A-Z]?)\b/i.exec(near)?.[1]?.toUpperCase() ?? null;
    leg.seat = seatsOn(leg, text, flights);
    seen.set(key, leg);
  }
  return [...seen.values()];
}

/** Everyone's seats on a flight, given beside its route or after its number. */
function seatsOn(leg: Leg, text: string, flights: Token[]): string | null {
  const seats = new Set<string>();
  const add = (list: string) => list.match(new RegExp(SEAT, "g"))?.forEach((seat) => seats.add(seat.replace(/^0/, "")));
  const list = `(${SEAT}(?:\\s*,\\s*${SEAT})*)\\b`;
  for (const m of text.matchAll(new RegExp(`\\b${leg.from!.code} ?(?:-|–|—|→|to) ?${leg.to!.code}[\\s:]{0,3}${list}`, "g"))) add(m[1]!);
  for (const m of text.matchAll(new RegExp(`\\b(?:Seats?|SEATS?)(?: (?:number|assignment)s?)?:?\\s*${list}`, "g"))) {
    if (flights.filter((f) => f.at < m.index).at(-1)?.value === leg.number) add(m[1]!);
  }
  for (const f of flights) if (f.value === leg.number) add(new RegExp(`^\\s*${list}`).exec(text.slice(f.end, f.end + 40))?.[1] ?? "");
  return seats.size ? [...seats].sort((a, b) => parseInt(a) - parseInt(b) || a.localeCompare(b)).slice(0, 9).join(", ") : null;
}

// ---------- stays ----------

const CHECK_IN = /\bcheck[- ]?in\b(?! (online|now|for your)\b)/gi;
const CHECK_OUT = /\bcheck[- ]?out\b/gi;
const STREET = /^\d{1,6}[A-Z]?[ -][^\n]*\b(st|street|ave|avenue|rd|road|blvd|boulevard|dr|drive|way|ln|lane|hwy|highway|pkwy|parkway|plaza|pl|place|sq|square|ct|court|broadway|row|terrace|circle|cir|pike|quay|[NSEW]{1,2}|north|south|east|west)\b/i;
const POSTCODE = /\b[A-Z]{2},? \d{5}(-\d{4})?\b/;

/** Two days that make a stay. */
const nights = (a: string | undefined, b: string | undefined) => {
  const n = a && b ? (Date.parse(b) - Date.parse(a)) / DAY : 0;
  return n > 0 && n <= 60;
};

/** The days in "May 28 – Jun 1" or "May 24 – 29". */
function spanIn(text: string, sent: number): [string, string] | null {
  const m = new RegExp(`(${MONTH}) (\\d{1,2})\\s*[-–—]\\s*(?:(${MONTH}) )?(\\d{1,2})(?!\\d|:)(?:, (20\\d\\d))?`, "i").exec(text);
  if (!m) return null;
  const start = dayOf(sent, monthOf(m[1]!), Number(m[2]), m[5]);
  const end = start && dayOf(Date.parse(start), monthOf(m[3] ?? m[1]!), Number(m[4]), m[5]);
  return start && end && nights(start, end) ? [start, end] : null;
}

function stayDays(text: string, sent: number): { days: [string, string]; at: number; end: number } | null {
  const dates = datesIn(text, sent);
  const outs = [...text.matchAll(CHECK_OUT)];
  for (const label of [...text.matchAll(CHECK_IN)].slice(0, 8)) {
    const out = outs.find((m) => m.index > label.index);
    if (!out || out.index - label.index > 400) continue;
    const end = out.index + out[0].length;
    const above = (at: number) => dates.find((d) => d.end <= at && !text.slice(d.end, at).trim())?.day;
    const after = dates.filter((d) => d.at > label.index && d.at < end + 200);
    const before = dates.filter((d) => d.end <= label.index && d.at > label.index - 200);
    const pairs: [string | undefined, string | undefined][] = [
      [above(label.index), above(out.index)],
      [after[0]?.day, after.find((d) => d.day > after[0]!.day)?.day],
      [before.at(-2)?.day, before.at(-1)?.day],
    ];
    const days = pairs.find(([a, b]) => nights(a, b));
    if (days) return { days: days as [string, string], at: label.index, end };
  }
  return null;
}

function stayIn(m: Mail, text: string): Leg | null {
  const found = stayDays(text, m.date);
  if (!found) return null;
  const [checkIn, checkOut] = timesIn(text.slice(found.at, found.end + 200));
  const lines = text.split("\n").map((line) => line.trim());
  const street = lines.findIndex((line) => STREET.test(line) || POSTCODE.test(line));
  const address: string[] = [];
  for (const line of street < 0 ? [] : lines.slice(street, street + 7)) {
    if (address.length && /^\+|phone|check|front desk|directions|\bmap\b|\(\d{3}\)|^-+$|@|:/i.test(line)) break;
    address.push(line.replace(/,$/, ""));
    if (POSTCODE.test(address.join(" "))) break;
  }
  const where = address.join(", ").replace(/, ([A-Z]{2}), (\d{5})/, ", $1 $2");
  const city = /(?:^|, )([A-Za-z][A-Za-z .'’-]+),? [A-Z]{2},? \d{5}/.exec(where)?.[1]?.trim() ?? /\ball set for ([A-Z][^\n!.,]{1,30})/.exec(text)?.[1]?.trim() ?? "";
  // A hotel's name stands over its address, and a home's over who lets it.
  const above = lines.slice(0, Math.max(street, 0)).filter((line) => /[A-Za-z]{3}/.test(line) && !/^address:?$/i.test(line)).at(-1) ?? "";
  const listing = /\ball set for [^\n]+\n(?:[^\n]*\d★[^\n]*\n)?([^\n]{3,80})\n/.exec(text)?.[1];
  // A chain's hotels give their own name under the chain's.
  const chain = shopName(m.fromName);
  const branded = above && lines[lines.lastIndexOf(above, street) - 1] === chain ? `${chain} ${above}` : above;
  const said = /\b(?:stay|reservation|booking) (?:at|with) (?:the )?([A-Z][^\n.,!|]{2,50})/.exec(`${m.subject}\n${text}`)?.[1];
  const name = listing ?? (above.length <= 60 && !/[.!?:]$|\b(your|you|we)\b/i.test(above) ? branded : "");
  return {
    kind: "stay",
    company: tidyName(name || said || chain),
    number: null,
    from: null,
    to: { code: null, name: city === city.toUpperCase() ? titled(city) : city },
    day: found.days[0],
    time: checkIn && checkIn.time >= "10:00" ? checkIn.time : null,
    endDay: found.days[1],
    endTime: checkOut && checkOut.time <= "16:00" ? checkOut.time : null,
    seat: null,
    terminal: null,
    gate: null,
    address: where || null,
  };
}

/** Capitals are shouting, except in short words, which can be initials. */
const tidyName = (name: string) => (name === name.toUpperCase() ? titled(name) : name).trim().slice(0, 80);

// ---------- rides ----------

const RIDES = /(^|[@.])(uber|lyft|lyftmail)\.com$/i;

function rideIn(m: Mail, text: string): Leg | null {
  const all = `${m.subject}\n${text}`;
  const [date] = datesIn(all, m.date);
  const pickup = /\bpick-?up\b[^\n]{0,20}?\bat (\d{1,2}(?::\d\d)? ?[ap]\.?m)\b/i.exec(all)?.[1];
  const [time, dropoff] = pickup ? [timesIn(pickup)[0], undefined] : timesIn(all);
  if (!date || !time) return null;
  const place = (line: string | undefined): TripPlace | null => {
    if (!line) return null;
    // "Terminal B, LaGuardia Airport (LGA), Queens, NY"
    const [, airport, code] = /^(.*?) ?\(([A-Z]{3})\)/.exec(line) ?? [];
    return { code: code && AIRPORTS.has(code) ? code : null, name: (airport ?? line).replace(/^terminal \w+, /i, "").replace(/[.,]$/, "").slice(0, 80) };
  };
  const pickedUp = /\bpick-?up\b[^\n]{0,30}\bfrom:?\s+([^\n]{3,120}?)(?:\. |\.?\n|$)/i.exec(text)?.[1] ?? /\bpick-?up at\n([^\n]{3,120})/i.exec(text)?.[1];
  // Below the drop-off's time come both addresses, the one you're picked up at first.
  const below = (/\bdrop-?off(?: at| location)?:?\s+([\s\S]{3,400}?)(?=\n(?:payment|your driver|cancel|edit)|$)/i.exec(text)?.[1] ?? "")
    .split("\n")
    .filter((line, i, all) => line !== pickedUp && !/\d{1,2}:\d\d/.test(line) && !(all[i - 1] === pickedUp && /^[A-Za-z .]+, [A-Z]{2}\b/.test(line)));
  const droppedOff = below.find((line) => /\([A-Z]{3}\)/.test(line)) ?? below[0];
  return {
    kind: "ride",
    company: shopName(m.fromName) || "Ride",
    number: null,
    from: place(pickedUp),
    to: place(droppedOff),
    day: date.day,
    time: time.time,
    endDay: dropoff && dropoff.time > time.time ? date.day : null,
    endTime: dropoff && dropoff.time > time.time ? dropoff.time : null,
    seat: null,
    terminal: null,
    gate: null,
    address: null,
  };
}

// ---------- the markup some senders add for this ----------

type Json = Record<string, unknown>;
const isJson = (v: unknown): v is Json => typeof v === "object" && v !== null && !Array.isArray(v);
const flat = (v: unknown): Json[] => (Array.isArray(v) ? v.flatMap(flat) : isJson(v) ? [v, ...flat(v["@graph"])] : []);
const words = (v: unknown, max = 80): string => (typeof v === "string" || typeof v === "number" ? String(v).replace(/\s+/g, " ").trim().slice(0, max) : "");
const within = (v: unknown, ...path: string[]): unknown => path.reduce<unknown>((at, key) => (isJson(at) ? at[key] : undefined), v);

/** The local day and time of "2027-03-04T20:15:00-08:00". */
function moment(v: unknown): [day: string, time: string | null] | null {
  const m = /^(20\d\d-[01]\d-[0-3]\d)(?:T([0-2]\d:[0-5]\d))?/.exec(words(v));
  return m && !Number.isNaN(Date.parse(m[1]!)) ? [m[1]!, m[2] ?? null] : null;
}

function markedUp(html: string): { leg: Leg; code: string | null; canceled: boolean }[] {
  return [...html.matchAll(/<script[^>]*application\/ld\+json[^>]*>([\s\S]*?)<\/script>/gi)].flatMap((script) => {
    let parsed: unknown;
    try {
      parsed = JSON.parse(script[1]!);
    } catch {
      return [];
    }
    return flat(parsed).slice(0, 40).flatMap((r) => {
      const leg = markedLeg(r);
      if (!leg) return [];
      return [{ leg, code: words(r.reservationNumber, 20).toUpperCase() || null, canceled: /Cancell?ed/i.test(words(r.reservationStatus)) }];
    });
  });
}

function markedLeg(r: Json): Leg | null {
  const type = words(r["@type"]);
  const what = r.reservationFor;
  const none = { seat: null, terminal: null, gate: null, address: null, number: null, from: null };
  if (type === "LodgingReservation") {
    const [start, end] = [moment(r.checkinDate ?? r.checkinTime), moment(r.checkoutDate ?? r.checkoutTime)];
    if (!start || !end || !nights(start[0], end[0]) || !words(within(what, "name"))) return null;
    const address = within(what, "address");
    const part = (key: string) => words(within(address, key));
    const street = words(within(address, "streetAddress"), 160);
    // Some put the whole address where only the street belongs.
    const whole = !isJson(address) || (part("addressLocality") !== "" && street.includes(part("addressLocality")));
    const where = whole ? street || words(address, 160) : [street, part("addressLocality"), `${part("addressRegion")} ${part("postalCode")}`.trim()].filter(Boolean).join(", ");
    return { ...none, kind: "stay", company: words(within(what, "name")), to: { code: null, name: part("addressLocality") }, day: start[0], time: start[1], endDay: end[0], endTime: end[1], address: where || null };
  }
  if (type === "TaxiReservation") {
    const at = moment(r.pickupTime);
    const spot = (key: string): TripPlace | null => {
      const [, name, code] = /^(.*?)(?: \(([A-Z]{3})\).*)?$/.exec(words(within(r, key, "name"))) ?? [];
      return name ? { code: code && AIRPORTS.has(code) ? code : null, name } : null;
    };
    if (!at?.[1]) return null;
    return { ...none, kind: "ride", company: words(within(r, "provider", "name")) || "Ride", from: spot("pickupLocation"), to: spot("dropoffLocation"), day: at[0], time: at[1], endDay: null, endTime: null };
  }
  if (type !== "FlightReservation" && type !== "TrainReservation") return null;
  const [start, end] = [moment(within(what, "departureTime")), moment(within(what, "arrivalTime"))];
  if (!start) return null;
  const ticket = within(r, "reservedTicket", "ticketedSeat");
  const seat = words(within(ticket, "seatNumber") ?? r.airplaneSeat, 8) || null;
  const times = { day: start[0], time: start[1], endDay: end?.[0] ?? null, endTime: end?.[1] ?? null };
  if (type === "TrainReservation") {
    const station = (key: string): TripPlace => ({ code: null, name: words(within(what, key, "name")) });
    const [from, to] = [station("departureStation"), station("arrivalStation")];
    if (!from.name || !to.name) return null;
    const car = words(within(ticket, "seatSection"), 8);
    return {
      ...none,
      ...times,
      kind: "train",
      company: words(within(what, "trainCompany", "name")) || words(within(what, "trainName")) || "Train",
      number: words(within(what, "trainNumber"), 12) || null,
      from,
      to,
      seat: seat && car ? `Car ${car}, ${seat}` : seat,
      gate: words(within(what, "departurePlatform"), 6) || null,
    };
  }
  const airport = (key: string): TripPlace | null => {
    const code = words(within(what, key, "iataCode"), 3).toUpperCase();
    const known = AIRPORTS.get(code);
    return known ? { code, name: known.city } : null;
  };
  const [from, to] = [airport("departureAirport"), airport("arrivalAirport")];
  const airline = words(within(what, "airline", "iataCode"), 2).toUpperCase();
  const digits = /\d{1,4}$/.exec(words(within(what, "flightNumber"), 8))?.[0];
  if (!from || !to || !digits || !airlineName(airline)) return null;
  return {
    ...none,
    ...times,
    kind: "flight",
    company: airlineName(airline)!,
    number: flightNumber(airline, digits),
    from,
    to,
    seat,
    terminal: words(within(what, "departureTerminal"), 4) || null,
    gate: words(within(what, "departureGate"), 6) || null,
  };
}

// ---------- the code, and what the email is ----------

const CODE = /\b(?:confirmation|reservation|booking|itinerary|record locator|pnr|airline reference)(?:\s+(?:code|number|no\.?|num|id|reference|locator))*(?:\s+(?:is|for))?[\s:#.*]*(?=([A-Z0-9]{5,14})\b)/gi;
const NOT_A_CODE = /^(FLIGHT|TRAVEL|NUMBER|REVIEW|STATUS|PLEASE|TICKET|DETAIL|CHANGE|MANAGE|CANCEL|ONLINE|UPDATE|UNITED|RETURN|DEPART|ARRIVE|BEFORE|THANKS|SELECT)$/;

/** An airline's code has six characters, and any other booking's has digits in it. */
function codeIn(subject: string, text: string): string | null {
  const shaped = (code: string) => code === code.toUpperCase() && !NOT_A_CODE.test(code) && (/^[A-Z0-9]{6}$/.test(code) || code.replace(/\D/g, "").length >= 3);
  for (const m of `${subject}\n${text}`.matchAll(CODE)) if (shaped(m[1]!)) return m[1]!;
  const named = /\(([A-Z0-9]{6})\)|[-–:#] ?([A-Z0-9]{6})$/.exec(subject.trim());
  const code = named?.[1] ?? named?.[2];
  return code && shaped(code) ? code : null;
}

const CANCELED = /\bcancell?ed\b|\bcancell?ation\b(?! (policy|fee|terms|insurance))/i;
const WAS_CANCELED = /\b(has|have|had|is|was|were|been)( now| just| been| successfully)* cancell?ed\b|^\W*(\w+ ){0,3}cancell?ed\W*$/im;
const MAYBE = /\b(if|can be|may be|until|unless|policy|refundable)\b/i;
const LATE = /\bdelay(ed)?\b|\bnew departure time\b|\b(is|are) (now )?(running )?late\b/i;
const CHECKIN = /\btime to check[- ]?in\b|\bcheck[- ]?in (now|for your (flight|trip)|is (now )?open)\b|\balmost here\b|\bupcoming (trip|flight|stay|reservation)\b|\bready to check[- ]?in\b/i;
const CHANGED = /\bchang(e|ed)\b|\bupdated?\b|\bmodified\b|\bnew (itinerary|flight)\b|\brebooked\b/i;

function whatItSays(subject: string, snippet: string, text: string): TripNotice["what"] {
  const top = `${snippet}\n${text.slice(0, 400)}`;
  if (CANCELED.test(subject) && !MAYBE.test(subject)) return "canceled";
  if (top.split(/\n+|(?<=[.!?])\s+/).some((line) => WAS_CANCELED.test(line) && !MAYBE.test(line))) return "canceled";
  if (LATE.test(subject) || /\b(is|has been|are) (now )?delayed\b|\bnew departure time\b/i.test(top)) return "delayed";
  if (CHECKIN.test(subject) || CHECKIN.test(snippet.slice(0, 120))) return "checkin";
  return CHANGED.test(subject) || /\bnew itinerary\b/i.test(snippet) ? "changed" : "booked";
}

const filled = (leg: Leg, more: Leg | undefined): Leg =>
  more ? { ...leg, seat: leg.seat ?? more.seat, terminal: leg.terminal ?? more.terminal, gate: leg.gate ?? more.gate } : leg;

/** The markup names each traveller's booking apart. They're one, with everyone's seats. */
function onceEach(legs: Leg[]): Leg[] {
  const all = new Map<string, Leg>();
  for (const leg of legs) {
    const key = [leg.kind, leg.number, leg.day, leg.time, leg.from?.name, leg.kind === "stay" ? leg.company : ""].join("|");
    const known = all.get(key);
    if (!known) all.set(key, leg);
    else if (leg.seat && !known.seat?.split(", ").includes(leg.seat)) all.set(key, { ...known, seat: known.seat ? `${known.seat}, ${leg.seat}` : leg.seat });
  }
  return [...all.values()];
}

/** What an email says about something booked, or null. It has to give a whole flight, stay or ride, or be news about a code. */
export function tripNoticeIn(m: Mail): TripNotice | null {
  if (["SENT", "DRAFT", "SPAM", "TRASH"].some((label) => m.labelIds.includes(label))) return null;
  // Someone else's trip, or talk about one.
  if (/^\s*(fw|fwd|re)\s*:/i.test(m.subject) || !mayTrip(m)) return null;
  const tab = gmailTab(m.labelIds);
  if (tab === "promotions" || tab === "social" || tab === "forums") return null;

  const marked = markedUp(m.bodyHtml);
  // Each cell on a line of its own, as an airport's code only counts there.
  const text = wordsOf({ bodyText: m.bodyText, bodyHtml: m.bodyHtml.replace(/<\/t[dh]>/gi, "\n$&") }).replace(/ ?[|*] ?/g, "\n").replace(/\n{2,}/g, "\n");
  const airline = airlineNamed(m.fromName) ?? airlineNamed(m.subject);
  const what = marked.length && marked.every((r) => r.canceled) ? "canceled" : whatItSays(m.subject, m.snippet, text);
  const code = codeIn(m.subject, text) ?? marked[0]?.code ?? null;
  let legs = onceEach(marked.map((r) => r.leg));
  if (RIDES.test(m.fromEmail)) {
    const ride = rideIn(m, text);
    // A ride you've had sends a receipt, and that's no booking.
    legs = ride && (what === "canceled" || /\b(reserv|schedul)/i.test(`${m.subject}\n${text.slice(0, 600)}`)) ? [ride] : [];
  } else if (legs.some((leg) => leg.kind === "flight")) {
    // The email's own words can say more, such as the seats.
    const said = flightLegs(text, m.date, airline);
    legs = legs.map((leg) => filled(leg, said.find((s) => s.number === leg.number && s.day === leg.day && s.from!.code === leg.from?.code)));
  } else if (!legs.length) {
    legs = flightLegs(text, m.date, airline);
    if (!legs.length) {
      const stay = stayIn(m, text);
      if (stay && (code || stay.address)) legs = [stay];
      else if (what === "canceled") {
        // "Your reservation for May 28 – Jun 1 is canceled": the days say which.
        const span = spanIn(`${m.subject}\n${text}`, m.date);
        if (span) legs = [{ kind: "stay", company: "", number: null, from: null, to: null, day: span[0], time: null, endDay: span[1], endTime: null, seat: null, terminal: null, gate: null, address: null }];
      }
    }
  }
  // A receipt that comes after the trip lists nothing to look forward to.
  const sentOn = isoDay(m.date - DAY);
  legs = legs.filter((leg) => (leg.endDay ?? leg.day) >= sentOn);
  let late: TripNotice["late"] = null;
  if (what === "delayed" && !legs.length) {
    const [flight] = flightsIn(`${m.subject}\n${text}`, airline);
    const time = /\b(?:new departure time(?: is)?|now (?:departs?|departing|leaves|scheduled to depart)(?: at)?)[:\s]*(\d{1,2}:\d\d ?(?:[ap]\.?m)?)/i.exec(text)?.[1];
    const [clock] = time ? timesIn(time) : [];
    if (flight && clock) late = { number: flight.value, time: clock.time };
  }
  if (!legs.length && !late && !(code && (what === "canceled" || what === "checkin"))) return null;
  return { what, code, legs, late };
}
