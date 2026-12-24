// Building blocks for every Portal screen. Text always goes in as text, never as HTML.
import { md } from "../assets/md.js";
import { report } from "../assets/report.js";
const { createClient } = window.supabase;
const cfg = window.RYA ?? {};
export const db = cfg.url && createClient(cfg.url, cfg.key, { auth: { flowType: "pkce", detectSessionInUrl: true } });
export const base = cfg.base ?? "";
export const apiUrl = cfg.url;

/** Everything the screens share: the signed-in user, their roles, and the lookups. */
export const state = { user: null, aal: null, roles: [], orgs: [], classes: [], national: null, membersOpen: false, approves: new Set() };

export function h(tag, props, ...kids) {
  const el = document.createElement(tag);
  for (const [k, v] of Object.entries(props ?? {})) {
    if (v == null || v === false) continue;
    if (k.startsWith("on")) el.addEventListener(k.slice(2), v);
    else if (k in el && !["list", "form", "type", "colSpan"].includes(k) && typeof v !== "string") el[k] = v;
    else el.setAttribute(k, v === true ? "" : v);
  }
  el.append(...kids.flat(9).filter((c) => c != null && c !== false));
  return el;
}
export const richText = (src) => { const d = h("div", { class: "prose" }); d.innerHTML = md(src ?? "", 3); return d; };  // md() escapes everything it is given

// ------------------------------------------------------------ data
export class AppError extends Error {}
function explain(e) {
  if (e.code === "23505") return "That already exists. Use a different name or code.";
  if (e.code === "23514") return "One of the values is not allowed. Check that dates and times are in order and that web addresses start with https://.";
  if (e.code === "23502") return "Fill in the required fields.";
  if (e.code === "23503") return "Something else still uses this, so it cannot be removed.";
  if (e.code === "42501" && /row-level security|permission denied/.test(e.message)) return "Your role does not allow that here.";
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
export async function save(query) {
  const rows = await run(query.select("*"));
  if (!rows.length) throw new AppError("Nothing was saved. Your role does not allow that here, or the record has changed.");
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
export const badge = (text, tone = "plain") => h("span", { class: `badge ${tone}` }, text);
export const statusBadge = (s) => badge(STATUS[s] ?? words(s), s === "sanctioned" || s === "completed" ? "plain" : `b-${s}`);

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
export function modal(title, body) {
  const box = h("dialog", { "aria-label": title }, h("div", { class: "dialoghead" }, h("h2", null, title), h("button", { type: "button", class: "btn", onclick: () => box.close() }, "Close")), body);
  document.body.append(box); box.addEventListener("close", () => box.remove()); box.showModal();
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
  const hint = f.hint && h("small", { id: id + "h" }, f.hint), common = { id, name: f.name, required: f.required, disabled: f.disabled, "aria-describedby": f.hint && id + "h" };
  if (f.type === "checkbox") return h("div", { class: "field check" }, h("label", null, h("input", { ...common, type: "checkbox", checked: !!v }), f.label), hint);
  if (f.type === "checks") return h("fieldset", { class: "field", disabled: f.disabled }, h("legend", null, f.label), h("div", { class: "checks" }, f.options.map(([val, text]) => h("label", { class: "chip" }, h("input", { type: "checkbox", name: f.name, value: String(val), checked: v.map(String).includes(String(val)) }), text))), hint);
  // One choice from a few, each with a line that explains it.
  if (f.type === "choice") return h("fieldset", { class: "field wide", disabled: f.disabled }, h("legend", null, f.label), h("div", { class: "choices" }, f.options.map(([val, text, more]) => h("label", { class: "choice" }, h("input", { type: "radio", name: f.name, value: val, checked: val === v }), h("span", null, h("strong", null, text), more && h("small", null, more))))), hint);
  let input;
  if (f.type === "select") {
    input = h("select", common, (f.blank != null || !f.required) && h("option", { value: "" }, f.blank ?? "None"), f.options.map(([val, text]) => h("option", { value: String(val) }, text)));
    input.value = String(v); if (input.selectedIndex < 0) input.selectedIndex = 0;
  } else if (f.type === "textarea") { input = h("textarea", { ...common, rows: String(f.rows ?? 4), maxlength: f.max && String(f.max) }); input.value = v; }
  else { input = h("input", { ...common, type: f.type ?? "text", maxlength: f.max && String(f.max), min: f.min, max: f.maxValue, step: f.step, autocomplete: f.autocomplete ?? "off", placeholder: f.placeholder }); input.value = f.type === "time" ? String(v).slice(0, 5) : v; }
  return h("div", { class: `field ${f.wide ? "wide" : ""}` }, h("label", { for: id }, f.label, (f.required || f.needed) && h("span", { class: "req" }, " (required)")), input, hint);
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
export const panel = (title, ...kids) => h("section", { class: "panel" }, title && h("h2", null, title), kids);
export const none = (text) => h("p", { class: "empty" }, text);
/** A table that turns into stacked rows on a phone. cols: [["Heading", row => cell], ...] */
export function table(cols, rows, blank = "Nothing here yet.") {
  if (!rows.length) return none(blank);
  return h("table", { class: "data" }, h("thead", null, h("tr", null, cols.map(([t]) => h("th", { scope: "col" }, t || h("span", { class: "sr" }, "Actions"))))),
    h("tbody", null, rows.map((r) => h("tr", null, cols.map(([t, f]) => h("td", { "data-label": t || null }, f(r)))))));
}
export const go = (path) => { if (location.hash === "#" + path) dispatchEvent(new Event("hashchange")); else location.hash = path; };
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
