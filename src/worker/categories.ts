import type { SortCategory } from "../shared/types";

/** The Gmail labels each category files into. Names avoid Gmail's reserved tab names. */
export const CATEGORY_LABEL: Record<Exclude<SortCategory, "other">, string> = {
  needs_reply: "Needs reply",
  travel: "Travel",
  receipts: "Receipts",
  newsletters: "Newsletters",
  notifications: "Notifications",
  promos: "Promos",
};

export const CATEGORIES = Object.keys(CATEGORY_LABEL).concat("other") as SortCategory[];

/** The tab Gmail put mail in, such as "promotions", from its labels. */
export function gmailTab(labels: string[]): string | null {
  const tab = labels.find((l) => l.startsWith("CATEGORY_"));
  return tab ? tab.slice("CATEGORY_".length).toLowerCase() : null;
}
