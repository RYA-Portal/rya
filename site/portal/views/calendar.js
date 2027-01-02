// The calendar and its events, for clubs, States and ARYA.
import { badge, none, chips, db, state, h, run, rpc, all, save, form, panel, table, action, modal, toast, when, date, dates, words, go, refresh, org, isSystem, isNational, has, canCalendar, statusBadge, level, classOptions, today, AppError, head, sys, right, icon, sail, classSails } from "../lib.js";
import { norBadge, writesNor } from "./nor.js";
import { resultsBadge, runsResults, openResults } from "./results.js";

export const clashList = (rows) => h("ul", { class: "clashes" }, rows.map((c) => h("li", null, h("strong", null, c.severity === "clash" ? "Clash: " : c.severity === "warning" ? "Check: " : "Note: "), `${c.event_name}, ${dates(c.start_date, c.end_date)}${c.host ? `, ${c.host}` : ""}${c.state ? ` (${c.state})` : ""}. ${c.rule}.`)));
const mayWrite = (e) => e.tier === "national" ? isNational("arya_admin", "arya_events") : e.tier === "club" ? canCalendar(org(e.org_id)) : isSystem() || has(e.state_id, "state_admin", "regatta_officer");
// Where a club's events come from, when that is not the Portal.
const SENDING = { working: "Being sent", waiting: "Waiting to be sent", needs_review: "Not sent, needs a look", failed: "Not sent" };
const https = (u) => (/^https:\/\//.test(u ?? "") ? u : null);
const ELSEWHERE = { feed: "the club's own system", msr: "mySailingResults" };
const feedClub = async (id) => ELSEWHERE[(await run(db.from("club_data_config").select("source").eq("club_id", id).eq("area", "events")))[0]?.source];

/** A club or a class association runs its own events. Those of a State or ARYA need the level's approval. */
const atClub = (o) => ["club", "class"].includes(o.type);

const offSite = (o) => { const s = o.type === "state" ? o : org(o.state_id); return s?.on_site === false && h("p", { class: "notice" }, `${s.name} is not on the public site yet, so only people with access see this. ARYA switches it on when the State agrees.`); };

export async function calendar(o) {
  const q = new URLSearchParams(location.hash.split("?")[1]), past = q.has("past"), clubToo = q.has("clubs");
  const rows = await all(() => {
    let b = db.from("events").select("id,name,start_date,end_date,start_time,tier,status,class_ids,org_id,series_id,schedules(name,status),msr_event_links(state)").order("start_date", { ascending: !past }).order("start_time", { nullsFirst: true }).order("id");
    b = past ? b.lt("end_date", today()) : b.gte("end_date", today());
    if (atClub(o)) return b.eq("org_id", o.id);
    if (o.type === "national") return b.eq("tier", "national");
    return clubToo ? b.eq("state_id", o.id) : b.eq("state_id", o.id).neq("tier", "club");
  });
  const feed = o.type === "club" && (await feedClub(o.id)), href = (p, c) => { const s = new URLSearchParams({ ...(p && { past: 1 }), ...(c && { clubs: 1 }) }); return `#/org/${o.id}/calendar${s.size ? "?" + s : ""}`; };
  const codes = (e) => (e.class_ids ?? []).map((c) => state.classes.find((k) => k.id === c)?.code).filter(Boolean), found = [...new Set(rows.flatMap(codes))].sort((a, b) => state.classes.findIndex((c) => c.code === a) - state.classes.findIndex((c) => c.code === b));
  const body = h("div", { class: "year" }), jump = h("div", { class: "chips slide jump", role: "group", "aria-label": "Month" }), months = [...new Set(rows.map((e) => e.start_date.slice(0, 7)))];
  let only = "", at = months[0];
  // On a phone one month shows at a time.
  const turn = (m) => { at = m; for (const x of body.children) x.classList.toggle("on", x.dataset.month === m); for (const b of jump.children) b.setAttribute("aria-pressed", String(b.dataset.month === m)); };
  const draw = () => { body.replaceChildren(...months.map((m) => month(o, m, rows.filter((e) => e.start_date.startsWith(m) && (!only || (only === "-" ? !codes(e).length : codes(e).includes(only))))))); turn(at); };
  jump.append(...months.map((m) => h("button", { type: "button", class: "chip", "data-month": m, onclick: () => turn(m) }, SHORT.format(new Date(`${m}-01T00:00:00Z`))))); draw();
  const bare = rows.filter((e) => !codes(e).length).length, sent = rows.some((e) => onMsr(e)), numbered = rows.some((e) => raceDay(e));
  return [head("Calendar", found.length > 0 && chips("Class", [["", "All", rows.length], ...found.map((c) => [c, c, rows.filter((e) => codes(e).includes(c)).length, sail(c)]), ...(bare ? [["-", "No class", bare, sail()]] : [])], (c) => { only = c; draw(); }),
      right(o.type === "state" && h("a", { class: "btn", href: href(past, !clubToo) }, clubToo ? "Hide club events" : "Include club events"), h("a", { class: "btn", href: href(!past, clubToo) }, icon(past ? "calendar-days" : "history"), past ? "Show coming events" : "Show past events"), canCalendar(o) && !feed && h("a", { class: "btn primary", href: `#/org/${o.id}/event/new` }, "Add an event"))),
    offSite(o), feed && h("p", { class: "notice" }, `Your club's events come from ${feed}. Change them there.`), months.length > 1 && jump, rows.length ? body : none(past ? "No past events." : "No coming events."),
    (sent || numbered) && h("p", { class: "key" }, sent && h("span", null, icon("refresh-cw"), "On mySailingResults"), numbered && h("span", null, sys(7), "Race day number, worked out by the Portal"))];
}
const LONG = new Intl.DateTimeFormat("en-AU", { month: "long", year: "numeric", timeZone: "UTC" }), SHORT = new Intl.DateTimeFormat("en-AU", { month: "short", timeZone: "UTC" });
const onMsr = (e) => e.msr_event_links?.some((l) => l.state === "synced");
/** The Portal numbers the race days of a series, so the number is a system value. */
const raceDay = (e) => (e.series_id ? e.name.match(/^(.*), Race day (\d+)$/) : null);
const eventName = (e) => { const m = raceDay(e); return m ? [m[1], h("span", { class: "sr" }, ", Race day "), " ", sys(m[2], "Race day number")] : e.name; };
function month(o, m, list) {
  const days = [...new Set(list.map((e) => e.start_date))], line = (e) => { const codes = (e.class_ids ?? []).map((c) => state.classes.find((k) => k.id === c)?.code).filter(Boolean), named = raceDay(e), host = !atClub(o) && e.org_id !== o.id && (org(e.org_id)?.short_name ?? org(e.org_id)?.name);
    return h("a", { class: `evt ${e.status === "withdrawn" ? "off" : ""}`, href: `#/org/${o.id}/event/${e.id}`, title: e.name }, e.start_time && h("time", null, e.start_time.slice(0, 5)), codes.length ? codes.slice(0, 3).map((c) => sail(c, c)) : sail(), h("span", { class: "nm" }, named ? named[1] : e.name), named && [h("span", { class: "sr" }, ", Race day "), sys(named[2], "Race day number")],
      h("span", { class: "end" }, e.end_date !== e.start_date && `to ${date(e.end_date).replace(/^\w+,? | \d{4}$/g, "")}`, host, !["sanctioned", "completed"].includes(e.status) && statusBadge(e.status), e.schedules?.status === "draft" && badge("Not published"), onMsr(e) && icon("refresh-cw", "On mySailingResults"))); };
  return h("section", { class: "mon", "data-month": m }, h("h2", null, LONG.format(new Date(`${m}-01T00:00:00Z`)), sys(list.length, "Events this month")),
    days.map((d) => h("div", { class: "day" }, h("b", { title: date(d) }, String(Number(d.slice(8)))), h("div", null, list.filter((e) => e.start_date === d).map(line)))));
}

async function lookups(o) {
  const stateId = o.type === "state" ? o.id : o.state_id ?? null;
  const [venues, plans, clubs] = await Promise.all([all(() => db.from("venues").select("id,name,org_id").eq("active", true).order("name").order("id")), run(db.from("schedules").select("id,name,status,org_id").eq("org_id", o.type === "club" ? o.state_id : o.id).order("created_at", { ascending: false })), o.type === "class" ? all(() => db.from("clubs_public").select("id,state_id").order("id")) : []]);
  const nearby = new Set([o.id, ...state.orgs, ...clubs].filter((x) => x === o.id || !stateId || x.state_id === stateId).map((x) => x.id ?? x));
  return { stateId, plans, states: o.type === "class" ? await rpc("state_names") : state.orgs.filter((x) => x.type === "state"), venues: venues.filter((v) => (o.type === "club" ? v.org_id === o.id || v.org_id === stateId : nearby.has(v.org_id))) };
}
function fields(o, look, e, dateLocked) {
  const club = e ? e.tier === "club" : atClub(o), byClass = org(e?.org_id ?? o.id)?.type === "class", states = look.states, tier = e?.tier;
  const hosts = state.orgs.filter((x) => atClub(x) && x.status === "active" && x.id !== e?.org_id && (!look.stateId || !x.state_id || x.state_id === look.stateId));
  // The State or ARYA itself, and the host the event has now, even if that club has lapsed since.
  const top = e ? (e.tier === "national" ? state.national : org(e.state_id)) : o, now = e && e.org_id !== top?.id && [e.org_id, org(e.org_id)?.name ?? "The host it has now"];
  return [{ name: "name", label: "Event name", required: true, max: 160, wide: true },
    !club && o.type === "state" && { name: "tier", label: "Level", type: "select", required: true, options: [["state", "State"], ["regional", "Regional"]] },
    !club && { name: "org_id", label: "Host", type: "select", required: true, options: [top && [top.id, top.name], now, ...hosts.map((c) => [c.id, c.name])].filter(Boolean), hint: "The club or class branch that runs the event. It writes the Notice of Race." },
    !club && tier !== "state" && tier !== "regional" && o.type === "national" && { name: "state_id", label: "Held in", type: "select", blank: "Not decided", options: states.map((s) => [s.id, s.name]) },
    !club && { name: "schedule_id", label: "Schedule", type: "select", blank: "None, show it to the public now", options: look.plans.map((p) => [p.id, `${p.name}${p.status === "draft" ? " (draft)" : ""}`]), hint: "Events in a draft schedule stay private until it is published." },
    byClass && club && !org(e?.org_id ?? o.id).state_id && { name: "state_id", label: "Held in", type: "select", blank: "Not decided", options: look.states.map((s) => [s.id, s.name]) },
    { name: "start_date", label: "First day", type: "date", required: true, disabled: dateLocked }, { name: "end_date", label: "Last day", type: "date", disabled: dateLocked, hint: dateLocked ? "Ask for a new date to move this event." : "Leave empty for one day." },
    { name: "start_time", label: "Start time", type: "time" }, { name: "end_time", label: "Finish time", type: "time" },
    { name: "class_ids", label: "Classes", type: "checks", options: classOptions() },
    { name: "venue_id", label: "Venue", type: "select", blank: "Another place", options: look.venues.map((v) => [v.id, v.name]) }, { name: "venue_text", label: "Other place", max: 200, hint: "Only if the venue is not in the list." },
    club && { name: "show_on_state", label: "Also show on the State calendar", type: "checkbox" }, { name: "entry_url", label: "Entry form address", type: "url", placeholder: "https://" }, { name: "description", label: "Details", type: "textarea", rows: 3, max: 4000, wide: true }];
}
const tidy = (v) => { const x = { ...v }; if ("start_date" in x) x.end_date ??= x.start_date; if (x.venue_id) x.venue_text = null; return x; };
/** Shows clashes as the dates and classes change. Warnings never block a save. */
function watch(box, o, fixed) {
  let last;
  return async (v) => {
    const start = v.start_date ?? fixed?.start_date, end = v.end_date ?? v.start_date ?? fixed?.end_date; if (!start || end < start) return box.replaceChildren();
    const args = { p_start: start, p_end: end, p_class_ids: v.class_ids ?? fixed?.class_ids ?? [], p_venue_id: v.venue_id ?? fixed?.venue_id ?? null, p_tier: fixed?.tier ?? v.tier ?? (atClub(o) ? "club" : o.type), p_state_id: fixed?.state_id ?? v.state_id ?? (o.type === "state" ? o.id : o.state_id ?? null), p_org_id: fixed?.org_id ?? o.id, p_exclude: fixed?.id ?? null };
    const key = JSON.stringify(args); if (key === last) return; last = key;
    try { const rows = await rpc("check_clashes", args); if (key !== last) return; box.replaceChildren(rows.length ? h("div", { class: "notice", role: "status" }, h("p", null, "Other events on or near these dates:"), clashList(rows.slice(0, 8)), rows.length > 8 && h("p", null, `And ${rows.length - 8} more.`)) : h("p", { class: "ok", role: "status" }, "No clashes on these dates.")); }
    catch (e) { box.replaceChildren(h("p", { class: "notice" }, `Clashes could not be checked. ${e.message}`)); }
  };
}

export async function eventNew(o) {
  if (!canCalendar(o)) throw new AppError("Your access does not allow adding events here.");
  const look = await lookups(o), clash = h("div", { class: "wide" }), draft = look.plans.find((p) => p.status === "draft");
  const el = form([...fields(o, look), clash], { schedule_id: draft?.id, org_id: o.id, tier: "state", class_ids: o.type === "class" ? state.classes.filter((c) => c.org_id === (o.state_id ? o.parent_id : o.id)).map((c) => c.id) : [], show_on_state: o.type === "class" }, { label: "Add event", change: watch(clash, o), submit: async (v) => {
    const row = await save(db.from("events").insert({ ...tidy(v), org_id: v.org_id ?? o.id, tier: atClub(o) ? "club" : v.tier ?? "national", ...(o.type === "state" && { state_id: o.id }), source: "portal" })); toast("Event added"); go(`/org/${o.id}/event/${row.id}`); } });
  return [head("Add an event"), el];
}

export async function event(o, id) {
  const [[e], [move], log, links, nors, sets] = await Promise.all([run(db.from("events").select("*,venues(name),schedules(name,status)").eq("id", id)), run(db.from("event_reschedules").select("*").eq("event_id", id).eq("status", "pending")), run(db.from("event_audit").select("*").eq("event_id", id).order("at", { ascending: false }).limit(50)), run(db.from("msr_event_links").select("*").eq("event_id", id)), run(db.from("nors").select("version,status").eq("event_id", id).neq("status", "replaced").order("version")), run(db.from("result_sets").select("version,status").eq("event_id", id).neq("status", "replaced").order("version"))]);
  if (!e) throw new AppError("This event was not found, or your access does not open it.");
  const feed = e.tier === "club" && (await feedClub(e.org_id)), write = mayWrite(e) && !feed, closed = ["withdrawn", "completed"].includes(e.status), draft = e.schedules?.status === "draft";
  const locked = e.tier !== "club" && !draft, look = write && !closed ? await lookups(o) : null, clash = h("div", { class: "wide" });
  const canMove = e.tier !== "club" && !draft && ["provisional", "sanctioned", "postponed"].includes(e.status) && (write || has(e.org_id, "club_admin", "race_officer"));
  const set = (status, done) => async () => { await save(db.from("events").update({ status }).eq("id", id)); toast(done); refresh(); };
  const move2 = () => { const c = h("div", { class: "wide" }); const box = modal("Ask for a new date", form([{ name: "start_date", label: "New first day", type: "date", required: true }, { name: "end_date", label: "New last day", type: "date" }, { name: "reason", label: "Why", type: "textarea", rows: 2, max: 1000, wide: true }, c], null, { label: "Send request", change: watch(c, o, e), submit: async (v) => { await rpc("propose_reschedule", { p_event_id: id, p_start: v.start_date, p_end: v.end_date ?? v.start_date, p_reason: v.reason }); box.close(); toast("Request sent. The current date stands until it is decided."); refresh(); } })); };
  const facts = [["calendar-days", dates(e.start_date, e.end_date)], e.start_time && ["clock", `${e.start_time.slice(0, 5)}${e.end_time ? ` to ${e.end_time.slice(0, 5)}` : ""}`], (e.venues || e.venue_text) && ["map-pin", e.venues?.name ?? e.venue_text], e.org_id !== o.id && org(e.org_id) && ["flag", org(e.org_id).name]].filter(Boolean);
  const codes = state.classes.filter((c) => e.class_ids?.includes(c.id)).map((c) => c.code);
  const heading = h("div", { class: "pagehead" }, h("a", { class: "btn only", href: `#/org/${o.id}/calendar`, "aria-label": "Back to the calendar" }, icon("arrow-left")), h("h1", null, codes.slice(0, 3).map((c) => sail(c, c)), h("span", null, eventName(e))), statusBadge(e.status), badge(level(e)), draft && badge("Not published"), facts.map(([i, t]) => h("span", { class: "iw" }, icon(i), t)),
    right(canMove && h("button", { type: "button", class: "btn", onclick: move2 }, "Ask for a new date"), write && !closed && e.status !== "postponed" && action("Postpone", set("postponed", "Event postponed"), { confirm: `Postpone ${e.name}? The host and State are told, and the public calendar shows it as postponed.` }),
      write && !closed && action("Cancel event", set("withdrawn", "Event cancelled"), { confirm: `Cancel ${e.name}? This cannot be undone. The host and State are told.` })));
  const paper = (nors.length > 0 || (writesNor(e) && !closed)) && panel(["Notice of Race", nors.map((n) => norBadge(n.status))], h("p", null, nors.length ? nors.map((n, i) => [i > 0 && ", ", "Version ", sys(n.version)]) : e.nor_url ? h("a", { href: e.nor_url, rel: "noopener" }, "Made somewhere else") : e.tier === "club" ? "Not written. A club event can do without one." : "Not written yet. The event is provisional until it is published."),
    h("p", { class: "actions" }, h("a", { class: "btn", href: `#/org/${o.id}/nor/${id}` }, nors.length || e.nor_url ? "Open the Notice of Race" : "Write the Notice of Race")));
  const scored = e.start_date <= today() && e.status !== "withdrawn" && panel(["Results", sets.map((s) => resultsBadge(s.status))], h("p", null, sets.length ? sets.map((s, i) => [i > 0 && ", ", "Version ", sys(s.version)]) : e.results_url ? "They open in a new tab." : "None yet."), h("p", { class: "actions" }, !sets.length && e.results_url ? openResults(e.results_url, "btn") : h("a", { class: "btn", href: `#/org/${o.id}/results/${id}` }, "Open results")));
  const there = links.length > 0 && panel("mySailingResults", table([["Class", (l) => classSails([l.class_id])], ["Status", (l) => (l.state === "synced" ? badge("Sent") : words(l.state))], ["Last sent", (l) => sys(when(l.last_synced_at))], links.some((l) => l.last_error) && ["Problem", (l) => l.last_error ?? ""], links.some((l) => l.results_state) && ["Results", (l) => l.results_state && [l.results_state === "sent" ? h("a", { href: https(l.results_url), rel: "noopener" }, "Sent ", sys(when(l.results_synced_at))) : SENDING[l.results_state], l.results_error && h("small", null, ` ${l.results_error}`)]]].filter(Boolean), links),
    links.some((l) => ["sent", "needs_review", "failed"].includes(l.results_state)) && runsResults(o) && h("p", { class: "actions" }, action("Send the results again", async () => { await rpc("msr_results_again", { p_event_id: id }); toast("They go within 5 minutes"); refresh(); })));
  const past = panel("History", table([["When", (a) => sys(when(a.at))], ["What", (a) => [words(a.action), Object.keys(a.changed_fields ?? {}).length > 0 && `: ${Object.keys(a.changed_fields).map(words).join(", ")}`, a.source !== "portal" && h("small", { class: "aft" }, words(a.source))]]], log)), side = [paper, scored, there, past].filter(Boolean);
  return [heading, move && h("p", { class: "notice" }, `A move to ${dates(move.to_start, move.to_end)} is waiting for a decision. ${move.reason ?? ""}`), feed && h("p", { class: "notice" }, `This event comes from ${feed}. Change it there.`),
    e.source === "msr" && e.tier !== "club" && !closed && h("p", { class: "notice" }, "This event came from mySailingResults and follows its dates there, until someone changes the name or dates here."),
    !look ? side : h("div", { class: "split" }, panel("Change this event", form([...fields(o, look, e, locked), clash], { ...e, end_date: e.end_date }, { done: "Event saved", change: locked ? null : watch(clash, o, { id: e.id, tier: e.tier, state_id: e.state_id, org_id: e.org_id }), submit: async (v) => { await save(db.from("events").update(tidy(v)).eq("id", id)); refresh(); } })), h("div", { class: "stack" }, side))];
}
