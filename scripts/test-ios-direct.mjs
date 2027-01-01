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
const gate = handler("function beginDirectSubmission(", "let dotCallbackDraft", "beginDirectSubmission");
const submit = gate + ";\n" + handler("const submitCueDirect = ", "\n    autoResizeComposerTextarea(cueDirectInput);", "submitCueDirect");
const resume = handler("const reconcileVisibleChat = ", 'document.addEventListener("visibilitychange", reconcileVisibleChat)', "reconcileVisibleChat");

for (const pid of ["muse", "dot"]) {
  for (const mode of ["double", "change", "nav", "edit", "fail", "uploadFail", "newDraft"]) {
    const key = pid + ":one";
    const ctx = {
      state: { platform: "ios" }, snapshot: { accounts: [], cueDirectChats: [] },
      activeDirectPid: pid, activeCueUuid: "one", activeDraftKey: key,
      modal: { kind: "cue-auth", providerId: pid, uuid: "one" },
      museHistoryEpoch: 0, pendingDirectSubmissions: new Set(), navSwitchGen: 0,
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
    if (mode === "double") {
      const second = go();
      const acquire = ctx.beginDirectSubmission;
      assert.equal(acquire(pid, "one"), null);
      acquire(pid, "two")();
      acquire(pid === "dot" ? "muse" : "dot", "one")();
      const clicks = {};
      ctx.document.querySelectorAll = selector => [{
        dataset: { resendDirectMsgId: "m", directRetryMsgId: "m" },
        addEventListener: (_, fn) => { clicks[selector] = fn; }
      }];
      ctx.state.cueDirectChats = [{ providerId: pid, accountUuid: "one", messages: [{ id: "m", content: "old" }] }];
      for (const [start, end] of [
        ['document.querySelectorAll<HTMLButtonElement>("[data-resend-direct-msg-id]")', 'document.querySelector("#ext-direct-edit-btn")'],
        ['document.querySelectorAll<HTMLButtonElement>("[data-direct-retry-msg-id]")', 'document.querySelectorAll<HTMLButtonElement>("[data-approve-msg-id]")']
      ]) vm.runInNewContext(handler(start, end, "undefined"), ctx);
      await Promise.all([second, ...Object.values(clicks).map(click => click())]);
    }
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

for (const mode of ["recent","ambiguous","fail"]) {
  const modal={kind:"cue-auth",providerId:"muse",uuid:"a"};
  const messages=[{role:"assistant",content:"已读",id:"1"}];
  const ctx={modal, museHistoryEpoch:0,museHistory:null,document:{hidden:false,querySelector:()=>null},
    window:{setTimeout(fn){ctx.cb=fn;}},pendingDirectSubmissions:new Set(),tHtml:x=>x,escapeHtml:x=>x,
    snapshot:{accounts:[{...modal,lightweightChat:true,authState:"authenticated"}],
      cueDirectChats:[{providerId:"muse",accountUuid:"a",messages}]},
    async invoke(){if(mode==="fail")throw Error("offline");
      return [["assistant","已读"],["user","网页问题"],["assistant",mode==="ambiguous"?"已读":"网页回复"]];}};
  vm.runInNewContext(historyCode,ctx)("a");
  await ctx.cb();
  assert.equal(ctx.museHistory.after,"1");
  assert.match(ctx.museHistory.html,mode==="fail"?/同步失败/:mode==="ambiguous"?/独立显示/:/网页回复/);
  if(mode==="recent")assert.doesNotMatch(ctx.museHistory.html.split("</details>").pop(),/已读/);
  assert.equal(messages.length,1);
}

const settings = {
  "auto-approve":"autoApprove","shared-ip-warning":"sharedIpWarningEnabled",
  "protocol-transport":"enableProtocolTransport","muse-direct-include-history":"museDirectIncludeHistory",
  "reply-notification":"replyNotificationEnabled","reply-sound":"replySoundEnabled",
  "notify-background-only":"notifyOnlyWhenBackground"
};
const rust = readFileSync("src-tauri/src/lib.rs","utf8");
function control(id,ctx) {
  const selector = 'document.querySelector<HTMLInputElement>("#modal-'+id+'")?.addEventListener(';
  const start=source.indexOf(selector);
  assert.ok(start>=0,id);
  const end=source.indexOf("\n  });",start);
  vm.runInNewContext(stripTypeScriptTypes(source.slice(start,end+6)),ctx);
}
const ctx={modal:{kind:"settings"},ensureNotifyAudioContext(){},
  document:{querySelector:()=>({addEventListener(_,fn){ctx.fire=fn;}})}};
for (const [id,key] of Object.entries(settings)) {
  control(id+"-checkbox",ctx);
  for(const checked of [true,false]) {
    ctx.fire({currentTarget:{checked}});
    assert.equal(ctx.modal[key],checked,key);
  }
  assert.ok(source.includes(key+": currentModal."+key),key);
  assert.ok(rust.includes(key.replace(/[A-Z]/g,m=>"_"+m.toLowerCase())+": Option<bool>"),key);
}
control("reply-sound-volume",ctx);
const audioCode=handler("function playReplyNotificationSound(", "type DesktopSidebarLayout", "playReplyNotificationSound");
const gains=[],played=[];
const audioCtx={state:"running",destination:{},decodeAudioData:async()=>({duration:8}),
  createBufferSource:()=>({connect(){},start(...args){played.push(args)},stop(){}}),
  createGain(){const node={gain:{value:1},connect(){}};gains.push(node);return node;}};
const env={snapshot:{platform:"ios",settings:{}},notifyGeneration:0,notifySource:null,
 sharedNotifyAudioStopTimer:null,sharedNotifyAudioEl:null,lastReplySoundAt:0,
 resolveReplySoundPreset:()=>({src:"preset"}),ensureNotifyAudioContext:()=>audioCtx,
 fetch:async()=>({arrayBuffer:async()=>new ArrayBuffer(1)}),playBuiltInChime(){throw Error("unexpected fallback")}};
const play=vm.runInNewContext(audioCode,env);
for(const value of [10,50,100]) {
  ctx.fire({currentTarget:{value:String(value)}});
  assert.equal(ctx.modal.replySoundVolume,value);
  env.snapshot.settings.replySoundVolume=value;
  env.lastReplySoundAt=0;
  play(false);
  await new Promise(setImmediate);
  assert.equal(gains.at(-1).gain.value,value/100);
  assert.equal(played.at(-1)[2],4);
}
play(true,{volume:10});
play(true,{volume:75,customDataUrl:"data:audio/wav;base64,AA=="});
await new Promise(setImmediate);
assert.equal(played.length,4);
assert.equal(gains.at(-1).gain.value,0.75);
console.log("PASS Muse boundary, settings on/off, 10/50/100% audio gain, stale preview cancellation");

const appearanceCode = handler("const APPEARANCE_STORAGE_KEY =", "\napplyAppearance();", "updateAppearanceConfig");
const css = {}, dataset = {}, storage = new Map();
const appearanceEnv = {window:{},snapshot:null,document:{documentElement:{dataset,style:{setProperty(k,v){css[k]=v;}}}},
  localStorage:{getItem:k=>storage.get(k),setItem:(k,v)=>storage.set(k,v)}};
for (const [accent,density,glassBlurPx,reduceMotion,performanceMode,fg] of [
  ["#196858","compact",8,true,true,"#fff"],["#ffffff","comfortable",32,false,false,"#000"]]) {
  const update=vm.runInNewContext(appearanceCode,{...appearanceEnv});
  update({accent,density,glassBlurPx,reduceMotion,performanceMode});
  const reload=vm.runInNewContext(appearanceCode,{...appearanceEnv});
  reload({});
  assert.equal(css["--ios-action"],accent);
  assert.equal(css["--ios-on-action"],fg);
  assert.equal(css["--glass-blur"],glassBlurPx+"px");
  assert.equal(dataset.density,density);
  assert.equal(dataset.reduceMotion,String(reduceMotion));
  assert.equal(dataset.perfMode,String(performanceMode));
}
console.log("PASS appearance save, reload, contrast, density, motion, performance and blur");
