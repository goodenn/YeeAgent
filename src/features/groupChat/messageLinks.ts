// Tokenize outside code spans. Keep the original URL encoding, including
// parentheses in article titles and query strings. Never return raw HTML.
type Link = { label: string; href: string };

export function messageLinks(text: string): Array<string | Link> {
  const parts: Array<string | Link> = [];
  const start = /\[([^\]\n]+)\]\((https?:\/\/)/gi;
  let cursor = 0;
  for (let match; (match = start.exec(text));) {
    const from = start.lastIndex - match[2].length;
    let depth = 0, end = start.lastIndex;
    for (; end < text.length; end++) {
      const ch = text[end];
      if (/\s/.test(ch)) break;
      if (ch === "\\" && /[()\\]/.test(text[end + 1] ?? "")) { end++; continue; }
      if (ch === "(") depth++;
      if (ch === ")") {
        if (depth === 0) break;
        depth--;
      }
    }
    if (text[end] !== ")" || end === start.lastIndex) continue;
    if (match.index > cursor) parts.push(text.slice(cursor, match.index));
    parts.push({ label: match[1], href: text.slice(from, end).replace(/\\([()\\])/g, "$1") });
    cursor = start.lastIndex = end + 1;
  }
  if (cursor < text.length) parts.push(text.slice(cursor));
  return parts;
}
