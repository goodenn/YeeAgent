// The iOS keyboard shrinks the visual viewport, while fixed sheets are laid out
// against the layout viewport. Resize the sheet and its backdrop together.
export function installIosViewport(alignComposer: () => void) {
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
      return;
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
