import { useEffect, useRef } from "react";
import type { ThreadSummary } from "../../shared/types";
import { shortTime } from "../format";
import { Icon } from "./icons";
import type { SwipeActions } from "./SwipeRow";
import { SwipeRow } from "./SwipeRow";

export function ThreadList({
  threads,
  selected,
  loading,
  emptyText,
  onOpen,
  onSelect,
  swipeActionsFor,
  labelName,
}: {
  threads: ThreadSummary[];
  selected: number;
  loading: boolean;
  emptyText: string;
  onOpen: (t: ThreadSummary) => void;
  onSelect: (i: number) => void;
  swipeActionsFor: (t: ThreadSummary) => SwipeActions;
  labelName: (id: string) => string | null;
}) {
  const listRef = useRef<HTMLDivElement>(null);

  useEffect(() => {
    const el = listRef.current?.querySelector<HTMLElement>(`[data-index="${selected}"]`);
    el?.scrollIntoView({ block: "nearest" });
  }, [selected]);

  if (!threads.length) {
    return (
      <div className="flex flex-1 flex-col items-center justify-center gap-3 p-10 text-center text-muted">
        {loading ? (
          <span className="text-sm">Loading…</span>
        ) : (
          <>
            <span className="text-accent">
              <Icon.Check />
            </span>
            <span className="text-sm">{emptyText}</span>
          </>
        )}
      </div>
    );
  }

  return (
    <div ref={listRef} className="scroll-area flex-1 overflow-y-auto" role="listbox" aria-label="Threads">
      <div className="mx-2 divide-y divide-line overflow-hidden rounded-[26px] bg-panel shadow-[0_1px_2px_rgba(20,28,38,0.06)] md:mx-3">
      {threads.map((t, i) => {
        const labels = t.labels.map(labelName).filter((x): x is string => Boolean(x));
        return (
          <div key={t.id} data-index={i} data-unread={t.unread ? "true" : "false"} role="option" aria-selected={i === selected} onMouseEnter={() => onSelect(i)}>
            <SwipeRow actions={swipeActionsFor(t)} onTap={() => onOpen(t)}>
              <div
                className={`flex cursor-default items-start gap-3 px-4 py-3 md:px-5 md:py-2.5 ${
                  i === selected ? "md:bg-accent-soft/70" : ""
                }`}
              >
                <span className="mt-2 h-2 w-2 shrink-0 rounded-full" style={{ background: t.unread ? "var(--accent)" : "transparent" }} />
                <div className="min-w-0 flex-1 md:flex md:items-baseline md:gap-4">
                  <div className="flex items-baseline justify-between gap-2 md:w-48 md:shrink-0">
                    <span className={`truncate ${t.unread ? "font-semibold" : "text-muted"}`}>
                      {t.fromName || t.fromEmail}
                      {t.messageCount > 1 && <span className="ml-1 text-xs font-normal text-faint">{t.messageCount}</span>}
                    </span>
                    <span className="shrink-0 text-xs text-faint md:hidden">{shortTime(t.lastMessageAt)}</span>
                  </div>
                  <div className="min-w-0 flex-1 md:flex md:items-baseline md:gap-2 md:truncate">
                    <div className={`truncate ${t.unread ? "font-medium" : ""} md:shrink-0 md:max-w-[50%]`}>{t.subject || "(no subject)"}</div>
                    <div className="truncate text-sm text-muted md:text-faint">{t.snippet}</div>
                  </div>
                  {labels.length > 0 && (
                    <div className="mt-1 flex gap-1 md:mt-0">
                      {labels.slice(0, 2).map((l) => (
                        <span key={l} className="rounded bg-accent-soft px-1.5 text-[11px] text-accent">
                          {l}
                        </span>
                      ))}
                    </div>
                  )}
                </div>
                {t.starred && (
                  <span className="mt-1 text-mark">
                    <Icon.Star filled />
                  </span>
                )}
                <span className="hidden shrink-0 text-xs text-faint md:block">
                  {t.snoozedUntil ? `Back ${shortTime(t.snoozedUntil)}` : shortTime(t.lastMessageAt)}
                </span>
              </div>
            </SwipeRow>
          </div>
        );
      })}
      </div>
    </div>
  );
}
