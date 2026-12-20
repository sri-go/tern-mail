import { useEffect, useRef } from "react";
import type { Mailbox, Section } from "../../shared/types";

const SWIPE = 32; // px of sideways drag that moves to the next section
const FLING = 0.35; // px per ms: a quick flick moves even on a short drag

/**
 * The bar of sections above the tabs on a phone. Swipe it left or right to move to the
 * next or previous section, or tap one. The active section stays scrolled into view.
 */
export function SectionBar({ sections, active, onPick }: { sections: Section[]; active: Mailbox; onPick: (id: Mailbox, dir: 1 | -1) => void }) {
  const bar = useRef<HTMLDivElement>(null);
  const inner = useRef<HTMLDivElement>(null);
  const g = useRef({ id: -1, x0: 0, y0: 0, dx: 0, lastX: 0, lastT: 0, v: 0, mode: "idle" as "idle" | "undecided" | "swipe" | "scroll" });
  const index = Math.max(
    sections.findIndex((s) => s.id === active),
    0,
  );

  useEffect(() => {
    const el = bar.current?.querySelector<HTMLElement>(`[data-section-index="${index}"]`);
    el?.scrollIntoView({ inline: "center", block: "nearest", behavior: "smooth" });
  }, [index]);

  const move = (dir: 1 | -1) => {
    const next = sections[index + dir];
    if (next) {
      navigator.vibrate?.(6);
      onPick(next.id, dir);
    }
  };

  const setShift = (px: number, animate = false) => {
    if (!inner.current) return;
    inner.current.style.transition = animate ? "transform 180ms ease-out" : "";
    inner.current.style.transform = `translate3d(${px}px,0,0)`;
  };

  return (
    <div
      ref={bar}
      className="section-bar no-scrollbar mx-3 mb-2 overflow-x-auto rounded-full border border-line bg-panel/95 shadow-sm backdrop-blur"
      role="tablist"
      aria-label="Sections"
      onPointerDown={(e) => {
        const s = g.current;
        s.id = e.pointerId;
        s.x0 = s.lastX = e.clientX;
        s.y0 = e.clientY;
        s.lastT = e.timeStamp;
        s.dx = 0;
        s.v = 0;
        s.mode = "undecided";
      }}
      onPointerMove={(e) => {
        const s = g.current;
        if (s.id !== e.pointerId || s.mode === "idle" || s.mode === "scroll") return;
        const mx = e.clientX - s.x0;
        if (s.mode === "undecided") {
          if (Math.abs(mx) < 8 && Math.abs(e.clientY - s.y0) < 8) return;
          s.mode = Math.abs(mx) >= Math.abs(e.clientY - s.y0) ? "swipe" : "scroll";
          if (s.mode === "swipe") try { bar.current?.setPointerCapture?.(e.pointerId); } catch { /* pointer already gone */ }
        }
        s.v = (e.clientX - s.lastX) / Math.max(e.timeStamp - s.lastT, 1);
        s.lastX = e.clientX;
        s.lastT = e.timeStamp;
        s.dx = mx;
        // The pills follow the finger a little, so the swipe feels connected.
        setShift(Math.max(-40, Math.min(40, mx * 0.4)));
      }}
      onPointerUp={(e) => {
        const s = g.current;
        if (s.id !== e.pointerId) return;
        const mode = s.mode;
        s.mode = "idle";
        s.id = -1;
        setShift(0, true);
        if (mode !== "swipe") return;
        const flick = Math.abs(s.v) > FLING && Math.abs(s.dx) > 12;
        // Swiping left (finger moving left) goes to the next section, like turning a page.
        if (s.dx <= -SWIPE || (flick && s.dx < 0)) move(1);
        else if (s.dx >= SWIPE || (flick && s.dx > 0)) move(-1);
      }}
      onPointerCancel={() => {
        g.current.mode = "idle";
        g.current.id = -1;
        setShift(0, true);
      }}
    >
      <div ref={inner} className="flex w-max items-center gap-1 p-1">
        {sections.map((s, i) => (
          <button
            key={s.id}
            role="tab"
            aria-selected={i === index}
            data-section-index={i}
            className={`whitespace-nowrap rounded-full px-4 py-2 text-[15px] transition-colors ${
              i === index ? "bg-accent-soft font-semibold text-accent" : "text-muted"
            }`}
            onClick={() => {
              if (g.current.mode === "idle" && Math.abs(g.current.dx) < 8 && i !== index) onPick(s.id, i > index ? 1 : -1);
            }}
          >
            {s.name}
            <span className={`ml-1.5 text-[13px] ${i === index ? "text-accent" : "text-faint"}`}>{s.count}</span>
          </button>
        ))}
      </div>
    </div>
  );
}
