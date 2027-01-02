// Building blocks for every Portal screen. Text always goes in as text, never as HTML.
import { md } from "../assets/md.js";
import { report } from "../assets/report.js";
import { CLASS_HUES, classIcon } from "../assets/theme.js";
import { forBadge, forButton, forField, forTitle } from "./icons.js";
const { createClient } = window.supabase;
const cfg = window.RYA ?? {};
export const db = cfg.url && createClient(cfg.url, cfg.key, { auth: { flowType: "pkce", detectSessionInUrl: true } });
export const base = cfg.base ?? "";
export const apiUrl = cfg.url;

/** Everything the screens share: the signed-in user, their roles, and the lookups. */
export const state = { user: null, aal: null, roles: [], orgs: [], classes: [], national: null, membersOpen: false, approves: new Set(), modules: new Set() };
/** Whether a club has a part of the Portal switched on. A new club has registers and email only. Mirrors org_modules, which the State's admin sets. */
export const showing = (o, module) => o.type !== "club" || state.modules.has(`${o.id}:${module}`);

export function h(tag, props, ...kids) {
  const el = document.createElement(tag);
  for (const [k, v] of Object.entries(props ?? {})) {
    if (v == null || v === false) continue;
    if (k.startsWith("on")) el.addEventListener(k.slice(2), v);
    else if (k in el && !["list", "form", "type", "colSpan"].includes(k) && typeof v !== "string") el[k] = v;
    else el.setAttribute(k, v === true ? "" : v);
  }
  el.append(...kids.flat(9).filter((c) => c != null && c !== false));
  // The gap before a small note is a real space, so it is heard and copied as two words.
  if (props?.class === "aft") el.prepend(" ");
  // A button gets the icon for its first word, so the same word looks the same on every screen.
  if (/\bbtn\b/.test(props?.class) && el.firstChild?.nodeType === 3) { const i = forButton(el.firstChild.data); if (i) { el.prepend(icon(i)); el.classList.add("ic"); } }
  else if (/^notice\b/.test(props?.class)) el.prepend(icon(/\berror\b/.test(props.class) ? "triangle-alert" : "info"));
  // Two buttons side by side with the same icon keep their words, or nobody could tell them apart.
  const pics = [...el.children].filter((b) => b.classList.contains("ic")).map((b) => [b, b.querySelector("use").getAttribute("href")]);
  for (const [b, pic] of pics) if (pics.some(([x, y]) => x !== b && y === pic)) b.classList.add("words");
  return el;
}
const SVG = "http://www.w3.org/2000/svg", SPRITE = new URL("icons.svg", import.meta.url).href, CLASSES = new URL("../assets/classes.svg", import.meta.url).href;
function drawing(cls, view, part, attrs, label) {
  const svg = document.createElementNS(SVG, "svg"), inner = document.createElementNS(SVG, part);
  for (const [k, v] of Object.entries({ class: cls, viewBox: view, ...(label ? { role: "img", "aria-label": label } : { "aria-hidden": "true" }) })) svg.setAttribute(k, v);
  for (const [k, v] of Object.entries(attrs)) inner.setAttribute(k, v);
  if (label) { const t = document.createElementNS(SVG, "title"); t.textContent = label; svg.append(t); }
  svg.append(inner); return svg;
}
/** An icon from icons.svg. Give it a label only when no word stands beside it. */
export const icon = (name, label) => drawing("i", "0 0 24 24", "use", { href: `${SPRITE}#${name}` }, label);
/** The icon of a class, the same as on the public site: its emblem, or a boat. A plain sail stands for no class. */
export const sail = (code, label) => (classIcon(code) ? drawing("emblem", "0 0 50 30", "use", { href: `${CLASSES}#${classIcon(code)}` }, label) : drawing("sail", "0 0 24 36", "path", { d: "M4 34V2c9 8 15 19 16 32z" }, label));
/** A value the Portal works out or records, in typewriter lettering. Never for a label, or for anything a person can type. */
export const sys = (value, why) => (value == null || value === "" ? "" : h("span", { class: "sys", title: why }, String(value)));
export const richText = (src) => { const d = h("div", { class: "prose" }); d.innerHTML = md(src ?? "", 3); return d; };  // md() escapes everything it is given

// ------------------------------------------------------------ data
export class AppError extends Error {}
function explain(e) {
  if (e.code === "23505") return "That already exists. Use a different name or code.";
  if (e.code === "23514") return "One of the values is not allowed. Check that dates and times are in order and that web addresses start with https://.";
  if (e.code === "23502") return "Fill in the required fields.";
  if (e.code === "23503") return "Something else still uses this, so it cannot be removed.";
  if (e.code === "42501" && /row-level security|permission denied/.test(e.message)) return "Your access does not allow that here.";
  if (e.message === "Failed to fetch" || e.name === "AuthRetryableFetchError") return "The Portal could not reach the database. Check your connection and try again.";
  return e.message ?? "Something went wrong.";
}
/** Runs a query and returns its rows, or throws an error a person can read. */
export async function run(query) {
  const { data, error } = await query;
  if (error) throw Object.assign(new AppError(explain(error)), { cause: error });
  return data;
}
/** A write that the access rules filter out changes no rows and raises no error, so an empty result is a refusal. */
export async function save(query, columns = "*") {
  const rows = await run(query.select(columns));
  if (!rows.length) throw new AppError("Nothing was saved. Your access does not allow that here, or the record has changed.");
  return rows[0];
}
export const rpc = (name, args) => run(db.rpc(name, args));
/** Reads every row, past the limit of 1,000 a request. */
export async function all(build) {
  const out = [];
  for (let from = 0; ; from += 1000) { const rows = await run(build().range(from, from + 999)); out.push(...rows); if (rows.length < 1000) return out; }
}

// ------------------------------------------------------------ roles
export const org = (id) => state.orgs.find((o) => o.id === id);
export const live = () => state.roles.filter((r) => r.active);
export const isSystem = () => live().some((r) => r.role === "system_admin");
export const isNational = (...roles) => isSystem() || live().some((r) => r.org_type === "national" && (!roles.length || roles.includes(r.role)));
export const has = (orgId, ...roles) => live().some((r) => r.org_id === orgId && roles.includes(r.role));
/** Mirrors app.can_edit_org in the database, which has the final say. */
export function canEdit(o) {
  if (!o) return false;
  if (isSystem()) return true;
  if (o.type === "club") return has(o.id, "club_admin") || has(o.state_id, "state_admin");
  if (o.type === "state") return has(o.id, "state_admin") || isNational("arya_admin");
  return isNational("arya_admin") || (o.type === "class" && runsClass(o));
}
/** The registrar of a class association also acts for its branches. Mirrors app.class_admin. */
export const runsClass = (o) => o.type === "class" && (has(o.id, "class_registrar") || (!!o.state_id && has(o.parent_id, "class_registrar")));
export function canCalendar(o) {
  if (!o) return false;
  if (o.type === "class") return runsClass(o) || isSystem();
  if (o.type === "club") return has(o.id, "club_admin", "race_officer") || has(o.state_id, "state_admin", "regatta_officer") || isSystem();
  if (o.type === "state") return has(o.id, "state_admin", "regatta_officer") || isSystem();
  return isNational("arya_admin", "arya_events");
}

/** Mirrors app.can_keep_members and app.member_states in the database. A system admin can look but not change. */
export const keepsMembers = (o) => (o.type === "club" ? has(o.id, "club_admin", "membership_secretary") || has(o.state_id, "state_admin", "registrar") : o.type === "state" && has(o.id, "state_admin", "registrar"));

// ------------------------------------------------------------ words
export const today = () => new Date().toLocaleDateString("sv-SE", { timeZone: "Australia/Sydney" });
const D = new Intl.DateTimeFormat("en-AU", { weekday: "short", day: "numeric", month: "short", year: "numeric", timeZone: "UTC" });
export const date = (d) => (d ? D.format(new Date(d.slice(0, 10) + "T00:00:00Z")) : "");
export const dates = (a, b) => (a === b || !b ? date(a) : `${date(a)} to ${date(b)}`);
export const when = (t) => (t ? new Date(t).toLocaleString("en-AU", { dateStyle: "medium", timeStyle: "short", timeZone: "Australia/Sydney" }) : "");
export const words = (s) => { const t = String(s ?? "").replaceAll("_", " "); return t.charAt(0).toUpperCase() + t.slice(1); };
export const STATUS = { provisional: "Provisional", sanctioned: "Confirmed", reschedule_pending: "Date under review", postponed: "Postponed", withdrawn: "Cancelled", completed: "Completed" };
export const TIER = { national: "National", state: "State", regional: "Regional", club: "Club" };
/** An event that a club or class runs for itself is kept at club level. */
export const level = (e) => (e.tier === "club" && org(e.org_id)?.type === "class" ? "Class" : TIER[e.tier]);
export const classCodes = (ids) => (ids ?? []).map((id) => state.classes.find((c) => c.id === id)?.code).filter(Boolean).join(", ");
export const badge = (text, tone = "plain") => { const [i, t] = forBadge(text, tone); return h("span", { class: `badge ${t}` }, i && icon(i), text); };
export const statusBadge = (s) => badge(STATUS[s] ?? words(s), s === "sanctioned" || s === "completed" ? "good" : `b-${s}`);
/** Classes by their sails, for a list. */
export const classSails = (ids) => h("span", { class: "iws" }, (ids ?? []).map((id) => state.classes.find((c) => c.id === id)?.code).filter(Boolean).map((c) => h("span", { class: "iw" }, sail(c), c)));
/** The top line of a screen: its name, then the choices, facts and buttons that belong to all of it. */
export const head = (title, ...kids) => { const i = forTitle(title); return h("div", { class: "pagehead" }, h("h1", null, i && icon(i), title), kids); };
/** The buttons at the right end of that line. The main one goes last. */
/** The heading of what is open beside a list. The page keeps its own above both. */
export const subhead = (title, ...kids) => { const i = forTitle(title); return h("div", { class: "pagehead" }, h("h2", null, i && icon(i), title), kids); };
export const right = (...kids) => h("div", { class: "right" }, kids);

// ------------------------------------------------------------ the name of an icon
/** An icon without its word shows the word under the mouse, and when someone gets to it with the Tab key. */
export function iconNames() {
  const tip = document.getElementById("tip"), hide = () => { tip.hidden = true; };
  const show = (e) => {
    const el = e.target.closest?.(".btn.ic, .btn.only, #usernav > *, #side a"); if (!el) return hide();
    if (e.type === "focusin" && !el.matches(":focus-visible")) return;
    const word = el.querySelector(".t"), text = (word ?? el).textContent.trim() || el.getAttribute("aria-label");
    if (!text || (word ? word.offsetWidth > 1 : getComputedStyle(el).fontSize !== "0px")) return hide();
    tip.textContent = text; tip.hidden = false;
    const at = el.getBoundingClientRect(), beside = el.closest("#side"), { offsetWidth: w, offsetHeight: t } = tip;
    const top = beside ? at.top + (at.height - t) / 2 : at.bottom + 6 + t > innerHeight ? at.top - t - 6 : at.bottom + 6;
    tip.style.left = `${Math.max(4, Math.min(innerWidth - w - 4, beside ? at.right + 4 : at.left + (at.width - w) / 2))}px`; tip.style.top = `${top}px`;
  };
  for (const on of ["pointerover", "focusin"]) document.addEventListener(on, show);
  for (const off of ["focusout", "click"]) document.addEventListener(off, hide);
  document.documentElement.addEventListener("pointerleave", hide); addEventListener("scroll", hide, true); addEventListener("hashchange", hide);
  addEventListener("keydown", (e) => { if (e.key === "Escape") hide(); });
}

// ------------------------------------------------------------ feedback
let timer;
export function toast(text) { const t = document.getElementById("toast"); t.textContent = text; t.classList.add("on"); clearTimeout(timer); timer = setTimeout(() => t.classList.remove("on"), 5000); }
export const problem = (e) => { if (!(e instanceof AppError)) { console.error(e); report(e); } return h("p", { class: "notice error", role: "alert" }, e.message || "Something went wrong."); };

/** A button that waits for its work, and shows what went wrong beside itself. */
export function action(label, work, { kind = "", confirm: ask } = {}) {
  const btn = h("button", { type: "button", class: `btn ${kind}` }, label);
  btn.addEventListener("click", async () => {
    if (ask && !(await confirmBox(ask, label))) return;
    btn.disabled = true; btn.parentElement?.querySelector(":scope > .error")?.remove();
    try { await work(btn); } catch (e) { btn.after(problem(e)); } finally { btn.disabled = false; }
  });
  return btn;
}
/** Shows a button as its icon only, for a line that is full. */
export const small = (btn) => { btn?.classList?.add("only"); return btn; };
/** A box over the page. With a place to go and a wide window, it opens there instead, beside a list that can still be used. */
export function modal(title, body, place) {
  const box = h("dialog", { "aria-label": title }, h("div", { class: "dialoghead" }, h("h2", null, title), h("button", { type: "button", class: "btn", onclick: () => box.close() }, "Close")), body);
  box.addEventListener("close", () => box.remove());
  if (place && innerWidth >= 1300) { const was = place.querySelector(":scope > dialog"); was?.close(); was?.remove(); place.append(box); box.addEventListener("keydown", (e) => { if (e.key === "Escape") box.close(); }); box.show(); }
  else { document.body.append(box); box.showModal(); }
  return box;
}
export function confirmBox(question, label) {
  return new Promise((done) => {
    let yes = false;
    const box = modal("Please confirm", h("div", null, h("p", null, question), h("p", { class: "actions" }, h("button", { type: "button", class: "btn primary", onclick: () => { yes = true; box.close(); } }, label))));
    box.addEventListener("close", () => done(yes));
  });
}

// ------------------------------------------------------------ forms
let seq = 0;
function field(f, value) {
  const id = `f${++seq}`, v = value ?? f.value ?? (f.type === "checks" ? [] : "");
  const mark = forField(f), sign = mark && icon(mark), hint = f.hint && h("small", { id: id + "h" }, f.hint), common = { id, name: f.name, required: f.required, "aria-required": f.needed && "true", disabled: f.disabled, "aria-describedby": f.hint && id + "h" };
  // The browser says "required" aloud, so the star is only for the eye. portal.css adds "* Required" at the end of the page or dialog.
  const star = (f.required || f.needed) && h("span", { class: "req", "aria-hidden": "true" }, "\u00a0*");
  if (f.type === "checkbox") return h("div", { class: "field check" }, h("label", null, h("input", { ...common, type: "checkbox", checked: !!v }), h("span", null, f.label, star)), hint);
  if (f.type === "checks") return h("fieldset", { class: "field", disabled: f.disabled }, h("legend", null, sign, f.label), h("div", { class: "checks" }, f.options.map(([val, text]) => h("label", { class: "chip" }, h("input", { type: "checkbox", name: f.name, value: String(val), checked: v.map(String).includes(String(val)) }), CLASS_HUES.includes(text) && sail(text), text))), hint);
  // One choice from a few, each with a line that explains it.
  if (f.type === "choice") return h("fieldset", { class: "field wide", disabled: f.disabled }, h("legend", null, f.label), h("div", { class: "choices" }, f.options.map(([val, text, more]) => h("label", { class: "choice" }, h("input", { type: "radio", name: f.name, value: val, checked: val === v }), h("span", null, h("strong", null, text), more && h("small", null, more))))), hint);
  let input;
  if (f.type === "select") {
    input = h("select", common, (f.blank != null || !f.required) && h("option", { value: "" }, f.blank ?? "None"), f.options.map(([val, text]) => h("option", { value: String(val) }, text)));
    input.value = String(v); if (input.selectedIndex < 0) input.selectedIndex = 0;
  } else if (f.type === "textarea") { input = h("textarea", { ...common, rows: String(f.rows ?? 4), maxlength: f.max && String(f.max) }); input.value = v; }
  else { input = h("input", { ...common, type: f.type ?? "text", maxlength: f.max && String(f.max), min: f.min, max: f.maxValue, step: f.step, autocomplete: f.autocomplete ?? "off", placeholder: f.placeholder }); input.value = f.type === "time" ? String(v).slice(0, 5) : v; }
  // Dates, times and numbers are short, so they share a line. A long hint needs more room.
  const short = ["date", "time", "number", "color"].includes(f.type) && !(f.hint?.length > 50);
  return h("div", { class: `field ${f.wide ? "wide" : short ? "short" : ""}` }, h("label", { for: id }, sign, f.label, star), input, hint);
}
/** form([{name,label,type,...}], values, { label, submit }). Empty text comes back as null.
 * A field that is needed, not required, can be empty in a draft. */
export function form(fields, values, { label = "Save", submit, change, extra, done } = {}) {
  fields = fields.flat().filter(Boolean);
  const btn = h("button", { class: "btn primary" }, label), foot = h("div", { class: "actions" }, btn, extra), err = h("div");
  const el = h("form", { class: "form", novalidate: false }, fields.map((f) => (f instanceof Node ? f : field(f, values?.[f.name]))), err, submit && foot);
  const read = () => {
    const fd = new FormData(el), out = {};
    for (const f of fields) {
      if (f instanceof Node || f.disabled) continue;
      if (f.type === "checkbox") out[f.name] = fd.has(f.name);
      else if (f.type === "checks") out[f.name] = fd.getAll(f.name).map((x) => (f.number ? Number(x) : x));
      else { const t = String(fd.get(f.name) ?? "").trim(); out[f.name] = t === "" ? null : f.type === "number" ? Number(t) : t; }
    }
    return out;
  };
  el.addEventListener("submit", async (e) => {
    e.preventDefault(); btn.disabled = true; err.replaceChildren();
    try { await submit(read(), el); if (done) toast(done); } catch (x) { err.replaceChildren(problem(x)); } finally { btn.disabled = false; }
  });
  if (change) { let t; const later = () => { clearTimeout(t); t = setTimeout(() => change(read(), el), 300); }; el.addEventListener("input", later); queueMicrotask(() => change(read(), el)); }
  return Object.assign(el, { read });
}
/** A box with its name on top. The name can come with things to show at the right: panel(["Results", badge], ...). */
export const panel = (title, ...kids) => { const [name, ...more] = [title].flat(), i = forTitle(name); return h("section", { class: "panel" }, name && h("header", null, i && icon(i), h("h2", null, name), more), kids); };
export const none = (text) => h("p", { class: "empty" }, text);
/** A list with one line for each record, and a few short lines on a phone. cols: [["Heading", row => cell, "opt"], ...]. A column marked opt hides where there is no room. */
export function table(cols, rows, blank = "Nothing here yet.") {
  if (!rows.length) return none(blank);
  // A short value stays on one line, and a list with few columns shares the width with the box beside it.
  const cell = ([t, f, opt], r) => { const td = h("td", { "data-label": t || null, class: opt }, f(r)); if (td.textContent.length <= 24) td.classList.add("nb"); return td; };
  return h("table", { class: cols.length <= 4 ? "data few" : "data" }, h("thead", null, h("tr", null, cols.map(([t, , opt]) => h("th", { scope: "col", class: opt }, t || h("span", { class: "sr" }, "Actions"))))),
    h("tbody", null, rows.map((r) => h("tr", null, cols.map((c) => cell(c, r))))));
}
/** A list whose lines open something: a click anywhere on a line follows its first link, and the line that is open is marked. */
export function openable(list) {
  for (const tr of list.querySelectorAll("tbody tr")) {
    const a = tr.querySelector("a"); if (!a) continue;
    if (a.hash === location.hash.split("?")[0]) { tr.classList.add("on"); a.setAttribute("aria-current", "true"); }
    tr.addEventListener("click", (e) => { if (!e.target.closest("a, button") && !String(getSelection())) a.click(); });
  }
  list.classList.add("openable"); return list;
}
export const go = (path) => { if (location.hash === "#" + path) dispatchEvent(new Event("hashchange")); else location.hash = path; };
/** Buttons that narrow a list, each with how many it leaves: [[key, name, count, picture], ...]. */
export function chips(name, list, change) {
  const box = h("div", { class: "chips slide", role: "group", "aria-label": name });
  box.append(...list.map(([key, text, n, mark], i) => h("button", { type: "button", class: "chip", "aria-pressed": String(i === 0), onclick: (e) => { for (const b of box.children) b.setAttribute("aria-pressed", String(b === e.currentTarget)); change(key); } }, mark, text, " ", sys(n))));
  return box;
}
export const refresh = () => dispatchEvent(new Event("hashchange"));
export const classOptions = () => state.classes.filter((c) => c.active).map((c) => [c.id, c.code]);
/** Shows a secret once, with a copy button. */
export function showOnce(title, secret, note) {
  const input = h("input", { readonly: true, "aria-label": title }); input.value = secret;
  modal(title, h("div", null, h("p", null, note), h("p", { class: "copy" }, input, action("Copy", async () => { await navigator.clipboard.writeText(secret); toast("Copied"); }, { kind: "primary" }))));
}
/** A date in a file, as 2027-04-10 or 10/4/2027. Null when it is neither, or not a real day. */
export function readDay(t) {
  const m = t.match(/^(\d{1,2})\/(\d{1,2})\/(\d{4})$/), d = m ? `${m[3]}-${m[2].padStart(2, "0")}-${m[1].padStart(2, "0")}` : t;
  return /^\d{4}-\d\d-\d\d$/.test(d) && !isNaN(Date.parse(d)) && new Date(d).toISOString().startsWith(d) ? d : null;
}
/** Splits CSV text into rows of fields, with quotes handled. */
export function csv(text) {
  const rows = [[]]; let cell = "", quoted = false;
  for (let i = 0; i < text.length; i++) {
    const c = text[i];
    if (quoted) { if (c === '"' && text[i + 1] === '"') { cell += '"'; i++; } else if (c === '"') quoted = false; else cell += c; }
    else if (c === '"') quoted = true;
    else if (c === "," || c === "\n") { rows.at(-1).push(cell.trim()); cell = ""; if (c === "\n") rows.push([]); }
    else if (c !== "\r" && c !== "\uFEFF") cell += c;
  }
  rows.at(-1).push(cell.trim());
  return rows.filter((r) => r.some(Boolean));
}
