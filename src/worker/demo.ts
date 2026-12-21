import type { Attachment } from "../shared/types";
import type { Db } from "./db";
import { getAccount, upsertLabel, upsertThread } from "./db";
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
  return messageId === "demo-invoice-0" && partId === "1" ? invoicePdf() : null;
}

const threads: DemoThread[] = [
  {
    id: "demo-dinner",
    subject: "Benachrichtigungseinstellungen für Paramètres de confidentialité et de sécurité 🦊",
    labels: ["INBOX", "UNREAD", "Label_travel", "Label_receipts", "Label_hiring", "Label_a", "Label_b", "Label_c"],
    messages: [
      {
        from: { name: "Aleksandra Wiśniewska-Kowalczyk, Platform Infrastructure", email: "bartholomew.fitzgerald.billing-notifications@northwind-industries-holdings.example.com" },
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
        from: { name: "Jo", email: "bartholomew.fitzgerald.billing-notifications@northwind-industries-holdings.finance.example.com" },
        ago: 9500 * H,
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
        body: "Hi,\n\nI lead engineering hiring at Fernhill. We're building scheduling tools for clinics and your background in health tech stood out. Would you be open to a 20-minute call next week?\n\nBest,\nPriya",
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
        from: { name: "Christopher Alexander Montgomery III of the Northwind Industries Holdings Platform Infrastructure Group", email: "leo@northpeak.example" },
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
  await upsertLabel(db, { id: "Label_a", name: "Customer-feedback-from-enterprise-onboarding", type: "user" });
  await upsertLabel(db, { id: "Label_b", name: "Clients/Northwind/Q3", type: "user" });
  await upsertLabel(db, { id: "Label_c", name: "Zzz", type: "user" });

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
