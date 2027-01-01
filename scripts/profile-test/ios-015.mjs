import assert from "node:assert/strict";
import fs from "node:fs";
import vm from "node:vm";
import { stripTypeScriptTypes as strip } from "node:module";

const source = fs.readFileSync("src/main.ts", "utf8");
const parser = fs.readFileSync("src/features/groupChat/messageLinks.ts", "utf8").replace("export function", "function");
const render = vm.runInNewContext(strip(parser + "\n" + source.slice(
  source.indexOf("function renderPlainTextWithMentions("), source.indexOf("function renderMarkdownBlocks(")) + "\nrenderInlineMarkdown"), {
  scanTextMentions: () => [], escapeHtml: s => s.replaceAll("&", "&amp;").replaceAll('"', "&quot;").replaceAll("<", "&lt;")
});
const links = raw => [...render(raw, []).matchAll(/href="([^"]+)"/g)].map(m => m[1]);
const url = "https://example.org/a_(b(c))?v=2&lang=zh";
const escaped = url.replace("&", "&amp;");
assert.deepEqual(links("[文章](" + url + ")"), [escaped]);
assert.deepEqual(links(url + "。"), [escaped]);
assert.deepEqual(links("[a](https://example.org/a\\(b\\)) [b](https://example.org/c)"), ["https://example.org/a(b)", "https://example.org/c"]);
assert.deepEqual(links("[x](javascript:alert(1))"), []);
assert.deepEqual(links("`[code](https://example.org/)`"), []);
assert.ok(!render('[<link>](https://example.org/)', []).includes('<link>'));
console.log("PASS inline message links: balanced, escaped, multiple, punctuation and code");

const i18n = fs.readFileSync("src/i18n.ts", "utf8");
const quotaUi = strip(i18n.slice(i18n.indexOf("const CJK_RE"), i18n.indexOf("export function tError("))
  .replace("export function tBackend", "function tBackend") + "\n" +
  source.slice(source.indexOf("function museQuotaHint("), source.indexOf("function renderAccountRowHtml(")) +
  "\n({ tBackend, museQuotaHint })");
for (const language of ["zh-CN", "en"]) {
  const { tBackend, museQuotaHint } = vm.runInNewContext(quotaUi, { language, translations: {}, escapeHtml: s => s });
  const hint = "额度刷新触发限流（429），显示上次记录（最近成功：1800000001000）";
  const state = { museQuotaHints: { a: hint } };
  const row = museQuotaHint(state, { providerId: "muse", uuid: "a" });
  assert.ok(row.includes("429") && !row.includes("1800000001000"));
  assert.ok(row.includes(new Date(1800000001000).toLocaleString(language === "en" ? "en-US" : "zh-CN")));
  assert.equal(museQuotaHint(state, { providerId: "dot", uuid: "a" }), "");
  assert.equal(museQuotaHint(state, { providerId: "muse", uuid: "b" }), "");
  const unknown = tBackend("Muse 状态已同步，额度刷新超时，额度未知");
  assert.match(unknown, language === "en" ? /timed out.*Quota unknown/ : /超时，额度未知/);
  assert.match(tBackend("暂无额度记录"), language === "en" ? /No quota record/ : /暂无额度记录/);
}
console.log("PASS Muse quota hints: scoped, timestamp localized, unknown and empty distinct");

// A second tap must not race the first asynchronous manager navigation.
const queue = source.slice(source.indexOf("  let notificationNavigation ="),
  source.indexOf("  await Promise.allSettled([", source.indexOf("  let notificationNavigation =")));
let tap;
const steps = [];
const drained = vm.runInNewContext(strip(queue + "\n() => notificationNavigation"), {
  listen: async (name, callback) => { assert.equal(name, "notification-open-target"); tap = callback; },
  navigateNotificationTarget: async target => {
    steps.push("start:" + target);
    await Promise.resolve();
    steps.push("finish:" + target);
  },
});
tap({ payload: "direct" });
tap({ payload: "group" });
await drained();
assert.deepEqual(steps, ["start:direct", "finish:direct", "start:group", "finish:group"]);
console.log("PASS ordered manager notification navigation");
