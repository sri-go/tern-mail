import type { RichText } from "../shared/types";
import type { Db } from "./db";
import { getSetting, setSetting } from "./db";
import { cleanMarks } from "./richtext";

/** The signature Tern puts below the person's mail as it goes out. Empty text means none. */

export const SIGNATURE_KEY = "signature";
export const MAX_SIGNATURE_LENGTH = 4000;

export const getSignature = async (db: Db): Promise<RichText> => parseSignature((await getSetting(db, SIGNATURE_KEY)) ?? undefined);

export function parseSignature(stored: string | undefined): RichText {
  try {
    const parsed = JSON.parse(stored ?? "{}") as Partial<RichText>;
    const text = typeof parsed.text === "string" ? parsed.text : "";
    return { text, marks: cleanMarks(text, parsed.marks) };
  } catch {
    return { text: "", marks: [] };
  }
}

export async function setSignature(db: Db, value: { text: string; marks?: unknown }): Promise<RichText> {
  // Trimmed at the end only, so the marks still line up.
  const text = value.text.trimEnd();
  const signature = { text, marks: cleanMarks(text, value.marks) };
  await setSetting(db, SIGNATURE_KEY, JSON.stringify(signature));
  return signature;
}
