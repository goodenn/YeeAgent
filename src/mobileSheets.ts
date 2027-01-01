// Keep interaction state outside the rerendered HTML. No form values are copied.
type Sheet = {kind: string};
const edited = new WeakSet<Sheet>();
const overlay = ".wx-mobile .inline-modal:not(.direct-fullscreen-overlay)";
const ignore = "button,a,label,input,select,textarea,[role=button],[contenteditable=true]";
const dirtyButtons = [
  "[data-timezone-preset]", "[data-pool-timezone-preset]", "[data-toggle-group-member]",
  "[data-add-skill-preset]", "[data-custom-site-preset]", "[data-reply-sound-preset]",
  "[data-brain-preset-id]", "[data-ext-preset-idx]", "[data-sync-interval-preset]",
  "#pool-select-all-btn", "#pool-select-unassigned-btn", "#pool-clear-select-btn",
  "#pool-sub-select-all-btn", "#pool-sub-fetch-btn", "#note-pin-toggle-btn", "[data-muse-vid-cd-preset]", "[data-max-warm-preset]", "[data-idle-reclaim-preset]",
  "#brain-keys-select-all-btn", "#brain-keys-clear-btn"
].join(",");
let prompt: HTMLDialogElement | null = null;

export function sheetHasEdits(sheet: Sheet): boolean {
  return edited.has(sheet);
}

export function cancelDiscardPrompt() {
  if (!prompt) return false;
  prompt.close();
  return true;
}

export function allowDiscard(sheet: Sheet, english: boolean): Promise<boolean> {
  if (prompt) return Promise.resolve(false);
  if (!edited.has(sheet)) return Promise.resolve(true);
  const dialog = document.createElement("dialog");
  prompt = dialog;
  dialog.className = "yee-discard";
  dialog.setAttribute("aria-labelledby", "yee-discard-title");
  dialog.innerHTML = '<h2 id="yee-discard-title"></h2><form method="dialog"><button autofocus value="keep"></button><button value="discard"></button></form>';
  dialog.querySelector("h2")!.textContent = english ? "Discard unsaved changes?" : "放弃未保存的修改？";
  const [keep, discard] = dialog.querySelectorAll("button");
  keep.textContent = english ? "Keep editing" : "继续编辑";
  discard.textContent = english ? "Discard" : "放弃修改";
  document.body.append(dialog);
  return new Promise(resolve => {
    dialog.addEventListener("close", () => {
      prompt = null;
      dialog.remove();
      resolve(dialog.returnValue === "discard");
    }, { once: true });
    dialog.showModal();
  });
}

export function installMobileSheets(current: () => Sheet, dismiss: () => void) {
  const mark = (event: Event) => {
    const el = event.target;
    if (!(el instanceof Element) || !el.closest(overlay)) return;
    const sheet = current();
    if (["none","dashboard","command-palette","notes-mobile","note-picker","group-files","media-preview","cue-auth"].includes(sheet.kind)) return;
    if (event.type === "click") {
      if (!el.closest(dirtyButtons)) return;
    } else if (el.matches('[type=search],[id*=search],#pool-test-target-select,#modal-broadcast-prompt,#modal-broadcast-channel,#modal-language-select,[id^=appearance-]')
      || el.closest('[data-settings-tab],.appearance-seg') || el.id.startsWith("modal-ui-zoom")) return;
    edited.add(sheet);
  };
  for (const type of ["input","change","click"]) document.addEventListener(type, mark, true);

  let outside: {node:Element; sheet:Sheet; x:number; y:number; keyboard:boolean} | null = null;
  document.addEventListener("pointerdown", e => {
    const el = e.target;
    outside = e.isPrimary && e.button === 0 && el instanceof Element && el.matches(overlay)
      ? {node:el, sheet:current(), x:e.clientX, y:e.clientY, keyboard:document.documentElement.classList.contains("ios-kb-open")}
      : null;
  }, true);
  document.addEventListener("pointercancel", () => { outside = null; }, true);
  document.addEventListener("click", e => {
    const start = outside;
    outside = null;
    if (!start || e.target !== start.node || current() !== start.sheet || prompt ||
        Math.hypot(start.x-e.clientX,start.y-e.clientY)>12) return;
    e.stopPropagation();
    if (start.keyboard) (document.activeElement as HTMLElement | null)?.blur();
    else dismiss();
  }, true);

  // Only pull from the grabber or non-interactive title at the top of the sheet.
  let drag: {card:HTMLElement; sheet:Sheet; x:number; y:number; dy:number; id:number} | null = null;
  function reset() {
    if (drag) {
      drag.card.style.removeProperty("translate");
      drag.card.removeEventListener("touchmove", move);
    }
    drag = null;
  }
  document.addEventListener("touchstart", e => {
    reset();
    const el = e.target;
    if (!(el instanceof Element) || e.touches.length !== 1 || prompt || el.closest(ignore)) return;
    const card = el.closest<HTMLElement>(overlay+" .modal-card");
    const t = e.touches[0];
    if (!card || card.scrollTop > 0 || t.clientY-card.getBoundingClientRect().top > 60 ||
        (el !== card && !el.closest(".modal-title,.settings-mobile-head,.dash-head-row"))) return;
    card.addEventListener("touchmove",move,{passive:false});
    drag = {card,sheet:current(),x:t.clientX,y:t.clientY,dy:0,id:t.identifier};
  }, {capture:true,passive:true});
  function move(e: TouchEvent) {
    if (!drag) return;
    const t=e.touches[0];
    if (e.touches.length!==1 || t.identifier!==drag.id || !drag.card.isConnected || current()!==drag.sheet) return reset();
    const dy=t.clientY-drag.y;
    if (!drag.dy && (dy < -6 || Math.abs(t.clientX-drag.x)>Math.max(10,dy))) return reset();
    if (dy<6 && !drag.dy) return;
    if (!e.cancelable) return reset();
    e.preventDefault();
    drag.dy=Math.max(0,dy);
    if (!matchMedia("(prefers-reduced-motion: reduce)").matches) drag.card.style.translate="0 "+Math.min(drag.dy,160)+"px";
  }
  document.addEventListener("touchcancel",reset,true);
  document.addEventListener("touchend", e => {
    const d=drag;
    reset();
    if (!d || !d.card.isConnected || d.sheet!==current() || e.changedTouches[0]?.identifier!==d.id || d.dy<64) return;
    if (e.cancelable) e.preventDefault();
    if (document.documentElement.classList.contains("ios-kb-open")) (document.activeElement as HTMLElement | null)?.blur();
    else dismiss();
  }, {capture:true,passive:false});
}
