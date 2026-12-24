// Series, race formats, and how handicap start times carry on. The database works out every score: see 20270102000100_scoring.sql.
import { db, h, run, rpc, all as every, form, panel, table, action, modal, toast, badge, date, dates, go, refresh, base, today, classOptions, AppError, problem, head, subhead, right, small, openable, sys } from "../lib.js";
import { fromMsr } from "../../assets/results-file.js";
import { runsResults, resultsBadge, msrId, askMsr } from "./results.js";

const RECALC = [["per_race", "After every race"], ["per_event", "Once, after each race day"], ["medal_round", "Only by a Handicap Medal round"]], CARRY = [["series", "Each series starts again at 0"], ["season", "From the boat's last handicap race this season"], ["last_race", "From the boat's last handicap race ever"]];
const DROPS = { max: 40, hint: "4,8,16 drops one from the 4th, two from the 8th and three from the 16th. End with +8 to drop one more for every 8 after that. Empty: none are dropped." };
const num = (n) => (n == null ? "" : String(Number(n)));

const rowsOf = async (o) => (await run(db.from("series").select("id,name,status,format_id,seasons(label,start_date)").eq("org_id", o.id).order("name"))).sort((a, b) => b.seasons.start_date.localeCompare(a.seasons.start_date) || a.name.localeCompare(b.name));
const stage = (s) => badge(s.status === "completed" ? "Final" : "Under way");
/** The list on the Results page. */
export async function seriesList(o) {
  return panel(["Series", small(h("a", { class: "btn", href: `#/org/${o.id}/series/setup` }, "Settings for series"))], openable(table([["Series", (s) => h("a", { href: `#/org/${o.id}/series/${s.id}` }, s.name)], ["Season", (s) => s.seasons.label], ["Status", stage]], await rowsOf(o), runsResults(o) ? "No series yet. Add one in the settings above." : "No series yet.")));
}
/** Everything that is set up for series: the series, how handicap start times carry on, and the formats. id: one series, or new. */
export async function seriesSetup(o, id) {
  if (id !== "setup") return oneSetup(o, id);
  const mine = runsResults(o), [rows, formats, [rules], [slot]] = await Promise.all([rowsOf(o), run(db.from("racing_formats").select("*").or(`org_id.is.null,org_id.eq.${o.id}`).order("name")), o.type === "club" ? run(db.from("club_handicap_settings").select("*").eq("club_id", o.id)) : [], o.type === "club" ? run(db.from("club_series").select("id").eq("club_id", o.id).limit(1)) : []]);
  return [head("Series setup", right(h("a", { class: "btn", href: `#/org/${o.id}/results` }, "Back to results"))),
    panel(["Series", mine && h("a", { class: "btn", href: `#/org/${o.id}/series/new` }, "Add a series")], openable(table([["Series", (s) => h("a", { href: `#/org/${o.id}/series/${s.id}${mine ? "/setup" : ""}` }, s.name)], ["Season", (s) => s.seasons.label], ["Format", (s) => formats.find((f) => f.id === s.format_id)?.name ?? ""], ["Status", stage]], rows, slot ? "No series yet. Add one for each series in your Season screen." : "No series yet."))),
    o.type === "club" && mine && panel("Handicap start times", h("p", null, "For every series, unless it has its own."), form([{ name: "recalc", label: "They change", type: "select", required: true, options: RECALC }, { name: "carry", label: "A new race day starts from", type: "select", required: true, options: CARRY }], rules ?? { recalc: "per_race", carry: "series" }, { done: "Saved", submit: (v) => rpc("set_handicap_rules", { p_club_id: o.id, p_recalc: v.recalc, p_carry: v.carry }) })),
    panel(["Formats", mine && h("button", { type: "button", class: "btn", onclick: () => format(o, null) }, "Add a format")], h("p", null, "How the races of a day are sailed and scored."), table([["Format", (f) => [h("strong", null, f.name), f.description && h("small", { class: "aft" }, f.description)]], ["From", (f) => (f.org_id ? o.name : "Standard")], ["Drops", (f) => f.drop_after || "None"], ["", (f) => mine && h("button", { type: "button", class: "btn", onclick: () => format(o, f) }, f.org_id ? "Change" : "Copy")]], formats.filter((f) => f.active || mine)))];
}

// ------------------------------------------------------------ formats
/** Races, one line for each kind: "2 scratch", "5 handicap", "1 scratch x2". */
const writeSpecs = (specs) => specs.map((s) => `${s.count} ${s.type}${(s.weight ?? 1) == 1 ? "" : ` x${s.weight}`}`).join("\n");
function readSpecs(text, config) {
  return text.split("\n").map((l) => l.trim()).filter(Boolean).map((l) => { const m = l.match(/^(\d{1,2})\s+(scratch|handicap)(?:\s*x\s*(\d+(?:\.\d+)?))?$/i); if (!m) throw new AppError(`Races: "${l}" cannot be read. Write it like 5 handicap, or 1 scratch x2.`); return { type: m[2].toLowerCase(), count: Number(m[1]), weight: Number(m[3] ?? 1), ...(m[2].toLowerCase() === "handicap" && { config }) }; });
}
/** Start times as a small table: the first line has the places, then one line for each size of fleet. */
const writeStarts = (c) => [["Boats", ...c.positions], ...Object.entries(c.brackets).map(([k, v]) => [k, ...v])].map((r) => r.join(", ")).join("\n");
function readStarts(text) {
  const [head, ...lines] = text.split("\n").map((l) => l.split(",").map((x) => x.trim())).filter((r) => r.some(Boolean)), positions = head?.slice(1) ?? [];
  return { method: "start_offset", positions, brackets: Object.fromEntries(lines.map(([k, ...v]) => { const n = v.map(Number); if (n.length !== positions.length || n.some(Number.isNaN)) throw new AppError(`Start times: the line for ${k} needs ${positions.length} numbers.`); return [k, n]; })) };
}
async function format(o, f) {
  const standard = (await run(db.from("racing_formats").select("specs").is("org_id", null).eq("name", "Handicap")))[0].specs[0].config, own = f?.org_id, config = f?.specs.find((s) => s.type === "handicap")?.config ?? standard;
  const box = modal(own ? "Change format" : "Add a format", form([{ name: "name", label: "Name", required: true, max: 60 }, { name: "description", label: "Description", max: 500 }, { name: "races", label: "Races in a day", type: "textarea", rows: 3, required: true, wide: true, hint: "One line for each kind, in order, such as 2 scratch, then 5 handicap. Add x2 for races that count double. The last line goes on if there are more races." },
    { name: "system", label: "Scoring", type: "select", required: true, options: [["low", "Low point: 1 for the winner, fewest wins"], ["high", "High point: a point for each boat behind, most wins"]] }, { name: "drop_after", label: "Drop the worst races of a day after", ...DROPS },
    { name: "min_boats", label: "Fewest boats for a race to count", type: "number", min: "1", maxValue: "20", required: true }, { name: "duty_average", label: "A race officer scores the average of their other races that day", type: "checkbox" }, { name: "turnout", label: "Points follow how many of the entered boats came", type: "checkbox", hint: "High point only. The series says how many entered." },
    { name: "starts", label: "Handicap start times, in seconds", type: "textarea", rows: 6, max: 2000, wide: true, hint: "The first line has the finishing places: 1, 2, L for last, L-1 for last but one, and n for everyone else. Then a line for each fleet size: how much later the boat in that place starts next time." }, { name: "ext_ref", label: "Its name in your own system", max: 60 }, own && { name: "active", label: "In use", type: "checkbox" }],
  f ? { ...f, name: own ? f.name : `${f.name} (${o.short_name ?? "ours"})`, races: writeSpecs(f.specs), starts: writeStarts(config) } : { system: "low", drop_after: "4,8,16,+8", min_boats: 4, duty_average: true, races: "12 scratch", starts: writeStarts(config) },
  { submit: async ({ races, starts, ...v }) => { await rpc("save_format", { p_org_id: o.id, p_id: own ? f.id : null, p: { ...v, active: v.active ?? true, specs: readSpecs(races ?? "", /handicap/i.test(races ?? "") ? readStarts(starts ?? "") : null) } }); box.close(); toast("Saved"); refresh(); } }));
}

// ------------------------------------------------------------ one series
async function oneSetup(o, id) {
  if (!runsResults(o)) throw new AppError("Your role does not open the settings of a series.");
  const add = id === "new", [[s], formats, seasons, slots] = await Promise.all([add ? [null] : run(db.from("series").select("*").eq("id", id)), run(db.from("racing_formats").select("id,name,active").or(`org_id.is.null,org_id.eq.${o.id}`).order("name")),
    run(db.from("seasons").select("id,label,start_date,end_date").eq("org_id", o.type === "club" ? o.state_id : o.id).order("start_date", { ascending: false })), o.type === "club" ? run(db.from("club_series").select("id,name,class_id,active").eq("club_id", o.id).order("name")) : []]);
  if (!add && !s) throw new AppError("This series was not found, or your role does not open it.");
  const now = seasons.find((x) => x.start_date <= today() && x.end_date >= today());
  const settings = form([{ name: "name", label: "Name", required: true, max: 80, wide: true }, { name: "season_id", label: "Season", type: "select", required: true, disabled: !add, options: seasons.map((x) => [x.id, x.label]) }, slots.length > 0 && { name: "club_series_id", label: "Race days", type: "select", blank: "Chosen one by one", options: slots.filter((x) => x.active || x.id === s?.club_series_id).map((x) => [x.id, `All of ${x.name}`]), hint: "From your Season screen." },
    { name: "format_id", label: "Format", type: "select", required: true, options: formats.filter((f) => f.active || f.id === s?.format_id).map((f) => [f.id, f.name]) }, { name: "drop_after", label: "Drop the worst race days after", ...DROPS }, { name: "min_races", label: "Fewest races for a place at the end", type: "number", min: "0", maxValue: "50" }, { name: "eligible_starters", label: "Boats entered in the series", type: "number", min: "1", maxValue: "500", hint: "Only for a format that follows turnout." },
    h("h2", null, "Who can be in it"), { name: "class_ids", label: "Only these classes", type: "checks", options: classOptions(), hint: "Leave all empty for every class." }, { name: "members_only", label: "Members of this club only", type: "checkbox" }, { name: "junior", label: "Under 18 only", type: "checkbox" }, { name: "registered", label: "Registered boats only", type: "checkbox" }, { name: "sails", label: "Only these sail numbers", max: 1000, hint: "Such as 12, 40-60." }, { name: "helms", label: "Only these helms", type: "textarea", rows: 3, max: 5000, wide: true, hint: "One name on each line." },
    o.type === "club" && h("h2", null, "Handicap start times"), o.type === "club" && { name: "recalc", label: "They change", type: "select", blank: "As the club does", options: RECALC }, o.type === "club" && { name: "carry", label: "A new race day starts from", type: "select", blank: "As the club does", options: CARRY }, o.type === "club" && { name: "medal_round", label: "This is a Handicap Medal round", type: "checkbox", hint: "When it ends, its last start times are where the club's other handicap series start." }],
  { ...(s ?? { season_id: now?.id, format_id: formats.find((f) => f.name === "Scratch")?.id, drop_after: "4,8,16,+8", min_races: 4 }), ...(s?.restrictions ?? {}) },
  { label: add ? "Add series" : "Save", submit: async ({ class_ids, members_only, junior, registered, sails, helms, ...v }) => { const row = await rpc("save_series", { p_org_id: o.id, p_id: s?.id ?? null, p: { ...v, season_id: s?.season_id ?? v.season_id, restrictions: { class_ids, members_only, junior, registered, sails, helms } } }); toast("Saved"); go(`/org/${o.id}/series/${row}`); } });
  const back = right(!add && h("a", { class: "btn", href: `#/org/${o.id}/series/${id}` }, "See the standings"), h("a", { class: "btn", href: `#/org/${o.id}/series/setup` }, "Back to series setup"));
  return [head(add ? "Add a series" : s.name, back), settings, !add && h("p", null, action("Delete this series", async () => { await rpc("delete_series", { p_id: s.id }); toast("Deleted"); go(`/org/${o.id}/series/setup`); }, { confirm: `Delete ${s.name}? The results of its race days stay.` }))];
}
/** The standings, and what can be done with them. */
export async function series(o, id) {
  const mine = runsResults(o), [[s], saved, formats, seasons, [st]] = await Promise.all([run(db.from("series").select("*,series_events(event_id,races)").eq("id", id)), rpc("series_table", { p_id: id }), run(db.from("racing_formats").select("id,name").or(`org_id.is.null,org_id.eq.${o.id}`)),
    run(db.from("seasons").select("id,label,start_date,end_date").eq("org_id", o.type === "club" ? o.state_id : o.id)), o.type === "club" ? run(db.from("states_public").select("slug").eq("id", o.state_id)) : []]);
  if (!s) throw new AppError("This series was not found, or your role does not open it.");
  const format = formats.find((f) => f.id === s.format_id);
  const season = seasons.find((x) => x.id === s.season_id);
  const cell = (l, d) => { const x = l.days.find((y) => y.event === d.event); if (!x) return ""; return x.dropped ? h("s", null, num(x.nett)) : num(x.nett); };
  const pickDays = async () => {
    const rows = await every(() => { const q = db.from("events").select("id,name,start_date,end_date").gte("start_date", season.start_date).lte("start_date", season.end_date).neq("status", "withdrawn").order("start_date").order("id"); return o.type === "club" ? q.eq("org_id", o.id) : o.type === "state" ? q.eq("state_id", o.id).neq("tier", "club") : q.eq("tier", "national"); });
    const on = new Set(s.series_events.map((x) => x.event_id)), kind = s.series_events.find((x) => x.races !== "all")?.races ?? "all";
    const b = modal("Race days", form([h("div", { class: "daylist wide" }, rows.map((e) => h("label", null, h("input", { type: "checkbox", name: "day", value: e.id, checked: on.has(e.id) }), `${dates(e.start_date, e.end_date)}, ${e.name}`))), { name: "races", label: "Count", type: "select", required: true, options: [["all", "All their races"], ["scratch", "Only their scratch races"], ["handicap", "Only their handicap races"]] }], { races: kind }, { submit: async (v, el) => {
      const ids = new FormData(el).getAll("day"); await rpc("save_series", { p_org_id: o.id, p_id: s.id, p: { ...s, events: ids.map((x) => ({ id: x, races: v.races })) } }); b.close(); toast("Saved"); refresh(); } }));
  };
  const page = st ? `${base}/${st.slug}/c/${o.slug}/results/${season?.label}/${s.slug}/` : null;
  const show = (t, away, note) => {
    const done = t.days.filter((d) => d.status), done2 = t.lines[0]?.days ?? [], provisional = done.some((d) => d.status !== "published" && !away.has(d.id));
    return [subhead(s.name, season?.label ?? "", badge(s.status === "completed" ? "Final" : provisional ? "Under way, provisional" : "Under way"), h("p", null, `${format?.name ?? ""}. `, sys(`${done.length} of ${t.days.length}`), " race days have results. ", page && saved.lines.length > 0 && h("a", { href: page }, "See the public page")),
      mine && right(small(h("a", { class: "btn", href: `#/org/${o.id}/series/${s.id}/setup` }, "Settings for this series")), h("button", { type: "button", class: "btn", onclick: pickDays }, s.club_series_id ? "Add other race days" : "Choose race days"), action(s.status === "completed" ? "Open it again" : "Finish the series", async () => { await rpc("finish_series", { p_id: s.id, p_done: s.status !== "completed" }); toast("Saved"); refresh(); }, { confirm: s.status === "completed" ? null : `Is ${s.name} over? Helms with fewer than ${s.min_races} races lose their place in the table.` }))),
    note, t.lines.length > 0 && !t.members_known && s.restrictions.members_only && h("p", { class: "notice" }, `Everyone is in the standings. This series is for members of ${o.short_name ?? o.name} only, and the Portal has no members for this season yet.`),
    t.lines.length ? h("div", { class: "sheet", tabindex: "0", role: "region", "aria-label": "Standings" }, h("table", null, h("thead", null, h("tr", null, ["Place", "Sail", "Helm"].map((x) => h("th", { scope: "col" }, x)), done2.map((d) => { const e = t.days.find((x) => x.id === d.event); return h("th", { scope: "col" }, h("a", { href: `#/org/${o.id}/results/${d.event}`, title: e?.name }, date(e?.date).replace(/^\w+,? /, "").replace(/ \d{4}$/, ""))); }), ["Races", "Total", "Nett"].map((x) => h("th", { scope: "col" }, x)))),
      h("tbody", null, t.lines.map((l) => h("tr", null, h("td", null, sys(l.rank || "")), h("td", null, l.sail_no), h("th", { scope: "row" }, l.helm, !l.qualified && h("small", null, ` fewer than ${s.min_races} races`)), done2.map((d) => h("td", null, cell(l, d))), h("td", null, sys(l.sailed)), h("td", null, sys(num(l.gross))), h("td", null, sys(num(l.nett)))))))) : !note && h("p", { class: "empty" }, "No results yet. Post the results of a race day and it appears here."),
    t.left_out.length > 0 && h("details", null, h("summary", null, `Not in this series (${t.left_out.length})`), table([["Helm", (x) => x.helm], ["Why", (x) => x.why]], t.left_out)),
    h("details", null, h("summary", null, `Race days (${t.days.length})`), table([["Date", (d) => date(d.date)], ["Event", (d) => h("a", { href: `#/org/${o.id}/results/${d.id}` }, d.name)], ["Results", (d) => (away.has(d.id) ? "On mySailingResults" : d.status ? resultsBadge(d.status) : "None yet")]], t.days))];
  };
  // Results that stay on mySailingResults are read from there each time, and the database adds them up with the others. It keeps no copy.
  const there = saved.days.filter((d) => !d.status && msrId(d.url)), n = (k) => `${k} race ${k === 1 ? "day" : "days"}`; if (!there.length) return show(saved, new Set());
  const box = h("div", { class: "stack" }, show(saved, new Set(), h("p", { role: "status" }, `Reading ${n(there.length)} from mySailingResults.`)));
  (async () => {
    const answers = await Promise.all(there.map((d) => askMsr(msrId(d.url)).then((x) => ({ event: d.id, ...fromMsr(x) })).catch(() => ({ event: d.id, lost: true })))), days = answers.filter((x) => x.entries).map(({ check, ...x }) => x);
    try {
      const t = days.length ? await rpc("series_preview", { p_id: s.id, p_days: days }) : { ...saved, failed: [] }, out = [...answers.filter((x) => x.lost).map((x) => x.event), ...t.failed.map((x) => x.event)], bad = there.filter((d) => out.includes(d.id));
      box.replaceChildren(...show(t, new Set(days.map((d) => d.event).filter((x) => !out.includes(x))), bad.length > 0 && h("p", { class: "notice" }, `${n(bad.length)} could not be read from mySailingResults and ${bad.length === 1 ? "is" : "are"} not counted: ${bad.map((d) => date(d.date)).join(", ")}. Try again in a few minutes.`)).flat(9).filter(Boolean));
    } catch (e) { box.replaceChildren(...show(saved, new Set(), problem(e)).flat(9).filter(Boolean)); }
  })();
  return box;
}
