// Small, safe Markdown: headings, lists, bold, italic, code, https links. Raw HTML is shown as text.
// Used by the site build (Node) and by the Portal previews (browser).
export const esc = (s) => String(s ?? "").replace(/[&<>"']/g, (c) => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" })[c]);

function inline(s) {
  const kept = [];
  const keep = (html) => `\u0000${kept.push(html) - 1}\u0000`;
  return esc(String(s).replace(/\u0000/g, ""))
    .replace(/`([^`]+)`/g, (_, c) => keep(`<code>${c}</code>`))
    .replace(/\[([^\]]+)\]\((https:\/\/[^\s)]+|mailto:[^\s)]+|\/[^\s)/][^\s)]*)\)/g, (_, t, u) => keep(`<a href="${u}">${t}</a>`))
    .replace(/\*\*([^*]+)\*\*/g, "<strong>$1</strong>")
    .replace(/\*([^*]+)\*/g, "<em>$1</em>")
    .replace(/\u0000(\d+)\u0000/g, (_, i) => kept[i]);
}

export function md(src, top = 2) {
  const out = []; let list = null, para = [];
  const endPara = () => { if (para.length) out.push(`<p>${inline(para.join(" "))}</p>`); para = []; };
  const endList = () => { if (list) out.push(`</${list}>`); list = null; };
  for (const line of String(src ?? "").replace(/\r/g, "").split("\n")) {
    let m;
    if (!line.trim()) { endPara(); endList(); }
    else if ((m = line.match(/^(#{1,4})\s+(.+)/))) { endPara(); endList(); const h = Math.min(6, m[1].length + top - 1); out.push(`<h${h}>${inline(m[2])}</h${h}>`); }
    else if ((m = line.match(/^\s*(?:([-*])|\d+\.)\s+(.+)/))) {
      endPara(); const want = m[1] ? "ul" : "ol";
      if (list !== want) { endList(); out.push(`<${want}>`); list = want; }
      out.push(`<li>${inline(m[2])}</li>`);
    } else { endList(); para.push(line.trim()); }
  }
  endPara(); endList();
  return out.join("\n");
}
