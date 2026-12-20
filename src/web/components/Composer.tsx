import { useEffect, useRef, useState } from "react";
import type { Draft } from "../../shared/types";
import { Icon } from "./icons";

export interface ComposerValue {
  to: string;
  cc: string;
  subject: string;
  body: string;
}

/**
 * Writes a reply or a new email. Send goes out now; "Save for later" leaves it in the
 * review queue next to the agent's drafts.
 */
export function Composer({
  title,
  initial,
  busy,
  onSend,
  onSave,
  onClose,
  showSubject,
}: {
  title: string;
  initial: ComposerValue;
  busy: boolean;
  onSend: (v: ComposerValue) => void;
  onSave: (v: ComposerValue) => void;
  onClose: () => void;
  showSubject: boolean;
}) {
  const [v, setV] = useState(initial);
  const bodyRef = useRef<HTMLTextAreaElement>(null);
  useEffect(() => {
    bodyRef.current?.focus();
  }, []);
  const field = "w-full border-b border-line bg-transparent px-4 py-2 text-sm outline-none placeholder:text-faint";
  const canSend = v.to.includes("@") && v.body.trim().length > 0 && !busy;

  return (
    <div className="fixed inset-0 z-40 flex items-end justify-center bg-black/20 px-2 pb-2 md:items-end md:justify-end md:p-6">
      <div
        className="glass-thick sheet-in pb-safe flex h-[85vh] w-full flex-col overflow-hidden rounded-[32px] md:h-[70vh] md:max-w-xl md:rounded-[28px]"
        onKeyDown={(e) => {
          if ((e.metaKey || e.ctrlKey) && e.key === "Enter" && canSend) {
            e.preventDefault();
            onSend(v);
          } else if (e.key === "Escape") {
            e.preventDefault();
            onClose();
          }
        }}
      >
        <div className="flex items-center justify-between border-b border-ink/10 px-5 py-3">
          <span className="font-medium">{title}</span>
          <button className="text-sm text-muted" onClick={onClose}>
            Close
          </button>
        </div>
        <input className={field} placeholder="To" value={v.to} onChange={(e) => setV({ ...v, to: e.target.value })} />
        <input className={field} placeholder="Cc" value={v.cc} onChange={(e) => setV({ ...v, cc: e.target.value })} />
        {showSubject && <input className={field} placeholder="Subject" value={v.subject} onChange={(e) => setV({ ...v, subject: e.target.value })} />}
        <textarea
          ref={bodyRef}
          className="flex-1 resize-none bg-transparent px-4 py-3 text-[15px] leading-relaxed outline-none placeholder:text-faint"
          placeholder="Write your message"
          value={v.body}
          onChange={(e) => setV({ ...v, body: e.target.value })}
        />
        <div className="flex items-center justify-between gap-2 border-t border-ink/10 px-5 py-3">
          <button className="text-sm text-muted hover:text-ink" disabled={busy || !v.body.trim()} onClick={() => onSave(v)}>
            Save for later
          </button>
          <button
            className="glass-press flex items-center gap-2 rounded-full bg-accent px-5 py-2.5 text-sm font-medium text-white shadow-[inset_0_1px_0_rgba(255,255,255,0.35)] disabled:opacity-40"
            disabled={!canSend}
            onClick={() => onSend(v)}
          >
            <Icon.Send /> {busy ? "Sending…" : "Send"} <kbd className="hidden border-white/30 bg-transparent text-white/80 md:inline">⌘↵</kbd>
          </button>
        </div>
      </div>
    </div>
  );
}

export function draftToValue(d: Draft): ComposerValue {
  return { to: d.to, cc: d.cc, subject: d.subject, body: d.body };
}
