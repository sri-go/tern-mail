import { useEffect, useMemo, useRef, useState, type ReactNode } from "react";
import type { Label } from "../../shared/types";
import { longTime, snoozeOptions } from "../format";

/** A centered dialog on desktop and a bottom sheet on a phone. */
export function Sheet({ title, onClose, children }: { title: string; onClose: () => void; children: ReactNode }) {
  return (
    <div className="fixed inset-0 z-40 flex items-end justify-center bg-black/20 px-2 pb-2 md:items-start md:px-0 md:pt-[12vh]" onClick={onClose}>
      <div
        role="dialog"
        aria-label={title}
        className="glass-thick sheet-in pb-safe w-full max-w-lg overflow-hidden rounded-[32px] md:rounded-[26px]"
        onClick={(e) => e.stopPropagation()}
      >
        <div className="mx-auto mt-2 h-1 w-10 rounded-full bg-ink/15 md:hidden" />
        {children}
      </div>
    </div>
  );
}

/** A filterable list you drive with arrows and Enter, or by tapping. */
export function PickList<T>({
  items,
  placeholder,
  render,
  keyOf,
  onPick,
  filter,
  footer,
}: {
  items: T[];
  placeholder: string;
  render: (item: T, active: boolean) => ReactNode;
  keyOf: (item: T) => string;
  onPick: (item: T, query: string) => void;
  filter: (item: T, q: string) => boolean;
  footer?: (query: string) => ReactNode;
}) {
  const [q, setQ] = useState("");
  const [active, setActive] = useState(0);
  const inputRef = useRef<HTMLInputElement>(null);
  const shown = useMemo(() => items.filter((i) => filter(i, q.trim().toLowerCase())), [items, q, filter]);
  useEffect(() => setActive(0), [q]);
  useEffect(() => {
    // Phones raise the keyboard on focus, which hides the sheet, so only focus with a real keyboard.
    if (window.matchMedia("(pointer: fine)").matches) inputRef.current?.focus();
  }, []);

  return (
    <div>
      <input
        ref={inputRef}
        value={q}
        onChange={(e) => setQ(e.target.value)}
        placeholder={placeholder}
        className="w-full border-b border-ink/10 bg-transparent px-5 py-3.5 outline-none placeholder:text-faint"
        onKeyDown={(e) => {
          if (e.key === "ArrowDown" || (e.ctrlKey && e.key === "n")) {
            e.preventDefault();
            setActive((a) => Math.min(a + 1, shown.length - 1));
          } else if (e.key === "ArrowUp" || (e.ctrlKey && e.key === "p")) {
            e.preventDefault();
            setActive((a) => Math.max(a - 1, 0));
          } else if (e.key === "Enter") {
            e.preventDefault();
            const item = shown[active];
            if (item) onPick(item, q);
            else if (footer) onPick(undefined as unknown as T, q);
          }
        }}
      />
      <div className="max-h-[50vh] overflow-y-auto px-2 py-1">
        {shown.map((item, i) => (
          <button key={keyOf(item)} className="block w-full text-left" onMouseMove={() => setActive(i)} onClick={() => onPick(item, q)}>
            {render(item, i === active)}
          </button>
        ))}
        {footer?.(q)}
      </div>
    </div>
  );
}

export function SnoozePicker({ onPick, onClose }: { onPick: (at: number) => void; onClose: () => void }) {
  const options = useMemo(() => snoozeOptions(), []);
  useEffect(() => {
    const onKey = (e: KeyboardEvent) => {
      const o = options.find((x) => x.key === e.key);
      if (o && !(e.target instanceof HTMLInputElement)) {
        e.preventDefault();
        onPick(o.at);
      }
    };
    window.addEventListener("keydown", onKey);
    return () => window.removeEventListener("keydown", onKey);
  }, [options, onPick]);
  return (
    <Sheet title="Snooze until" onClose={onClose}>
      <div className="px-4 pt-3 pb-1 text-xs font-semibold tracking-wide text-faint uppercase">Snooze until</div>
      <PickList
        items={options}
        placeholder="Pick a time, or type a date like 2027-01-05 09:00"
        keyOf={(o) => o.key}
        filter={(o, q) => !q || o.label.toLowerCase().includes(q)}
        render={(o, active) => (
          <div className={`flex items-center justify-between px-4 py-2.5 ${active ? "glass-lens rounded-2xl" : ""}`}>
            <span>{o.label}</span>
            <span className="flex items-center gap-3 text-sm text-faint">
              {longTime(o.at)} <kbd className="hidden md:inline">{o.key}</kbd>
            </span>
          </div>
        )}
        onPick={(o, q) => {
          if (o) return onPick(o.at);
          const t = Date.parse(q.replace(" ", "T"));
          if (!Number.isNaN(t) && t > Date.now()) onPick(t);
        }}
        footer={(q) => {
          const t = Date.parse(q.replace(" ", "T"));
          return q && !Number.isNaN(t) && t > Date.now() ? (
            <button className="block w-full px-4 py-2.5 text-left text-accent" onClick={() => onPick(t)}>
              Snooze until {longTime(t)}
            </button>
          ) : null;
        }}
      />
    </Sheet>
  );
}

export function LabelPicker({
  labels,
  current,
  onToggle,
  onClose,
}: {
  labels: Label[];
  current: string[];
  onToggle: (name: string, on: boolean) => void;
  onClose: () => void;
}) {
  const userLabels = labels.filter((l) => l.type === "user" && !l.name.startsWith("Tern/"));
  return (
    <Sheet title="Labels" onClose={onClose}>
      <div className="px-4 pt-3 pb-1 text-xs font-semibold tracking-wide text-faint uppercase">Labels</div>
      <PickList
        items={userLabels}
        placeholder="Find or create a label"
        keyOf={(l) => l.id}
        filter={(l, q) => !q || l.name.toLowerCase().includes(q)}
        render={(l, active) => (
          <div className={`flex items-center justify-between px-4 py-2.5 ${active ? "glass-lens rounded-2xl" : ""}`}>
            <span>{l.name}</span>
            {current.includes(l.id) && <span className="text-sm text-accent">On</span>}
          </div>
        )}
        onPick={(l, q) => {
          if (l) onToggle(l.name, !current.includes(l.id));
          else if (q.trim()) onToggle(q.trim(), true);
        }}
        footer={(q) =>
          q.trim() && !userLabels.some((l) => l.name.toLowerCase() === q.trim().toLowerCase()) ? (
            <button className="block w-full px-4 py-2.5 text-left text-accent" onClick={() => onToggle(q.trim(), true)}>
              Create “{q.trim()}”
            </button>
          ) : null
        }
      />
    </Sheet>
  );
}

export interface Command {
  id: string;
  label: string;
  keys?: string;
  run: () => void;
}

export function CommandPalette({ commands, onClose }: { commands: Command[]; onClose: () => void }) {
  return (
    <Sheet title="Commands" onClose={onClose}>
      <PickList
        items={commands}
        placeholder="Type a command"
        keyOf={(c) => c.id}
        filter={(c, q) => !q || q.split(/\s+/).every((w) => c.label.toLowerCase().includes(w))}
        render={(c, active) => (
          <div className={`flex items-center justify-between px-4 py-2.5 ${active ? "glass-lens rounded-2xl" : ""}`}>
            <span>{c.label}</span>
            {c.keys && <kbd>{c.keys}</kbd>}
          </div>
        )}
        onPick={(c) => {
          if (!c) return;
          onClose();
          c.run();
        }}
      />
    </Sheet>
  );
}

const SHORTCUTS: [string, string][] = [
  ["j / k", "Next or previous thread"],
  ["Enter / o", "Open"],
  ["Esc / u", "Back to the list"],
  ["e", "Done (archive)"],
  ["h", "Snooze"],
  ["l", "Label"],
  ["s", "Star"],
  ["r / a", "Reply / reply all"],
  ["c", "Compose"],
  ["Shift+U / Shift+I", "Mark unread / read"],
  ["z", "Undo"],
  ["Tab / Shift+Tab", "Next or previous section"],
  ["/", "Search"],
  ["⌘K", "Commands"],
  ["g then i, r, s, z, t, a", "Go to inbox, review, starred, snoozed, sent, all mail"],
  ["⌘Enter", "Send, in a reply or the review queue"],
];

export function HelpSheet({ onClose }: { onClose: () => void }) {
  return (
    <Sheet title="Keyboard shortcuts" onClose={onClose}>
      <div className="px-5 py-4">
        <div className="mb-3 font-semibold">Keyboard shortcuts</div>
        <div className="grid grid-cols-[auto_1fr] gap-x-6 gap-y-2 text-sm">
          {SHORTCUTS.map(([k, d]) => (
            <div key={k} className="contents">
              <kbd className="justify-self-start">{k}</kbd>
              <span className="text-muted">{d}</span>
            </div>
          ))}
        </div>
        <div className="mt-4 text-sm text-muted">On a phone, swipe the bar at the bottom to move between sections. Swipe a row right for done (further for star) and left to snooze (further to label); a quick flick counts too.</div>
      </div>
    </Sheet>
  );
}

export function Toast({ text, onUndo, onClose }: { text: string; onUndo?: () => void; onClose: () => void }) {
  useEffect(() => {
    const t = window.setTimeout(onClose, 6000);
    return () => window.clearTimeout(t);
  }, [text, onClose]);
  return (
    <div className="pointer-events-none fixed inset-x-0 bottom-[calc(env(safe-area-inset-bottom)+150px)] z-50 flex justify-center px-4 md:bottom-6">
      <div className="glass-thick sheet-in pointer-events-auto flex items-center gap-4 rounded-full px-5 py-2.5 text-sm font-medium text-ink">
        <span>{text}</span>
        {onUndo && (
          <button className="font-semibold text-accent underline-offset-2 hover:underline" onClick={onUndo}>
            Undo <kbd className="ml-1 hidden md:inline">z</kbd>
          </button>
        )}
      </div>
    </div>
  );
}
