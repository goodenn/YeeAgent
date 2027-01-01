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
