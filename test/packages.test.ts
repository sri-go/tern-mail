import { describe, expect, it } from "vitest";
import type { Home, Package, ThreadSummary } from "../src/shared/types";
import type { Db } from "../src/worker/db";
import { getSetting, relabel, upsertThread } from "../src/worker/db";
import type { ParsedMessage } from "../src/worker/mime";
import { READ_ALL } from "../src/worker/older-mail";
import { PACKAGES_READ_KEY, readOlderPackages } from "../src/worker/package-list";
import { type DatedNotice, noticesIn, packagesFrom, trackingUrl } from "../src/worker/packages";
import { MAIL_CHANGED_KEY } from "../src/worker/sync";
import { signedInApp } from "./api";
import { makeDb } from "./sqlite-db";

// Every shop, order and tracking number here is made up. The emails have the shapes real ones do.

const UPS = "1Z00000W0300004182";
/** A Monday, at noon in New York. */
const MONDAY = Date.parse("2026-12-21T17:00:00Z");
const H = 3_600_000;

const mail = (m: Partial<ParsedMessage>): ParsedMessage => ({
  id: "m1", threadId: "t1", labelIds: ["INBOX"], fromName: "Oakline Goods", fromEmail: "orders@oakline.example", to: "", cc: "", bcc: "", replyTo: "",
  subject: "Your order has shipped", date: MONDAY, snippet: "", bodyText: "", bodyHtml: "", messageIdHeader: "", referencesHeader: "", attachments: [], ...m,
});

/** The parts of an email's only notice that aren't empty. */
function notice(m: Partial<ParsedMessage>) {
  const all = noticesIn(mail(m));
  expect(all.length, "one notice").toBe(1);
  return Object.fromEntries(Object.entries(all[0]!).filter(([, v]) => v !== null && v !== ""));
}

describe("what a shipping email says", () => {
  it.each(["Order confirmed", "We got your order! [55821]", "Thank you for your purchase", "Your Oakline order confirmation", "Ordered: Oak desk lamp"])("reads %j as an order", (subject) => {
    expect(notice({ subject, bodyText: "Order #55821\nEstimated delivery: Wednesday" })).toEqual({ status: "ordered", store: "Oakline Goods", order: "55821" });
  });

  it("reads a delivery whose sentence names the day, without a tracking number", () => {
    expect(notice({ subject: "News about your order", bodyText: "Order #55821 was delivered on Monday." })).toEqual({ status: "delivered", store: "Oakline Goods", order: "55821" });
  });

  it("reads a shop's email: status, carrier, number, order and day", () => {
    expect(
      notice({
        fromName: "Oakline Goods, LLC",
        bodyHtml: `<p>Your order is on its way.</p><p>Order <b>#55821</b></p><p>UPS® tracking number: <a href="https://click.example/x">${UPS}</a></p><p>Estimated delivery:</p><p>Wednesday 12/23/2026 between 4:30 PM - 8:30 PM</p>`,
      }),
    ).toEqual({ status: "shipped", store: "Oakline Goods", carrier: "UPS", tracking: UPS, order: "55821", due: "2026-12-23", hours: "4:30 PM – 8:30 PM" });
  });

  it.each([
    ["Your order is on the way", "shipped"],
    ["A shipment from order #55821 is on the way", "shipped"],
    ["A shipment from order #55821 is out for delivery", "out"],
    ["A shipment from order #55821 has been delivered", "delivered"],
    ["Your package is almost there!", "shipped"],
    ["Your order is arriving today!", "out"],
    ["Your Order is Arriving Tomorrow", "shipped"],
    ["Your Order From Oakline Was Delivered!", "delivered"],
    ["Part of your order has shipped", "shipped"],
    ["📦PACKAGE DELIVERED: Wooden train", "delivered"],
    ["OUT FOR DELIVERY: Wooden train", "out"],
    ["Your package is now with its carrier!", "shipped"],
    ["Delivered: \"Wooden train\"", "delivered"],
    ["Shipped: \"Wooden train\"", "shipped"],
    ["Your package is delayed", "delayed"],
    ["UPS Update: Package Scheduled for Delivery Tomorrow", "shipped"],
  ])("knows %j", (subject, status) => {
    expect(notice({ subject, bodyText: "Order number: 55821" }).status).toBe(status);
  });

  it("looks in the body when the subject only hints", () => {
    const body = "Your gear has been delivered.\nORDER ID:\nC100200300400\nTracking Number\n1lsabcd0000001";
    expect(notice({ subject: "The waiting game is over", snippet: "Your gear has been delivered", bodyText: body })).toMatchObject({ status: "delivered", tracking: "1LSABCD0000001", carrier: "OnTrac" });
    expect(notice({ subject: "Shipping update for order #55821", bodyText: "Your package was delivered.\nOrder #55821" }).status).toBe("delivered");
  });

  it("takes a promise for a promise", () => {
    expect(notice({ subject: "Shipment update", bodyText: "We'll write once your package has been delivered.\nYour package will be delivered on Friday.\nOrder #55821" })).toMatchObject({ status: "shipped", due: "5" });
  });

  it.each([
    ["Order confirmed", "Order #55821. We'll email you when it has shipped."],
    ["We got your order! [55821]", "Order number: 55821\nEstimated delivery date: 2026-12-23"],
    ["Ordered: Oak desk lamp", "Arriving tomorrow\nOrder # 55821"],
    ["Your lamp is in good hands", "Order #55821\nEstimated delivery: Wednesday"],
    ["Your Order is Packed", `Order #55821 ${UPS}`],
    ["Thank you for your order", "Order #55821 will be on its way soon"],
    ["Your return has been delivered", `Order #55821 ${UPS}`],
    ["The delivery of your newspaper was changed", "Your delivery is on its way back to normal"],
    ["Everything about package tracking", "How the best shops handle delivery updates. Your package is on its way, they say."],
    ["Your flight to Lisbon is delayed", "Order #55821"],
    ["Package Room Holiday Hours", "Packages delivered after 5 PM. Order #12345"],
    ["Your order is delayed", "Order #55821 hasn't left yet"],
  ])("leaves %j alone", (subject, bodyText) => {
    expect(noticesIn(mail({ subject, bodyText })).filter((n) => n.status !== "ordered")).toEqual([]);
  });

  it("leaves alone what you sent, spam, and ads that only talk of shipping", () => {
    const bodyText = `Your order has shipped. Order #55821, ${UPS}`;
    expect(noticesIn(mail({ labelIds: ["SENT"], bodyText }))).toEqual([]);
    expect(noticesIn(mail({ labelIds: ["SPAM"], bodyText }))).toEqual([]);
    expect(noticesIn(mail({ labelIds: ["CATEGORY_PROMOTIONS"], subject: "Free shipping ends today", bodyText }))).toEqual([]);
    expect(noticesIn(mail({ labelIds: ["CATEGORY_PROMOTIONS"], bodyText }))).toHaveLength(1);
  });

  it.each([
    ["Your tracking number is\n000000417730\nShipped via FedEx", "FedEx", "000000417730"],
    ["USPS tracking number: 9400 1000 0000 0000 0071 26", "USPS", "9400100000000000007126"],
    ["DHL waybill 1234567890", "DHL", "1234567890"],
    ["Tracking number: ZXCV12345678", undefined, "ZXCV12345678"],
  ])("tells the carrier from %j", (bodyText, carrier, tracking) => {
    const found = notice({ bodyText });
    expect([found.carrier, found.tracking]).toEqual([carrier, tracking]);
  });

  it("finds the number in a button's link, and no number in a phone number", () => {
    expect(notice({ bodyHtml: `<p>On its way</p><a href="https://shop.example/t?a=1&amp;trackNums=${UPS}">Track</a>` }).tracking).toBe(UPS);
    expect(notice({ bodyText: "Order #55821. Questions? Call 8005550100" }).tracking).toBeUndefined();
  });

  it.each([
    ["Arriving tomorrow", "+1"],
    ["Expected delivery: Tuesday.", "2"],
    ["Estimated delivery:\nFri, Jan 8", "2027-01-08"],
    ["Estimated delivery: Dec 23 - Dec 28", "2026-12-28"],
    ["Estimated delivery: December 23-28", "2026-12-28"],
    ["Estimated delivery: December 24th, 2026", "2026-12-24"],
    ["Scheduled Delivery Date: Tuesday, 12/29/2026", "2026-12-29"],
    ["Your estimated arrival is still Mon, 12/28", "2026-12-28"],
    ["Arrives by 2026-12-30", "2026-12-30"],
    ["Arrives by 2026-99-99", undefined],
    ["Estimated delivery: 45/45", undefined],
    ["Ordered on December 19", undefined],
  ])("reads the day in %j", (line, due) => {
    expect(notice({ bodyText: `Order #55821\n${line}` }).due).toBe(due);
  });

  it("gives each package in one email its own day", () => {
    const bodyText = "Your package is almost there!\nTracking Number\n1lsabcd0000001\nAdditional shipments in your order\nArriving Tuesday, December 22\nLaserShip # 1lsabcd0000002";
    expect(noticesIn(mail({ subject: "Your order is arriving today!", bodyText })).map((n) => [n.tracking, n.status, n.due])).toEqual([
      ["1LSABCD0000001", "out", "+0"],
      ["1LSABCD0000002", "shipped", "2026-12-22"],
    ]);
  });

  it("takes the shop from a carrier's own email", () => {
    const later = notice({ fromEmail: "mcinfo@ups.com", subject: "UPS Update: Package Scheduled for Delivery Tomorrow", bodyText: `${UPS}\nEstimated Delivery\nTuesday 12/22/2026 between 4:30 PM - 8:30 PM` });
    expect(later).toMatchObject({ due: "2026-12-22", hours: "4:30 PM – 8:30 PM" });
    const found = notice({ fromName: "UPS", fromEmail: "mcinfo@ups.com", subject: "UPS Update: Package Scheduled for Delivery Tomorrow", bodyText: `Hello, your package is coming.\nFrom *OAKLINE GOODS*\n${UPS}` });
    expect(found).toMatchObject({ store: "Oakline Goods", carrier: "UPS", tracking: UPS });
    expect(found.order).toBeUndefined();
  });

  it("is quick with an email written to be slow", () => {
    const start = performance.now();
    for (const junk of ["order ", "arriving on ", "delivered ", "tracking number ", "1 1/1 - ", "9400 ", "from: ", " \n"]) noticesIn(mail({ bodyText: `Order #55821\n${junk.repeat(40_000)}` }));
    expect(performance.now() - start).toBeLessThan(3000);
  });
});

it("makes the tracking page from the number alone", () => {
  expect(trackingUrl("UPS", UPS)).toBe(`https://www.ups.com/track?tracknum=${UPS}`);
  expect(trackingUrl(null, "ZXCV12345678")).toBeNull();
  expect(trackingUrl("UPS", null)).toBeNull();
});

describe("the list of packages", () => {
  const threads = new Map(["t1", "t2", "t3", "t4"].map((id) => [id, { id } as ThreadSummary]));
  /** The list as it was some hours after Monday noon, from emails sent a number of hours after it. */
  function list(at: number, ...mails: [number, Partial<ParsedMessage>][]): Package[] {
    const notices = mails.flatMap(([hours, m], i) => noticesIn(mail({ ...m, date: MONDAY + hours * H })).map((n): DatedNotice => ({ ...n, threadId: `t${i + 1}`, date: MONDAY + hours * H })));
    return packagesFrom(notices, threads, "America/New_York", MONDAY + at * H);
  }
  const shipped = { bodyText: `Order #55821\n${UPS}\nExpected delivery: Wednesday` };
  const delivered = { subject: "Your order has been delivered", bodyText: `Order #55821\n${UPS}` };

  it("follows one package through its emails, and keeps it delivered", () => {
    const carrier = { fromName: "UPS", fromEmail: "mcinfo@ups.com", subject: "UPS Update: out for delivery", bodyText: `From OAKLINE COM\n${UPS}` };
    expect(list(1, [0, shipped])).toMatchObject([{ id: UPS, store: "Oakline Goods", status: "shipped", due: "2026-12-23", url: trackingUrl("UPS", UPS), thread: { id: "t1" } }]);
    expect(list(50, [0, shipped], [45, carrier])).toMatchObject([{ store: "Oakline Goods", status: "out", due: "2026-12-23", thread: { id: "t2" } }]);
    expect(list(60, [0, shipped], [45, carrier], [50, delivered], [51, carrier])).toMatchObject([{ status: "delivered", due: null, deliveredOn: "2026-12-23", thread: { id: "t3" } }]);
  });

  it("keeps a package out for delivery when an email about another one lists it", () => {
    const [a, b] = ["1LSABCD0000001", "1LSABCD0000002"];
    const today = (first: string, other: string) => ({ subject: "Your order is arriving today!", bodyText: `Tracking Number\n${first}\nAdditional shipments\nArriving Wednesday, December 23\nLaserShip # ${other}` });
    expect(list(2, [0, today(a, b)], [1, today(b, a)]).map((p) => [p.id, p.status, p.due])).toEqual([[b, "out", "2026-12-21"], [a, "out", "2026-12-21"]]);
  });

  /** What each step says, and the email it came from. */
  const steps = (p: Package | undefined) => p?.updates.map((u) => [u.what, u.due, u.thread?.id ?? null]);

  it("keeps each step an email told, and not what it says again", () => {
    const ordered = { subject: "Thank you for your order", bodyText: "Order #55821" };
    const due = (day: string) => ({ subject: "Your package is almost there", bodyText: `Order #55821\n${UPS}\nExpected delivery: ${day}` });
    const out = { subject: "Your package is out for delivery", bodyText: UPS };
    expect(steps(list(75, [-20, ordered], [0, shipped], [20, due("Wednesday")], [25, due("Thursday")])[0])).toEqual([
      ["ordered", null, "t1"],
      ["shipped", "2026-12-23", "t2"],
      ["due", "2026-12-24", "t4"],
    ]);
    // Out twice on a day is once, and on the next day it's another try.
    expect(steps(list(75, [0, shipped], [44, out], [45, out], [68, out])[0])).toEqual([["shipped", "2026-12-23", "t1"], ["out", "2026-12-23", "t2"], ["out", "2026-12-24", "t4"]]);
  });

  it("ends the steps where the front desk has it, and still shows one whose email is in the trash", () => {
    const desk = { fromName: "Front Desk", fromEmail: "desk@building.example", subject: "You have a package", bodyText: `Location: BIN 28\n${UPS}` };
    const all: [number, Partial<ParsedMessage>][] = [[0, shipped], [1, {}], [2, {}], [3, {}], [4, { subject: "Your order is on the way", bodyText: UPS }], [50, delivered], [51, desk]];
    threads.set("t6", { id: "t6" } as ThreadSummary);
    expect(steps(list(52, ...all)[0])).toEqual([["shipped", "2026-12-23", "t1"], ["delivered", null, "t6"], ["desk", null, null]]);
    threads.delete("t6");
  });

  it("lists nothing for an order that hasn't shipped", () => {
    expect(list(2, [0, { subject: "Order confirmed", bodyText: "Order #55821" }])).toEqual([]);
  });

  it("counts days where you are", () => {
    // 9 PM on Monday in New York is already Tuesday in UTC.
    expect(list(10, [9, { bodyText: `${UPS}\nArriving tomorrow` }])[0]!.due).toBe("2026-12-22");
    // "Arriving Monday", said on a Monday, is the next one.
    expect(list(1, [0, { bodyText: `${UPS}\nArriving Monday` }])[0]!.due).toBe("2026-12-28");
  });

  it("matches a shop's own email, which has only the order, to the package", () => {
    const orderOnly = { subject: "Your order was delivered", bodyText: "Order #55821" };
    expect(list(60, [0, shipped], [50, orderOnly])).toMatchObject([{ id: UPS, status: "delivered" }]);
    // With two packages it could be either.
    const second = { bodyText: "Order #55821\n1Z00000W0300004199" };
    expect(list(52, [0, shipped], [1, second], [50, orderOnly]).map((p) => p.status)).toEqual(["shipped", "shipped"]);
    // Another shop can have the same short number.
    expect(list(52, [0, shipped], [50, { ...orderOnly, fromName: "Paper & Pine" }]).map((p) => [p.store, p.status])).toEqual([["Oakline Goods", "shipped"], ["Paper & Pine", "delivered"]]);
  });

  it("says where the front desk put a package, and lists no one else's", () => {
    const desk = (number: string) => ({ fromName: "Front Desk", fromEmail: "desk@building.example", subject: "You have a FedEx package", bodyText: `A package has arrived for you.\nLocation: BIN 28\n${number}` });
    const fedex = { bodyText: "FedEx tracking number: 000000417730" };
    expect(list(30, [0, fedex], [20, desk(`9622${"0".repeat(18)}000000417730`)])).toMatchObject([{ status: "delivered", place: "Bin 28", thread: { id: "t1" } }]);
    expect(list(30, [20, desk("000000999999")])).toEqual([]);
  });

  it("drops what's done or has gone quiet", () => {
    const day = 24;
    expect(list(4 * day, [0, delivered])).toHaveLength(1);
    expect(list(5 * day, [0, delivered])).toHaveLength(0);
    expect(list(5 * day, [0, shipped])).toHaveLength(1);
    expect(list(6 * day, [0, shipped])).toHaveLength(0);
    expect(list(10 * day, [0, { bodyText: UPS }])).toHaveLength(1);
    expect(list(11 * day, [0, { bodyText: UPS }])).toHaveLength(0);
  });
});

describe("packages in the apps", () => {
  it("come with everything else, soonest first, for the app's own day", async () => {
    const { call } = await signedInApp();
    const { packages } = await call<Home>("/api/home?zone=America/New_York");
    expect(packages.map((p) => [p.store, p.status, p.carrier])).toEqual([
      ["Fernway Outfitters", "out", "UPS"],
      expect.arrayContaining(["shipped"]),
      expect.arrayContaining(["shipped"]),
      ["Little Harbor Toys", "delivered", "USPS"],
    ]);
    expect((await call<Home>("/api/home?zone=Nowhere/Else")).packages).toHaveLength(4);
  });

  it("go when their email goes to the trash", async () => {
    const { env, call } = await signedInApp();
    await relabel(env.DB as Db, "demo-receipt", ["TRASH"], ["INBOX"]).stmt.run();
    expect((await call<Home>("/api/home")).packages.map((p) => p.store)).not.toContain("Oakline Goods");
  });

  it("are read once from mail stored before Tern knew about them", async () => {
    const db: Db = makeDb();
    const now = Date.now();
    for (let i = 0; i < 40; i++) {
      await upsertThread(db, `t${i}`, [mail({ id: `m${i}`, threadId: `t${i}`, date: now - i * H, bodyText: i % 2 ? "Order #1" : `Tracking number: 1Z00000W03000041${10 + i}` })], null);
    }
    const count = async () => (await db.prepare("SELECT COUNT(*) AS n FROM package_notices").first<{ n: number }>())!.n;
    const all = await count();
    await db.prepare("DELETE FROM package_notices").run();
    let runs = 0;
    while ((await getSetting(db, PACKAGES_READ_KEY)) !== READ_ALL && runs < 10) {
      await readOlderPackages(db);
      runs++;
    }
    expect([await count(), runs]).toEqual([all, 3]);
    expect(await getSetting(db, MAIL_CHANGED_KEY)).toBeTruthy();
    expect(await readOlderPackages(db)).toBe(0);
  });
});
