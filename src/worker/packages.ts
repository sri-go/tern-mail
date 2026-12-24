import type { Carrier, Package, PackageStatus, PackageUpdate, ThreadSummary } from "../shared/types";
import { gmailTab } from "./categories";
import type { ParsedMessage } from "./mime";
import { htmlToText } from "./mime";

// Packages on their way, read from the shipping emails that arrive anyway. It's all plain rules: no AI
// sees the mail for this, and no carrier or tracking service is asked. So the list knows only what the
// latest email said, and a tap opens the carrier's own page for the rest.

/** What one email said about one package. */
export interface Notice {
  /** `ordered` is an order's confirmation. It lists nothing, and only adds to the packages that order turns into. */
  status: PackageStatus | "ordered";
  /** The shop's name, or "" when only the carrier is known. */
  store: string;
  carrier: Carrier | null;
  tracking: string | null;
  order: string | null;
  /** The day as the email put it, which needs no time zone: `YYYY-MM-DD`, `+1` for tomorrow, or `0` to `6` for a weekday. */
  due: string | null;
  /** The part of that day, such as "4:30 PM – 8:30 PM". */
  hours: string | null;
  /** Where a building's front desk put the package, or "" if it didn't say. Null in any other email. */
  place: string | null;
}

type Mail = Pick<ParsedMessage, "fromName" | "fromEmail" | "subject" | "snippet" | "date" | "labelIds" | "bodyText" | "bodyHtml">;

// ---------- what an email is about ----------

/** Most mail stops here, before its HTML is read. */
const MAY_SHIP = /ship(ped|ment|ping|s)?\b|deliver|packages?\b|parcel|tracking|\bon (its|the|their) way|\barriv(es?|ing|ed|al)\b|\border\b/i;
export const mayShip = (m: Pick<Mail, "subject" | "snippet" | "bodyText">) => MAY_SHIP.test(`${m.subject}\n${m.snippet}\n${m.bodyText.slice(0, 600)}`);

/** Mail that names a package or an order but isn't news of one on its way. */
const NOT_SHIPPING =
  /confirm|^\W*ordered\b|\bgot your order\b|\bpacked\b|processing|preparing|being prepared|\breceived\b|\bthank(s| you) for|\breturn(s|ed|ing)?\b|refund|cancell?ed|label (was )?created|\blisted\b|gift ?card|holiday|\bhours\b|\bpick ?up\b|feedback|\breview\b|\brate\b|\bflight\b|newspaper/i;
const ORDERED = /\border (is |was |has been )?(confirm|received|placed)|\bconfirm\w* (of |for )?(your )?([\w.&'’-]+ )?order\b|\bthank(s| you) for (your |the )?(order|purchase)|\bgot your order\b|^\W*ordered\b/i;
const UNDONE = /cancel|refund|\breturn/i;
const FRONT_DESK = /\byou have (an?|\d+|new)\b.{0,30}\b(packages?|deliver(y|ies)|parcels?)\b/i;

const THING = String.raw`(?:order|package|shipment|delivery|parcel|items?|gear)`;
const DELIVERED = /\b(has|have|was|were|is|been)( now| just| been| successfully)* delivered\b|^\W*(\w+ )?delivered\b(?!.*\b(will|by|to)\b)|\b(order|package|shipment|parcel) delivered\b/i;
const NOT_DELIVERED = /\b(not|n['’]t|never|will|to|could ?n['’]t|unable)( yet)?( be| been)? delivered\b/i;
const OUT = /\bout for delivery\b|\b(arriving|arrives|being delivered|delivery|scheduled for|delivered) (is )?today\b/i;
const DELAYED = new RegExp(String.raw`\b(package|shipment|delivery|parcel)\b[^.!?]{0,40}\b(delayed|delay|running late)\b|\bdelayed (package|shipment|delivery|parcel)\b`, "i");
const SHIPPED = new RegExp(
  [
    String.raw`\b(has|have|is|was|were|are)( now| just| been)* (shipped|in transit)\b`,
    String.raw`^\W*(${THING} )?shipped\b`,
    String.raw`\bon (its|the|their) way\b`,
    String.raw`\bship(ping|ment)? (notification|confirmation|update)\b`,
    String.raw`\bwith (its|the|our) carrier\b`,
    String.raw`\balmost there\b`,
  ].join("|"),
  "i",
);
/** An order that was only just placed can have one of these too, so it takes a tracking number to count. */
const EXPECTED = /\b(scheduled|expected|estimated|early|schedule) (delivery|arrival)\b|\b(arriving|arrives|scheduled for delivery|delivered) (soon|early|tomorrow|by|on|mon|tue|wed|thu|fri|sat|sun)/i;
/** "We'll email you when it has shipped" isn't news. */
const CONDITIONAL = /\b(when|once|after|until|if|as soon as|before|will be|we['’]ll|what['’]s next)\b/i;

function statusIn(text: string): PackageStatus | null {
  if (DELAYED.test(text)) return "delayed";
  if (DELIVERED.test(text) && !NOT_DELIVERED.test(text)) return "delivered";
  if (OUT.test(text)) return "out";
  return SHIPPED.test(text) || EXPECTED.test(text) ? "shipped" : null;
}

/** The status the top of an email gives, from its first sentence that has one. */
function statusInBody(text: string, numbered: boolean): PackageStatus | null {
  for (const sentence of text.slice(0, 1500).split(/\n+|(?<=[.!?])\s+/)) {
    const status = CONDITIONAL.test(sentence) ? null : statusIn(sentence.trim());
    if (status && (numbered || status !== "shipped" || SHIPPED.test(sentence.trim()))) return status;
  }
  return null;
}

/** An email's words with one line for each block. The HTML comes first: some shops leave the number out of their plain text. */
export function wordsOf(m: Pick<Mail, "bodyText" | "bodyHtml">): string {
  return (m.bodyHtml.trim() ? htmlToText(m.bodyHtml.replace(/<!--[\s\S]*?-->/g, "")) : m.bodyText)
    .replace(/&#(\d+);/g, (_, code: string) => (Number(code) < 0x10ffff ? String.fromCodePoint(Number(code)) : " "))
    .replace(/&zwnj;|&shy;|[\u00ad\u034f\u200b-\u200f\u2060\ufeff]/g, "")
    .replace(/&reg;|&trade;|[®™]/g, "")
    .replace(/[\u00a0\u2007\u202f\t\r ]+/g, " ")
    .replace(/ ?\n[ \n]*/g, "\n")
    .trim();
}

// ---------- tracking and order numbers ----------

const CARRIER_NAMES: [Carrier, RegExp][] = [
  ["UPS", /\bUPS\b/],
  ["USPS", /\bUSPS\b|\bU\.?S\.? Postal Service\b/i],
  ["FedEx", /\bfedex\b/i],
  ["OnTrac", /\bontrac\b|\blaser ?ship\b/i],
  ["DHL", /\bDHL\b/],
];
const carrierNamed = (text: string): Carrier | null => CARRIER_NAMES.find(([, name]) => name.test(text))?.[0] ?? null;
const CARRIER_MAIL: [Carrier, RegExp][] = [
  ["UPS", /(^|[@.])ups\.com$/i],
  ["USPS", /(^|[@.])usps\.(com|gov)$/i],
  ["FedEx", /(^|[@.])fedex\.com$/i],
  ["OnTrac", /(^|[@.])(ontrac|lasership)\.com$/i],
  ["DHL", /(^|[@.])dhl(ecommerce)?\.com$/i],
];

interface Numbered {
  carrier: Carrier | null;
  tracking: string;
  at: number;
}

/** Numbers that can only be one carrier's, whatever is written beside them. */
const CLEAR_NUMBERS: [Carrier, RegExp][] = [
  ["UPS", /\b1Z[0-9A-Z]{16}\b/gi],
  ["OnTrac", /\b1LS[0-9A-Z]{9,17}\b/gi],
  ["USPS", /\b9[2-5]\d{2}(?: ?\d{4}){4}(?: ?\d{2})?\b/g],
  ["USPS", /\b[A-Z]{2}\d{9}US\b/g],
];
/** Any other number has to be called a tracking number. */
const LABELLED = /\b(?:tracking|waybill|air ?way ?bill|fedex)(?: ?(?:number|no\.?|id|code|#))*(?: is)?\W{0,6}((?=[A-Z]{0,6}\d)[A-Z0-9]{8,34})\b/gi;

function carrierOf(number: string, named: Carrier | null): Carrier | null {
  for (const [carrier, shape] of CLEAR_NUMBERS) if (number.match(shape)?.[0] === number) return carrier;
  if (/^\d{12}$|^\d{15}$/.test(number)) return named === null || named === "FedEx" ? "FedEx" : null;
  if (/^\d{10}$/.test(number)) return named === "DHL" ? "DHL" : null;
  if (/^[CD]\d{14}$/.test(number)) return "OnTrac";
  return null;
}

function trackingNumbers(text: string, html: string): Numbered[] {
  const found = new Map<string, Numbered>();
  const add = (carrier: Carrier | null, raw: string, at: number) => {
    const tracking = raw.replace(/ /g, "").toUpperCase();
    if (!found.has(tracking)) found.set(tracking, { carrier, tracking, at });
  };
  for (const [carrier, shape] of CLEAR_NUMBERS) for (const m of text.matchAll(shape)) add(carrier, m[0], m.index);
  for (const m of text.matchAll(LABELLED)) {
    const number = m[1]!.toUpperCase();
    // Mostly digits, so a word in capitals isn't one.
    if (number.replace(/\D/g, "").length < 8) continue;
    const at = m.index + m[0].length - number.length;
    // The start of a number written in groups was read whole above.
    if ([...found.values()].some((n) => n.at <= at && at < n.at + n.tracking.length)) continue;
    add(carrierOf(number, carrierNamed(text.slice(Math.max(0, m.index - 200), m.index + 200)) ?? carrierNamed(text)), number, at);
  }
  // A button can hold what the words leave out. Only the number is read: Tern never opens an email's own link.
  if (!found.size) {
    for (const m of html.matchAll(/[?&;](tracknums?|inquirynumber1|trknbr|tracknumbers|tlabels|tracking-id|awb)=([a-z0-9]{10,34})\b/gi)) {
      const named = /^(trknbr|tracknumbers)$/i.test(m[1]!) ? "FedEx" : /^(tracking-id|awb)$/i.test(m[1]!) ? "DHL" : null;
      const carrier = carrierOf(m[2]!.toUpperCase(), named);
      if (carrier) add(carrier, m[2]!, 0);
    }
  }
  return [...found.values()].sort((a, b) => a.at - b.at).slice(0, 10);
}

/** An order's number, which has to follow a "#", a colon or a word like "number". */
const ORDER = /\border(?: ?(?:number|num|no\.?|id)\s*[:#]*|\s*[:#]+)\s*#?\s*([A-Z]{0,8}[-_]?\d[\dA-Z-]{2,24})\b/i;

/**
 * The carrier's own page for a number. It's made from the number alone, never taken from the email,
 * so a forged shipping notice can't choose where a tap goes.
 */
export function trackingUrl(carrier: Carrier | null, tracking: string | null): string | null {
  if (!carrier || !tracking) return null;
  const number = encodeURIComponent(tracking);
  return {
    UPS: `https://www.ups.com/track?tracknum=${number}`,
    USPS: `https://tools.usps.com/go/TrackConfirmAction?tLabels=${number}`,
    FedEx: `https://www.fedex.com/fedextrack/?trknbr=${number}`,
    OnTrac: `https://www.ontrac.com/tracking/?number=${number}`,
    DHL: `https://www.dhl.com/us-en/home/tracking/tracking-express.html?submit=1&tracking-id=${number}`,
  }[carrier];
}

// ---------- when it's due ----------

const DAY = 86_400_000;
const MONTHS = ["jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep", "oct", "nov", "dec"];
const WEEKDAYS = ["sun", "mon", "tue", "wed", "thu", "fri", "sat"];
const MONTH = String.raw`(?:jan|feb|mar|apr|may|jun|jul|aug|sep|oct|nov|dec)[a-z]*\.?`;
const WEEKDAY = String.raw`(?:sun|mon|tue|wed|thu|fri|sat)(?:day|sday|nesday|rsday|urday|s|r|rs)?\.?`;
const TO = String.raw`\s*(?:-|–|—|to|and|through)\s*`;
const CLOCK = String.raw`\d{1,2}(?::\d{2})? ?[ap]\.?m\b\.?`;
const DATE = [
  String.raw`(?<near>today|tomorrow)`,
  String.raw`(?<isoYear>20\d{2})-(?<isoMonth>\d{2})-(?<isoDay>\d{2})`,
  // The end of a range is the day to go by.
  String.raw`(?:${WEEKDAY},?\s*)?(?<month>${MONTH})\s+(?<day>\d{1,2})(?:st|nd|rd|th)?(?:${TO}(?:${WEEKDAY},?\s*)?(?<month2>${MONTH})?\s*(?<day2>\d{1,2})(?:st|nd|rd|th)?(?!\d|:))?(?:,?\s+(?<year>20\d{2}))?`,
  String.raw`(?:${WEEKDAY},?\s*)?(?<m>\d{1,2})\/(?<d>\d{1,2})(?:\/(?<y>20\d{2}|\d{2}))?(?:${TO}(?:${WEEKDAY},?\s*)?(?<m2>\d{1,2})\/(?<d2>\d{1,2})(?:\/(?<y2>20\d{2}|\d{2}))?)?`,
  String.raw`(?<weekday>${WEEKDAY})(?![a-z])`,
].join("|");
const DUE = new RegExp(
  String.raw`\b(?:(?:estimated|expected|scheduled|anticipated|updated|new|early|guaranteed)\s+(?:delivery|arrival)|delivery (?:date|by|on|is|estimate)|deliver(?:y|ed)?(?: by| on|:)|arriv(?:ing|es?|al)|get it|due|scheduled for delivery)` +
    String.raw`(?:\s+(?:date|day|window|is|still|now|by|on|between|for|estimate))*\s*[:\-–]?\s*(?:${DATE})` +
    String.raw`(?:,?\s*(?:between|from|by|before|,|at)?\s*(?<hours>${CLOCK}(?:${TO}${CLOCK})?))?`,
  "gi",
);

export const isoDay = (ms: number) => new Date(ms).toISOString().slice(0, 10);

/** The day a month and a day name, in the year that puts it nearest the email. */
function dayNear(date: number, month: number, day: number, year?: string): string | null {
  if (month < 1 || month > 12 || day < 1 || day > 31) return null;
  const years = year ? [Number(year.length === 2 ? `20${year}` : year)] : [-1, 0, 1].map((n) => new Date(date).getUTCFullYear() + n);
  const times = years.map((y) => Date.UTC(y, month - 1, day));
  const nearest = times.sort((a, b) => Math.abs(a - date) - Math.abs(b - date))[0]!;
  // Further off than that, it was some other date.
  return Math.abs(nearest - date) < 90 * DAY ? isoDay(nearest) : null;
}

interface Due {
  due: string;
  hours: string | null;
  at: number;
  end: number;
}

function dueDates(text: string, date: number): Due[] {
  return [...text.matchAll(DUE)].flatMap((m) => {
    const g = m.groups!;
    const month = (name: string | undefined) => MONTHS.indexOf((name ?? "").slice(0, 3).toLowerCase()) + 1;
    let due: string | null = null;
    if (g.near) due = g.near.toLowerCase() === "today" ? "+0" : "+1";
    else if (g.isoYear) due = dayNear(date, Number(g.isoMonth), Number(g.isoDay), g.isoYear);
    else if (g.month) due = dayNear(date, month(g.month2 ?? g.month), Number(g.day2 ?? g.day), g.year);
    else if (g.m) due = dayNear(date, Number(g.m2 ?? g.m), Number(g.d2 ?? g.d), g.m2 ? g.y2 : g.y);
    else if (g.weekday) due = String(WEEKDAYS.indexOf(g.weekday.slice(0, 3).toLowerCase()));
    const hours = g.hours?.replace(/ ?([ap])\.?m\b\.?/gi, (_, half: string) => ` ${half.toUpperCase()}M`).replace(new RegExp(TO), " – ") ?? null;
    return due ? [{ due, hours, at: m.index, end: m.index + m[0].length }] : [];
  });
}

// ---------- who it's from ----------

/** A sender's name as you'd say it: "Oakline Goods, LLC" is Oakline Goods. */
export const shopName = (name: string) =>
  name
    .replace(/["*]/g, "")
    .replace(/,? (inc|llc|ltd|co|corp)\.?$/i, "")
    .replace(/\.com$/i, "")
    .replace(/ (orders?|shipping|shipment|delivery|customer (service|care)|support|notifications?)( updates?)?$/i, "")
    .trim();

function storeOf(m: Mail, text: string, carrier: Carrier | null): string {
  if (!carrier) return shopName(m.fromName) || m.fromEmail.split("@")[1]?.split(".").at(-2) || "";
  // A carrier's email names the shop on a line of its own.
  const named = /^(?:ship(?:ped|ment)? )?from:?\s+\*?([^\n*]{2,40})/im.exec(text)?.[1]?.trim() ?? "";
  return named && !/\d{3}|@|:/.test(named) ? shopName(named === named.toUpperCase() ? titled(named) : named) : "";
}

/** Carriers print names in capitals. Short words can be initials, so they stay. */
export const titled = (name: string) => name.replace(/[A-Z]{4,}/g, (word) => word[0] + word.slice(1).toLowerCase());

// ---------- an email's notices ----------

export function noticesIn(m: Mail): Notice[] {
  if (["SENT", "DRAFT", "SPAM", "TRASH"].some((label) => m.labelIds.includes(label))) return [];
  if (!mayShip(m)) return [];
  const sender = CARRIER_MAIL.find(([, mail]) => mail.test(m.fromEmail))?.[0] ?? null;
  let status = statusIn(m.subject);
  if (!sender && !status && FRONT_DESK.test(`${m.subject}\n${m.snippet}`)) return frontDesk(m);
  if (!sender && !status && ORDERED.test(m.subject) && !UNDONE.test(m.subject)) return ordered(m);
  if (NOT_SHIPPING.test(m.subject)) return [];

  const tab = gmailTab(m.labelIds);
  // Advertising talks about shipping all day, so there the subject has to say it.
  if (!status && (tab === "promotions" || tab === "social" || tab === "forums")) return [];
  const text = `${m.subject}\n${wordsOf(m)}`;
  const top = text.slice(m.subject.length + 1);
  const numbers = trackingNumbers(text, m.bodyHtml);
  // "Delivery update" says there's news, and the body says which.
  if (!status || (status === "shipped" && /\bupdate\b/i.test(m.subject))) status = statusInBody(top, numbers.length > 0) ?? status;
  if (!status) return [];

  const order = sender ? null : (ORDER.exec(text)?.[1]?.toUpperCase() ?? null);
  // Without a number of some kind it's only talk of a package.
  if (!numbers.length && !order) return [];

  const store = storeOf(m, text, sender);
  const days = dueDates(text, m.date);
  // In a list of shipments the day stands just before the number it belongs to, or it's the first package's.
  const owner = (day: Due) => numbers.slice(1).find((n) => n.at >= day.end && n.at - day.end < 60 && !numbers.some((o) => o.at > day.end && o.at < n.at));
  const notice = (number: Numbered | null, index: number): Notice => {
    const its = index === 0 ? "first" : "other";
    // What the email says is about its first package. One it adds below is at least on its way.
    const now: PackageStatus = its === "first" || status === "shipped" ? status : "shipped";
    const all = days.filter((day) => (its === "first" ? !owner(day) : owner(day) === number));
    // One that gives the hours too says more than the subject's "tomorrow".
    const own = all.find((day) => day.hours) ?? all[0];
    const day = own ?? (its === "other" && status === "shipped" ? days.find((d) => !owner(d)) : undefined);
    return {
      status: now,
      store,
      carrier: number?.carrier ?? sender ?? (its === "first" ? shippedVia(text) : null),
      tracking: number?.tracking ?? null,
      order,
      due: now === "delivered" ? null : now === "out" ? "+0" : (day?.due ?? null),
      hours: now === "delivered" ? null : (day?.hours ?? null),
      place: null,
    };
  };
  return numbers.length ? numbers.map(notice) : [notice(null, 0)];
}

const shippedVia = (text: string) => carrierNamed(/\b(?:carrier|shipped (?:via|with|by)|courier)\b:?\s*[^\n]{0,30}/i.exec(text)?.[0] ?? "");

/** An order's confirmation, which is worth keeping when it gives the order's number. */
function ordered(m: Mail): Notice[] {
  const text = `${m.subject}\n${wordsOf(m)}`;
  const order = ORDER.exec(text)?.[1]?.toUpperCase();
  return order ? [{ status: "ordered", store: storeOf(m, text, null), carrier: null, tracking: null, order, due: null, hours: null, place: null }] : [];
}

/** "You have a package" from a building's front desk. It says where a package is, by the number on its label. */
function frontDesk(m: Mail): Notice[] {
  const text = wordsOf(m);
  const place = /\blocation:?\s*([^\n]{1,30})/i.exec(text)?.[1]?.trim() ?? "";
  const numbers = new Set((text.match(/\b[A-Z0-9]{10,34}\b/gi) ?? []).filter((n) => n.replace(/\D/g, "").length >= 8).map((n) => n.toUpperCase()));
  return [...numbers].slice(0, 10).map((number) => ({
    status: "delivered",
    store: "",
    carrier: null,
    // FedEx's barcode has 34 digits, and the last 12 are the tracking number.
    tracking: /^\d{34}$/.test(number) ? number.slice(-12) : number,
    order: null,
    due: null,
    hours: null,
    place: place === place.toUpperCase() ? place.replace(/[A-Z]{2,}/g, (word) => word[0] + word.slice(1).toLowerCase()) : place,
  }));
}

// ---------- the list ----------

/** How long after its day a package that nobody has written about again stays. */
const LATE_DAYS = 3;
/** The same for one that never had a day. */
const QUIET_DAYS = 10;
const DELIVERED_DAYS = 4;
/** How far back emails are looked at, since something can ship weeks after it's announced. */
export const NOTICE_DAYS = 45;

export interface DatedNotice extends Notice {
  threadId: string;
  date: number;
}

/** The time zone an app asked for, or UTC if it isn't one. */
export function zoneOf(name: string | undefined): string {
  try {
    return new Intl.DateTimeFormat("en-CA", { timeZone: name || "UTC" }).resolvedOptions().timeZone;
  } catch {
    return "UTC";
  }
}

export const dayIn = (zone: string) => {
  const format = new Intl.DateTimeFormat("en-CA", { timeZone: zone, year: "numeric", month: "2-digit", day: "2-digit" });
  return (time: number) => format.format(time);
};
export const plusDays = (day: string, n: number) => isoDay(Date.parse(day) + n * DAY);

/** The day an email meant, where you are. */
function dueDay(due: string, sent: string): string {
  if (due.startsWith("+")) return plusDays(sent, Number(due));
  if (due.length > 1) return due;
  // "Arriving Tuesday" in Tuesday's email is next week's: a shop would have said today.
  return plusDays(sent, (Number(due) - new Date(sent).getUTCDay() + 7) % 7 || 7);
}

const plain = (name: string) => name.toLowerCase().replace(/[^\p{L}\p{N}]/gu, "");

interface Update extends Omit<PackageUpdate, "thread"> {
  threadId: string;
}

interface Parcel extends Omit<Package, "id" | "url" | "thread" | "updates"> {
  key: string;
  /** The order it came from, as `orderKey` names it. */
  from: string | null;
  updates: Update[];
  threadId: string;
  updatedAt: number;
}

/** Puts together what every email said about each package. Emails must come oldest first. */
export function packagesFrom(notices: DatedNotice[], threads: Map<string, ThreadSummary>, zone: string, now = Date.now()): Package[] {
  const day = dayIn(zone);
  const today = day(now);
  // Two shops can both have an order 1042, but not one with a long number.
  const orderKey = (n: Notice) => (n.order!.length >= 8 ? n.order! : `${plain(n.store)} ${n.order}`);
  const byOrder = new Map<string, Set<string>>();
  for (const n of notices) if (n.order && n.tracking) byOrder.set(orderKey(n), (byOrder.get(orderKey(n)) ?? new Set()).add(n.tracking));

  const parcels = new Map<string, Parcel>();
  const orders = new Map<string, Update>();
  /** Adds what an email said to a package's steps, unless an earlier one said it. */
  const step = (parcel: Parcel, what: PackageUpdate["what"], n: DatedNotice) => {
    const told = parcel.updates;
    const newDay = parcel.due !== null && parcel.due !== (told.filter((u) => u.due).at(-1)?.due ?? null);
    // Shops write "on its way" for days. After the first, only another day is news.
    if (what === "shipped" && told.length) what = "due";
    if (what === "due" ? !newDay : what === "delayed" ? told.at(-1)?.what === what && !newDay : told.some((u) => u.what === what && (what !== "out" || day(u.at) === day(n.date)))) return;
    told.push({ what, at: n.date, due: parcel.due, threadId: n.threadId });
  };
  for (const n of notices) {
    if (n.status === "ordered") {
      if (!orders.has(orderKey(n))) orders.set(orderKey(n), { what: "ordered", at: n.date, due: null, threadId: n.threadId });
      continue;
    }
    let key = n.tracking;
    if (!key) {
      const tracked = [...(byOrder.get(orderKey(n)) ?? [])];
      // An order split over several packages: this email doesn't say which of them it means.
      if (tracked.length > 1) continue;
      key = tracked[0] ?? `order ${orderKey(n)}`;
    }
    const known = parcels.get(key);
    // The front desk writes about everyone's packages, and only adds where one of yours is.
    if (n.place !== null) {
      if (known) {
        const deliveredOn = known.deliveredOn ?? day(n.date);
        Object.assign(known, { status: "delivered", deliveredOn, due: null, hours: null, place: n.place || known.place, updatedAt: n.date });
        step(known, "desk", n);
      }
      continue;
    }
    const parcel: Parcel = known ?? {
      key,
      from: null,
      updates: [],
      store: "",
      carrier: null,
      tracking: null,
      order: null,
      status: n.status,
      due: null,
      hours: null,
      deliveredOn: null,
      place: null,
      threadId: n.threadId,
      updatedAt: n.date,
    };
    parcels.set(key, parcel);
    // Only a shop gives an order number, and its own name for itself is better than the one a carrier prints.
    if (n.store && (!parcel.store || n.order)) parcel.store = n.store;
    parcel.carrier ??= n.carrier;
    parcel.tracking ??= n.tracking;
    parcel.order ??= n.order;
    if (n.order) parcel.from ??= orderKey(n);
    // A package doesn't leave again once delivered. An order can, when only a part of it had come.
    if (parcel.status === "delivered" && known && parcel.tracking) continue;
    // Nor does one that's out for delivery go back the same day, when an email about another lists it too.
    if (parcel.status === "out" && n.status === "shipped" && day(n.date) === day(parcel.updatedAt)) continue;
    const due = n.due ? dueDay(n.due, day(n.date)) : null;
    if (due || n.status === "delayed" || n.status === "delivered") Object.assign(parcel, { due, hours: n.hours });
    Object.assign(parcel, { status: n.status, deliveredOn: n.status === "delivered" ? day(n.date) : null, threadId: n.threadId, updatedAt: n.date });
    step(parcel, n.status, n);
  }

  const current = (p: Parcel) => {
    const heard = day(p.updatedAt);
    if (p.deliveredOn) return today <= plusDays(p.deliveredOn, DELIVERED_DAYS);
    return today <= (p.due ? plusDays(p.due > heard ? p.due : heard, LATE_DAYS) : plusDays(heard, QUIET_DAYS));
  };
  const rank = (p: Parcel) => (p.status === "delivered" ? 2 : p.status === "out" ? 0 : 1);
  return [...parcels.values()]
    .filter((p) => current(p) && threads.has(p.threadId))
    .sort((a, b) => rank(a) - rank(b) || (a.status === "delivered" ? 0 : (a.due ?? "9").localeCompare(b.due ?? "9")) || b.updatedAt - a.updatedAt)
    .map(({ key, from, threadId, updatedAt: _, updates, ...p }) => ({
      ...p,
      id: key,
      store: p.store || (p.carrier ? `${p.carrier} package` : "Package"),
      url: trackingUrl(p.carrier, p.tracking),
      thread: threads.get(threadId)!,
      updates: [...(from && orders.has(from) ? [orders.get(from)!] : []), ...updates].map(({ threadId: id, ...u }) => ({ ...u, thread: threads.get(id) ?? null })),
    }));
}
