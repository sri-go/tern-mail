// Reading Gmail's message format and writing outgoing mail.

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
  replyTo: string;
  subject: string;
  date: number;
  snippet: string;
  bodyText: string;
  bodyHtml: string;
  messageIdHeader: string;
  referencesHeader: string;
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

/** Splits an address list on commas that are outside quotes and angle brackets. */
export function splitAddressList(value: string): string[] {
  const out: string[] = [];
  let current = "";
  let inQuotes = false;
  let inAngle = false;
  for (const ch of value) {
    if (ch === '"') inQuotes = !inQuotes;
    else if (ch === "<" && !inQuotes) inAngle = true;
    else if (ch === ">" && !inQuotes) inAngle = false;
    if (ch === "," && !inQuotes && !inAngle) {
      if (current.trim()) out.push(current.trim());
      current = "";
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
    replyTo: header(headers, "Reply-To"),
    subject: header(headers, "Subject"),
    date: msg.internalDate ? Number(msg.internalDate) : Number.isFinite(dateHeader) ? dateHeader : 0,
    snippet: decodeEntities(msg.snippet ?? ""),
    bodyText: bodies.text.join("\n"),
    bodyHtml: bodies.html.join("\n"),
    messageIdHeader: header(headers, "Message-ID") || header(headers, "Message-Id"),
    referencesHeader: header(headers, "References"),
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

export interface OutgoingMail {
  from: string;
  to: string;
  cc?: string;
  subject: string;
  body: string;
  inReplyTo?: string;
  references?: string;
  /** Adds an HTML copy of the body that ends in this image, so opens can be counted. */
  pixelUrl?: string;
}

const escapeHtml = (s: string) => s.replace(/&/g, "&amp;").replace(/</g, "&lt;").replace(/>/g, "&gt;").replace(/"/g, "&quot;");

function base64Part(contentType: string, content: string): string[] {
  const b64 = bytesToBase64(new TextEncoder().encode(content.replace(/\r?\n/g, "\r\n")));
  return [`Content-Type: ${contentType}; charset="UTF-8"`, "Content-Transfer-Encoding: base64", "", b64.match(/.{1,76}/g)?.join("\r\n") ?? ""];
}

/** Builds an RFC 5322 message and returns it base64url-encoded, ready for Gmail's send endpoint. */
export function buildRawMessage(mail: OutgoingMail): string {
  const lines = [
    `From: ${encodeAddressHeader(mail.from)}`,
    `To: ${encodeAddressHeader(mail.to)}`,
  ];
  if (mail.cc?.trim()) lines.push(`Cc: ${encodeAddressHeader(mail.cc)}`);
  lines.push(`Subject: ${encodeHeaderValue(mail.subject)}`);
  if (mail.inReplyTo) lines.push(`In-Reply-To: ${mail.inReplyTo}`);
  if (mail.references) lines.push(`References: ${mail.references}`);
  lines.push("MIME-Version: 1.0");
  if (!mail.pixelUrl) return toBase64Url([...lines, ...base64Part("text/plain", mail.body)].join("\r\n") + "\r\n");
  // Mail apps show the last part they can, so the HTML copy with the pixel goes second.
  const boundary = `tern-${crypto.randomUUID()}`;
  const html = `<div style="white-space:pre-wrap">${escapeHtml(mail.body)}</div><img src="${escapeHtml(mail.pixelUrl)}" width="1" height="1" alt="" style="display:none">`;
  lines.push(
    `Content-Type: multipart/alternative; boundary="${boundary}"`,
    "",
    `--${boundary}`,
    ...base64Part("text/plain", mail.body),
    `--${boundary}`,
    ...base64Part("text/html", html),
    `--${boundary}--`,
  );
  return toBase64Url(lines.join("\r\n") + "\r\n");
}

export function replySubject(subject: string): string {
  return /^re:/i.test(subject.trim()) ? subject.trim() : `Re: ${subject.trim()}`;
}
