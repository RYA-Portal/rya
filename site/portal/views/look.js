// How a club looks: the colours on its Portal screens, and the parts of the Website screen that choose and preview them.
// The preview is made by the same page templates as the public site (scripts/lib/pages.mjs, copied to portal/page by the build).
import { db, run, h, base, today, problem, badge, table, words, icon, sail, sys } from "../lib.js";
import { MEMBERSHIP } from "../icons.js";
import { CLASS_HUES, contrast, inState, look, PAGES, SECTIONS } from "../../assets/theme.js";

// ------------------------------------------------------------ the Portal's own screens
const seen = new Map(), KEYS = ["theme", "appearance", "font", "spacing", "icons", "brand_colour", "accent_colour", "state_colours", "logo_url"];
const WORN = ["theme", "appearance", "font", "spacing", "icons"];
const keep = (key, ask) => { if (!seen.has(key)) seen.set(key, ask().catch(() => { seen.delete(key); return null; })); return seen.get(key); };
/** What the club has published, with its State's colours until it picks its own, or null. Anyone may read it, so members see it too. */
const ofClub = (id) => keep(id, async () => {
  const [[site], [club], states] = await Promise.all([run(db.from("club_sites_public").select(KEYS.map((k) => `${k}:published->>${k}`).join(",")).eq("club_id", id)), run(db.from("clubs_public").select("state_id").eq("id", id)), run(db.from("org_looks_public").select("org_id,published"))]);
  return inState(site && { ...site, state_colours: site.state_colours !== "false" }, states.find((s) => s.org_id === club?.state_id)?.published) ?? null;
});
/** Of a State or ARYA. It reads the table, not the public view: a State that is not on the public site yet has its colours here too. The lettering is for its public pages only. */
const ofState = (id) => keep(id, async () => { const [s] = await run(db.from("org_look").select("published").eq("org_id", id)); return s?.published ? { ...s.published, font: null } : null; });
/** Clubs can wear their State's colours, so a change at either means asking again. */
export const forgetLook = () => seen.clear();
export const loadLook = (o) => (o?.type === "club" ? ofClub(o.id) : ["state", "national"].includes(o?.type) ? ofState(o.id) : null);
/** Puts the look of a club, a State or ARYA on the Portal. Anywhere else, the Portal has its standard look. */
export function wear(site) {
  const b = document.body, t = site && look(site);
  b.classList.toggle("clubsite", !!t); b.style.cssText = t ? t.style : "";
  for (const k of WORN) if (t) b.dataset[k] = t[k]; else delete b.dataset[k];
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
const place = { club: null, at: "", y: 0 };   // where the preview was, so it stays there after a publish
/** The real pages of a club, a State or ARYA with the settings on the screen, saved or not. */
export function sitePreview(o) {
  const national = o.type === "national", ofState = o.type !== "club";
  const frame = h("iframe", { title: `Preview of ${o.name}'s pages`, sandbox: "allow-same-origin" }), box = h("div", { class: "frame" }, frame), note = h("p", { role: "status" });
  const which = h("select", { "aria-label": "Page", onchange: () => { at = which.value; place.y = 0; paint(); } });
  if (place.club !== o.id) Object.assign(place, { club: o.id, at: "", y: 0 });
  let data, tools, site, empty, seek, at = place.at, wide = innerWidth >= 700;
  const size = () => { const w = wide ? 1200 : 390, k = Math.min(1, box.clientWidth / w), tall = box.clientHeight / k; Object.assign(frame.style, { width: `${w}px`, height: `${tall}px`, transform: k < 1 ? `scale(${k})` : "none" }); };
  new ResizeObserver(size).observe(box);
  const pick = (text, on) => h("button", { type: "button", class: "btn", "aria-pressed": String(on === wide), onclick: (e) => { wide = on; for (const b of e.target.parentElement.querySelectorAll("[aria-pressed]")) b.setAttribute("aria-pressed", String(b === e.target)); size(); } }, text);
  async function loadState() {
    const all = (view, col, value = o.id) => run(db.from(view).select("*").eq(col, value));
    const [page, states, classes, clubs, officials, mine, everyones, keyDates, rankings] = await Promise.all([import("../page/pages.js"), run(db.from("states_public").select("*").order("name")), run(db.from("classes_public").select("*")), national ? run(db.from("clubs_public").select("*").order("name")) : run(db.from("clubs_public").select("*").eq("state_id", o.id).order("name")),
      run(db.from("officials_public").select("*").eq("org_id", o.id).order("sort")), national ? run(db.from("calendar_public").select("*").neq("tier", "club")) : all("calendar_public", "state_slug", o.slug), all("calendar_public", "tier", "national"), all("key_dates_public", "state_slug", o.slug), all("rankings_public", "org_id")]);
    const events = [...new Map([...mine, ...everyones].map((e) => [e.id, e])).values()].sort((a, b) => a.start_date.localeCompare(b.start_date) || (a.start_time ?? "").localeCompare(b.start_time ?? ""));
    // A State that is not on the public site yet can still see how it will look.
    tools = page; data = { states: national || states.some((s) => s.id === o.id) ? states : [...states, o], classes, clubs, sites: [], venues: [], officials, events, keyDates, rankings, help: [], privacy: [] };
  }
  async function loadClub() {
    const one = (view, col = "org_id") => run(db.from(view).select("*").eq(col, o.id));
    const [page, [club], states, classes, venues, officials, events, join, series, rankings, looks] = await Promise.all([import("../page/pages.js"), one("clubs_public", "id"), run(db.from("states_public").select("*").order("name")), run(db.from("classes_public").select("*")),
      one("venues_public"), run(db.from("officials_public").select("*").eq("org_id", o.id).order("sort")), run(db.from("calendar_public").select("*").eq("host_id", o.id).order("start_date").order("start_time", { nullsFirst: true })), one("join_public", "club_id"), one("series_public"), one("rankings_public"), run(db.from("org_looks_public").select("*"))]);
    if (!club) throw new Error("not listed");
    // The forecast on the live site, if there is one yet.
    const forecast = await fetch(`${base}/${club.state_slug}/c/${club.slug}/weather.json`, { cache: "no-cache" }).then((r) => (r.ok ? r.json() : null)).catch(() => null);
    tools = page; data = { states, classes, clubs: [club], venues, officials, events, join, series, rankings, looks, keyDates: [], help: [], privacy: [], weather: { [o.id]: forecast } };
    const spot = [...venues.map((v) => v.lat != null && v.lng != null), ...events.map((e) => e.venue_lat != null && e.venue_lng != null)].includes(true);
    empty = { events: "Add events in Calendar.", results: "It shows once a race day has results.", membership: "Fill it in under Membership.", about: "Write it under Words.", classes: "Choose your classes in Details.", venue: "Add a venue in Details, or tick In use on one that is there.", officials: "Add them in Officials, and tick to show them on the public site.",
      weather: spot ? "The first forecast comes with the next update of the live site." : "It needs the latitude and longitude of your venue. Add them in Details." };
  }
  const paint = () => {
    const now = new Date().toLocaleString("sv-SE", { timeZone: "Australia/Sydney" }).replace(" ", "T");
    const { out, clubPath } = tools.pages({ ...data, ...(ofState ? { looks: [{ org_id: o.id, type: o.type, published: site }] } : { sites: [{ club_id: o.id, published: { ...site, mode: "full" } }] }) }, { base, origin: location.origin, api: null, preview: false, today: today(), builtAt: now, version: "preview", empty });
    const home = national ? "/" : ofState ? `/${o.slug}/` : clubPath(data.clubs[0]), shown = [["", "Home"], ...(ofState ? [["clubs", "Clubs"], ["events", "Calendar"]] : PAGES)].filter(([k]) => out[`${home}${k && `${k}/`}index.html`]);
    if (!shown.some(([k]) => k === at)) at = "";
    which.replaceChildren(...shown.map(([k, t]) => h("option", { value: k }, t))); which.value = at;
    place.at = at; const keep = place.y, to = seek; seek = null;
    frame.onload = () => {
      // The live page's script leaves only the next few events, so do the same here.
      for (const ul of frame.contentDocument.querySelectorAll("[data-next]")) [...ul.children].slice(+ul.dataset.next).forEach((li) => li.remove());
      const w = frame.contentWindow; w.scrollTo(0, keep); w.addEventListener("scroll", () => { place.y = w.scrollY; });
      if (to) frame.contentDocument.querySelector(`[data-section="${to}"]`)?.scrollIntoView({ block: "center" });
    };
    // It is only to look at: no scripts, and nothing in it can be pressed.
    frame.srcdoc = out[`${home}${at && `${at}/`}index.html`].replace(/<script.*?<\/script>/g, "").replace("<body", "<body inert");
  };
  const ready = (ofState ? loadState() : loadClub()).then(() => true, (e) => { note.replaceChildren(e.message === "not listed" ? "The preview opens once the club is on the public list." : problem(e)); box.hidden = true; return false; });
  return { el: h("section", { class: "sitepreview", "aria-label": "Preview" }, h("div", { class: "bar" }, h("h2", null, national ? "The national pages" : ofState ? "Your State's pages" : "Your website"), which, pick("Computer", true), pick("Phone", false)), note, box),
    /** section: one that was just added, to bring into view. */
    show: async (s, section) => { site = s; if (section) { seek = section; at = ""; } if (await ready && site === s) paint(); } };
}

// ------------------------------------------------------------ the style guide
const ICONS = [["calendar-days", "Date"], ["clock", "Time"], ["map-pin", "Venue"], ["sailboat", "Boat or class"], ["trophy", "Results"], ["file-text", "Notice of Race"], ["users", "Members"], ["id-card", "Application"], ["wallet", "Fees"], ["banknote", "Payment"], ["mail", "Email"], ["phone", "Phone"], ["shield-user", "Guardian"], ["megaphone", "Notice"], ["key-round", "Access"], ["refresh-cw", "Sent on"], ["history", "History"], ["pencil", "Change"], ["plus", "Add"], ["upload", "Upload or publish"], ["download", "Download"], ["search", "Find"]];
/** Every rule of the look, drawn with the settings on the screen. The parts it shows are the Portal's own. */
export function styleGuide(whose = "Club") {
  const colours = h("div", { class: "swatches" }), page = sys("0"), button = sys("0"), row = (label, value) => [h("dt", null, label), h("dd", null, value)], part = (i, name, ...kids) => h("section", null, h("h2", null, icon(i), name), kids);
  const sample = (one, note) => h("p", { class: "sample" }, one, h("small", null, note)), lock = (t) => h("li", null, icon("lock"), " ", t);
  const list = [["Alex Rivera", "senior", ["Approved", "good"], "", "4 Jul 2026"], ["Robin Chen", "junior", ["Sent back", "b-postponed"], "shield-user", "22 Dec 2026"], ["Sam Taylor", "family", ["Waiting for the State", "b-provisional"], "hash", "20 Dec 2026"]];
  const el = h("div", { class: "guide", role: "region", "aria-label": "Style guide" },
    part("palette", "Colours", colours, h("dl", { class: "kv" }, row("Text on the page", h("span", null, page, " to 1")), row("Text on a button", h("span", null, button, " to 1"))), h("small", null, "You pick two colours. The Portal works out the rest, and keeps text at 4.5 to 1 or better.")),
    part("type", "Lettering", sample(h("strong", { class: "h1" }, "Page title"), "One on each screen"), sample(h("strong", { class: "h2" }, "Box title"), "Top of each box"), sample(h("strong", null, "Name of a record"), "First in a list"), sample("Words and typed values", "All that people write"), sample(h("small", null, "Label or hint"), "Always this lettering")),
    part("cpu", "System values", h("dl", { class: "kv" }, row("Last sent", sys("24 Dec 2026, 1:15 pm")), row("Members approved", sys(18)), row("Nett points", sys("23")), row("Total to pay", sys("$105.00")), row("Key starts with", sys("rya_7Kd2"))),
      h("p", null, icon("check"), " Typewriter: counts, totals, points, race day numbers, times the Portal records, keys and record numbers."), h("p", null, icon("x"), " Not typewriter: labels, headings, and anything a person can type or change.")),
    part("mouse-pointer-click", "Buttons and fields", h("div", { class: "actions", inert: true }, h("button", { type: "button", class: "btn primary" }, "Add an event"), h("button", { type: "button", class: "btn" }, "Download")), h("div", { class: "form", inert: true }, [["Event name", "IOM Racing"], ["Start", "11:00", "clock"]].map(([t, v, i]) => h("div", { class: "field" }, h("label", null, i && icon(i), t), h("input", { value: v, "aria-label": t })))), h("small", null, "One main button on each screen, at the top right.")),
    part("circle-check", "Status", h("p", { class: "tags" }, badge("Approved", "good"), badge("Waiting", "b-provisional"), badge("Sent back", "b-postponed"), badge("Ended", "b-withdrawn")), h("p", { class: "notice" }, "Something to know before you go on."), h("small", null, "Always an icon and a word, never colour alone.")),
    part("sailboat", "Classes", h("p", { class: "iws" }, CLASS_HUES.map((c) => h("span", { class: "iw" }, sail(c), c))), h("small", null, "Each class has the same icon at every club, on the Portal and the public site.")),
    h("section", { class: "all" }, h("h2", null, icon("shapes"), "Icons"), h("div", { class: "iconlist" }, ICONS.map(([i, t]) => h("span", null, icon(i), " ", t)))),
    h("section", { class: "all" }, h("h2", null, icon("list-ordered"), "List"), table([["Member", (m) => h("strong", null, m[0])], ["Membership", (m) => h("span", { class: "iw" }, icon(MEMBERSHIP[m[1]]), words(m[1]))], ["Status", (m) => badge(...m[2])], ["Missing", (m) => m[3] && h("span", { class: "iw" }, icon(m[3]), { hash: "ARYA number", "shield-user": "Parent or guardian" }[m[3]])], ["Last change", (m) => sys(m[4])]], list)),
    h("section", { class: "all" }, h("h2", null, icon("lock"), "The same at every club"), h("ul", { class: "locked" }, ["Typewriter lettering for system values", "What each icon means", "Class sail colours", "Status words and icons"].map(lock))));
  return { el, show: (site) => {
    const t = look(site), v = t.vars; el.style.cssText = t.style; for (const k of WORN) el.dataset[k] = t[k];
    colours.replaceChildren(...[[whose, v.brand], ["Button", v["club-accent"]], ["Links", v.glow], ["Page", v.deep], ["Box", v.panel], ["Text", v.foam], ["Labels", v.dim], ["Lines", v.line]].map(([name, c]) => h("div", null, h("i", { style: `background:${c}` }), name, h("br"), sys(c))));
    page.textContent = contrast(v.foam, v.deep).toFixed(1); button.textContent = contrast(v["on-accent"], v["club-accent"]).toFixed(1);
  } };
}
