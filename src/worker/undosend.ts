import type { Db } from "./db";
import { getSetting, setSetting } from "./db";

/** Undo Send: how many seconds the Worker holds each message, so the person can take it back. */

const SETTING = "undo_send_seconds";
/** The longest is 20 because a Worker can keep working for only 30 seconds after it answers a request. */
export const UNDO_SEND_CHOICES = [0, 5, 10, 20];
const DEFAULT_SECONDS = 10;

export async function undoSendSeconds(db: Db): Promise<number> {
  const stored = await getSetting(db, SETTING);
  const seconds = Number(stored);
  return stored !== null && UNDO_SEND_CHOICES.includes(seconds) ? seconds : DEFAULT_SECONDS;
}

export async function setUndoSendSeconds(db: Db, seconds: number) {
  await setSetting(db, SETTING, String(seconds));
}
