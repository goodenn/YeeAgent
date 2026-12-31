// Run with Node >=22.13: node scripts/test-ios-direct.mjs
// Exercise the production handlers with a suspended web view and deferred IPC.
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { stripTypeScriptTypes } from "node:module";
import vm from "node:vm";

const source = readFileSync(new URL("../src/main.ts", import.meta.url), "utf8");
function handler(start, end, name) {
  const begin = source.indexOf(start);
  const finish = source.indexOf(end, begin);
  assert.ok(begin >= 0 && finish > begin, name);
  return stripTypeScriptTypes(source.slice(begin, finish), { mode: "transform" }) + "\n" + name;
}
const submit = handler("const submitCueDirect = ", "\n    autoResizeComposerTextarea(cueDirectInput);", "submitCueDirect");
const resume = handler("const reconcileVisibleChat = ", 'document.addEventListener("visibilitychange", reconcileVisibleChat)', "reconcileVisibleChat");

for (const pid of ["muse", "dot"]) {
  for (const mode of ["double", "change", "nav", "edit", "fail", "uploadFail", "newDraft"]) {
    const key = pid + ":one";
    const ctx = {
      state: { platform: "ios" }, snapshot: { accounts: [], cueDirectChats: [] },
      activeDirectPid: pid, activeCueUuid: "one", activeDraftKey: key,
      modal: { kind: "cue-auth", providerId: pid, uuid: "one" },
      museHistoryEpoch: 0, pendingDirectSubmissions: new Set(), navSwitchGen: 0, cueDirectSending: false,
      cueDirectInput: null, cueDirectDrafts: { [key]: "你好" }, directAttachedFiles: {},
      document: { querySelector: () => null }, t: x => x, forceChatScrollBottomKeys: new Set(),
      cueStageError: "", rerenderPreservingScroll() {}, acceptSnapshot() {}, calls: [],
      async buildUploadAttachmentsWithPdfText() {
        if (mode === "uploadFail") throw Error("upload");
        return [];
      },
      async invoke(command, args) {
        ctx.calls.push([command, args.providerId, args.uuid]);
        if (mode === "newDraft") ctx.cueDirectDrafts[key] = "next";
        if (mode === "fail" || mode === "newDraft") throw Error("send");
      }
    };
    const go = vm.runInNewContext(submit, ctx);
    const first = go();
    if (mode === "change") ctx.modal.uuid = "two";
    if (mode === "nav") ctx.navSwitchGen++;
    if (mode === "edit") ctx.cueDirectDrafts[key] = "next";
    if (mode === "double") await go();
    await first;
    const sent = ["double", "fail", "newDraft"].includes(mode);
    assert.deepEqual(ctx.calls, sent ? [["send_direct_message", pid, "one"]] : [], mode);
    assert.equal(ctx.pendingDirectSubmissions.size, 0);
    const expected = mode === "double" ? "" : ["edit", "newDraft"].includes(mode) ? "next" : "你好";
    assert.equal(ctx.cueDirectDrafts[key], expected);
  }
}

for (const mode of ["stale", "change", "hidden", "ime", "valid", "unchanged", "busy"]) {
  const ctx = {
    resumeTimer: 0, resumeGeneration: 0, window: { clearTimeout() {}, setTimeout(fn) { ctx.cb = fn; } },
    snapshot: { platform: "ios", cueDirectChats: [{ providerId: "muse", accountUuid: "a", messages: [] }] },
    modal: { providerId: "muse", kind: "cue-auth", uuid: "a" }, document: { hidden: mode === "hidden" },
    navSwitchGen: 1, snapshotEventSeq: 0, pendingDirectSubmissions: new Set(mode === "busy" ? ["muse:a"] : []),
    async invoke() {
      if (mode === "stale") ctx.snapshotEventSeq++;
      if (mode === "change") ctx.modal.uuid = "b";
      const messages = mode === "unchanged" ? [] : ["reply"];
      return { cueDirectChats: [{ providerId: "muse", accountUuid: "a", messages }] };
    },
    isSnapshotNewerOrEqual: () => true, saveScrollPosition() {}, acceptSnapshot() { ctx.accepted = true; },
    imeComposing: mode === "ime", pendingRenderAfterComposition: false,
    scheduleCoalescedSnapshotRender() { ctx.rendered = true; }
  };
  vm.runInNewContext(resume, ctx)();
  await ctx.cb?.();
  assert.equal(!!ctx.accepted, ["ime", "valid"].includes(mode));
  assert.equal(!!ctx.rendered, mode === "valid");
  assert.equal(ctx.pendingRenderAfterComposition, mode === "ime");
}
console.log("21 direct submit/resume cases passed");

const historyCode = handler("function scheduleMuseHistory(", "\n\nasync function callCommand(", "scheduleMuseHistory");
for (const mode of ["ok","account","topic","switched","hidden","busy","expired","login"]) {
  const chat = {providerId:"muse",accountUuid:"a",activeTopicId:"one",messages:[]};
  const ctx = {
    modal:{kind:"cue-auth",providerId:"muse",uuid:"a"}, museHistoryEpoch:0, museHistory:null,
    snapshot:{cueDirectChats:[chat],accounts:[{providerId:"muse",uuid:"a",lightweightChat:true,authState:"authenticated"}]},
    window:{setTimeout(fn){ctx.cb=fn;}},document:{hidden:mode==="hidden",querySelector(){return null;}},
    pendingDirectSubmissions:new Set(mode==="busy"?["muse:a"]:[]),tHtml:x=>x,
    escapeHtml:x=>x.replaceAll("<","&lt;"),calls:0,
    async invoke(command,{uuid}) {
      ctx.calls++;
      if(mode==="account")ctx.modal.uuid="b";
      if(mode==="topic")chat.activeTopicId="two";
      if(mode==="expired")ctx.museHistoryEpoch++;
      if(mode==="login")ctx.snapshot.accounts[0].authState="logged_out";
      return [["assistant","<script>hello"]];
    }
  };
  vm.runInNewContext(historyCode,ctx)("a");
  if(mode==="switched")ctx.modal.uuid="b";
  await ctx.cb();
  assert.equal(ctx.calls,["hidden","busy","switched"].includes(mode)?0:1,mode);
  assert.equal(!!ctx.museHistory,mode==="ok",mode);
  if(ctx.museHistory)assert.ok(ctx.museHistory.html.includes("&lt;script>"));
}
console.log("8 Muse history isolation cases passed");

const viewport = readFileSync(new URL("../src/iosViewport.ts", import.meta.url), "utf8");
const edgeCode = stripTypeScriptTypes(viewport.slice(viewport.indexOf("function installEdgeBack()")), {mode:"transform"});
for (const mode of ["left","right","short","vertical","center","input","scroll","zoom","select","cancel","multi","other","menu","root"]) {
  const events = {};
  const layer = {};
  const menu = {open:true};
  class Element {
    clientWidth = 400;
    scrollWidth = mode==="scroll" ? 800 : 400;
    closest() { return mode==="input" ? this : null; }
  }
  let backs=0, changed=false;
  const ctx = { Element, performance:{now:()=>100}, getComputedStyle:()=>({overflowX:"auto"}),
    window:{innerWidth:430, addEventListener(){}, getSelection:()=>mode==="select"?"text":"",
      visualViewport:{scale:mode==="zoom"?2:1}, __maamHandleAndroidBack(){backs++;}},
    document:{addEventListener(key,fn){events[key]=fn;}, querySelector(selector){
      if (selector==="dialog[open]") return null;
      if (selector.includes("yee-chat-menu")) return mode==="menu"?menu:null;
      return mode==="root"?null:changed?{}:layer;
    }}
  };
  vm.runInNewContext(edgeCode+"\ninstallEdgeBack()",ctx);
  const point=(x,y)=>({identifier:1,clientX:x,clientY:y});
  const start=point(mode==="right"?425:mode==="center"?140:5,200);
  const end=point(mode==="right"?320:mode==="short"?35:250,mode==="vertical"?420:205);
  events.touchstart({target:new Element(), touches:[start]});
  events.touchmove({touches:mode==="multi"?[start,end]:[end]});
  if(mode==="cancel")events.touchcancel();
  if(mode==="other")changed=true;
  events.touchend({changedTouches:[end], touches:[], stopPropagation(){}});
  assert.equal(backs,["left","right"].includes(mode)?1:0,mode);
  assert.equal(menu.open,mode!=="menu");
}
console.log("14 iOS edge navigation cases passed");
