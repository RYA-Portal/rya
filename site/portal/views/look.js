// How a club looks: the colours on its Portal screens, and the parts of the Website screen that choose and preview them.
// The preview is made by the same page templates as the public site (scripts/lib/pages.mjs, copied to portal/page by the build).
import { db, run, h, base, today, problem } from "../lib.js";
import { look, PAGES, SECTIONS } from "../../assets/theme.js";

// ------------------------------------------------------------ the Portal's own screens
const seen = new Map(), KEYS = ["theme", "appearance", "font", "brand_colour", "accent_colour", "logo_url"];
/** What the club has published, or null. Anyone may read it, so members see it too. */
function published(clubId) {
  if (!seen.has(clubId)) seen.set(clubId, run(db.from("club_sites_public").select(KEYS.map((k) => `${k}:published->>${k}`).join(",")).eq("club_id", clubId)).then(([s]) => s ?? null).catch(() => { seen.delete(clubId); return null; }));
  return seen.get(clubId);
}
export const forgetLook = (clubId) => seen.delete(clubId);
export const loadLook = (clubId) => (clubId ? published(clubId) : null);
/** Puts a club's look on the Portal. With no club, the Portal has its standard look. */
export function wear(site) {
  const b = document.body, t = site && look(site);
  b.classList.toggle("clubsite", !!t); b.style.cssText = t ? t.style : "";
  for (const k of ["theme", "appearance", "font"]) if (t) b.dataset[k] = t[k]; else delete b.dataset[k];
  document.querySelector("meta[name=theme-color]").content = t ? t.vars.brand : "#071b2c";
}
export const logoAddress = (p) => (p?.startsWith("/assets/") ? base + p : /^https:\/\//i.test(p ?? "") ? p : null);

// ------------------------------------------------------------ choosing sections
/** A list to tick and put in order. The chosen ones come first. */
export function sectionPicker(chosen) {
  const list = h("ol", { class: "order" }), say = h("p", { class: "sr", role: "status" });
  const moved = (li, by) => { const at = by < 0 ? li.previousElementSibling : li.nextElementSibling; if (!at) return; if (by < 0) at.before(li); else at.after(li); say.textContent = `${li.dataset.name} is now number ${[...list.children].indexOf(li) + 1}`; list.dispatchEvent(new Event("input", { bubbles: true })); };
  const row = ([key, name]) => { const li = h("li", { "data-key": key, "data-name": name }); const move = (text, by) => h("button", { type: "button", class: "btn", "aria-label": `Move ${name} ${text.toLowerCase()}`, onclick: (e) => { moved(li, by); e.target.focus(); } }, text);
    li.append(h("label", null, h("input", { type: "checkbox", checked: chosen.includes(key) }), name), move("Up", -1), move("Down", 1)); return li; };
  list.append(...[...chosen.map((k) => SECTIONS.find(([s]) => s === k)).filter(Boolean), ...SECTIONS.filter(([k]) => !chosen.includes(k))].map(row));
  return { el: h("fieldset", { class: "field wide" }, h("legend", null, "Home page sections"), list, say, h("small", null, "Tick what to show, and put it in order. A section with nothing in it stays hidden.")),
    read: () => [...list.children].filter((li) => li.querySelector("input").checked).map((li) => li.dataset.key) };
}

// ------------------------------------------------------------ the preview
/** The club's real pages with the settings on the screen, saved or not. */
export function sitePreview(o) {
  const frame = h("iframe", { title: `Preview of ${o.name}'s pages`, sandbox: "allow-same-origin" }), box = h("div", { class: "frame" }, frame), note = h("p", { role: "status" });
  const which = h("select", { "aria-label": "Page", onchange: () => { at = which.value; paint(); } });
  let data, tools, site, at = "", wide = innerWidth >= 700;
  const size = () => { const w = wide ? 1200 : 390, k = Math.min(1, box.clientWidth / w), tall = box.clientHeight / k; Object.assign(frame.style, { width: `${w}px`, height: `${tall}px`, transform: k < 1 ? `scale(${k})` : "none" }); };
  new ResizeObserver(size).observe(box);
  const pick = (text, on) => h("button", { type: "button", class: "btn", "aria-pressed": String(on === wide), onclick: (e) => { wide = on; for (const b of e.target.parentElement.querySelectorAll("[aria-pressed]")) b.setAttribute("aria-pressed", String(b === e.target)); size(); } }, text);
  async function load() {
    const one = (view, col = "org_id") => run(db.from(view).select("*").eq(col, o.id));
    const [page, [club], states, classes, venues, officials, events, join] = await Promise.all([import("../page/pages.js"), one("clubs_public", "id"), run(db.from("states_public").select("*").order("name")), run(db.from("classes_public").select("*")),
      one("venues_public"), run(db.from("officials_public").select("*").eq("org_id", o.id).order("sort")), run(db.from("calendar_public").select("*").eq("host_id", o.id).order("start_date").order("start_time", { nullsFirst: true })), one("join_public", "club_id")]);
    if (!club) throw new Error("not listed");
    tools = page; data = { states, classes, clubs: [club], venues, officials, events, join, keyDates: [], help: [], privacy: [] };
  }
  const paint = () => {
    const now = new Date().toLocaleString("sv-SE", { timeZone: "Australia/Sydney" }).replace(" ", "T");
    const { out, clubPath } = tools.pages({ ...data, sites: [{ club_id: o.id, published: { ...site, mode: "full" } }] }, { base, origin: location.origin, api: null, preview: false, today: today(), builtAt: now, version: "preview" });
    const home = clubPath(data.clubs[0]), shown = [["", "Home"], ...PAGES].filter(([k]) => out[`${home}${k && `${k}/`}index.html`]);
    if (!shown.some(([k]) => k === at)) at = "";
    which.replaceChildren(...shown.map(([k, t]) => h("option", { value: k }, t))); which.value = at;
    const same = frame.dataset.at === at, keep = same ? frame.contentWindow?.scrollY ?? 0 : 0;
    frame.onload = () => {
      // The live page's script leaves only the next few events, so do the same here.
      for (const ul of frame.contentDocument.querySelectorAll("[data-next]")) [...ul.children].slice(+ul.dataset.next).forEach((li) => li.remove());
      frame.contentWindow.scrollTo(0, keep);
    };
    // It is only to look at: no scripts, and nothing in it can be pressed.
    frame.dataset.at = at; frame.srcdoc = out[`${home}${at && `${at}/`}index.html`].replace(/<script.*?<\/script>/g, "").replace("<body", "<body inert");
  };
  const ready = load().then(() => true, (e) => { note.replaceChildren(e.message === "not listed" ? "The preview opens once the club is on the public list." : problem(e)); box.hidden = true; return false; });
  return { el: h("section", { class: "sitepreview", "aria-label": "Preview" }, h("div", { class: "bar" }, h("h2", null, "Preview"), which, pick("Computer", true), pick("Phone", false)), note, box),
    show: async (s) => { site = s; if (await ready && site === s) paint(); } };
}
