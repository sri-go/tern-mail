import { useEffect, useState } from "react";
import type { ActionRecord, Draft } from "../../shared/types";
import { relative } from "../format";
import { Icon } from "./icons";

const KIND_TEXT: Record<string, string> = {
  archive: "Archived",
  unarchive: "Moved to inbox",
  mark_read: "Marked read",
  mark_unread: "Marked unread",
  star: "Starred",
  unstar: "Unstarred",
  label: "Labeled",
  snooze: "Snoozed",
  unsnooze: "Unsnoozed",
  draft: "Drafted",
  discard_draft: "Discarded a draft",
  send: "Sent",
};

function describe(a: ActionRecord): string {
  const base = KIND_TEXT[a.kind] ?? a.kind;
  if (a.kind === "label") {
    const add = (a.params.add as string[] | undefined) ?? [];
    const remove = (a.params.remove as string[] | undefined) ?? [];
    return [add.length ? `Labeled ${add.join(", ")}` : "", remove.length ? `removed ${remove.join(", ")}` : ""].filter(Boolean).join(", ");
  }
  if (a.kind === "snooze" && a.params.until) return `Snoozed until ${new Date(String(a.params.until)).toLocaleString([], { weekday: "short", hour: "numeric", minute: "2-digit" })}`;
  return base;
}

function DraftCard({
  draft,
  active,
  onSend,
  onDiscard,
  onSave,
  onOpenThread,
}: {
  draft: Draft;
  active: boolean;
  onSend: (d: Draft, body: string) => void;
  onDiscard: (d: Draft) => void;
  onSave: (d: Draft, body: string) => void;
  onOpenThread: (id: string) => void;
}) {
  const [body, setBody] = useState(draft.body);
  useEffect(() => setBody(draft.body), [draft.id, draft.body]);
  const edited = body !== draft.body;
  return (
    <div className={`mx-2 rounded-[26px] bg-panel px-4 py-4 shadow-[0_1px_2px_rgba(20,28,38,0.06)] md:mx-0 md:px-5 ${active ? "md:ring-2 md:ring-accent/50" : ""}`}>
      <div className="flex items-start justify-between gap-3">
        <div className="min-w-0">
          <div className="truncate font-medium">{draft.subject || "(no subject)"}</div>
          <div className="truncate text-sm text-muted">
            To {draft.to}
            {draft.cc && `, cc ${draft.cc}`}
          </div>
        </div>
        <span className="shrink-0 text-xs text-faint">{relative(draft.createdAt)}</span>
      </div>
      {draft.reason && (
        <div className="mt-2 flex items-start gap-2 rounded-2xl bg-accent-soft px-3 py-2 text-sm text-accent">
          <span className="mt-0.5">
            <Icon.Bolt />
          </span>
          <span>{draft.reason}</span>
        </div>
      )}
      <textarea
        className="mt-3 h-36 w-full resize-y rounded-2xl border border-line bg-paper px-3 py-2 text-[15px] leading-relaxed outline-none focus:border-accent"
        value={body}
        onChange={(e) => setBody(e.target.value)}
        onKeyDown={(e) => {
          if ((e.metaKey || e.ctrlKey) && e.key === "Enter") {
            e.preventDefault();
            onSend(draft, body);
          }
        }}
      />
      <div className="mt-3 flex flex-wrap items-center gap-2">
        <button className="glass-press flex items-center gap-2 rounded-full bg-accent px-5 py-2 text-sm font-medium text-white shadow-[inset_0_1px_0_rgba(255,255,255,0.35)]" onClick={() => onSend(draft, body)}>
          <Icon.Send /> Send
        </button>
        {edited && (
          <button className="glass glass-press rounded-full px-4 py-2 text-sm" onClick={() => onSave(draft, body)}>
            Save edit
          </button>
        )}
        <button className="rounded-lg px-3 py-2 text-sm text-muted hover:text-ink" onClick={() => onDiscard(draft)}>
          Discard
        </button>
        {draft.threadId && (
          <button className="ml-auto text-sm text-accent" onClick={() => onOpenThread(draft.threadId!)}>
            Open thread
          </button>
        )}
      </div>
    </div>
  );
}

export function Review({
  drafts,
  actions,
  activeIndex,
  onSend,
  onDiscard,
  onSave,
  onUndo,
  onOpenThread,
}: {
  drafts: Draft[];
  actions: ActionRecord[];
  activeIndex: number;
  onSend: (d: Draft, body: string) => void;
  onDiscard: (d: Draft) => void;
  onSave: (d: Draft, body: string) => void;
  onUndo: (a: ActionRecord) => void;
  onOpenThread: (id: string) => void;
}) {
  return (
    <div className="scroll-area flex-1 overflow-y-auto">
      <div className="mx-auto max-w-3xl md:px-6">
        <h2 className="px-4 pt-4 pb-2 text-xs font-semibold tracking-wide text-faint uppercase md:px-0">
          Drafts waiting for you {drafts.length > 0 && `· ${drafts.length}`}
        </h2>
        {drafts.length === 0 ? (
          <div className="px-4 py-6 text-sm text-muted md:px-0">No drafts to review. When an agent drafts a reply, it waits here until you send it.</div>
        ) : (
          <div className="flex flex-col gap-2 md:gap-3">
            {drafts.map((d, i) => (
              <DraftCard key={d.id} draft={d} active={i === activeIndex} onSend={onSend} onDiscard={onDiscard} onSave={onSave} onOpenThread={onOpenThread} />
            ))}
          </div>
        )}

        <h2 className="px-4 pt-8 pb-2 text-xs font-semibold tracking-wide text-faint uppercase md:px-0">What the agent did</h2>
        {actions.length === 0 ? (
          <div className="px-4 py-6 text-sm text-muted md:px-0">Nothing yet. Connect an agent in Settings.</div>
        ) : (
          <div className="mx-2 divide-y divide-line overflow-hidden rounded-[26px] bg-panel shadow-[0_1px_2px_rgba(20,28,38,0.06)] md:mx-0">
            {actions.map((a) => (
              <div key={a.id} className="flex items-start gap-3 px-4 py-3">
                <div className="min-w-0 flex-1">
                  <div className="text-sm">
                    <span className={a.undoneAt ? "text-faint line-through" : "font-medium"}>{describe(a)}</span>
                    {a.threadSubject && (
                      <button className="ml-1 text-muted hover:text-ink" onClick={() => a.threadId && onOpenThread(a.threadId)}>
                        · {a.threadSubject}
                      </button>
                    )}
                  </div>
                  {a.reason && <div className="mt-0.5 text-sm text-muted">{a.reason}</div>}
                </div>
                <span className="shrink-0 text-xs text-faint">{relative(a.createdAt)}</span>
                {a.canUndo && (
                  <button className="shrink-0 text-sm text-accent" onClick={() => onUndo(a)}>
                    Undo
                  </button>
                )}
              </div>
            ))}
          </div>
        )}
      </div>
    </div>
  );
}
