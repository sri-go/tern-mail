import type { Db } from "./db";
import { ours } from "./db";

/**
 * Reads a search the way Gmail does, for Tern's own copy of the mail. The apps have the same rules in
 * `ios/Tern/MailQuery.swift`, for searching without a connection, and `test/search-cases.json` holds
 * both to them.
 */
export interface MailQuery {
  /** Each has to be somewhere in the thread, or nowhere in it with `not`. */
  words: { text: string; not: boolean }[];
  filters: { name: string; value: string; not: boolean }[];
  /** What only Gmail can look for. A copy of the mail can't answer a search with any of these. */
  unsupported: string[];
}

const NAMES = ["from", "to", "cc", "bcc", "subject", "filename", "has", "is", "in", "label", "after", "before", "newer", "older", "newer_than", "older_than"];
const GMAIL_ONLY = ["category", "list", "deliveredto", "rfc822msgid", "size", "larger", "smaller", "larger_than", "smaller_than"];
const VALUES: Record<string, string[]> = {
  has: ["attachment"],
  is: ["unread", "read", "starred", "important", "snoozed"],
  in: ["inbox", "sent", "starred", "snoozed", "anywhere", "all"],
};
const DATED = ["after", "before", "newer", "older", "newer_than", "older_than"];
const DAY = 86_400_000;

export function parseQuery(text: string): MailQuery {
  const query: MailQuery = { words: [], filters: [], unsupported: [] };
  // A quote keeps its words together, also after a name: subject:"weekly plan".
  for (const part of text.match(/(?:"[^"]*"?|[^\s"])+/g) ?? []) {
    const not = part.length > 1 && part.startsWith("-");
    const term = not ? part.slice(1) : part;
    const colon = term.indexOf(":");
    const name = term.slice(0, Math.max(colon, 0)).toLowerCase();
    if (GMAIL_ONLY.includes(name)) {
      query.unsupported.push(`${name}:`);
    } else if (NAMES.includes(name)) {
      const value = term.slice(colon + 1).replaceAll('"', "").trim();
      if (!value) continue; // still being typed
      const known = VALUES[name] ? VALUES[name].includes(value.toLowerCase()) : !DATED.includes(name) || moment(name, value, 0) != null;
      // Which addresses are yours is for Gmail to say. Mail you sent is marked, so from:me works.
      const mine = value.toLowerCase() === "me" && ["to", "cc", "bcc"].includes(name);
      if (known && !mine && !/^[({]/.test(value)) query.filters.push({ name, value, not });
      else query.unsupported.push(`${name}:${value}`);
    } else if (["OR", "AROUND"].includes(term) || /^\{/.test(term) || (not && term.startsWith("("))) {
      query.unsupported.push(term);
    } else {
      // Words in brackets all have to match, as they do without them.
      const word = (term.includes('"') ? term : term.replace(/^\(+|\)+$/g, "")).replaceAll('"', "").trim();
      if (word) query.words.push({ text: word, not });
    }
  }
  return query;
}

/** The time a filter such as before:2026/12/01 or older_than:1y is about, in milliseconds. Null if it isn't one. */
function moment(name: string, value: string, now: number): number | null {
  if (name.endsWith("_than")) {
    const [, count, unit] = /^(\d{1,4})([dmy])$/i.exec(value) ?? [];
    if (!count || !unit) return null;
    const date = new Date(now);
    if (unit.toLowerCase() === "d") return now - Number(count) * DAY;
    if (unit.toLowerCase() === "m") date.setUTCMonth(date.getUTCMonth() - Number(count));
    else date.setUTCFullYear(date.getUTCFullYear() - Number(count));
    return date.getTime();
  }
  if (/^\d{9,10}$/.test(value)) return Number(value) * 1000;
  const [, year, month, day] = /^(\d{4})[/-](\d{1,2})[/-](\d{1,2})$/.exec(value) ?? [];
  if (!year || Number(month) < 1 || Number(month) > 12 || Number(day) < 1 || Number(day) > 31) return null;
  return Date.UTC(Number(year), Number(month) - 1, Number(day));
}

interface Sql {
  sql: string;
  binds: unknown[];
}

/** LIKE is several times faster, but D1 refuses it for over 50 bytes, such as a long address, and % and _ mean something in it. */
function contains(column: string, text: string): Sql {
  const plain = !/[%_]/.test(text) && new TextEncoder().encode(text).length <= 48;
  return plain ? { sql: `${column} LIKE ?`, binds: [`%${text}%`] } : { sql: `instr(lower(${column}), lower(?)) > 0`, binds: [text] };
}

/** The conditions on a row of `threads` for this search. */
export function queryWhere(db: Db, text: string, now = Date.now()): Sql {
  const { words, filters, unsupported } = parseQuery(text);
  if (unsupported.length) return { sql: "0", binds: [] };
  const where: string[] = [];
  const binds: unknown[] = [];
  const add = (not: boolean, { sql, binds: values }: Sql, to = where) => {
    to.push(not ? `NOT (${sql})` : `(${sql})`);
    binds.push(...values);
  };
  for (const { text: word, not } of words.slice(0, 8)) {
    const row = contains("(subject || ' ' || from_name || ' ' || from_email || ' ' || snippet)", word);
    const head = contains("(subject || ' ' || from_name || ' ' || from_email || ' ' || to_addrs)", word);
    const body = contains("body_text", word);
    add(not, {
      sql: `${row.sql} OR id IN (SELECT thread_id FROM messages WHERE ${ours(db)} AND (${head.sql} OR ${body.sql}))`,
      binds: [...row.binds, ...head.binds, ...body.binds],
    });
  }
  const messages: typeof filters = [];
  for (const filter of filters) {
    const thread = threadFilter(db, filter.name, filter.value.toLowerCase());
    if (thread) add(filter.not, thread);
    else messages.push(filter);
  }
  // As in Gmail, one email has to fit all of these: a file from Sam, not a file and something from Sam.
  if (messages.length) {
    const one: string[] = [];
    for (const { name, value, not } of messages) add(not, messageFilter(name, value, now), one);
    where.push(`id IN (SELECT thread_id FROM messages m WHERE ${ours(db, "m")} AND ${one.join(" AND ")})`);
  }
  return { sql: where.join(" AND ") || "1", binds };
}

/** What Tern keeps for the whole thread. Its emails hold the labels from when they were copied, which may have changed since. */
function threadFilter(db: Db, name: string, value: string): Sql | null {
  const labelled = (id: string) => ({ sql: "instr(label_ids, ?) > 0", binds: [JSON.stringify(id)] });
  if (name === "label") {
    return {
      sql: `EXISTS (SELECT 1 FROM labels l WHERE ${ours(db, "l")} AND replace(replace(lower(l.name), ' ', '-'), '/', '-') = ? AND instr(threads.label_ids, '"' || l.id || '"') > 0)`,
      binds: [value.replace(/[ /]/g, "-")],
    };
  }
  if (name !== "is" && name !== "in") return null;
  switch (value) {
    case "unread":
      return { sql: "unread = 1", binds: [] };
    case "read":
      return { sql: "unread = 0", binds: [] };
    case "starred":
      return { sql: "starred = 1", binds: [] };
    case "snoozed":
      return { sql: "snoozed_until IS NOT NULL", binds: [] };
    case "inbox":
      return { sql: "in_inbox = 1", binds: [] };
    case "important":
      return labelled("IMPORTANT");
    case "sent":
      return labelled("SENT");
    default: // in:anywhere
      return { sql: "1", binds: [] };
  }
}

/** A condition on one email, a row of `messages m`. */
function messageFilter(name: string, value: string, now: number): Sql {
  const file = ({ sql, binds }: Sql) => ({
    sql: `EXISTS (SELECT 1 FROM json_each(COALESCE(m.attachments, '[]')) f WHERE json_extract(f.value, '$.inline') = 0 AND ${sql})`,
    binds,
  });
  switch (name) {
    case "from":
      if (value.toLowerCase() === "me") return { sql: `instr(m.label_ids, '"SENT"') > 0`, binds: [] };
      return contains("(m.from_name || ' ' || m.from_email)", value);
    case "to": // cc and bcc too, as in Gmail
      return contains("(m.to_addrs || ' ' || m.cc_addrs || ' ' || m.bcc_addrs)", value);
    case "cc":
    case "bcc":
      return contains(`m.${name}_addrs`, value);
    case "subject":
      return contains("m.subject", value);
    case "has":
      return file({ sql: "1", binds: [] });
    case "filename":
      return file(contains("json_extract(f.value, '$.filename')", value));
    case "after":
    case "newer":
    case "newer_than":
      return { sql: "m.date >= ?", binds: [moment(name, value, now)] };
    default: // before, older, older_than
      return { sql: "m.date < ?", binds: [moment(name, value, now)] };
  }
}
