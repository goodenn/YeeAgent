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
      pendingDirectSubmissions: new Set(), navSwitchGen: 0, cueDirectSending: false,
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
