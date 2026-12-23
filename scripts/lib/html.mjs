// html`...` escapes every value unless it is already html. Arrays are joined, and null or false is nothing.
import { esc } from "../../site/assets/md.js";
class Html { constructor(s) { this.s = s; } toString() { return this.s; } }
export const raw = (s) => new Html(String(s));
const show = (v) => v instanceof Html ? v.s : Array.isArray(v) ? v.map(show).join("") : v == null || v === false ? "" : esc(v);
/** One element, with its attributes and children escaped. For code the build shares with the Portal's h(). */
export const el = (tag, attrs, ...kids) => raw(`<${tag}${Object.entries(attrs ?? {}).map(([k, v]) => ` ${k}="${esc(v)}"`).join("")}>${show(kids)}${tag === "img" ? "" : `</${tag}>`}`);
export const html = (strings, ...values) => new Html(strings.reduce((out, s, i) => out + s + (i < values.length ? show(values[i]) : ""), ""));
