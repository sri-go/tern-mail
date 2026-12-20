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

/**
 * Counts a pixel load. Every load counts, including your own when you view the sent copy in
 * Gmail. Unknown tokens match no row, so the public route can't be used to write any.
 */
export async function recordOpen(db: Db, token: string, at = Date.now()) {
  await db
    .prepare("UPDATE opens SET open_count = open_count + 1, first_opened_at = COALESCE(first_opened_at, ?), last_opened_at = ? WHERE token = ?")
    .bind(at, at, token)
    .run();
}

/** A transparent 1×1 GIF. */
export const PIXEL = Uint8Array.from(atob("R0lGODlhAQABAIAAAAAAAP///yH5BAEAAAAALAAAAAABAAEAAAIBRAA7"), (c) => c.charCodeAt(0));
