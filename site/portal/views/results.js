// The Results page: race results, series and rankings in lists on the left, and the one that is open on the right. For an event: enter its results or read them from a file, show them as provisional, finish them, and check them for a State or ARYA. Series and formats are in series.js.
import { db, h, run, rpc, form, panel, table, action, modal, toast, when, date, dates, badge, go, refresh, csv, state, isSystem, isNational, has, today, base, AppError, head, subhead, right, none, openable, sys } from "../lib.js";
import { fromJurySheet, fromMsr, fromMsrTable, readResults, code } from "../../assets/results-file.js";
import { KIND, cardBadge, cardForm, cardTable } from "./cards.js";
import { seriesList, series, seriesSetup } from "./series.js";
import { rankingList, ranking, rankingSettings } from "./rankings.js";

const STATUS = { draft: "Draft", provisional: "Provisional", submitted: "Being checked", published: "Published", replaced: "Replaced", withdrawn: "Taken down" };
export const resultsBadge = (s) => badge(STATUS[s], s === "withdrawn" ? "b-withdrawn" : ["provisional", "submitted"].includes(s) ? "b-provisional" : "plain");
/** Results kept on another site, such as mySailingResults. They open in a new tab, so closing it comes back here. */
export const openResults = (url, cls, text = "Open results") => h("a", { href: url, target: "_blank", rel: "noopener", class: cls }, text, h("span", { class: "sr" }, " (opens in a new tab)"));
const REASONS = [["scoring_error", "A scoring mistake"], ["protest_decision", "A protest decision"], ["redress", "Redress"], ["appeal_decision", "An appeal decision"], ["data_fix", "Another correction"]];
/** These mirror app.can_run_series, app.can_write_results and app.can_decide_results. The database has the final say. */
export const runsResults = (o) => isSystem() || (o.type === "national" ? isNational("arya_admin", "arya_events") : has(o.id, "club_admin", "race_officer", "results_officer", "class_registrar", "state_admin", "state_results_officer") || (o.type === "club" && has(o.state_id, "state_admin")));
export const seesResults = (o) => runsResults(o) || has(o.id, "judge") || (o.type === "state" && has(o.id, "results_approver"));
export const decidesResults = (e) => e.tier !== "club" && (isSystem() || (e.tier === "national" ? isNational("arya_admin", "arya_events") : has(e.state_id, "state_admin", "results_approver")));
const btn = (label, onclick, kind = "") => h("button", { type: "button", class: `btn ${kind}`, onclick }, label);
const daysFrom = (d) => (Date.parse(d) - Date.parse(today())) / 864e5;
const num = (n) => (n == null ? "" : String(Number(n)));

// ------------------------------------------------------------ the page
/** The club or State whose older events are on show. It lasts until the Portal is closed. */
let older = null;
/** kind: results, series or ranking. id: what is open. */
export async function results(o, id, kind = "results", sub) {
  const asked = new URLSearchParams(location.hash.split("?")[1]);
  if (kind === "series" && (["new", "setup"].includes(id) || sub === "setup")) return seriesSetup(o, id);
  if (kind === "results" && id && asked.has("edit")) return sheet(o, id, asked);
  const one = !id ? none("Choose a race, a series or a class, and it opens here.") : kind === "series" ? series(o, id) : kind === "ranking" ? (id === "settings" ? rankingSettings(o) : ranking(o, id)) : id === "cards" ? allCards(o) : sheet(o, id, asked);
  const [lists, chosen] = await Promise.all([seesResults(o) ? Promise.all([raceList(o), seriesList(o), runsResults(o) && rankingList(o)]) : null, one]);
  return [head("Results"), h("div", { class: `board${id ? " picked" : ""}${lists ? "" : " alone"}` }, lists && h("div", { class: "stack lists" }, lists.flat(2)),
    h("div", { class: "stack chosen", tabindex: "-1", role: "region", "aria-label": "What is open" }, lists && id && h("p", { class: "actions back" }, h("a", { class: "btn", href: `#/org/${o.id}/results` }, "Back to the lists")), chosen))];
}
async function raceList(o) {
  const more = older === o.id, since = new Date(Date.now() - 60 * 864e5).toISOString().slice(0, 10);
  let q = db.from("events").select("id,name,start_date,end_date,tier,results_url,result_sets(version,status)").lte("start_date", today()).neq("status", "withdrawn").order("start_date", { ascending: false }).order("start_time", { ascending: false }).limit(more ? 500 : 60);
  if (!more) q = q.gte("end_date", since);
  q = o.type === "national" ? q.eq("tier", "national") : o.type === "state" ? q.eq("state_id", o.id).neq("tier", "club") : q.eq("org_id", o.id);
  const [rows, cards] = await Promise.all([run(q), rpc("card_register", { p_org_id: o.id })]);
  // Published is what a visitor expects, so only another status is named.
  const now = (e) => { const live = [...e.result_sets].sort((a, b) => b.version - a.version).filter((x) => x.status !== "replaced"); return live.length || e.results_url ? h("span", { class: "tags" }, h("a", { href: `#/org/${o.id}/results/${e.id}` }, "Open results"), live.slice(0, 2).filter((x) => x.status !== "published").map((x) => resultsBadge(x.status))) : "None yet"; };
  return panel(["Race results", btn(more ? "Show recent events" : "Show older events", () => { older = more ? null : o.id; refresh(); })], h("div", { class: "long" }, openable(table([["Date", (e) => dates(e.start_date, e.end_date)], ["Event", (e) => h("a", { href: `#/org/${o.id}/results/${e.id}` }, e.name)], ["Results", now]], rows, more ? "No events yet." : "No events in the last 60 days."))),
    cards.length > 0 && h("p", null, h("a", { href: `#/org/${o.id}/results/cards` }, `Cards in the last 12 months (${cards.length})`)));
}
async function allCards(o) {
  return [subhead("Cards in the last 12 months"), table([["Date", (c) => dates(c.date, c.date)], ["Event", (c) => h("a", { href: `#/org/${o.id}/results/${c.event_id}` }, c.event)], ["Race", (c) => `R${c.race}`], ["Boat", (c) => `${c.sail_no} ${c.helm}`], ["Card", (c) => KIND[c.kind]], ["Status", cardBadge]], await rpc("card_register", { p_org_id: o.id }), "No cards.")];
}

// ------------------------------------------------------------ one event
async function sheet(o, id, params) {
  const [[e], all] = await Promise.all([run(db.from("events").select("id,name,start_date,end_date,tier,state_id,org_id,class_ids,status,results_url,venue_text,venues(name)").eq("id", id)), rpc("results_sheet", { p_event_id: id })]);
  if (!e) throw new AppError("This event was not found, or your access does not open it.");
  const sets = all.sets, draft = sets.find((s) => s.status === "draft"), wait = sets.find((s) => ["provisional", "submitted"].includes(s.status)), out = sets.find((s) => s.status === "published"), down = sets.find((s) => s.status === "withdrawn");
  const here = `/org/${o.id}/results/${id}`, write = all.write && all.open && all.source === "portal" && e.status !== "withdrawn";
  const asked = sets.find((s) => String(s.version) === params.get("v")), show = asked ?? draft ?? wait ?? out ?? down, editing = write && wait?.status !== "submitted" && params.has("edit"), away = !sets.length && e.results_url;
  const [lines, jury] = await Promise.all([show && rpc("result_lines", { p_set_id: show.id }), rpc("event_cards", { p_event_id: id, p_set_id: show?.id ?? null })]), host = state.orgs.find((x) => x.id === e.org_id)?.name ?? "";
  const about = h("p", null, `${dates(e.start_date, e.end_date)}. Host: ${host}. `, h("a", { href: `#/org/${o.id}/event/${id}` }, "Open the event"));
  const top = [params.has("edit") ? head("Results", h("strong", null, e.name), about) : subhead(e.name, about),
    !all.open && !away && h("p", { class: "notice" }, "Results are not open in this State yet. They hold people's names, so the State opens them when it is ready."),
    all.source !== "portal" && !away && h("p", { class: "notice" }, all.source === "msr" ? "This club's results are read from mySailingResults. Change them there. A change can take an hour to reach us." : "This club's results come from its own system. Change them there."),
    write && daysFrom(e.end_date) >= -3 && daysFrom(e.start_date) <= 8 && h("p", { class: "actions" }, h("a", { class: "btn", href: `raceday/#/${id}` }, "Race day"), h("small", null, "Record races at the lake, on a phone.")),
    (out || wait) && h("p", null, h("a", { href: `${base}/events/${id}/results/` }, "See the public page"), h("small", null, " Changes show there within an hour or so."))];
  if (editing) return [...top, h("h2", null, out ? "New version" : draft || wait ? "Change the results" : "Enter the results"), await editor(o, e, all, draft ?? wait ?? out, draft || wait || out ? lines : null, out, here, jury.cards)];
  const enter = write && !show && h("a", { class: "btn", href: `#${here}?edit` }, "Enter the results");
  if (away) return [...top, theirs(e.results_url, enter)];
  if (!show) return [...top, none("No results yet."), enter && h("p", { class: "actions" }, enter)];

  for (const m of jury.marks ?? []) { const n = lines.entries.find((x) => x.id === m.entry); (n.marks ??= {})[m.race] = m; }
  const stops = (show.problems ?? []).filter((p) => p.stop), notes = (show.problems ?? []).filter((p) => !p.stop), current = !["replaced", "withdrawn"].includes(show.status);
  const act = (label, name, done, opt) => action(label, async () => { await rpc(name, { p_set_id: show.id }); toast(done); go(here); }, opt);
  const ask = (label, title, name, args, hint) => btn(label, () => { const b = modal(title, form([{ name: "note", label: "Why", type: "textarea", rows: 3, max: 500, wide: true, required: true, hint }], null, { label, submit: async (v) => { await rpc(name, { p_set_id: show.id, ...args(v.note) }); b.close(); toast("Done"); go(here); } })); });
  const buttons = [
    write && ["draft", "provisional", "published"].includes(show.status) && !(show !== draft && draft) && h("a", { class: "btn", href: `#${here}?edit` }, show.status === "published" ? "Correct these results" : "Change"),
    write && show.status === "draft" && !out && act("Show as provisional", "post_results", "They are public, marked provisional"),
    write && ["draft", "provisional"].includes(show.status) && action(all.approver ? `Finish and send to ${all.approver}` : "Finish and publish", async () => { const r = await rpc("finish_results", { p_set_id: show.id }); toast(r === "published" ? "Published" : "Sent"); go(here); }, { kind: "primary", confirm: all.approver ? `Are these results final? ${all.approver} checks them before they are published.` : "Are these results final? They are published and count for series." }),
    write && ["draft", "provisional"].includes(show.status) && lines.entries.some((n) => !n.person_id && !n.is_guest) && act("Mark the unmatched as guests", "guests_in_results", "Marked as guests"),
    all.decide && show.status === "submitted" && action("Approve", async () => { await rpc("decide_results", { p_set_id: show.id, p_approve: true }); toast("Published"); go(here); }, { kind: "primary", confirm: `Approve the results of ${e.name}? They are published.` }),
    all.decide && show.status === "submitted" && ask("Send back", "Send them back", "decide_results", (n) => ({ p_approve: false, p_comment: n }), "Goes in the email to the host."),
    write && show.status === "submitted" && act("Take them back", "take_back_results", "You can change them again"),
    (all.write || all.decide) && show.status === "published" && action(show.under_appeal ? "The appeal is over" : "Mark as under appeal", async () => { await rpc("set_results_appeal", { p_set_id: show.id, p_on: !show.under_appeal }); refresh(); }),
    (e.tier === "club" || show.status === "provisional" ? all.write : all.decide) && ["provisional", "published"].includes(show.status) && ask("Take down", "Take these results down?", "withdraw_results", (n) => ({ p_reason: n }), "The reason is public."),
    write && show.status === "draft" && act("Delete draft", "delete_results", "Draft deleted", { confirm: "Delete this draft? What is public stays as it is." })];
  return [...top, asked && h("p", null, h("a", { href: `#${here}` }, "Back to the latest version")), h("h2", null, `Version ${show.version} `, resultsBadge(show.status)),
    show.source_note && h("p", { class: "notice" }, show.source_note, "."), show.comment && h("p", { class: "notice" }, h("strong", null, "Sent back: "), show.comment), show.under_appeal && h("p", { class: "notice" }, "Under appeal. They count until the appeal is decided."),
    draft && out && show === draft && h("p", null, `Version ${out.version} stays public until this one is published.`), show.reason && h("p", null, h("strong", null, show.status === "withdrawn" ? "Why: " : "What changed: "), show.reason),
    current && (stops.length + notes.length > 0) && h("div", { class: "notice" }, stops.length > 0 && [h("p", null, h("strong", null, "To do before they are final")), h("ul", null, stops.map((p) => h("li", null, p.text)))], notes.length > 0 && [h("p", null, h("strong", null, "Have a look at")), h("ul", null, notes.map((p) => h("li", null, p.text)))]),
    h("p", { class: "actions" }, buttons), h("p", null, `${show.format_name}, ${show.system === "low" ? "low" : "high"} point.`, show.posted_at && [" Public since ", sys(when(show.posted_at)), "."]),
    scores(lines, show, all, o), cards(e, all, jury, lines, show, here), starts(lines), show.report && panel("Race report", show.report.split("\n").map((t) => h("p", null, t))),
    sets.length > 1 && h("details", null, h("summary", null, "Versions"), table([["Version", (s) => h("a", { href: `#${here}?v=${s.version}` }, sys(s.version))], ["Status", (s) => resultsBadge(s.status)], ["Published", (s) => sys(when(s.published_at))], ["What changed", (s) => s.reason ?? ""]], sets))];
}

/** The number of an event on mySailingResults, from the address of its results. */
export const msrId = (url) => url?.match(/^https:\/\/mysailingresults\.com\/results\/(\d+)$/)?.[1];
const asked = new Map();
/** What mySailingResults has for an event. One answer serves every screen for five minutes. */
const askMsr = (id) => {
  const last = asked.get(id); if (last && Date.now() - last.at < 3e5) return last.answer;
  const answer = fetch(`https://mysailingresults.com/api/results/get_results.php?eventid=${id}`, { credentials: "omit", referrerPolicy: "no-referrer", signal: AbortSignal.timeout(15e3) }).then((r) => r.json());
  asked.set(id, { at: Date.now(), answer }); answer.catch(() => asked.delete(id)); return answer;
};
/** The race days of a series or ranking that stay there. list: [{id, url}]. days: what the database scores. lost: those that did not answer. */
export async function readAway(list) {
  const all = await Promise.all(list.map((d) => askMsr(msrId(d.url)).then((x) => ({ event: d.id, ...fromMsr(x) })).catch(() => ({ event: d.id, lost: true }))));
  return { days: all.filter((x) => x.entries).map(({ event, entries, races }) => ({ event, entries, races })), lost: all.filter((x) => x.lost).map((x) => x.event) };
}
/** Says which race days are missing from a table, if any. out: their ids. */
export function notRead(list, out) {
  const bad = list.filter((d) => out.includes(d.id));
  return bad.length > 0 && h("p", { class: "notice" }, `${countDays(bad.length)} could not be read from mySailingResults and ${bad.length === 1 ? "is" : "are"} not counted: ${bad.map((d) => date(d.date)).join(", ")}. Try again in a few minutes.`);
}
export const countDays = (n) => `${n} race ${n === 1 ? "day" : "days"}`;

/** Results that stay on mySailingResults, read from there when someone looks. The Portal keeps no copy. */
function theirs(url, enter) {
  const id = msrId(url); if (!id) return h("p", { class: "actions" }, openResults(url, "btn primary"), enter, h("small", null, "They open on another website."));
  const box = h("div", { role: "status" }, h("p", null, "Reading the results from mySailingResults."));
  (async () => {
    let list; try { list = fromMsrTable(await askMsr(id)); } catch { return box.replaceChildren(h("p", { class: "notice" }, "mySailingResults did not answer. Open the results there, or try again in a few minutes.")); }
    if (!list) return box.replaceChildren(none("mySailingResults has no scores for this event yet."));
    const clubs = list.lines.some((n) => n.club);
    box.replaceChildren(...groups(list.lines).flatMap((fleet) => [fleet && h("h3", null, fleet), h("div", { class: "sheet", tabindex: "0", role: "region", "aria-label": `Results ${fleet}` }, h("table", null, h("thead", null, h("tr", null, ["Place", "Sail", "Helm", clubs && "Club", ...list.races.map((k) => `R${k}`), "Total", "Nett"].filter(Boolean).map((x) => h("th", { scope: "col" }, x)))),
      h("tbody", null, list.lines.filter((n) => n.fleet === fleet).map((n) => h("tr", null, h("td", null, sys(n.place)), h("td", null, n.sail_no), h("th", { scope: "row" }, n.helm), clubs && h("td", null, n.club), n.scores.map((s) => h("td", null, s.dropped ? h("s", null, s.text) : s.text)), h("td", null, sys(n.total)), h("td", null, sys(n.nett)))))))]).filter(Boolean));
  })();
  return [box, h("p", { class: "actions" }, openResults(url, "btn", "See them on mySailingResults"), enter)];
}

const groups = (list) => [...new Set(list.map((n) => n.fleet))];
/** The table of a day, one for each fleet. */
function scores(lines, set, all, o) {
  const many = lines.entries.some((n) => n.class !== lines.entries[0]?.class), clubs = lines.entries.some((n) => n.club);
  return groups(lines.entries).map((fleet) => {
    const races = lines.races.filter((r) => r.fleet === fleet), rows = lines.entries.filter((n) => n.fleet === fleet).sort((a, b) => (a.rank ?? 999) - (b.rank ?? 999));
    const who = (n) => [n.helm, !n.person_id && [" ", (all.write || all.decide) && ["draft", "provisional", "submitted", "published"].includes(set.status) ? h("button", { type: "button", class: "linkish", onclick: () => pick(n) }, n.is_guest ? "Guest" : "Not matched") : badge(n.is_guest ? "Guest" : "Not matched")]];
    const cell = (n, r) => { const s = n.scores[r.no], m = n.marks?.[r.no], c = m?.code ?? s?.code, t = s || m?.code ? (r.counted && (s?.points ?? m?.points) != null ? [num(s?.points ?? m.points), c].filter(Boolean).join(" ") : [s?.place, c].filter(Boolean).join(" ")) : r.status === "abandoned" ? "" : "DNC"; return [s?.dropped ? h("s", null, t) : t, m?.cards > 0 && h("abbr", { title: "Has a card in this race" }, " Y")]; };
    return [fleet && h("h3", null, fleet), h("div", { class: "sheet", tabindex: "0", role: "region", "aria-label": `Results ${fleet}` }, h("table", null, h("thead", null, h("tr", null, ["Place", "Sail", "Helm", many && "Class", clubs && "Club"].filter(Boolean).map((t) => h("th", { scope: "col" }, t)), races.map((r) => h("th", { scope: "col", title: `Race ${r.no}, ${r.type}` }, `R${r.no}`, r.type === "handicap" && h("small", null, " H"), r.status === "abandoned" ? h("small", null, " abandoned") : !r.counted && h("small", null, " no result"))), h("th", { scope: "col" }, "Total"), h("th", { scope: "col" }, "Nett"))),
      h("tbody", null, rows.map((n) => h("tr", null, h("td", null, sys(n.rank || "")), h("td", null, n.sail_no), h("th", { scope: "row" }, who(n)), many && h("td", null, n.class ?? ""), clubs && h("td", null, n.club ?? ""), races.map((r) => h("td", null, cell(n, r))), h("td", null, sys(num(n.gross))), h("td", null, sys(num(n.nett))))))))];
  });
}
/** Yellow cards and umpire penalties. The scores follow them. */
function cards(e, all, jury, lines, show, here) {
  const give = jury.give && all.open && all.source === "portal" && e.status !== "withdrawn" && !["submitted", "replaced"].includes(show.status); if (!give && !jury.cards.length) return null;
  const save = async (p) => rpc("save_card", { p_event_id: e.id, p }), decide = async (c, status, reason) => { await rpc("decide_card", { p_card_id: c.id, p_status: status, p_reason: reason }); refresh(); };
  const open = (c) => { const b = modal(c ? "Change the card" : "Give a card", cardForm(lines.entries, c, async (v) => { await save({ ...v, id: c?.id }); b.close(); toast("Card saved"); go(here); })); };
  const why = (label, c, status, required) => btn(label, () => { const b = modal(`${label}: ${c.helm}, race ${c.race}`, form([{ name: "reason", label: "Why", required, max: 500, wide: true, hint: "The sailor sees it too." }], null, { label, submit: async (v) => { await decide(c, status, v.reason); b.close(); } })); });
  const buttons = (c) => !give && !jury.decide ? null : [give && ["issued", "contested"].includes(c.status) && btn("Change", () => open(c)), jury.decide && c.status !== "contested" && action(c.status === "issued" ? "Contested" : "Open again", () => decide(c, "contested")), jury.decide && c.status === "contested" && why("It stands", c, "upheld", false), (c.status === "contested" ? jury.decide : c.status === "issued" && (jury.decide || c.mine)) && why(c.status === "contested" ? "Overturn" : "Take back", c, "overturned", true)];
  const read = async (ev) => { const f = ev.target.files[0], at = ev.target.closest(".actions"); ev.target.value = ""; at.querySelector(".error")?.remove(); if (!f) return;
    try { let list; try { list = fromJurySheet(csv(await f.text()), lines.entries); } catch (x) { throw new AppError(x.message); } const fresh = list.filter((v) => !jury.cards.some((c) => c.helm === v.helm && c.fleet === v.fleet && c.race === v.race && c.kind === v.kind)); for (const v of fresh) await save(v); toast(`${fresh.length} added${fresh.length < list.length ? `, ${list.length - fresh.length} were there already` : ""}`); go(here); }
    catch (x) { at.append(h("p", { class: "notice error", role: "alert" }, x.message)); } };
  return panel("Cards", jury.changed && h("p", { class: "notice" }, "A card has changed since these results were published. Choose Correct these results, and the new version uses it."), cardTable(jury.cards, buttons),
    give && h("p", { class: "actions" }, btn("Give a card", () => open()), h("label", { class: "btn" }, "Read a jury sheet", h("input", { type: "file", class: "sr", accept: ".csv,text/csv", onchange: read })), h("small", null, "A CSV with Sail no and Race, and if you have them Kind, Taken, Judge and Note.")));
}
/** Seconds each boat waits at the next start, from the lowest. */
function starts(lines) {
  const last = lines.entries.map((n) => ({ n, v: Object.entries(n.scores).filter(([, s]) => s.after != null).sort((a, b) => b[0] - a[0])[0]?.[1].after })).filter((x) => x.v != null); if (!last.length) return null;
  const low = Math.min(...last.map((x) => x.v)); last.sort((a, b) => a.v - b.v);
  return h("details", null, h("summary", null, "Start times for the next handicap race"), table([["Sail", (x) => x.n.sail_no], ["Helm", (x) => x.n.helm], ["Handicap", (x) => sys(`${num(x.v)} s`)], ["Starts after", (x) => sys(`${num(x.v - low)} s`)]], last));
}
/** Says who a helm is. */
function pick(n) {
  const list = h("div"), box = modal(`Who is ${n.helm}?`, h("div", null, form([{ name: "q", label: "Family name of a member", required: true, max: 80 }], { q: n.helm.split(" ").at(-1) }, { label: "Find", submit: async (v) => {
    const rows = await run(db.from("people").select("id,given_name,family_name").ilike("family_name", `${v.q.replace(/[%_\\]/g, "")}%`).order("family_name").order("given_name").limit(20));
    list.replaceChildren(table([["Name", (p) => `${p.given_name} ${p.family_name}`], ["", (p) => action("This is them", async () => { await rpc("fix_result_entry", { p_entry_id: n.id, p: { person_id: p.id } }); box.close(); toast("Matched"); refresh(); })]], rows, "No member that you can see has this name."));
  } }), list, !n.is_guest && h("p", null, action("They are a guest", async () => { await rpc("fix_result_entry", { p_entry_id: n.id, p: { is_guest: true } }); box.close(); refresh(); }))));
}

// ------------------------------------------------------------ typing them in
/** A cell: "3", "DNF", "3 SCP" (finished 3rd, with a penalty), "RDG 4.5" (redress, 4.5 points). */
export function typed(text) {
  const t = text.trim(); if (!t || t === "-") return null;
  const m = t.match(/^(\d{1,3})?\s*([A-Za-z]{2,4})?\s*(\d{1,3}(?:\.\d+)?)?$/), c = m?.[2] && code(m[2]); if (!m || (m[2] && !c) || (!m[2] && m[3]) || m[1] === "0") return undefined;
  return { ...(m[1] && { place: Number(m[1]) }), ...(c && { code: c }), ...(m[3] && { points: Number(m[3]) }) };
}
const shown = (s) => (s ? [s.place, s.code, s.given == null ? null : num(s.given)].filter((x) => x != null).join(" ") : "");

async function editor(o, e, all, from, lines, out, here, cards) {
  const [formats, helms, series] = await Promise.all([run(db.from("racing_formats").select("id,name,org_id,active,specs").or(`org_id.is.null,org_id.eq.${e.org_id}`).order("name")), rpc("results_helms", { p_event_id: e.id }), all.series]);
  const one = e.class_ids.length === 1, codes = state.classes.filter((c) => !e.class_ids.length || e.class_ids.includes(c.id)).map((c) => c.code);
  const blank = () => ({ sail_no: "", helm: "", class: "", club: "", fleet: "", cells: {} }), spec = (n) => { const f = formats.find((x) => x.id === el.read().format_id); let k = n; for (const s of f?.specs ?? []) { if (k <= s.count) return s; k -= s.count; } return f?.specs.at(-1); };
  // What is on the page. A race: {no, type, weight, status}. type and weight are empty until someone sets them, and then the format says.
  let rows, races, source = from?.source === "file" ? "file" : "typed", ref = from?.external_ref ?? null, dirty = false;
  if (lines) {
    rows = lines.entries.map((n) => ({ ...n, class: n.class ?? "", club: n.club ?? "", cells: Object.fromEntries(Object.entries(n.scores).map(([k, s]) => [k, shown(s)])), keep: n.scores }));
    races = [...new Map(lines.races.map((r) => [r.no, { no: r.no, type: r.type, weight: r.weight, status: r.status }])).values()].sort((a, b) => a.no - b.no);
  } else { rows = [blank(), blank(), blank(), blank()]; races = [{ no: 1 }]; }
  let clubs = e.tier !== "club" || rows.some((r) => r.club), fleets = rows.some((r) => r.fleet);
  const grid = h("div", { class: "sheet edit" }), names = h("datalist", { id: "helms" }, helms.map((x) => h("option", { value: x.helm }, [x.sail_no, x.class, x.club].filter(Boolean).join(", "))));
  const input = (r, k, label, w, extra) => h("input", { value: r[k] ?? "", "aria-label": label, style: `width:${w}rem`, maxlength: "120", oninput: (ev) => { r[k] = ev.target.value; dirty = true; }, ...extra });
  const about = (r) => { const b = modal(`Race ${r.no}`, form([{ name: "type", label: "Kind", type: "select", blank: "As the format says", options: [["scratch", "Scratch"], ["handicap", "Handicap"]] }, { name: "weight", label: "Counts", type: "number", min: "0.1", maxValue: "10", step: "0.1", hint: "2 counts double. Empty: as the format says." }, { name: "off", label: "Abandoned", type: "checkbox", hint: "It keeps its number and has no scores." }], { type: r.type, weight: r.weight, off: r.status === "abandoned" },
    { label: "Done", submit: (v) => { Object.assign(r, { type: v.type, weight: v.weight, status: v.off ? "abandoned" : "sailed" }); dirty = true; b.close(); draw(); }, extra: action("Delete race", async () => { if (cards.some((c) => c.status !== "overturned" && c.race >= r.no)) throw new AppError("A boat has a card in this race or a later one. Delete the race on Race day, or take the card back first."); races = races.filter((x) => x !== r); for (const x of races) if (x.no > r.no) { for (const row of rows) { row.cells[x.no - 1] = row.cells[x.no]; delete row.cells[x.no]; } x.no--; } if (!races.some((x) => x.no === r.no)) for (const row of rows) delete row.cells[r.no]; dirty = true; b.close(); draw(); }) })); };
  const draw = () => {
    grid.replaceChildren(h("table", null, h("thead", null, h("tr", null, h("th", { scope: "col" }, "Helm"), h("th", { scope: "col" }, "Sail no"), !one && h("th", { scope: "col" }, "Class"), clubs && h("th", { scope: "col" }, "Club"), fleets && h("th", { scope: "col" }, "Fleet"),
      races.map((r) => h("th", { scope: "col" }, h("button", { type: "button", class: "linkish", title: "Kind, abandon or delete", onclick: () => about(r) }, `R${r.no}`), (r.type ?? spec(r.no)?.type) === "handicap" && h("small", null, " H"), r.status === "abandoned" && h("small", null, " abandoned"))), h("th", null, h("span", { class: "sr" }, "Remove")))),
      h("tbody", null, rows.map((r, i) => { const n = r.helm || `line ${i + 1}`; return h("tr", null, h("td", null, input(r, "helm", `Helm, line ${i + 1}`, 12, { list: "helms", onchange: (ev) => { const x = helms.find((y) => y.helm === ev.target.value); if (x && !r.sail_no) { Object.assign(r, { sail_no: x.sail_no ?? "", class: x.class ?? r.class, club: x.club ?? r.club }); draw(); } } })), h("td", null, input(r, "sail_no", `Sail number, ${n}`, 5)),
        !one && h("td", null, h("select", { "aria-label": `Class, ${n}`, onchange: (ev) => { r.class = ev.target.value; dirty = true; } }, h("option", { value: "" }, ""), [...new Set([...codes, r.class].filter(Boolean))].map((c) => h("option", { value: c, selected: c === r.class }, c)))),
        clubs && h("td", null, input(r, "club", `Club, ${n}`, 8)), fleets && h("td", null, input(r, "fleet", `Fleet, ${n}`, 5)),
        races.map((c) => h("td", null, h("input", { value: r.cells[c.no] ?? "", disabled: c.status === "abandoned", "aria-label": `Race ${c.no}, ${n}`, class: "cell", autocapitalize: "characters", oninput: (ev) => { r.cells[c.no] = ev.target.value; ev.target.toggleAttribute("aria-invalid", typed(ev.target.value) === undefined); dirty = true; } }))),
        h("td", null, h("button", { type: "button", class: "linkish", "aria-label": `Remove ${n}`, onclick: () => { rows.splice(i, 1); dirty = true; draw(); } }, "Remove"))); }))));
  };
  const read = async (file) => {
    if (file.size > 5e6) throw new AppError("The file is larger than 5 MB.");
    const bytes = new Uint8Array(await file.arrayBuffer()); if (bytes[0] === 0x50 && bytes[1] === 0x4b) throw new AppError("This is a spreadsheet. Save it as CSV first, then choose the CSV file.");
    let text, x; try { text = new TextDecoder("utf-8", { fatal: true }).decode(bytes); } catch { text = new TextDecoder("windows-1252").decode(bytes); }
    try { x = readResults(text, csv); } catch (err) { throw new AppError(err.message); }
    if (x.about?.date && (x.about.date < e.start_date || x.about.date > e.end_date)) throw new AppError(`This file is for ${x.about.name ?? "an event"} on ${dates(x.about.date, x.about.date)}, and this event is ${dates(e.start_date, e.end_date)}.`);
    rows = x.entries.map((n, i) => ({ ...blank(), ...n, cells: Object.fromEntries(x.races.flatMap((r) => r.results.filter((s) => s.e === i).map((s) => [r.no, shown({ ...s, given: s.points })]))) }));
    races = [...new Map(x.races.map((r) => [r.no, { no: r.no, type: r.type, status: r.status }])).values()]; clubs ||= rows.some((r) => r.club); fleets = rows.some((r) => r.fleet); source = "file"; ref = x.external_ref ?? null; dirty = true;
    if (x.report && !el.elements.report.value) el.elements.report.value = x.report; draw(); toast(`${rows.length} boats and ${races.length} races read. Check them, then save.`);
  };
  const local = (t) => (t ? new Date(new Date(t) - new Date(t).getTimezoneOffset() * 6e4).toISOString().slice(0, 16) : null);
  const pack = (v) => {
    const kept = rows.filter((r) => r.helm.trim() || r.sail_no.trim() || Object.values(r.cells).some((x) => x?.trim())), names2 = [...new Set(kept.map((r) => r.fleet.trim()))];
    if (!kept.length) throw new AppError("Add the boats first.");
    return { ...v, protest_until: v.protest_until && new Date(v.protest_until).toISOString(), external_ref: ref, entries: kept.map(({ sail_no, helm, class: c, club, fleet, crew, arya_no, is_guest, ext_ref }) => ({ sail_no, helm, class: c, club, fleet, crew, arya_no, is_guest, ext_ref })),
      races: races.flatMap((r) => names2.map((fleet) => ({ no: r.no, fleet, type: r.type, weight: r.weight, status: r.status ?? "sailed", results: r.status === "abandoned" ? [] : kept.flatMap((n, i) => {
        if (n.fleet.trim() !== fleet) return []; const c = typed(n.cells[r.no] ?? ""); if (c === undefined) throw new AppError(`${n.helm || `Line ${i + 1}`}, race ${r.no}: "${n.cells[r.no]}" is not a place or a code.`);
        const was = n.keep?.[r.no]; return c ? [{ e: i, ...c, ...(was?.pct && { pct: was.pct }), ...(was?.adjust && { adjust: was.adjust }) }] : []; }) }))) };
  };
  const el = form([names, h("div", null, h("p", null, "Type each boat's place in each race, or a code such as DNF, DNS or DUTY for a race officer. Leave it empty if the boat was not there. 3 SCP is 3rd with a penalty, and RDG 4.5 is redress of 4.5 points."),
    h("p", { class: "actions" }, h("label", { class: "btn" }, "Read a file", h("input", { type: "file", class: "sr", accept: ".csv,.json,text/csv,application/json", onchange: async (ev) => { const f = ev.target.files[0], at = ev.target.closest(".actions"); ev.target.value = ""; at.querySelector(".error")?.remove(); if (f) try { await read(f); } catch (x) { at.append(h("p", { class: "notice error", role: "alert" }, x.message)); } } })), h("small", null, "A CSV from Sailwave, TopYacht or a spreadsheet, or a race day file."))), grid,
    h("p", { class: "actions" }, btn("Add a boat", () => { rows.push(blank()); draw(); grid.querySelector("tbody tr:last-child input").focus(); }), btn("Add a race", () => { races.push({ no: (races.at(-1)?.no ?? 0) + 1 }); draw(); }), !fleets && btn("Use fleets", (ev) => { fleets = true; ev.target.remove(); draw(); })),
    { name: "format_id", label: "Format", type: "select", required: true, options: formats.filter((f) => f.active || f.id === from?.format_id).map((f) => [f.id, f.name]) }, { name: "protest_until", label: "Protests can be lodged until", type: "datetime-local" }, { name: "hearing_open", label: "A hearing is still open", type: "checkbox" }, { name: "report", label: "Race report", type: "textarea", rows: 4, max: 4000, wide: true, hint: "Public." },
    out && { name: "reason_code", label: "Why there is a new version", type: "select", required: true, blank: "Choose one", options: REASONS }, out && { name: "reason", label: "What changed", required: true, max: 500, wide: true, hint: "Shown on the public page." }],
  { ...from, format_id: from?.format_id ?? series ?? formats.find((f) => !f.org_id && f.name === "Scratch")?.id, protest_until: local(from?.protest_until), ...(from === out && { reason: null, reason_code: null }) },
  { label: "Save draft", submit: async (v) => { await rpc("save_results", { p_event_id: e.id, p_results: pack(v), p_source: source }); dirty = false; toast("Draft saved"); go(here); }, extra: h("a", { class: "btn", href: `#${here}` }, "Stop without saving") });
  el.elements.format_id?.addEventListener("change", () => { for (const r of races) r.type = r.weight = null; draw(); }); draw();
  // Typed places are easy to lose, so ask before the page closes.
  const warn = (ev) => { if (!el.isConnected) return removeEventListener("beforeunload", warn); if (dirty) ev.preventDefault(); }; addEventListener("beforeunload", warn);
  return el;
}
