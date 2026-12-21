import type { RichText } from "../shared/types";
import type { Db } from "./db";
import { getSetting, setSetting } from "./db";
import { cleanMarks } from "./richtext";

/** The signature Tern puts below the person's mail as it goes out. Empty text means none. */

const SETTING = "signature";
export const MAX_SIGNATURE_LENGTH = 4000;

export async function getSignature(db: Db): Promise<RichText> {
  try {
    const stored = JSON.parse((await getSetting(db, SETTING)) ?? "{}") as Partial<RichText>;
    const text = typeof stored.text === "string" ? stored.text : "";
    return { text, marks: cleanMarks(text, stored.marks) };
  } catch {
    return { text: "", marks: [] };
  }
}

export async function setSignature(db: Db, value: { text: string; marks?: unknown }): Promise<RichText> {
  // Trimmed at the end only, so the marks still line up.
  const text = value.text.trimEnd();
  const signature = { text, marks: cleanMarks(text, value.marks) };
  await setSetting(db, SETTING, JSON.stringify(signature));
  return signature;
}
