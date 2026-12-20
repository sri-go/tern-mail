import { useEffect, useLayoutEffect, useRef, useState } from "react";
import type { Mailbox, Section } from "../../shared/types";

const START = 5; // px of sideways movement before a touch becomes a drag
const EDGE = 36; // px from either end where a held finger scrolls a bar that overflows
const MAX_FIT = 5; // more sections than this and the bar scrolls (Apple: about five on iPhone)
const LIFT_X = 1.14; // how much the lens grows when a finger lifts it
const LIFT_Y = 1.3;
const PROJECT_MS = 140; // momentum: where the lens would be this long after the finger lets go

type Box = { x: number; w: number };

/**
 * The bar of sections above the tabs on a phone, built to behave like an iOS 26 segmented
 * control: equal segments under a glass thumb. Touch the bar and the thumb lifts into a clear
 * lens that magnifies the label under it; drag and it follows the finger, stretching with
 * speed; let go and it carries its momentum to the nearest section and settles with a spring.
 * The list switches when the thumb lands. A tap moves straight to a section.
 */
export function SectionBar({ sections, active, onPick }: { sections: Section[]; active: Mailbox; onPick: (id: Mailbox, dir: 1 | -1) => void }) {
  const bar = useRef<HTMLDivElement>(null);
  const inner = useRef<HTMLDivElement>(null);
  const lens = useRef<HTMLSpanElement>(null);
  const mag = useRef<HTMLSpanElement>(null);
  const tick = useRef<HTMLLabelElement>(null);
  const scrolls = sections.length > MAX_FIT;
  const index = Math.max(
    sections.findIndex((s) => s.id === active),
    0,
  );
  const [lifted, setLifted] = useState(false);
  const g = useRef({
    id: -1,
    x0: 0,
    y0: 0,
    mode: "idle" as "idle" | "press" | "drag",
    items: [] as Box[],
    cx: 0,
    lastX: 0,
    lastT: 0,
    v: 0,
    hover: -1,
    raf: 0,
    slid: false,
    reduce: false,
  });

  const boxes = (): Box[] => Array.from(inner.current?.querySelectorAll<HTMLElement>("[data-section-index]") ?? []).map((el) => ({ x: el.offsetLeft, w: el.offsetWidth }));

  // Draw the thumb. Written straight to the DOM so a drag repaints every frame without React.
  const place = (b: Box, state: "rest" | "lift" | "drag" | "settle", sx = 1, sy = 1, hover = index) => {
    const el = lens.current;
    if (!el) return;
    el.dataset.state = state;
    el.dataset.hover = String(hover);
    el.style.width = `${b.w}px`;
    el.style.transform = `translateX(${b.x}px) scale(${sx.toFixed(3)},${sy.toFixed(3)})`;
    if (mag.current) {
      mag.current.style.width = `${inner.current?.offsetWidth ?? 0}px`;
      mag.current.style.transform = `translateX(${-b.x}px)`;
    }
  };

  // At rest the thumb sits under the chosen section.
  useLayoutEffect(() => {
    if (g.current.mode !== "idle") return;
    const b = boxes()[index];
    if (b) place(b, "rest");
  }, [index, sections]);

  useEffect(() => {
    const el = inner.current?.querySelector<HTMLElement>(`[data-section-index="${index}"]`);
    if (scrolls) el?.scrollIntoView?.({ inline: "center", block: "nearest", behavior: "smooth" });
  }, [index, scrolls]);

  useEffect(() => {
    g.current.reduce = window.matchMedia?.("(prefers-reduced-motion: reduce)").matches ?? false;
    return () => cancelAnimationFrame(g.current.raf);
  }, []);

  // A light tick each time the thumb crosses into another section. Android vibrates; on iPhone,
  // toggling a hidden switch is the one way a web page can ask for the system's selection tick.
  const haptic = () => {
    if (navigator.vibrate) navigator.vibrate(4);
    else tick.current?.click();
  };

  // Which section a point along the bar falls in.
  const at = (cx: number) => {
    const items = g.current.items;
    const i = items.findIndex((b) => cx < b.x + b.w + 2);
    return i < 0 ? items.length - 1 : i;
  };

  // Put the lens's centre under the finger, sized to the section it is over, stretched by speed.
  const draw = () => {
    const s = g.current;
    const items = s.items;
    const first = items[0];
    const last = items[items.length - 1];
    if (!first || !last || !inner.current) return;
    const cx = Math.max(first.x + first.w / 2, Math.min(last.x + last.w / 2, s.lastX - inner.current.getBoundingClientRect().left));
    s.cx = cx;
    const hover = at(cx);
    const w = items[hover]?.w ?? first.w;
    const x = cx - w / 2;
    if (hover !== s.hover) {
      if (s.hover !== -1) haptic();
      s.hover = hover;
    }
    // Faster drags stretch the glass along the motion and thin it, like a drop of liquid.
    const stretch = s.reduce ? 1 : 1 + Math.min(Math.abs(s.v) * 0.18, 0.28);
    place({ x, w }, "drag", (s.reduce ? 1 : LIFT_X) * stretch, (s.reduce ? 1 : LIFT_Y) / Math.sqrt(stretch), hover);
  };

  // While a finger is down: let the stretch relax when it pauses, and scroll an overflowing bar.
  const loop = () => {
    const s = g.current;
    cancelAnimationFrame(s.raf);
    const frame = (t: number) => {
      if (s.mode !== "drag") return;
      if (t - s.lastT > 40) s.v *= 0.82; // the finger has paused: the stretch relaxes
      const el = bar.current;
      if (el && scrolls && el.scrollWidth > el.clientWidth) {
        const r = el.getBoundingClientRect();
        const step = s.lastX < r.left + EDGE ? -6 : s.lastX > r.right - EDGE ? 6 : 0;
        if (step) el.scrollLeft += step;
      }
      draw();
      s.raf = requestAnimationFrame(frame);
    };
    s.raf = requestAnimationFrame(frame);
  };

  const lift = () => {
    const b = boxes()[index];
    setLifted(true);
    if (b) place(b, "lift", g.current.reduce ? 1 : LIFT_X, g.current.reduce ? 1 : LIFT_Y);
  };

  const end = (commit: boolean) => {
    const s = g.current;
    const was = s.mode;
    s.mode = "idle";
    s.id = -1;
    cancelAnimationFrame(s.raf);
    setLifted(false);
    if (was !== "drag") {
      const b = boxes()[index];
      if (b) place(b, "settle");
      return;
    }
    s.slid = true; // swallow the click that follows the lift
    window.setTimeout(() => (s.slid = false), 350);
    // Carry the flick's momentum (none if the finger paused before lifting), at most most of a
    // section further, then land on the nearest section with a spring.
    if (performance.now() - s.lastT > 60) s.v = 0;
    const reach = (s.items[0]?.w ?? 0) * 0.75;
    const throwBy = s.reduce ? 0 : Math.max(-reach, Math.min(reach, s.v * PROJECT_MS));
    const pick = commit ? at(s.cx + throwBy) : index;
    s.hover = -1;
    const b = s.items[pick];
    if (b) place(b, "settle", 1, 1, pick);
    if (commit && pick !== index && sections[pick]) onPick(sections[pick].id, pick > index ? 1 : -1);
  };

  const labels = (forLens: boolean) =>
    sections.map((s) => (
      <span key={s.id} className="flex h-9 items-center justify-center whitespace-nowrap px-4 text-[15px]">
        <span className={forLens ? "font-semibold text-accent" : ""}>{s.name}</span>
        <span className={`ml-1.5 text-[13px] ${forLens ? "text-accent" : "text-faint"}`}>{s.count}</span>
      </span>
    ));

  return (
    <div className="glass section-glass relative mx-4 rounded-full">
      <div
        ref={bar}
        className={`section-bar rounded-full ${scrolls ? "no-scrollbar overflow-x-auto" : ""}`}
        role="tablist"
        aria-label="Sections"
        onPointerDown={(e) => {
          if (e.pointerType === "mouse" && e.button !== 0) return;
          const s = g.current;
          s.id = e.pointerId;
          s.x0 = s.lastX = e.clientX;
          s.y0 = e.clientY;
          s.lastT = performance.now();
          s.v = 0;
          s.mode = "press";
          s.hover = -1;
          s.slid = false;
          s.items = boxes();
          // Pressing the thumb itself lifts it straight away, as on iOS.
          const on = (e.target as HTMLElement).closest?.("[data-section-index]");
          if (on && Number((on as HTMLElement).dataset.sectionIndex) === index) lift();
        }}
        onPointerMove={(e) => {
          const s = g.current;
          if (s.id !== e.pointerId || s.mode === "idle") return;
          if (s.mode === "press") {
            const dx = Math.abs(e.clientX - s.x0);
            if (dx < START) return;
            if (Math.abs(e.clientY - s.y0) > dx * 1.5) return end(false);
            s.mode = "drag";
            setLifted(true);
            try {
              bar.current?.setPointerCapture?.(e.pointerId);
            } catch {
              /* pointer already gone */
            }
            loop();
          }
          const now = performance.now();
          const dt = Math.max(now - s.lastT, 8);
          s.v = Math.max(-2.5, Math.min(2.5, s.v * 0.4 + ((e.clientX - s.lastX) / dt) * 0.6));
          s.lastX = e.clientX;
          s.lastT = now;
          draw();
        }}
        onPointerUp={(e) => {
          if (g.current.id === e.pointerId) end(true);
        }}
        onPointerCancel={(e) => {
          if (g.current.id === e.pointerId) end(false);
        }}
      >
        <div ref={inner} className={`relative grid grid-flow-col auto-cols-fr gap-1 p-1 ${scrolls ? "w-max min-w-full" : "w-full"}`}>
          {sections.map((s, i) => (
            <button
              key={s.id}
              role="tab"
              aria-selected={i === index}
              aria-label={`${s.name} ${s.count}`}
              data-section-index={i}
              className={`section-seg relative flex h-9 items-center justify-center whitespace-nowrap rounded-full px-4 text-[15px] text-ink/70 transition-opacity duration-150 ${
                i === index && !lifted ? "opacity-0" : ""
              }`}
              onClick={() => {
                if (!g.current.slid && i !== index) onPick(s.id, i > index ? 1 : -1);
              }}
            >
              {s.name}
              <span className="ml-1.5 text-[13px] text-faint">{s.count}</span>
            </button>
          ))}
          {/* The thumb: a glass lens holding a copy of the labels, so what sits under it is magnified when it lifts. */}
          <span ref={lens} aria-hidden className="section-lens" data-state="rest">
            <span ref={mag} className="section-lens-mag grid grid-flow-col auto-cols-fr gap-1 px-1">
              {labels(true)}
            </span>
          </span>
        </div>
      </div>
      <label ref={tick} aria-hidden className="pointer-events-none absolute h-0 w-0 overflow-hidden opacity-0">
        <input type="checkbox" tabIndex={-1} {...{ switch: "" }} />
      </label>
    </div>
  );
}
