export function shortTime(ms: number, now = Date.now()): string {
  const d = new Date(ms);
  const today = new Date(now);
  if (d.toDateString() === today.toDateString()) return d.toLocaleTimeString([], { hour: "numeric", minute: "2-digit" });
  const days = (now - ms) / 86_400_000;
  if (days < 6) return d.toLocaleDateString([], { weekday: "short" });
  if (d.getFullYear() === today.getFullYear()) return d.toLocaleDateString([], { month: "short", day: "numeric" });
  return d.toLocaleDateString([], { year: "numeric", month: "short", day: "numeric" });
}

export function longTime(ms: number): string {
  return new Date(ms).toLocaleString([], { weekday: "short", month: "short", day: "numeric", hour: "numeric", minute: "2-digit" });
}

export function relative(ms: number, now = Date.now()): string {
  const s = Math.round((now - ms) / 1000);
  if (s < 60) return "just now";
  if (s < 3600) return `${Math.floor(s / 60)}m ago`;
  if (s < 86_400) return `${Math.floor(s / 3600)}h ago`;
  return `${Math.floor(s / 86_400)}d ago`;
}

export interface SnoozeOption {
  key: string;
  label: string;
  at: number;
}

/** Snooze choices relative to now, in the device's time zone. */
export function snoozeOptions(now = new Date()): SnoozeOption[] {
  const at = (days: number, hour: number) => {
    const d = new Date(now);
    d.setDate(d.getDate() + days);
    d.setHours(hour, 0, 0, 0);
    return d.getTime();
  };
  const laterToday = now.getHours() < 17 ? at(0, Math.max(now.getHours() + 3, 13)) : null;
  const daysToSat = (6 - now.getDay() + 7) % 7 || 7;
  const daysToMon = (8 - now.getDay()) % 7 || 7;
  const opts: SnoozeOption[] = [];
  if (laterToday) opts.push({ key: "1", label: "Later today", at: laterToday });
  opts.push({ key: "2", label: "Tomorrow morning", at: at(1, 8) });
  opts.push({ key: "3", label: "This weekend", at: at(daysToSat, 9) });
  opts.push({ key: "4", label: "Next week", at: at(daysToMon, 8) });
  opts.push({ key: "5", label: "In a month", at: at(30, 8) });
  return opts.map((o, i) => ({ ...o, key: String(i + 1) }));
}

export function initials(name: string): string {
  const parts = name.replace(/[^\p{L}\s]/gu, "").trim().split(/\s+/);
  return ((parts[0]?.[0] ?? "") + (parts[1]?.[0] ?? "")).toUpperCase() || "?";
}
