import type { Attachment, CalendarEvent, CalendarGuest, CalendarResponse } from "../shared/types";
import type { Db } from "./db";
import { getAccount, getSetting, setSetting, upsertLabel, upsertThread } from "./db";
import type { ParsedMessage } from "./mime";

// A made-up inbox, so Tern can be tried without a Google account. Every name and address is fictional.

const ME = { name: "You", email: "you@example.com" };
const H = 3_600_000;

interface DemoMsg {
  from: { name: string; email: string };
  to?: string;
  cc?: string;
  ago: number;
  body: string;
  labels?: string[];
  attachments?: Attachment[];
}

interface DemoThread {
  id: string;
  subject: string;
  labels: string[];
  messages: DemoMsg[];
}

/** The one file in the demo: a one-page PDF. */
function invoicePdf(): Uint8Array {
  const page = "BT /F1 24 Tf 72 700 Td (Lumen Studio) Tj 0 -40 Td /F1 14 Tf (Invoice #1042) Tj 0 -24 Td (Total: $480.00, due January 5) Tj ET";
  const objects = [
    "<< /Type /Catalog /Pages 2 0 R >>",
    "<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
    "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] /Contents 4 0 R /Resources << /Font << /F1 5 0 R >> >> >>",
    `<< /Length ${page.length} >>\nstream\n${page}\nendstream`,
    "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>",
  ];
  let pdf = "%PDF-1.4\n";
  const offsets = objects.map((body, i) => {
    const at = pdf.length;
    pdf += `${i + 1} 0 obj\n${body}\nendobj\n`;
    return at;
  });
  const xref = pdf.length;
  pdf += `xref\n0 ${objects.length + 1}\n0000000000 65535 f \n${offsets.map((o) => `${String(o).padStart(10, "0")} 00000 n \n`).join("")}`;
  pdf += `trailer\n<< /Size ${objects.length + 1} /Root 1 0 R >>\nstartxref\n${xref}\n%%EOF\n`;
  return new TextEncoder().encode(pdf);
}

export function demoFile(messageId: string, partId: string): Uint8Array | null {
  if (partId !== "1") return null;
  if (messageId === "demo-invoice-0") return invoicePdf();
  return messageId === "demo-recruiter-0" ? inviteFile() : null;
}

/** Its event is `demoInvitation`. */
const inviteFile = () => new TextEncoder().encode("BEGIN:VCALENDAR\r\nMETHOD:REQUEST\r\nBEGIN:VEVENT\r\nUID:fernhill@demo.tern\r\nSUMMARY:Fernhill intro call\r\nEND:VEVENT\r\nEND:VCALENDAR\r\n");

const threads: DemoThread[] = [
  {
    id: "demo-dinner",
    subject: "Dinner Thursday?",
    labels: ["INBOX", "UNREAD", "IMPORTANT"],
    messages: [
      {
        from: { name: "Maya Brooks", email: "maya@example.org" },
        ago: 0.4 * H,
        body: "Hey! Are you free Thursday for dinner? Thinking that new noodle place on 2nd Ave around 7:30. Let me know and I'll book it.",
      },
    ],
  },
  {
    id: "demo-invoice",
    subject: "Invoice #1042 from Lumen Studio",
    labels: ["INBOX", "UNREAD"],
    messages: [
      {
        from: { name: "Lumen Studio Billing", email: "billing@lumen-studio.example" },
        ago: 1.5 * H,
        body: "Hi,\n\nYour invoice #1042 for $480.00 is ready. Payment is due by January 5.\n\nThanks for working with us,\nLumen Studio",
        attachments: [{ partId: "1", filename: "Invoice 1042.pdf", mimeType: "application/pdf", size: invoicePdf().length, contentId: null, inline: false }],
      },
    ],
  },
  {
    id: "demo-recruiter",
    subject: "Senior product engineer role at Fernhill",
    labels: ["INBOX", "UNREAD", "IMPORTANT"],
    messages: [
      {
        from: { name: "Priya Shah", email: "priya@fernhill.example" },
        ago: 3 * H,
        body: "Hi,\n\nI lead engineering hiring at Fernhill. We're building scheduling tools for clinics and your background in health tech stood out. Would you be open to a short call? I've sent an invitation for Wednesday.\n\nBest,\nPriya",
        attachments: [{ partId: "1", filename: "invite.ics", mimeType: "application/ics", size: inviteFile().length, contentId: null, inline: false }],
      },
    ],
  },
  {
    id: "demo-ci",
    subject: "[tern-mail] Build failed on main",
    labels: ["INBOX", "UNREAD"],
    messages: [
      {
        from: { name: "CI Bot", email: "ci@builds.example" },
        ago: 4 * H,
        body: "The build for commit 3f9c2ab failed.\n\nStep: typecheck\nError: src/worker/sync.ts(42,7): Property 'historyId' does not exist.\n\nView the run for details.",
      },
    ],
  },
  {
    id: "demo-newsletter",
    subject: "This week in web performance",
    labels: ["INBOX", "UNREAD", "CATEGORY_PROMOTIONS"],
    messages: [
      {
        from: { name: "Fast Web Weekly", email: "news@fastweb.example" },
        ago: 6 * H,
        body: "Issue 212: streaming SSR patterns, a deep dive on INP, and why your fonts are still blocking render.\n\nUnsubscribe any time.",
      },
    ],
  },
  {
    id: "demo-flight",
    subject: "Your trip to Lisbon is confirmed",
    labels: ["INBOX", "Label_travel"],
    messages: [
      {
        from: { name: "Skyway Air", email: "trips@skyway.example" },
        ago: 9 * H,
        body: "Booking code K7Q2PX\n\nJFK to LIS, Feb 14, departs 7:10 PM, arrives 7:05 AM (+1).\nLIS to JFK, Feb 21, departs 11:45 AM.\n\nCheck-in opens 24 hours before departure.",
      },
    ],
  },
  {
    id: "demo-project",
    subject: "Re: Q1 roadmap draft",
    labels: ["INBOX"],
    messages: [
      {
        from: ME,
        to: "Leo Martin <leo@northpeak.example>, Ana Ruiz <ana@northpeak.example>",
        ago: 26 * H,
        body: "Here's the first pass at the Q1 roadmap. The big question is whether search ships before or after the mobile work.",
        labels: ["SENT"],
      },
      {
        from: { name: "Leo Martin", email: "leo@northpeak.example" },
        to: "You <you@example.com>",
        cc: "Ana Ruiz <ana@northpeak.example>",
        ago: 11 * H,
        body: "Thanks, this is close. I'd put search first since sales keeps asking for it. Ana, can you sanity-check the estimates for the mobile work?",
      },
      {
        from: { name: "Ana Ruiz", email: "ana@northpeak.example" },
        to: "Leo Martin <leo@northpeak.example>",
        cc: "You <you@example.com>",
        ago: 8 * H,
        body: "Estimates look about right, maybe add a week of buffer for the offline mode. Agree on search first.",
      },
    ],
  },
  {
    id: "demo-receipt",
    subject: "Your order has shipped",
    labels: ["INBOX", "Label_receipts"],
    messages: [
      {
        from: { name: "Oakline Goods", email: "orders@oakline.example" },
        ago: 20 * H,
        body: "Order #55821 is on its way. 1 x Ceramic pour-over set, $38.00.\n\nExpected delivery: Tuesday.",
      },
    ],
  },
  {
    id: "demo-school",
    subject: "Winter concert on Friday",
    labels: ["INBOX", "UNREAD"],
    messages: [
      {
        from: { name: "Riverside School Office", email: "office@riverside-school.example" },
        ago: 30 * H,
        body: "Dear families,\n\nThe winter concert is this Friday at 10 AM in the gym. Please send children in festive colors. Pickup is at the usual time.",
      },
    ],
  },
  {
    id: "demo-security",
    subject: "New sign-in to your Cloudbox account",
    labels: ["INBOX"],
    messages: [
      {
        from: { name: "Cloudbox", email: "no-reply@cloudbox.example" },
        ago: 34 * H,
        body: "We noticed a new sign-in from Chrome on macOS in New York, NY. If this was you, no action is needed.",
      },
    ],
  },
  {
    id: "demo-landlord",
    subject: "Radiator repair visit",
    labels: ["INBOX", "STARRED"],
    messages: [
      {
        from: { name: "Dan Okafor", email: "dan@harborproperty.example" },
        ago: 50 * H,
        body: "Hi, the repair tech can come Monday between 9 and 12 to look at the radiator. Does that work, or would Wednesday afternoon be better?",
      },
    ],
  },
  {
    id: "demo-promo",
    subject: "48 hours only: 30% off everything",
    labels: ["INBOX", "CATEGORY_PROMOTIONS"],
    messages: [
      {
        from: { name: "Thread & Pine", email: "hello@threadpine.example" },
        ago: 60 * H,
        body: "Our winter sale ends Sunday at midnight. Use code WINTER30 at checkout.",
      },
    ],
  },
  {
    id: "demo-lunch",
    subject: "Lunch last week",
    labels: [],
    messages: [
      { from: { name: "Maya Brooks", email: "maya@example.org" }, ago: 252 * H, body: "That was fun! Same time next month?" },
      { from: ME, to: "Maya Brooks <maya@example.org>", ago: 250 * H, body: "Hey Maya,\n\nSo good to see you! Next month works, you pick the place.\n\nTalk soon", labels: ["SENT"] },
    ],
  },
  {
    id: "demo-old",
    subject: "Photos from the hike",
    labels: ["Label_travel"],
    messages: [
      {
        from: { name: "Sam Lee", email: "sam@example.net" },
        ago: 200 * H,
        body: "Finally uploaded the photos from the ridge trail. The one at the overlook came out great.",
      },
    ],
  },
];

export async function seedDemo(db: Db) {
  if (await getAccount(db)) return;
  await db
    .prepare("INSERT INTO account (id, email, refresh_token, history_id, last_sync_at) VALUES (1, ?, NULL, 'demo', ?)")
    .bind(ME.email, Date.now())
    .run();
  const system = ["INBOX", "UNREAD", "STARRED", "IMPORTANT", "SENT", "DRAFT", "TRASH", "SPAM", "CATEGORY_PROMOTIONS"];
  for (const id of system) await upsertLabel(db, { id, name: id, type: "system" });
  await upsertLabel(db, { id: "Label_travel", name: "Travel", type: "user" });
  await upsertLabel(db, { id: "Label_receipts", name: "Receipts", type: "user" });
  await upsertLabel(db, { id: "Label_hiring", name: "Hiring", type: "user" });

  const now = Date.now();
  for (const t of threads) {
    const parsed: ParsedMessage[] = t.messages.map((m, i) => ({
      id: `${t.id}-${i}`,
      threadId: t.id,
      labelIds: m.labels ?? t.labels,
      fromName: m.from.name,
      fromEmail: m.from.email,
      to: m.to ?? `${ME.name} <${ME.email}>`,
      cc: m.cc ?? "",
      bcc: "",
      replyTo: "",
      subject: i === 0 ? t.subject : `Re: ${t.subject.replace(/^Re:\s*/i, "")}`,
      date: now - m.ago,
      snippet: m.body.replace(/\s+/g, " ").slice(0, 140),
      bodyText: m.body,
      bodyHtml: "",
      messageIdHeader: `<${t.id}-${i}@demo.tern>`,
      attachments: m.attachments ?? [],
      referencesHeader: i > 0 ? `<${t.id}-${i - 1}@demo.tern>` : "",
    }));
    // The thread's labels go on its newest message so the thread reads correctly.
    const last = parsed[parsed.length - 1]!;
    last.labelIds = [...new Set([...last.labelIds, ...t.labels])];
    await upsertThread(db, t.id, parsed, null);
  }
}

// ---------- the made-up calendar ----------

interface DemoEvent {
  /** 0 is Sunday. */
  days: number[];
  title: string;
  /** Hours into the day; without them it lasts all day. */
  from?: number;
  to?: number;
  location?: string;
  description?: string;
  meet?: string;
  with?: { name: string; email: string }[];
  mine?: CalendarGuest["response"];
  /** For an all-day event, how many more days it runs. */
  nights?: number;
  home?: boolean;
}

const LEO = { name: "Leo Martin", email: "leo@northpeak.example" };
const ANA = { name: "Ana Ruiz", email: "ana@northpeak.example" };

const week: DemoEvent[] = [
  { days: [1, 2, 3, 4, 5], title: "Standup", from: 9.5, to: 9.75, with: [LEO, ANA], meet: "standup" },
  { days: [1], title: "Focus: search ranking", from: 13, to: 15.5 },
  { days: [2], title: "Q1 roadmap review", from: 14, to: 15, with: [LEO, ANA], meet: "roadmap", description: "Agenda:\n- Search before mobile?\n- Buffer for offline mode" },
  { days: [2], title: "Dentist", from: 14.5, to: 15.5, location: "Harbor Dental, 14 Pier Street", home: true },
  { days: [3], title: "Fernhill intro call", from: 11, to: 11.5, with: [{ name: "Priya Shah", email: "priya@fernhill.example" }], mine: "needsAction", meet: "fernhill" },
  { days: [3], title: "Radiator repair", from: 16, to: 17, home: true },
  { days: [4], title: "Dinner with Maya", from: 19.5, to: 21, location: "Noodle place, 2nd Ave", home: true },
  { days: [5], title: "Winter concert", from: 10, to: 11, location: "Riverside School gym", home: true },
  { days: [5], title: "Vendor demo", from: 10.5, to: 11.5, with: [ANA], mine: "declined" },
  { days: [6], title: "Farmers' market", home: true },
  { days: [2], title: "Stay at Harbor Hotel", nights: 2, home: true },
];

/** The same made-up week, every week. `from` is midnight where the person is, which sets the days. */
export function demoCalendar(from: number, to: number, answers: Record<string, CalendarResponse> = {}): CalendarEvent[] {
  const events: CalendarEvent[] = [];
  for (let day = from; day < to; day += 24 * H) {
    // Midday is the same date in UTC as where the person is, nearly everywhere.
    const noon = new Date(day + 12 * H);
    const date = (offset: number) => new Date(noon.getTime() + offset * 24 * H).toISOString().slice(0, 10);
    week.forEach((e, i) => {
      if (!e.days.includes(noon.getUTCDay())) return;
      const timed = e.from !== undefined && e.to !== undefined;
      const id = `demo/${date(0)}-${i}`;
      const mine = answers[id] ?? e.mine ?? "accepted";
      events.push({
        id,
        title: e.title,
        start: timed ? day + e.from! * H : null,
        end: timed ? day + e.to! * H : null,
        startDate: timed ? null : date(0),
        endDate: timed ? null : date(1 + (e.nights ?? 0)),
        location: e.location ?? "",
        description: e.description ?? "",
        meetUrl: e.meet ? `https://meet.example/${e.meet}` : null,
        url: null,
        organizer: e.with?.[0]?.name ?? ME.name,
        guests: e.with ? [{ ...ME, response: mine, self: true }, ...e.with.map((p) => ({ ...p, response: "accepted" as const, self: false }))] : [],
        myResponse: e.with ? mine : null,
        answerable: Boolean(e.with),
        seriesId: null,
        repeats: false,
        calendar: e.home ? "Home" : "Work",
        color: e.home ? "#0b8043" : "#3f51b5",
        uid: null,
      });
    });
  }
  return events.sort((a, b) => (a.start ?? Date.parse(a.startDate!)) - (b.start ?? Date.parse(b.startDate!)));
}

const ANSWERS_KEY = "demo_answers";

/** Your answers in the demo, by event, where the real calendar has Google to keep them. */
export async function demoAnswers(db: Db): Promise<Record<string, CalendarResponse>> {
  return JSON.parse((await getSetting(db, ANSWERS_KEY)) ?? "{}") as Record<string, CalendarResponse>;
}

export async function demoAnswer(db: Db, eventId: string, response: CalendarResponse): Promise<CalendarResponse> {
  const answers = await demoAnswers(db);
  const mine = week[Number(eventId.split("-").pop())]?.mine ?? "accepted";
  await setSetting(db, ANSWERS_KEY, JSON.stringify({ ...answers, [eventId]: response }));
  return answers[eventId] ?? mine;
}

/** The event the demo's invitation is for: the next Fernhill call, at 11 AM in New York in winter. */
export function demoInvitation(answers: Record<string, CalendarResponse>): CalendarEvent {
  const today = new Date().setUTCHours(5, 0, 0, 0);
  return demoCalendar(today, today + 7 * 24 * H, answers).find((e) => e.title.startsWith("Fernhill"))!;
}
