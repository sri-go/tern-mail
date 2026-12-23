import type { Db } from "./db";
import { getSetting, setSetting } from "./db";

/**
 * Read status for sent mail: each send carries a 1×1 image with its own address, and a
 * recipient's mail app loading it counts as an open. It is a hint, not proof: Apple Mail
 * loads images whether or not the person reads, and some apps block them entirely.
 */

const SETTING = "read_status";

/** On unless the person turned it off in settings. */
export async function readStatusEnabled(db: Db): Promise<boolean> {
  return (await getSetting(db, SETTING)) !== "off";
}

export async function setReadStatusEnabled(db: Db, enabled: boolean) {
  await setSetting(db, SETTING, enabled ? "on" : "off");
}

/** Starts tracking one outgoing message and returns the address of its pixel. */
export async function startTracking(db: Db, origin: string): Promise<{ token: string; pixelUrl: string }> {
  const token = [...crypto.getRandomValues(new Uint8Array(16))].map((b) => b.toString(16).padStart(2, "0")).join("");
  await db.prepare("INSERT INTO opens (token, sent_at) VALUES (?, ?)").bind(token, Date.now()).run();
  return { token, pixelUrl: `${origin}/t/${token}.gif` };
}

export async function attachMessage(db: Db, token: string, messageId: string) {
  await db.prepare("UPDATE opens SET message_id = ? WHERE token = ?").bind(messageId, token).run();
}

export async function stopTracking(db: Db, token: string) {
  await db.prepare("DELETE FROM opens WHERE token = ?").bind(token).run();
}

/** How long an address counts as yours after a signed-in app last used it. */
const OWN_ADDRESS_MS = 24 * 3_600_000;

/**
 * The part of an IP address that identifies a network. Devices rotate the second half of an
 * IPv6 address for privacy, so only its first 64 bits are kept.
 */
export function networkOf(ip: string | undefined): string | null {
  const address = ip?.trim().toLowerCase();
  if (!address) return null;
  if (!address.includes(":")) return address;
  const [head = "", tail] = address.split("::");
  const left = head ? head.split(":") : [];
  const right = tail ? tail.split(":") : [];
  const groups = tail === undefined ? left : [...left, ...Array<string>(Math.max(0, 8 - left.length - right.length)).fill("0"), ...right];
  return `${groups.slice(0, 4).map((g) => g.replace(/^0+(?=.)/, "")).join(":")}::/64`;
}

/** Every app checks in every few seconds, so a network it's still on is written down again only this often. */
const NOTE_EVERY_MS = 3_600_000;

/** Remembers that a signed-in app is on this network, and forgets networks it has left. */
export async function noteOwnAddress(db: Db, ip: string | undefined, at = Date.now()) {
  const network = networkOf(ip);
  if (!network) return;
  await db.batch([
    db
      .prepare(
        "INSERT INTO own_addresses (address, seen_at) VALUES (?, ?) ON CONFLICT (address) DO UPDATE SET seen_at = excluded.seen_at WHERE seen_at <= ?",
      )
      .bind(network, at, at - NOTE_EVERY_MS),
    db.prepare("DELETE FROM own_addresses WHERE seen_at <= ?").bind(at - OWN_ADDRESS_MS),
  ]);
}

/**
 * Counts a pixel load, unless it comes from a network your apps used in the last day: that is
 * you viewing the sent copy in another mail app (or someone who shares your network). Gmail
 * loads images from Google's servers for everyone, so your own views there still count.
 * Unknown tokens match no row, so the public route can't be used to write any.
 */
export async function recordOpen(db: Db, token: string, ip?: string, at = Date.now()) {
  await db
    .prepare(
      "UPDATE opens SET open_count = open_count + 1, first_opened_at = COALESCE(first_opened_at, ?), last_opened_at = ? " +
        "WHERE token = ? AND NOT EXISTS (SELECT 1 FROM own_addresses WHERE address = ? AND seen_at > ?)",
    )
    .bind(at, at, token, networkOf(ip), at - OWN_ADDRESS_MS)
    .run();
}

/** Whether an image address is a read-status pixel, on whichever host Tern ran when it was sent. */
export function isPixelUrl(url: URL): boolean {
  return /^\/t\/[0-9a-f]{32}\.gif$/i.test(url.pathname);
}

/** A transparent 1×1 GIF. */
export const PIXEL = Uint8Array.from(atob("R0lGODlhAQABAIAAAAAAAP///yH5BAEAAAAALAAAAAABAAEAAAIBRAA7"), (c) => c.charCodeAt(0));
