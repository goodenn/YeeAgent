// The iOS keyboard shrinks the visual viewport, while fixed sheets are laid out
// against the layout viewport. Resize the sheet and its backdrop together.
export function installIosViewport(alignComposer: () => void) {
  installEdgeBack();
  const root = document.documentElement;
  const vv = window.visualViewport;
  if (!vv) return;
  let nativeRatio = 0;
  let frame = 0;
  let settle = 0;
  let previousField: HTMLElement | null = null;
  let previousHeight = 0;

  function revealField(field: HTMLElement) {
    if (field.closest(".group-composer")) {
      alignComposer();
    }
    // Move only the scrollable ancestors inside the current sheet. Scrolling
    // the document can pan WKWebView and crop the title or the first row.
    for (let box = field.parentElement; box && !box.classList.contains("wx-mobile"); box = box.parentElement) {
      if (box.scrollHeight <= box.clientHeight || !/^(auto|scroll)$/.test(getComputedStyle(box).overflowY)) continue;
      const frame = box.getBoundingClientRect();
      const rect = field.getBoundingClientRect();
      const margin = Math.min(12, Math.max(0, (frame.height - rect.height) / 2));
      const above = rect.top - frame.top - margin;
      const below = rect.bottom - frame.bottom + margin;
      if (above < 0) box.scrollTop += above;
      else if (below > 0 && rect.height <= frame.height) box.scrollTop += below;
    }
  }

  const sync = () => {
    frame = 0;
    const field = document.activeElement as HTMLElement | null;
    const editing = field && (field.matches("input,textarea,select") || field.isContentEditable);
    const zoom = parseFloat(root.style.zoom) || 1;
    // UIKit and WebKit report the same occlusion on different animation frames.
    // Use the smaller usable height, never subtract the keyboard twice.
    const available = Math.min(vv.height, window.innerWidth * nativeRatio || vv.height);
    const height = Math.floor(available / zoom);
    const open = !!editing && (window.innerHeight - available > 64 || nativeRatio > 0) && vv.scale <= 1.01;
    root.classList.toggle("ios-kb-open", open);
    root.classList.toggle("ios-kb-short", open && height < 360);
    if (open) {
      root.style.setProperty("--ios-vv-height", height + "px");
      root.style.setProperty("--ios-vv-top", Math.max(0, Math.round(vv.offsetTop / zoom)) + "px");
      if (field && (field !== previousField || height !== previousHeight)) revealField(field);
    } else {
      root.style.removeProperty("--ios-vv-height");
      root.style.removeProperty("--ios-vv-top");
    }
    previousHeight = open ? height : 0;
    previousField = open ? field : null;
  };
  const schedule = () => {
    if (!frame) frame = requestAnimationFrame(sync);
  };
  const reconcile = () => {
    schedule();
    clearTimeout(settle);
    settle = window.setTimeout(schedule, 350);
  };
  window.addEventListener("yee-keyboard", event => {
    const ratio = Number((event as CustomEvent).detail);
    nativeRatio = Number.isFinite(ratio) && ratio > 0 ? ratio : 0;
    reconcile();
  });
  window.addEventListener("pagehide", () => { nativeRatio = 0; });
  vv.addEventListener("resize", reconcile);
  vv.addEventListener("scroll", schedule);
  for (const name of ["resize", "pageshow", "orientationchange"]) window.addEventListener(name, reconcile);
  document.addEventListener("focusin", reconcile);
  document.addEventListener("focusout", reconcile);
  schedule();
}

// Use the same guarded back stack as the existing mobile back action. Edge
// gestures have priority over tab swipes only when there is a layer to leave.
function installEdgeBack() {
  type Start = { id: number; x: number; y: number; sign: number; time: number; layer: Element };
  let start: Start | null = null;
  let lastBack = -Infinity;
  const layer = () => document.querySelector(".wx-mobile .inline-modal") ??
    document.querySelector(".wx-mobile #mobile-group-back-btn");
  const blocked = () => document.hidden || !!window.getSelection()?.toString() ||
    (window.visualViewport?.scale ?? 1) > 1.01 || !!document.querySelector("dialog[open]");
  let motion: Animation | undefined;
  let distance = 0;
  const surface = (el: Element) => el.id === "mobile-group-back-btn" ? el.closest(".group-chat-stage, .wx-stage, .group-chat") : el;
  const canSlide = () => (window as Window & { yeeCanSlideBack?: () => boolean }).yeeCanSlideBack?.() ?? true;
  const reduced = () => !canSlide() || document.documentElement?.dataset.reduceMotion === "true" ||
    window.matchMedia?.("(prefers-reduced-motion: reduce)").matches;
  const clearMotion = () => {
    const old = motion;
    motion = undefined;
    if (old) {
      old.onfinish = null;
      old.cancel();
    }
  };
  const abort = () => {
    start = null;
    distance = 0;
    clearMotion();
  };
  const settle = (el: Element, to: number, duration: number, onDone?: () => void) => {
    const from = distance;
    abort();
    const slide = reduced() ? undefined : surface(el)?.animate?.(
      [{translate: from + "px"}, {translate: to + "px"}],
      {duration, fill: "both", easing: "ease-out"}
    );
    if (!slide) { onDone?.(); return; }
    motion = slide;
    slide.onfinish = () => {
      if (motion !== slide) return;
      // A close may synchronously render a different list. Release the
      // composited page *before* invoking the shared back handler.
      clearMotion();
      if (layer() === el && !blocked()) onDone?.();
    };
  };
  const reset = () => {
    if (start && distance && layer() === start.layer && !document.hidden) settle(start.layer, 0, 150);
    else abort();
  };
  document.addEventListener("touchstart", event => {
    if (!start && motion && performance.now() - lastBack < 400 && event.touches.length === 1) return;
    abort();
    if (event.touches.length !== 1 || !(event.target instanceof Element)) return;
    const point = event.touches[0];
    const width = window.innerWidth;
    const edge = Math.min(28, width * 0.075);
    const sign = point.clientX <= edge ? 1 : point.clientX >= width - edge ? -1 : 0;
    if (!sign || blocked() || performance.now() - lastBack < 400) return;
    const top = layer();
    if (!top || event.target.closest("input,textarea,select,button,a,video,audio,canvas,[contenteditable=true],[role=slider],.mob-drag-handle,.group-composer,.media-preview")) return;
    for (let el: Element | null = event.target; el && el !== document.body; el = el.parentElement) {
      if (el.scrollWidth > el.clientWidth + 4 && /auto|scroll/.test(getComputedStyle(el).overflowX)) return;
    }
    start = { id: point.identifier, x: point.clientX, y: point.clientY, sign, time: performance.now(), layer: top };
  }, { capture: true, passive: true });
  document.addEventListener("touchmove", event => {
    if (!start) return;
    const p = event.touches[0];
    if (event.touches.length !== 1 || p.identifier !== start.id) return reset();
    const dx = (p.clientX - start.x) * start.sign;
    const dy = Math.abs(p.clientY - start.y);
    if (dx < -5 || (dy > 10 && dy > dx * 0.7)) return reset();
    if (dx > 12 && dx > dy * 1.7) {
      if (event.cancelable) event.preventDefault();
      if (!document.querySelector(".yee-chat-menu[open]") && layer() === start.layer) {
        distance = start.sign * Math.min(dx * 0.65, window.innerWidth * 0.65);
        if (!reduced()) {
          // Scrub a single animation instead of stacking zero-time fills
          // in the WebKit compositor for every touchmove.
          if (!motion) {
            motion = surface(start.layer)?.animate?.(
              [{translate: "0px"}, {translate: start.sign * window.innerWidth + "px"}],
              {duration: 1000, fill: "both", easing: "linear"}
            );
            motion?.pause();
          }
          if (motion) motion.currentTime = Math.abs(distance) / window.innerWidth * 1000;
        }
      }
    }
  }, { capture: true, passive: false });
  document.addEventListener("touchend", event => {
    const s = start;
    const p = event.changedTouches[0];
    if (!s) return;
    if (!p || event.touches.length || p.identifier !== s.id || blocked() ||
        layer() !== s.layer || performance.now() - s.time > 900) return reset();
    const dx = (p.clientX - s.x) * s.sign;
    if (dx < Math.max(60, Math.min(100, window.innerWidth * 0.16)) ||
        dx < Math.abs(p.clientY - s.y) * 1.7) return reset();
    if (event.cancelable) event.preventDefault();
    event.stopPropagation();
    lastBack = performance.now();
    const menu = document.querySelector<HTMLDetailsElement>(".yee-chat-menu[open]");
    if (menu) { menu.open = false; return reset(); }
    const mobile = window as Window & { __maamHandleAndroidBack?: () => boolean };
    settle(s.layer, s.sign * window.innerWidth, 185, () => mobile.__maamHandleAndroidBack?.());
  }, { capture: true, passive: false });
  document.addEventListener("touchcancel", abort, true);
  document.addEventListener("visibilitychange", abort);
  window.addEventListener("pagehide", abort);
  window.addEventListener("orientationchange", abort);
}
