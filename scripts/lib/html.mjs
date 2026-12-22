// html`...` escapes every value unless it is already html. Arrays are joined, and null or false is nothing.
import { esc } from "../../site/assets/md.js";
class Html { constructor(s) { this.s = s; } toString() { return this.s; } }
export const raw = (s) => new Html(String(s));
const show = (v) => v instanceof Html ? v.s : Array.isArray(v) ? v.map(show).join("") : v == null || v === false ? "" : esc(v);
export const html = (strings, ...values) => new Html(strings.reduce((out, s, i) => out + s + (i < values.length ? show(values[i]) : ""), ""));
