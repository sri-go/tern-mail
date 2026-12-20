import { useEffect, useLayoutEffect, useRef, useState } from "react";
import type { Mailbox, Section } from "../../shared/types";

const START = 6; // px of sideways movement before a touch becomes a slide
const EDGE = 36; // px from either end of the bar where a held finger scrolls it

type Box = { x: number; w: number };

/**
 * The bar of sections above the tabs on a phone. It works like a slider: put a finger
 * anywhere on it and drag, and the glass lens follows the finger from section to section.
 * Let go and the list switches to the section under the lens. A tap picks a section too.
 */
export function SectionBar({ sections, active, onPick }: { sections: Section[]; active: Mailbox; onPick: (id: Mailbox, dir: 1 | -1) => void }) {
  const bar = useRef<HTMLDivElement>(null);
  const inner = useRef<HTMLDivElement>(null);
  const index = Math.max(
    sections.findIndex((s) => s.id === active),
    0,
  );

  // Where each section's button sits inside the bar, measured when a slide starts.
  const boxes = (): Box[] => Array.from(inner.current?.querySelectorAll<HTMLElement>("[data-section-index]") ?? []).map((el) => ({ x: el.offsetLeft, w: el.offsetWidth }));

  // Resting lens: under the chosen section.
  const [rest, setRest] = useState<Box | null>(null);
  useLayoutEffect(() => {
    const b = boxes()[index];
    if (b) setRest(b);
  }, [index, sections]);

  // While sliding: the lens follows the finger, and `hover` is the section under it.
  const [slide, setSlide] = useState<{ box: Box; hover: number } | null>(null);
  const g = useRef({ id: -1, x0: 0, y0: 0, mode: "idle" as "idle" | "undecided" | "slide", items: [] as Box[], lastX: 0, hover: -1, raf: 0, slid: false });

  useEffect(() => {
    const el = inner.current?.querySelector<HTMLElement>(`[data-section-index="${index}"]`);
    el?.scrollIntoView?.({ inline: "center", block: "nearest", behavior: "smooth" });
  }, [index]);

  useEffect(() => () => cancelAnimationFrame(g.current.raf), []);

  // Put the lens's centre under the finger, sized to the section it is over.
  const follow = (clientX: number) => {
    const s = g.current;
    const items = s.items;
    const first = items[0];
    const last = items[items.length - 1];
    if (!first || !last || !inner.current) return;
    s.lastX = clientX;
    const cx = Math.max(first.x + first.w / 2, Math.min(last.x + last.w / 2, clientX - inner.current.getBoundingClientRect().left));
    let hover = items.findIndex((b) => cx < b.x + b.w);
    if (hover < 0) hover = items.length - 1;
    const w = items[hover]?.w ?? first.w;
    const x = Math.max(first.x, Math.min(last.x + last.w - w, cx - w / 2));
    if (hover !== s.hover) {
      if (s.hover !== -1) navigator.vibrate?.(4);
      s.hover = hover;
    }
    setSlide({ box: { x, w }, hover });
  };

  // When the bar holds more sections than fit, a finger held near either end keeps scrolling it.
  const edgeScroll = () => {
    const s = g.current;
    cancelAnimationFrame(s.raf);
    const tick = () => {
      const el = bar.current;
      if (!el || s.mode !== "slide") return;
      const r = el.getBoundingClientRect();
      const step = s.lastX < r.left + EDGE ? -6 : s.lastX > r.right - EDGE ? 6 : 0;
      if (step && el.scrollWidth > el.clientWidth) {
        el.scrollLeft += step;
        follow(s.lastX);
      }
      s.raf = requestAnimationFrame(tick);
    };
    s.raf = requestAnimationFrame(tick);
  };

  const end = (commit: boolean) => {
    const s = g.current;
    const was = s.mode;
    s.mode = "idle";
    s.id = -1;
    cancelAnimationFrame(s.raf);
    setSlide(null);
    if (was !== "slide") return;
    s.slid = true; // swallow the click that follows the lift
    window.setTimeout(() => (s.slid = false), 350);
    const pick = s.hover;
    s.hover = -1;
    if (commit && pick >= 0 && pick !== index && sections[pick]) onPick(sections[pick].id, pick > index ? 1 : -1);
  };

  const lens = slide?.box ?? rest;

  return (
    <div className="glass mx-4 rounded-full">
      <div
        ref={bar}
        className="section-bar no-scrollbar overflow-x-auto rounded-full"
        role="tablist"
        aria-label="Sections"
        onPointerDown={(e) => {
          if (e.pointerType === "mouse" && e.button !== 0) return;
          const s = g.current;
          s.id = e.pointerId;
          s.x0 = e.clientX;
          s.y0 = e.clientY;
          s.mode = "undecided";
          s.hover = -1;
          s.slid = false;
        }}
        onPointerMove={(e) => {
          const s = g.current;
          if (s.id !== e.pointerId || s.mode === "idle") return;
          if (s.mode === "undecided") {
            const dx = Math.abs(e.clientX - s.x0);
            if (dx < START) return;
            if (Math.abs(e.clientY - s.y0) > dx * 1.5) return end(false);
            s.mode = "slide";
            s.items = boxes();
            try {
              bar.current?.setPointerCapture?.(e.pointerId);
            } catch {
              /* pointer already gone */
            }
            edgeScroll();
          }
          follow(e.clientX);
        }}
        onPointerUp={(e) => {
          if (g.current.id === e.pointerId) end(true);
        }}
        onPointerCancel={(e) => {
          if (g.current.id === e.pointerId) end(false);
        }}
      >
        <div ref={inner} className="relative flex w-max min-w-full items-center gap-1 p-1">
          {lens && (
            <span
              aria-hidden
              data-sliding={slide ? "true" : "false"}
              className="glass-lens section-lens absolute top-1 bottom-1 left-0 rounded-full"
              style={{ width: lens.w, transform: `translateX(${lens.x}px) scale(${slide ? 1.08 : 1})` }}
            />
          )}
          {sections.map((s, i) => {
            const on = slide ? i === slide.hover : i === index;
            return (
              <button
                key={s.id}
                role="tab"
                aria-selected={i === index}
                data-section-index={i}
                className={`glass-press relative z-10 flex-1 whitespace-nowrap rounded-full px-4 py-2 text-[15px] transition-colors ${on ? "font-semibold text-accent" : "text-ink/70"}`}
                onClick={() => {
                  if (!g.current.slid && i !== index) onPick(s.id, i > index ? 1 : -1);
                }}
              >
                {s.name}
                <span className={`ml-1.5 text-[13px] ${on ? "text-accent" : "text-faint"}`}>{s.count}</span>
              </button>
            );
          })}
        </div>
      </div>
    </div>
  );
}
