import type { Mark, RichText } from "../shared/types";

/**
 * Rich text is plain text plus marks: which stretches are bold, a link and so on. The apps never
 * send HTML; it's made here, from text that is always escaped, when a message goes out. Lists are
 * lines that start with "• " or a number, so the plain-text copy of an email reads right as it is.
 */

const TAGS = { bold: "b", italic: "i", underline: "u", strike: "s" } as const;
const MAX_MARKS = 2000;
const BULLET = /^• /;
const NUMBER = /^(\d{1,3})\. /;

export const escapeHtml = (s: string) => s.replace(/&/g, "&amp;").replace(/</g, "&lt;").replace(/>/g, "&gt;").replace(/"/g, "&quot;");

function safeHref(href: unknown): string | null {
  if (typeof href !== "string" || href.length > 2000 || !/^(https?:\/\/|mailto:|tel:)[^\s\p{Cc}]+$/iu.test(href)) return null;
  return href;
}

/** Keeps only marks that make sense for this text, so whatever an app sends can't break the email. */
export function cleanMarks(text: string, value: unknown): Mark[] {
  if (!Array.isArray(value)) return [];
  const out: Mark[] = [];
  for (const raw of value.slice(0, MAX_MARKS) as Partial<Mark>[]) {
    const start = raw?.start;
    const end = Math.min(Number(raw?.end), text.length);
    if (!Number.isInteger(start) || !Number.isInteger(end) || start! < 0 || end <= start!) continue;
    if (raw.style === "link") {
      const href = safeHref(raw.href);
      if (href) out.push({ start: start!, end, style: "link", href });
    } else if (raw.style && Object.hasOwn(TAGS, raw.style)) {
      out.push({ start: start!, end, style: raw.style });
    }
  }
  return out.sort((a, b) => a.start - b.start || a.end - b.end);
}

/** Whether sending this as plain text alone would lose something. */
export const isRich = ({ text, marks }: RichText) => marks.length > 0 || /^• /m.test(text);

/** Text as HTML that keeps its spacing. Not `white-space: pre-wrap`, which Outlook ignores. */
function spaced(text: string, startsLine: boolean): string {
  const html = escapeHtml(text).replace(/\t/g, "    ").replace(/ (?= )/g, "&nbsp;");
  return startsLine ? html.replace(/^ /, "&nbsp;") : html;
}

function inline(text: string, marks: Mark[], from: number, to: number): string {
  const here = marks.filter((m) => m.start < to && m.end > from);
  const cuts = [...new Set([from, to, ...here.flatMap((m) => [Math.max(m.start, from), Math.min(m.end, to)])])].sort((a, b) => a - b);
  let html = "";
  for (let i = 0; i + 1 < cuts.length; i++) {
    const [a, b] = [cuts[i]!, cuts[i + 1]!];
    const on = here.filter((m) => m.start <= a && m.end >= b);
    let piece = spaced(text.slice(a, b), a === from);
    for (const style of ["strike", "underline", "italic", "bold"] as const) {
      if (on.some((m) => m.style === style)) piece = `<${TAGS[style]}>${piece}</${TAGS[style]}>`;
    }
    const link = on.find((m) => m.style === "link");
    html += link ? `<a href="${escapeHtml(link.href!)}">${piece}</a>` : piece;
  }
  return html;
}

/** The HTML copy of something the person wrote. `lists` turns lines with bullets or numbers into real lists. */
export function richTextToHtml({ text, marks }: RichText, lists = true): string {
  let html = "";
  let open: "ul" | "ol" | null = null;
  const enter = (tag: "ul" | "ol" | null) => {
    if (open === tag) return;
    if (open) html += `</${open}>`;
    if (tag) html += `<${tag}>`;
    open = tag;
  };
  for (const line of text.matchAll(/(.*?)(\r\n|[\n\r\u2028\u2029]|$)/gsu)) {
    const start = line.index;
    const content = line[1]!;
    // The last match is the empty one at the very end of the text, not a line of its own.
    if (!line[0] && start > 0 && !/[\n\r\u2028\u2029]$/.test(text)) break;
    const bullet = lists ? content.match(BULLET) : null;
    const number = lists ? content.match(NUMBER) : null;
    const item = bullet ?? number;
    enter(bullet ? "ul" : number ? "ol" : null);
    const inner = inline(text, marks, start + (item?.[0].length ?? 0), start + content.length) || "<br>";
    html += bullet ? `<li>${inner}</li>` : number ? `<li value="${Number(number[1])}">${inner}</li>` : `<div>${inner}</div>`;
  }
  enter(null);
  return html;
}
