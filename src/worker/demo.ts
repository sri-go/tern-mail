import type { Attachment, CalendarEvent, CalendarGuest, CalendarResponse, NewEvent, OwnCalendar } from "../shared/types";
import type { Db } from "./db";
import { accountNamed } from "./accounts";
import { countSenders } from "./cleanup";
import { FIRST_ACCOUNT, forAccount, getAccount, getSetting, setSetting, upsertLabel, upsertThread } from "./db";
import type { ParsedMessage } from "./mime";
import type { Unsubscribe } from "./unsubscribe";
import { base64ToBytes } from "./mime";

// A made-up inbox, so Tern can be tried without a Google account. Every name and address is fictional.

const ME = { name: "You", email: "you@example.com" };
const H = 3_600_000;

interface DemoMsg {
  from: { name: string; email: string };
  to?: string;
  cc?: string;
  ago: number;
  /** Trips say when they are, so that's worked out as the mail is stored: `day(1)` is tomorrow, such as "Sunday, February 14, 2027". */
  body: string | ((day: (n: number) => string) => string);
  html?: DemoMsg["body"];
  labels?: string[];
  attachments?: Attachment[];
  unsubscribe?: Unsubscribe;
}

interface DemoThread {
  id: string;
  subject: string;
  labels: string[];
  messages: DemoMsg[];
}

/** The invoice in the demo: a one-page PDF. */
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
  if (messageId === "demo-promo-0") return partId === "1" ? salePicture() : partId === "2" ? dot() : null;
  if (partId !== "1") return null;
  if (messageId === "demo-invoice-0") return invoicePdf();
  return messageId === "demo-recruiter-0" ? inviteFile() : null;
}

/** Its event is `demoInvitation`. */
const inviteFile = () => new TextEncoder().encode("BEGIN:VCALENDAR\r\nMETHOD:REQUEST\r\nBEGIN:VEVENT\r\nUID:fernhill@demo.tern\r\nSUMMARY:Fernhill intro call\r\nEND:VEVENT\r\nEND:VCALENDAR\r\n");

/** The picture in the sale email, a small PNG, and the one-dot GIF that spaces its text out. */
const salePicture = () =>
  base64ToBytes(
    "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",
  );
const dot = () => base64ToBytes("R0lGODlhAQABAIAAAAAAAP///yH5BAEAAAAALAAAAAABAAEAAAIBRAA7");

/** A designed email with its pictures inside it, laid out with stretched dots, as many senders still do. */
const saleHtml = `<html><body style="margin:0;background-color:#f4efe4">
<table role="presentation" width="100%" cellpadding="0" cellspacing="0" bgcolor="#f4efe4"><tr><td align="center">
<table role="presentation" width="600" cellpadding="0" cellspacing="0" bgcolor="#ffffff" style="font-family:Georgia,serif;color:#183a37">
<tr><td><img src="cid:sale%40threadpine.example" width="600" height="220" alt="Hills at dusk" style="display:block"></td></tr>
<tr><td><img src="cid:dot@threadpine.example" width="600" height="24" alt="" style="display:block"></td></tr>
<tr><td align="center" style="font-size:30px">30% off everything</td></tr>
<tr><td><img src="cid:dot@threadpine.example" width="600" height="12" alt="" style="display:block"></td></tr>
<tr><td align="center" style="font-size:16px">Our winter sale ends Sunday at midnight.<br>Use code <b>WINTER30</b> at checkout.</td></tr>
<tr><td><img src="cid:dot@threadpine.example" width="600" height="24" alt="" style="display:block"></td></tr>
</table></td></tr></table></body></html>`;

/** A list's emails, two days apart, archived without being opened, or all but `opened` of them. */
function unopened(id: string, from: { name: string; email: string }, subjects: string[], { oneClick = true, opened = 0 } = {}): DemoThread[] {
  return subjects.map((subject, i) => ({
    id: `demo-${id}-${i}`,
    subject,
    labels: i < subjects.length - opened ? ["UNREAD", "CATEGORY_PROMOTIONS"] : ["CATEGORY_PROMOTIONS"],
    messages: [{ from, ago: (80 + i * 48) * H, body: `${subject}. Open this email to see more.`, unsubscribe: { url: `https://${from.email.split("@")[1]}/unsubscribe`, oneClick } }],
  }));
}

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
        body: (day) =>
          `Booking code: K7Q2PX\n\n${day(1)}\nJFK\nNew York\n7:10 PM\nTP 210\nLIS\nLisbon\n7:05 AM\nSeat: 14C\n\n${day(8)}\nLIS\nLisbon\n11:45 AM\nTP 209\nJFK\nNew York\n2:50 PM\nSeat: 9A\n\nCheck-in opens 24 hours before departure.`,
      },
    ],
  },
  {
    id: "demo-flight-late",
    subject: "Your flight to Lisbon is delayed",
    labels: ["Label_travel"],
    messages: [
      {
        from: { name: "Skyway Air", email: "trips@skyway.example" },
        ago: 1.5 * H,
        body: (day) => `Booking code: K7Q2PX\n\nThe plane is coming in late, so you leave later. We're sorry.\n\nNew departure time: 7:55 PM\n\n${day(1)}\nJFK\nNew York\n7:55 PM\nTP 210\nTerminal: 5\nGate: 12\nLIS\nLisbon\n7:50 AM`,
      },
    ],
  },
  {
    id: "demo-hotel",
    subject: "Your reservation confirmation #40418821",
    labels: ["Label_travel"],
    messages: [
      {
        from: { name: "Casa do Farol", email: "stay@casadofarol.example" },
        ago: 80 * H,
        body: (day) => `We look forward to seeing you.\n\nConfirmation #40418821\nCasa do Farol\n27 Rua do Exemplo Square\nLisbon, Portugal\n\nCheck-in: ${day(2)}, 3:00 PM\nCheck-out: ${day(8)}, 11:00 AM`,
      },
    ],
  },
  {
    id: "demo-ride",
    subject: "Your ride is booked",
    labels: ["Label_travel"],
    messages: [
      {
        from: { name: "Kestrel Cars", email: "rides@kestrel.example" },
        ago: 30 * H,
        body: (day) => `Your reservation is confirmed. A driver meets you at arrivals.\n\n${day(2)}, 8:30 AM\nLisbon Airport to Casa do Farol`,
        html: (day) =>
          `<script type="application/ld+json">${JSON.stringify({
            "@context": "http://schema.org",
            "@type": "TaxiReservation",
            reservationNumber: "KC-20417",
            provider: { "@type": "Organization", name: "Kestrel Cars" },
            pickupTime: `${new Date(day(2) + " UTC").toISOString().slice(0, 10)}T08:30:00`,
            pickupLocation: { "@type": "Place", name: "Lisbon Airport (LIS)" },
            dropoffLocation: { "@type": "Place", name: "Casa do Farol" },
          })}</script><p>Your reservation is confirmed. A driver meets you at arrivals.</p><p>${day(2)}, 8:30 AM<br>Lisbon Airport to Casa do Farol</p>`,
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
  // Shipping mail that has left the inbox, as most of it soon does. The tracking numbers are made up.
  {
    id: "demo-package-out",
    subject: "Your package is out for delivery",
    labels: [],
    messages: [
      {
        from: { name: "Fernway Outfitters", email: "shipping@fernway.example" },
        ago: 5 * H,
        body: "Order #FW-20418 is out for delivery.\n\nUPS tracking number: 1Z00000W0300004182\n\nEstimated delivery: today between 2:15 PM - 6:15 PM",
      },
    ],
  },
  {
    id: "demo-package-almost",
    subject: "Your package is almost there",
    labels: [],
    messages: [
      {
        from: { name: "Fernway Outfitters", email: "shipping@fernway.example" },
        ago: 31 * H,
        body: "Order #FW-20418\n\nUPS tracking number: 1Z00000W0300004182\n\nNow arriving tomorrow.",
      },
    ],
  },
  {
    id: "demo-package-shipped",
    subject: "Your order has shipped",
    labels: [],
    messages: [
      {
        from: { name: "Fernway Outfitters", email: "shipping@fernway.example" },
        ago: 71 * H,
        body: "Order #FW-20418 is on its way.\n\nUPS tracking number: 1Z00000W0300004182\n\nEstimated delivery: in 3 to 5 days",
      },
    ],
  },
  {
    id: "demo-package-ordered",
    subject: "Thank you for your order",
    labels: [],
    messages: [
      {
        from: { name: "Fernway Outfitters", email: "shipping@fernway.example" },
        ago: 90 * H,
        body: "We're getting order #FW-20418 ready.\n\n1 x Trail shell, $128.00",
      },
    ],
  },
  {
    id: "demo-package-tomorrow",
    subject: "Your order is on the way",
    labels: [],
    messages: [
      {
        from: { name: "Paper & Pine", email: "hello@paperandpine.example" },
        ago: 9 * H,
        body: "Order number: 700318\n\nShipped via FedEx\nYour tracking number is 000000417730\n\nArriving tomorrow",
      },
    ],
  },
  {
    id: "demo-paper-ordered",
    subject: "Your order is confirmed",
    labels: [],
    messages: [
      {
        from: { name: "Paper & Pine", email: "hello@paperandpine.example" },
        ago: 50 * H,
        body: "Order number: 700318\n\n2 x Dot grid notebook, $24.00",
      },
    ],
  },
  {
    id: "demo-package-delivered",
    subject: "Your order has been delivered",
    labels: [],
    messages: [
      {
        from: { name: "Little Harbor Toys", email: "orders@littleharbor.example" },
        ago: 29 * H,
        body: "Order #LH-3307 has been delivered.\n\nUSPS tracking number: 9400 1000 0000 0000 0071 26",
      },
    ],
  },
  {
    id: "demo-package-harbor",
    subject: "Your order has shipped",
    labels: [],
    messages: [
      {
        from: { name: "Little Harbor Toys", email: "orders@littleharbor.example" },
        ago: 98 * H,
        body: "Order #LH-3307 is on its way.\n\nUSPS tracking number: 9400 1000 0000 0000 0071 26",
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
        html: saleHtml,
        attachments: [
          { partId: "1", filename: "sale.png", mimeType: "image/png", size: salePicture().length, contentId: "sale@threadpine.example", inline: true },
          { partId: "2", filename: "dot.gif", mimeType: "image/gif", size: dot().length, contentId: "dot@threadpine.example", inline: true },
        ],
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
    id: "demo-sent",
    subject: "Dinner on Saturday?",
    labels: ["SENT"],
    messages: [
      {
        from: ME,
        to: "Sam Lee <sam@example.net>, nora@example.net",
        ago: 30 * H,
        body: "Are you two free on Saturday? I was thinking of trying the new noodle place around seven.",
      },
    ],
  },
  // Mail nobody opens, for Clean Up to find.
  ...unopened("spoon", { name: "Gilded Spoon", email: "hello@gildedspoon.example" }, ["Dinner is on us tonight", "Your $60 is about to expire", "New: 15-minute ramen", "We miss you! Here's $80", "Last call for free dessert"]),
  {
    // Theirs, but not from their list, so Clean Up leaves it alone.
    id: "demo-spoon-code",
    subject: "Your sign-in code is 482 116",
    labels: ["UNREAD"],
    messages: [{ from: { name: "Gilded Spoon", email: "hello@gildedspoon.example" }, ago: 100 * H, body: "Enter this code to sign in. It works for ten minutes." }],
  },
  ...unopened("dunes", { name: "Dune & Harbor", email: "offers@members.newsletter.duneandharbor-stores.example" }, ["Swim week starts now", "Extra 20% off sale", "The linen edit", "Free shipping ends tonight"]),
  ...unopened("miles", { name: "Northwind Rewards", email: "rewards@northwind-rewards.example" }, ["You have 412 points", "Double points Friday", "A gift for members"], { oneClick: false }),
  ...unopened("ledger", { name: "The Morning Ledger", email: "brief@morningledger.example" }, ["Markets wobble before the holiday", "Five charts to end the year", "What the Fed said", "The week ahead", "Why eggs cost less"], { opened: 1 }),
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

const ME_AT_HOME = { name: "You", email: "you.at.home@example.net" };

const threadsAtHome: DemoThread[] = [
  {
    id: "home-allotment",
    subject: "Garden plot 14 is yours",
    labels: ["INBOX", "UNREAD"],
    messages: [
      {
        from: { name: "Rosa Lind", email: "rosa@mossgarden.example" },
        ago: 2 * H,
        body: "Good news: plot 14 came free, and you're next on the list.\n\nCould you let me know by Sunday if you'd still like it? The key costs $20, and the water is on from March.\n\nRosa",
      },
    ],
  },
  {
    id: "home-choir",
    subject: "Choir practice moves to Tuesdays",
    labels: ["INBOX", "UNREAD"],
    messages: [
      {
        from: { name: "Tom Becker", email: "tom@millstreetchoir.example" },
        ago: 9 * H,
        body: "From January we'll sing on Tuesdays at 7 PM instead of Wednesdays. Same hall, same biscuits.\n\nTom",
      },
    ],
  },
  {
    id: "home-bike",
    subject: "Your bike is ready",
    labels: ["INBOX"],
    messages: [
      {
        from: { name: "Spoke & Chain", email: "workshop@spokeandchain.example" },
        ago: 27 * H,
        body: "Your bike is ready to pick up. We fitted new brake pads and trued the back wheel.\n\nWe're open until 6 PM.",
      },
    ],
  },
];

export async function seedDemo(db: Db) {
  if (await getAccount(db)) return;
  await db
    .prepare("INSERT INTO account (id, email, refresh_token, history_id, last_sync_at) VALUES (?, ?, NULL, 'demo', ?)")
    .bind(FIRST_ACCOUNT, ME.email, Date.now())
    .run();
  await seedMail(db, threads, ME);
}

/** The second made-up account, for trying to add one. Returns its id. */
export async function seedSecondDemo(db: Db): Promise<number> {
  const there = await accountNamed(db, ME_AT_HOME.email);
  if (there !== null) return there;
  const { meta } = await db.prepare("INSERT INTO account (email, refresh_token, history_id, last_sync_at) VALUES (?, NULL, 'demo', ?)").bind(ME_AT_HOME.email, Date.now()).run();
  const id = Number(meta.last_row_id);
  await seedMail(forAccount(db, id), threadsAtHome, ME_AT_HOME);
  return id;
}

async function seedMail(db: Db, threads: DemoThread[], me: typeof ME) {
  const system = ["INBOX", "UNREAD", "STARRED", "IMPORTANT", "SENT", "DRAFT", "TRASH", "SPAM", "CATEGORY_PROMOTIONS"];
  for (const id of system) await upsertLabel(db, { id, name: id, type: "system" });
  await upsertLabel(db, { id: "Label_travel", name: "Travel", type: "user" });
  await upsertLabel(db, { id: "Label_receipts", name: "Receipts", type: "user" });
  await upsertLabel(db, { id: "Label_hiring", name: "Hiring", type: "user" });

  const now = Date.now();
  const day = (n: number) => new Date(now + n * 24 * H).toLocaleDateString("en-US", { weekday: "long", month: "long", day: "numeric", year: "numeric", timeZone: "UTC" });
  const written = (words: DemoMsg["body"]) => (typeof words === "string" ? words : words(day));
  for (const t of threads) {
    const parsed: ParsedMessage[] = t.messages.map((m, i) => ({
      id: `${t.id}-${i}`,
      threadId: t.id,
      labelIds: m.labels ?? t.labels,
      fromName: m.from.name,
      fromEmail: m.from.email,
      to: m.to ?? `${me.name} <${me.email}>`,
      cc: m.cc ?? "",
      bcc: "",
      replyTo: "",
      subject: i === 0 ? t.subject : `Re: ${t.subject.replace(/^Re:\s*/i, "")}`,
      date: now - m.ago,
      snippet: written(m.body).replace(/\s+/g, " ").slice(0, 140),
      bodyText: written(m.body),
      bodyHtml: written(m.html ?? ""),
      messageIdHeader: `<${t.id}-${i}@demo.tern>`,
      attachments: m.attachments ?? [],
      unsubscribe: m.unsubscribe ?? null,
      referencesHeader: i > 0 ? `<${t.id}-${i - 1}@demo.tern>` : "",
    }));
    // The thread's labels go on its newest message so the thread reads correctly.
    const last = parsed[parsed.length - 1]!;
    last.labelIds = [...new Set([...last.labelIds, ...t.labels])];
    await upsertThread(db, t.id, parsed, null);
  }
  await countSenders(db, null, 100);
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

const WORK = { id: "demo-work", name: "Work", color: "#3f51b5" };
const HOME = { id: "demo-home", name: "Home", color: "#0b8043" };
export const DEMO_CALENDARS: OwnCalendar[] = [WORK, HOME];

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
        calendar: (e.home ? HOME : WORK).name,
        color: (e.home ? HOME : WORK).color,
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

const ADDED_KEY = "demo_events";

/** The events you've added in the demo. */
export async function demoAdded(db: Db): Promise<CalendarEvent[]> {
  return JSON.parse((await getSetting(db, ADDED_KEY)) ?? "[]") as CalendarEvent[];
}

export async function demoAdd(db: Db, { id, calendarId, timeZone: _, ...event }: NewEvent): Promise<CalendarEvent> {
  const calendar = DEMO_CALENDARS.find((c) => c.id === calendarId) ?? WORK;
  const added: CalendarEvent = {
    ...event,
    id: `${calendar.id}/${id}`,
    meetUrl: null,
    url: null,
    organizer: ME.name,
    guests: [],
    myResponse: null,
    answerable: false,
    seriesId: null,
    repeats: false,
    calendar: calendar.name,
    color: calendar.color,
    uid: null,
  };
  const others = (await demoAdded(db)).filter((e) => e.id !== added.id);
  await setSetting(db, ADDED_KEY, JSON.stringify([...others, added]));
  return added;
}

export async function demoRemove(db: Db, eventId: string): Promise<void> {
  await setSetting(db, ADDED_KEY, JSON.stringify((await demoAdded(db)).filter((e) => e.id !== eventId)));
}

/** The event the demo's invitation is for: the next Fernhill call, at 11 AM in New York in winter. */
export function demoInvitation(answers: Record<string, CalendarResponse>): CalendarEvent {
  const today = new Date().setUTCHours(5, 0, 0, 0);
  return demoCalendar(today, today + 7 * 24 * H, answers).find((e) => e.title.startsWith("Fernhill"))!;
}
