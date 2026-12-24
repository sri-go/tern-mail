// Reading Gmail's message format and writing outgoing mail.

import type { Attachment, Message } from "../shared/types";
import { escapeHtml, richTextToHtml } from "./richtext";
import { readUnsubscribe, type Unsubscribe } from "./unsubscribe";

export interface GmailHeader {
  name: string;
  value: string;
}

export interface GmailPart {
  partId?: string;
  mimeType?: string;
  filename?: string;
  headers?: GmailHeader[];
  body?: { data?: string; size?: number; attachmentId?: string };
  parts?: GmailPart[];
}

export interface GmailMessage {
  id: string;
  threadId: string;
  labelIds?: string[];
  snippet?: string;
  internalDate?: string;
  payload?: GmailPart;
}

export interface ParsedMessage {
  id: string;
  threadId: string;
  labelIds: string[];
  fromName: string;
  fromEmail: string;
  to: string;
  cc: string;
  bcc: string;
  replyTo: string;
  subject: string;
  date: number;
  snippet: string;
  bodyText: string;
  bodyHtml: string;
  messageIdHeader: string;
  referencesHeader: string;
  attachments: Attachment[];
  /** How to leave the list it came from; null when it's from none, and left out when that isn't known. */
  unsubscribe?: Unsubscribe | null;
}

export interface Address {
  name: string;
  email: string;
}

// ---------- base64 helpers ----------

export function bytesToBase64(bytes: Uint8Array): string {
  let binary = "";
  const chunk = 0x8000;
  for (let i = 0; i < bytes.length; i += chunk) {
    binary += String.fromCharCode(...bytes.subarray(i, i + chunk));
  }
  return btoa(binary);
}

export function base64ToBytes(b64: string): Uint8Array {
  const binary = atob(b64);
  const out = new Uint8Array(binary.length);
  for (let i = 0; i < binary.length; i++) out[i] = binary.charCodeAt(i);
  return out;
}

export function base64UrlToBytes(data: string): Uint8Array {
  let b64 = data.replace(/-/g, "+").replace(/_/g, "/");
  while (b64.length % 4) b64 += "=";
  return base64ToBytes(b64);
}

export function toBase64Url(text: string): string {
  return bytesToBase64(new TextEncoder().encode(text)).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");
}

function decodeBytes(bytes: Uint8Array, charset: string | undefined): string {
  const label = (charset || "utf-8").toLowerCase();
  try {
    return new TextDecoder(label).decode(bytes);
  } catch {
    return new TextDecoder("utf-8").decode(bytes);
  }
}

// ---------- addresses ----------

/** Splits an address list on commas, semicolons and line breaks that are outside quotes and angle brackets. */
export function splitAddressList(value: string): string[] {
  const out: string[] = [];
  let current = "";
  let inQuotes = false;
  let inAngle = false;
  for (const ch of value) {
    if (ch === '"') inQuotes = !inQuotes;
    else if (ch === "<" && !inQuotes) inAngle = true;
    else if (ch === ">" && !inQuotes) inAngle = false;
    if (/[\r\n]/.test(ch) || (/[,;]/.test(ch) && !inQuotes && !inAngle)) {
      if (current.trim()) out.push(current.trim());
      current = "";
      inQuotes = inAngle = false;
    } else {
      current += ch;
    }
  }
  if (current.trim()) out.push(current.trim());
  return out;
}

export function parseAddress(value: string): Address {
  const v = value.trim();
  const match = v.match(/^(.*?)\s*<([^>]+)>\s*$/);
  if (match) {
    const name = (match[1] ?? "").trim().replace(/^"(.*)"$/, "$1").replace(/\\"/g, '"');
    return { name, email: (match[2] ?? "").trim().toLowerCase() };
  }
  return { name: "", email: v.replace(/^"|"$/g, "").toLowerCase() };
}

export function parseAddressList(value: string): Address[] {
  return splitAddressList(value).map(parseAddress).filter((a) => a.email.includes("@"));
}

export function formatAddress(a: Address): string {
  if (!a.name) return a.email;
  const safe = /[",;<>@()]/.test(a.name) ? `"${a.name.replace(/"/g, '\\"')}"` : a.name;
  return `${safe} <${a.email}>`;
}

// ---------- reading ----------

function header(headers: GmailHeader[] | undefined, name: string): string {
  const lower = name.toLowerCase();
  return headers?.find((h) => h.name.toLowerCase() === lower)?.value ?? "";
}

function charsetOf(part: GmailPart): string | undefined {
  const ct = header(part.headers, "Content-Type");
  return ct.match(/charset="?([^";\s]+)"?/i)?.[1];
}

function collectBodies(part: GmailPart, acc: { text: string[]; html: string[] }): void {
  const mime = (part.mimeType ?? "").toLowerCase();
  const isAttachment = Boolean(part.filename) || /attachment/i.test(header(part.headers, "Content-Disposition"));
  if (part.parts?.length) {
    for (const child of part.parts) collectBodies(child, acc);
    return;
  }
  if (isAttachment || !part.body?.data) return;
  const text = decodeBytes(base64UrlToBytes(part.body.data), charsetOf(part));
  if (mime === "text/plain") acc.text.push(text);
  else if (mime === "text/html") acc.html.push(text);
}

/** The content IDs of the files an email's HTML shows. Addresses there may be percent-encoded (RFC 2392). */
function shownContentIds(html: string): Set<string> {
  const ids = new Set<string>();
  for (const [, quoted, bare] of html.matchAll(/(?:["']\s*cid:([^"']+)|\bcid:([^"'\s>)]+))/gi)) {
    const id = (quoted ?? bare)!.trim().replace(/&amp;/g, "&");
    ids.add(id.toLowerCase());
    try {
      ids.add(decodeURIComponent(id).toLowerCase());
    } catch {
      // It wasn't encoded.
    }
  }
  return ids;
}

/** The files in an email. Text parts Gmail keeps apart because they're long aren't files. */
function collectAttachments(root: GmailPart, html: string): Attachment[] {
  const found: Attachment[] = [];
  const shown = shownContentIds(html);
  const walk = (part: GmailPart) => {
    const mimeType = (part.mimeType ?? "").toLowerCase() || "application/octet-stream";
    const disposition = header(part.headers, "Content-Disposition");
    const isBody = mimeType === "text/plain" || mimeType === "text/html";
    // Outlook sends its invitations as a part with no name, beside the text.
    const isInvite = mimeType === "text/calendar" && !part.filename;
    const isFile = isInvite || Boolean(part.filename) || /^\s*attachment/i.test(disposition) || (Boolean(part.body?.attachmentId) && !isBody);
    if (isFile && part.partId && !mimeType.startsWith("multipart/")) {
      const contentId = header(part.headers, "Content-ID").trim().replace(/^<|>$/g, "") || null;
      found.push({
        partId: part.partId,
        filename: part.filename || (isInvite ? INVITE_NAME : mimeType === "message/rfc822" ? "Forwarded email.eml" : "Untitled"),
        mimeType,
        size: part.body?.size ?? 0,
        contentId,
        inline: contentId !== null && shown.has(contentId.toLowerCase()),
      });
      // An attached email is one file; what's inside it isn't listed.
      return;
    }
    part.parts?.forEach(walk);
  };
  walk(root);
  // Google sends the same invitation twice, the second time as a file. One is enough.
  const named = found.some((a) => a.filename !== INVITE_NAME && isCalendarFile(a));
  return named ? found.filter((a) => a.filename !== INVITE_NAME) : found;
}

const INVITE_NAME = "Invitation.ics";

/** Whether a file can hold an invitation. The apps ask about an email's invitation by the same rule. */
export function isCalendarFile(file: Attachment): boolean {
  return /^(text\/calendar|application\/ics)$/i.test(file.mimeType) || /\.ics$/i.test(file.filename);
}

export function findPart(root: GmailPart | undefined, partId: string): GmailPart | undefined {
  if (!root || root.partId === partId) return root;
  for (const child of root.parts ?? []) {
    const hit = findPart(child, partId);
    if (hit) return hit;
  }
  return undefined;
}

export function parseGmailMessage(msg: GmailMessage): ParsedMessage {
  const headers = msg.payload?.headers;
  const from = parseAddress(header(headers, "From"));
  const bodies = { text: [] as string[], html: [] as string[] };
  if (msg.payload) collectBodies(msg.payload, bodies);
  const dateHeader = Date.parse(header(headers, "Date"));
  return {
    id: msg.id,
    threadId: msg.threadId,
    labelIds: msg.labelIds ?? [],
    fromName: from.name,
    fromEmail: from.email,
    to: header(headers, "To"),
    cc: header(headers, "Cc"),
    bcc: header(headers, "Bcc"),
    replyTo: header(headers, "Reply-To"),
    subject: header(headers, "Subject"),
    date: msg.internalDate ? Number(msg.internalDate) : Number.isFinite(dateHeader) ? dateHeader : 0,
    snippet: decodeEntities(msg.snippet ?? ""),
    bodyText: bodies.text.join("\n"),
    bodyHtml: bodies.html.join("\n"),
    messageIdHeader: header(headers, "Message-ID") || header(headers, "Message-Id"),
    referencesHeader: header(headers, "References"),
    attachments: msg.payload ? collectAttachments(msg.payload, bodies.html.join("\n")) : [],
    unsubscribe: readUnsubscribe(headers),
  };
}

export function decodeEntities(s: string): string {
  return s
    .replace(/&#(\d+);/g, (_, n: string) => String.fromCodePoint(Number(n)))
    .replace(/&#x([0-9a-f]+);/gi, (_, n: string) => String.fromCodePoint(parseInt(n, 16)))
    .replace(/&quot;/g, '"')
    .replace(/&#39;|&apos;/g, "'")
    .replace(/&lt;/g, "<")
    .replace(/&gt;/g, ">")
    .replace(/&nbsp;/g, " ")
    .replace(/&amp;/g, "&");
}

/** A rough plain-text version of an HTML body, for agents and previews. */
export function htmlToText(html: string): string {
  return decodeEntities(
    html
      .replace(/<(script|style|head)[\s\S]*?<\/\1>/gi, "")
      .replace(/<br\s*\/?>/gi, "\n")
      .replace(/<\/(p|div|tr|li|h[1-6]|blockquote)>/gi, "\n")
      .replace(/<li[^>]*>/gi, "- ")
      .replace(/<[^>]+>/g, ""),
  )
    .replace(/[ \t]+\n/g, "\n")
    .replace(/\n{3,}/g, "\n\n")
    .trim();
}

// ---------- writing ----------

function encodeHeaderValue(value: string): string {
  // ASCII stays as is; anything else becomes an RFC 2047 encoded word.
  if (/^[\x20-\x7e]*$/.test(value)) return value;
  return `=?UTF-8?B?${bytesToBase64(new TextEncoder().encode(value))}?=`;
}

function encodeAddressHeader(list: string): string {
  return parseAddressList(list)
    .map((a) => (a.name ? `${encodeHeaderValue(a.name.includes(",") ? `"${a.name}"` : a.name)} <${a.email}>` : a.email))
    .join(", ");
}

export interface OutgoingAttachment {
  filename: string;
  mimeType: string;
  contentId: string | null;
  /** Base64 in pieces, in order, each already wrapped into lines by `wrapBase64`. */
  chunks: string[];
}

export interface OutgoingMail {
  from: string;
  to: string;
  cc?: string;
  /** Gmail delivers to these people and takes the header off everyone else's copy. */
  bcc?: string;
  subject: string;
  body: string;
  /** An HTML copy of the body. Without it, one is made only when there's a pixel to carry. */
  html?: string;
  inReplyTo?: string;
  references?: string;
  /** Adds an HTML copy of the body that ends in this image, so opens can be counted. */
  pixelUrl?: string;
  attachments?: OutgoingAttachment[];
}

/** Plain text as HTML, line for line. */
export const textToHtml = (text: string) => richTextToHtml({ text, marks: [] }, false);

/** Base64 in the 76-character lines email allows. */
export function wrapBase64(b64: string): string {
  return b64.match(/.{1,76}/g)?.join("\r\n") ?? "";
}

/** One piece of a message: its headers and its content, which can come in several strings. */
interface Part {
  headers: string[];
  content: string[];
}

function textPart(contentType: string, content: string): Part {
  const b64 = bytesToBase64(new TextEncoder().encode(content.replace(/\r?\n/g, "\r\n")));
  return { headers: [`Content-Type: ${contentType}; charset="UTF-8"`, "Content-Transfer-Encoding: base64"], content: [wrapBase64(b64)] };
}

function multipart(subtype: string, parts: Part[]): Part {
  const boundary = `tern-${crypto.randomUUID()}`;
  return {
    headers: [`Content-Type: multipart/${subtype}; boundary="${boundary}"`],
    content: [...parts.flatMap((p) => [`--${boundary}\r\n${p.headers.join("\r\n")}\r\n\r\n`, ...p.content, "\r\n"]), `--${boundary}--`],
  };
}

/** A file name as a header parameter: plain when it can be, RFC 2231 when it has other letters. */
function nameParam(key: string, filename: string): string {
  const clean = filename.replace(/[\r\n]+/g, " ");
  if (/^[\x20-\x7e]*$/.test(clean)) return `${key}="${clean.replace(/(["\\])/g, "\\$1")}"`;
  const encoded = encodeURIComponent(clean).replace(/['()*]/g, (c) => `%${c.charCodeAt(0).toString(16).toUpperCase()}`);
  return `${key}*=UTF-8''${encoded}`;
}

function filePart(a: OutgoingAttachment): Part {
  const type = /^[\w.+-]+\/[\w.+-]+$/.test(a.mimeType) && !/^(multipart|message)\//i.test(a.mimeType) ? a.mimeType : "application/octet-stream";
  const headers = [
    `Content-Type: ${type}; ${nameParam("name", a.filename)}`,
    `Content-Disposition: ${a.contentId ? "inline" : "attachment"}; ${nameParam("filename", a.filename)}`,
    "Content-Transfer-Encoding: base64",
  ];
  if (a.contentId) headers.push(`Content-ID: <${a.contentId.replace(/[\s<>]/g, "")}>`);
  // Lines may be shorter where two pieces meet, which base64 in email allows.
  return { headers, content: a.chunks.flatMap((c, i) => (i ? ["\r\n", c] : [c])) };
}

/** Builds an RFC 5322 message, in pieces so a large attachment isn't copied into one long string. */
export function buildMessage(mail: OutgoingMail): string[] {
  const lines = [`From: ${encodeAddressHeader(mail.from)}`];
  for (const [name, list] of [["To", mail.to], ["Cc", mail.cc], ["Bcc", mail.bcc]] as const) {
    const people = encodeAddressHeader(list ?? "");
    if (people) lines.push(`${name}: ${people}`);
  }
  lines.push(`Subject: ${encodeHeaderValue(mail.subject)}`);
  if (mail.inReplyTo) lines.push(`In-Reply-To: ${mail.inReplyTo}`);
  if (mail.references) lines.push(`References: ${mail.references}`);
  lines.push("MIME-Version: 1.0");

  let content = textPart("text/plain", mail.body);
  const pixel = mail.pixelUrl ? `<img src="${escapeHtml(mail.pixelUrl)}" width="1" height="1" alt="" style="display:none">` : "";
  if (mail.html || pixel) {
    // Mail apps show the last part they can, so the HTML copy with the pixel goes second.
    content = multipart("alternative", [content, textPart("text/html", (mail.html ?? textToHtml(mail.body)) + pixel)]);
  }
  const files = mail.attachments ?? [];
  const inline = mail.html ? files.filter((f) => f.contentId) : [];
  const attached = files.filter((f) => !inline.includes(f)).map((f) => ({ ...f, contentId: null }));
  if (inline.length) content = multipart("related", [content, ...inline.map(filePart)]);
  if (attached.length) content = multipart("mixed", [content, ...attached.map(filePart)]);
  return [[...lines, ...content.headers].join("\r\n") + "\r\n\r\n", ...content.content, "\r\n"];
}

/** The same message as one base64url string, ready for Gmail's plain send endpoint. */
export function buildRawMessage(mail: OutgoingMail): string {
  return toBase64Url(buildMessage(mail).join(""));
}

/** The body of a forward: what the person wrote, then the email they're passing on, as text and as HTML. */
export function forwardBody(note: string, noteHtml: string, original: Pick<Message, "fromName" | "fromEmail" | "to" | "cc" | "subject" | "date" | "bodyText" | "bodyHtml">) {
  const lines = [
    "---------- Forwarded message ---------",
    `From: ${formatAddress({ name: original.fromName, email: original.fromEmail })}`,
    `Date: ${new Date(original.date).toUTCString()}`,
    `Subject: ${original.subject}`,
    `To: ${original.to}`,
    ...(original.cc ? [`Cc: ${original.cc}`] : []),
  ];
  const head = lines.join("\n");
  const lead = note.trim() ? `${note.trimEnd()}\n\n` : "";
  const text = original.bodyText.trim() ? original.bodyText : htmlToText(original.bodyHtml);
  return {
    body: `${lead}${head}\n\n${text}`,
    html: `${lead ? `${noteHtml}<br>` : ""}<div>${lines.map(escapeHtml).join("<br>")}</div><br>${original.bodyHtml.trim() ? embeddable(original.bodyHtml) : textToHtml(original.bodyText)}`,
  };
}

/** An email's HTML made ready to sit inside another: its styles and the inside of its body. */
function embeddable(html: string): string {
  const body = html.match(/<body[^>]*>([\s\S]*?)(<\/body>|$)/i)?.[1];
  const styles = body === undefined ? "" : (html.slice(0, html.search(/<body/i)).match(/<style[\s\S]*?<\/style>/gi) ?? []).join("");
  // Without Tern's own read-status pixel: the new recipient opening this isn't the first one reading it.
  return styles + (body ?? html).replace(/<img[^>]*\/t\/[0-9a-f]{32}\.gif[^>]*>/gi, "");
}

export function replySubject(subject: string): string {
  return /^re:/i.test(subject.trim()) ? subject.trim() : `Re: ${subject.trim()}`;
}
