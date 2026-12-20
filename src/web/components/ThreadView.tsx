import { useEffect, useRef, useState } from "react";
import type { Message, ThreadDetail } from "../../shared/types";
import { initials, longTime, shortTime } from "../format";
import { Icon } from "./icons";

/**
 * Shows an HTML email in a sandboxed frame: no scripts, links open in a new tab, and
 * remote images stay blocked until the person asks for them, since they can track opens.
 */
function HtmlBody({ html, loadImages }: { html: string; loadImages: boolean }) {
  const ref = useRef<HTMLIFrameElement>(null);
  const [height, setHeight] = useState(200);
  const csp = `default-src 'none'; style-src 'unsafe-inline'; img-src data: cid:${loadImages ? " https: http:" : ""}; font-src data:`;
  const doc = `<!doctype html><html><head><meta charset="utf-8"><meta http-equiv="Content-Security-Policy" content="${csp}"><base target="_blank"><style>body{margin:0;font:15px/1.5 -apple-system,system-ui,sans-serif;color:#1b2129;background:#fff;word-wrap:break-word}img{max-width:100%;height:auto}table{max-width:100%}</style></head><body>${html}</body></html>`;

  useEffect(() => {
    const frame = ref.current;
    if (!frame) return;
    const measure = () => {
      const body = frame.contentDocument?.body;
      if (body) setHeight(Math.min(Math.max(body.scrollHeight + 16, 60), 20000));
    };
    frame.addEventListener("load", measure);
    const t = window.setInterval(measure, 500);
    window.setTimeout(() => window.clearInterval(t), 4000);
    return () => {
      frame.removeEventListener("load", measure);
      window.clearInterval(t);
    };
  }, [doc]);

  return (
    <iframe
      ref={ref}
      title="Message"
      // allow-same-origin without allow-scripts lets Tern measure the height while the email can run nothing.
      sandbox="allow-same-origin allow-popups allow-popups-to-escape-sandbox"
      srcDoc={doc}
      className="w-full rounded-md bg-white"
      style={{ height }}
    />
  );
}

function MessageCard({ m, expanded, onToggle }: { m: Message; expanded: boolean; onToggle: () => void }) {
  const [images, setImages] = useState(false);
  const hasRemoteImages = /<img[^>]+src=["']?https?:/i.test(m.bodyHtml);
  return (
    <article className="border-b border-line bg-panel px-4 py-4 md:rounded-lg md:border md:px-6">
      <button className="flex w-full items-start gap-3 text-left" onClick={onToggle}>
        <span className="flex h-9 w-9 shrink-0 items-center justify-center rounded-full bg-accent-soft text-xs font-semibold text-accent">
          {initials(m.fromName || m.fromEmail)}
        </span>
        <div className="min-w-0 flex-1">
          <div className="flex items-baseline justify-between gap-2">
            <span className="truncate font-medium">{m.fromName || m.fromEmail}</span>
            <span className="shrink-0 text-xs text-faint" title={longTime(m.date)}>
              {shortTime(m.date)}
            </span>
          </div>
          {expanded ? (
            <div className="truncate text-xs text-muted">
              to {m.to}
              {m.cc && `, cc ${m.cc}`}
            </div>
          ) : (
            <div className="truncate text-sm text-muted">{m.snippet}</div>
          )}
        </div>
      </button>
      {expanded && (
        <div className="mt-4">
          {m.bodyHtml ? (
            <>
              {hasRemoteImages && !images && (
                <button className="mb-2 text-xs text-accent underline" onClick={() => setImages(true)}>
                  Images are hidden. Show them
                </button>
              )}
              <HtmlBody html={m.bodyHtml} loadImages={images} />
            </>
          ) : (
            <div className="whitespace-pre-wrap break-words text-[15px] leading-relaxed">{m.bodyText}</div>
          )}
        </div>
      )}
    </article>
  );
}

export function ThreadView({
  thread,
  onBack,
  onArchive,
  onReply,
  onSnooze,
  onStar,
  onLabel,
  labelName,
}: {
  thread: ThreadDetail;
  onBack: () => void;
  onArchive: () => void;
  onReply: (all: boolean) => void;
  onSnooze: () => void;
  onStar: () => void;
  onLabel: () => void;
  labelName: (id: string) => string | null;
}) {
  const last = thread.messages.length - 1;
  const [open, setOpen] = useState<Set<number>>(() => new Set([last]));
  useEffect(() => setOpen(new Set([last])), [thread.id, last]);
  const labels = thread.labels.map(labelName).filter((x): x is string => Boolean(x));

  const tool = "flex items-center gap-1.5 rounded-md px-2.5 py-1.5 text-sm text-muted hover:bg-accent-soft hover:text-ink";
  return (
    <div className="flex min-h-0 flex-1 flex-col">
      <div className="pt-safe sticky top-0 z-10 flex items-center gap-1 border-b border-line bg-paper/95 px-2 py-2 backdrop-blur md:px-4">
        <button className={tool} onClick={onBack} aria-label="Back">
          <Icon.Back />
        </button>
        <div className="flex-1" />
        <button className={tool} onClick={onArchive} title="Archive (e)">
          <Icon.Archive /> <span className="hidden md:inline">Done</span> <kbd className="hidden md:inline">e</kbd>
        </button>
        <button className={tool} onClick={onSnooze} title="Snooze (h)">
          <Icon.Clock /> <kbd className="hidden md:inline">h</kbd>
        </button>
        <button className={tool} onClick={onLabel} title="Label (l)">
          <Icon.Tag /> <kbd className="hidden md:inline">l</kbd>
        </button>
        <button className={`${tool} ${thread.starred ? "text-mark" : ""}`} onClick={onStar} title="Star (s)">
          <Icon.Star filled={thread.starred} /> <kbd className="hidden md:inline">s</kbd>
        </button>
      </div>
      <div className="flex-1 overflow-y-auto">
        <div className="mx-auto max-w-3xl md:px-6 md:py-6">
          <h1 className="px-4 pt-4 pb-3 text-xl font-semibold leading-snug md:px-0">{thread.subject || "(no subject)"}</h1>
          {labels.length > 0 && (
            <div className="flex gap-1 px-4 pb-3 md:px-0">
              {labels.map((l) => (
                <span key={l} className="rounded bg-accent-soft px-1.5 text-xs text-accent">
                  {l}
                </span>
              ))}
            </div>
          )}
          <div className="flex flex-col md:gap-3">
            {thread.messages.map((m, i) => (
              <MessageCard
                key={m.id}
                m={m}
                expanded={open.has(i)}
                onToggle={() =>
                  setOpen((s) => {
                    const next = new Set(s);
                    if (next.has(i)) next.delete(i);
                    else next.add(i);
                    return next;
                  })
                }
              />
            ))}
          </div>
          <div className="flex gap-2 px-4 py-5 md:px-0">
            <button className="flex items-center gap-2 rounded-lg border border-line bg-panel px-4 py-2 text-sm hover:border-accent" onClick={() => onReply(false)}>
              <Icon.Reply /> Reply <kbd className="hidden md:inline">r</kbd>
            </button>
            <button className="flex items-center gap-2 rounded-lg border border-line bg-panel px-4 py-2 text-sm hover:border-accent" onClick={() => onReply(true)}>
              Reply all <kbd className="hidden md:inline">a</kbd>
            </button>
          </div>
          <div className="pb-safe h-16" />
        </div>
      </div>
    </div>
  );
}
