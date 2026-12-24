// A club's season pattern, and the yearly State and National schedules.
import { db, state, h, run, rpc, all, save, form, panel, table, action, modal, toast, badge, date, dates, refresh, org, classOptions, classCodes, csv, readDay, today, TIER, AppError, none, head, right, sys, classSails } from "../lib.js";
import { reminders } from "./state.js";
import { msrList } from "./msr-list.js";

const DAYS = ["Sunday", "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday"], MON = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"], NTH = ["1st", "2nd", "3rd", "4th", "5th"];
const months = MON.map((m, i) => [i + 1, m]), weeks = NTH.map((n, i) => [i + 1, n]), hm = (t) => t?.slice(0, 5);
const box = (name, fields, values, submit, extra) => { const b = modal(name, form(fields, values, { submit: async (v) => { await submit(v); b.close(); toast("Saved"); refresh(); }, extra: extra?.(() => b.close()) })); };

export async function season(o) {
  const [plans, series, venues, seasons, made, [cfg]] = await Promise.all([run(db.from("club_schedules").select("*").eq("club_id", o.id).order("name")), run(db.from("club_series").select("*").eq("club_id", o.id).order("slot_start").order("name")), run(db.from("venues").select("id,name").eq("org_id", o.id).eq("active", true)), run(db.from("seasons").select("*").eq("org_id", o.state_id).order("start_date")), run(db.from("club_schedule_seasons").select("*").eq("club_id", o.id)), run(db.from("club_data_config").select("source").eq("club_id", o.id).eq("area", "events"))]);
  const slots = [1, 2, 3].flatMap((i) => [{ name: `s${i}`, label: `Slot ${i} start`, type: "time", required: i === 1 }, { name: `e${i}`, label: `Slot ${i} finish`, type: "time", required: i === 1 }]);
  const P = [{ name: "name", label: "Name for a normal race day", required: true, max: 120, placeholder: "Such as Saturday club racing", wide: true }, { name: "weekday", label: "Day", type: "select", required: true, options: DAYS.map((d, i) => [i, d]) }, { name: "venue_id", label: "Venue", type: "select", options: venues.map((v) => [v.id, v.name]) }, { name: "week_of_month", label: "Which weeks of the month", type: "checks", number: true, options: weeks }, { name: "months", label: "Months", type: "checks", number: true, options: months }, ...slots, { name: "show_on_state", label: "Also show on the State calendar", type: "checkbox" }];
  const pack = (v) => { if (!v.week_of_month.length || !v.months.length) throw new AppError("Choose at least one week and one month."); const { s1, e1, s2, e2, s3, e3, weekday, ...x } = v; return { ...x, weekday: Number(weekday), time_slots: [[s1, e1], [s2, e2], [s3, e3]].filter(([a, b]) => a && b).map(([start, end]) => ({ start, end })) }; };
  const open = (p) => ({ ...p, ...Object.fromEntries(p.time_slots.flatMap((s, i) => [[`s${i + 1}`, hm(s.start)], [`e${i + 1}`, hm(s.end)]])) });
  const S = (p) => [{ name: "name", label: "Series name", required: true, max: 120, wide: true }, { name: "class_id", label: "Class", type: "select", required: true, options: classOptions() }, { name: "slot_start", label: "Time slot", type: "select", required: true, options: p.time_slots.map((s) => [hm(s.start), `${hm(s.start)} to ${hm(s.end)}`]) }, { name: "scoring", label: "Scoring", type: "select", required: true, options: [["scratch", "Scratch"], ["handicap", "Handicap"]] }, { name: "week_of_month", label: "Which weeks of the month", type: "checks", number: true, options: weeks }, { name: "months", label: "Months", type: "checks", number: true, options: months, hint: "Leave all empty to use every month of the pattern." }, { name: "is_championship", label: "This is the club championship", type: "checkbox" }, { name: "counts_for_club_ranking", label: "Counts for the club ranking", type: "checkbox" }];
  const packS = (v) => { if (!v.week_of_month.length) throw new AppError("Choose at least one week."); return { ...v, months: v.months.length ? v.months : null }; };
  if (cfg?.source === "msr") return [head("Season", right(h("a", { class: "btn", href: "https://mysailingresults.com/", target: "_blank", rel: "noopener" }, "Open mySailingResults", h("span", { class: "sr" }, " (opens in a new tab)")))), h("p", null, "Your club's events, as mySailingResults lists them. Change them there."), await msrList(o)];
  if (cfg && cfg.source !== "portal") return [head("Season"), h("p", { class: "notice" }, "Your club's events are not kept in the Portal, so the season is set up in the club's own system.")];
  return [head("Season", right(h("button", { type: "button", class: "btn primary", onclick: () => box("Add a pattern", P, { weekday: 6, week_of_month: [1, 2, 3, 4, 5], months: months.map(([m]) => m) }, (v) => save(db.from("club_schedules").insert({ ...pack(v), club_id: o.id }))) }, "Add a pattern"))), h("p", null, "Set the pattern once. The Portal then adds every race day to your calendar."),
    plans.map((p) => { const mine = series.filter((s) => s.schedule_id === p.id); return panel([p.name, h("button", { type: "button", class: "btn", onclick: () => box("Change the pattern", P, open(p), (v) => save(db.from("club_schedules").update(pack(v)).eq("id", p.id))) }, "Change the pattern"), h("button", { type: "button", class: "btn", onclick: () => box("Add a series", S(p), { scoring: "scratch", counts_for_club_ranking: true }, (v) => save(db.from("club_series").insert({ ...packS(v), club_id: o.id, schedule_id: p.id }))) }, "Add a series")],
      h("p", null, `${p.week_of_month.length === 5 ? "Every" : p.week_of_month.map((w) => NTH[w - 1]).join(", ")} ${DAYS[p.weekday]} in ${p.months.map((m) => MON[m - 1]).join(", ")}. ${p.time_slots.map((s) => `${hm(s.start)} to ${hm(s.end)}`).join(", ")}.`),
      table([["Series", (s) => s.name], ["Class", (s) => classSails([s.class_id])], ["Weeks", (s) => s.week_of_month.map((w) => NTH[w - 1]).join(", ")], ["Slot", (s) => hm(s.slot_start)], ["", (s) => h("button", { type: "button", class: "btn", onclick: () => box("Change series", [...S(p), { name: "active", label: "In use", type: "checkbox" }], { ...s, slot_start: hm(s.slot_start) }, (v) => save(db.from("club_series").update(packS(v)).eq("id", s.id))) }, "Change")]], mine, "No series yet. Race days use the pattern's name."),
      rollForward(p, seasons, made)); }),
    !plans.length && none("No pattern yet. Add one to fill your calendar.")];
}

function rollForward(p, seasons, made) {
  const out = h("div"), pick = h("select", { "aria-label": "Season" }, seasons.map((s) => h("option", { value: s.id }, s.label)));
  pick.value = seasons.find((s) => s.end_date >= today())?.id ?? seasons.at(-1)?.id ?? "";
  if (!seasons.length) return none("Your State has not added a season yet.");
  const show = async () => {
    const id = pick.value, rows = await rpc("preview_season", { p_schedule_id: p.id, p_season_id: id }), done = made.find((m) => m.schedule_id === p.id && m.season_id === id), off = new Set(done?.exceptions ?? []);
    const byDay = Map.groupBy ? Map.groupBy(rows, (r) => r.session_date) : rows.reduce((m, r) => m.set(r.session_date, [...(m.get(r.session_date) ?? []), r]), new Map());
    const count = h("p", null), tell = () => { count.replaceChildren(sys([...byDay].filter(([d]) => !off.has(d)).reduce((n, [, r]) => n + r.length, 0)), " sessions on ", sys([...byDay.keys()].filter((d) => !off.has(d)).length), " days."); }; tell();
    out.replaceChildren(h("p", null, "Untick a day to skip it, such as a public holiday."), count, h("div", { class: "daylist" }, [...byDay].map(([d, r]) => h("label", null, h("input", { type: "checkbox", checked: !off.has(d), onchange: (e) => { e.target.checked ? off.delete(d) : off.add(d); tell(); } }), h("span", null, h("strong", null, date(d)), ` ${r.map((x) => `${hm(x.slot_start)} ${x.series_name ? `${x.series_name}, Race day ${x.race_day}` : p.name}`).join("; ")}`)))),
      h("p", { class: "actions" }, action(done ? "Update the calendar" : "Create sessions", async () => { const r = await rpc("roll_forward_season", { p_schedule_id: p.id, p_season_id: id, p_exceptions: [...off].filter((d) => byDay.has(d)) }); toast(`${r.added} added, ${r.withdrawn} cancelled, ${r.restored} put back`); refresh(); }, { kind: "primary" })));
  };
  return h("div", { class: "roll" }, h("p", { class: "actions" }, h("strong", null, "Put it in the calendar"), pick, action("Preview", show)), out);
}

// ------------------------------------------------------------ State and National schedules
export async function schedules(o) {
  const [plans, seasons] = await Promise.all([run(db.from("schedules").select("*,seasons(label)").eq("org_id", o.id).order("created_at", { ascending: false })), run(db.from("seasons").select("*").eq("org_id", o.id).order("start_date", { ascending: false }))]);
  const counts = await Promise.all(plans.map(async (p) => (await all(() => db.from("events").select("id").eq("schedule_id", p.id).order("id"))).length));
  return [head("Schedules", right(h("button", { type: "button", class: "btn", onclick: () => box("Add a season", [{ name: "label", label: "Name", required: true, max: 20, placeholder: "2027-28" }, { name: "start_date", label: "First day", type: "date", required: true }, { name: "end_date", label: "Last day", type: "date", required: true }], null, (v) => save(db.from("seasons").insert({ ...v, org_id: o.id }))) }, "Add a season"),
      seasons.length > 0 && h("button", { type: "button", class: "btn primary", onclick: () => box("Add a schedule", [{ name: "season_id", label: "Season", type: "select", required: true, options: seasons.map((s) => [s.id, s.label]) }, { name: "name", label: "Name", required: true, max: 120, wide: true }], { name: `${o.short_name ?? o.name} schedule` }, (v) => save(db.from("schedules").insert({ ...v, org_id: o.id }))) }, "Add a schedule"))),
    h("p", null, "Build the year's events in a draft. Clubs and the public see them when you publish."),
    table([["Schedule", (p) => p.name], ["Season", (p) => p.seasons?.label], ["Events", (p) => sys(counts[plans.indexOf(p)])], ["Status", (p) => (p.status === "draft" ? badge("Draft", "b-provisional") : [badge("Published"), " ", sys(date(p.published_at))])],
      ["", (p) => [h("button", { type: "button", class: "btn", onclick: () => importCsv(o, p) }, "Add from CSV"), " ", p.status === "draft" && action("Publish", async () => { const n = await rpc("publish_schedule", { p_id: p.id }); toast(`Published with ${n} ${n === 1 ? "event" : "events"}`); refresh(); }, { kind: "primary", confirm: `Publish ${p.name}? Its events become public, and ${o.type === "national" ? "the States are" : "ARYA is"} told.` })]]], plans, "No schedules yet."),
    o.type === "state" ? await clashReport(o) : await reminders(o)];
}
async function clashReport(o) {
  const to = new Date(Date.now() + 365 * 864e5).toISOString().slice(0, 10), rows = (await rpc("state_clashes", { p_state_id: o.id, p_from: today(), p_to: to })).filter((r) => r.severity !== "info");
  return panel("Clashes in the next year", table([["Event", (r) => h("a", { href: `#/org/${o.id}/event/${r.event_id}` }, r.event_name)], ["Date", (r) => dates(r.start_date, r.end_date)], ["Clashes with", (r) => `${r.other_name}${r.other_state ? ` (${r.other_state})` : ""}`], ["Date of the other", (r) => dates(r.other_start, r.other_end)]], rows, "No clashes."));
}

function importCsv(o, plan) {
  const out = h("div"), file = h("input", { type: "file", accept: ".csv,text/csv" }), clubs = state.orgs.filter((x) => x.type === "club" && (o.type === "national" || x.state_id === o.id)), states = state.orgs.filter((x) => x.type === "state");
  const find = (list, t) => list.find((x) => [x.name, x.short_name, x.slug, x.region_code].some((n) => n?.toLowerCase() === t.toLowerCase()));
  file.addEventListener("change", async () => {
    const [head = [], ...body] = csv(await file.files[0].text()), cols = head.map((c) => c.toLowerCase().replace(/[^a-z]+/g, "_"));
    const missing = ["name", "start_date"].filter((c) => !cols.includes(c)); if (missing.length) return out.replaceChildren(h("p", { class: "notice error", role: "alert" }, `The file needs these columns in its first row: ${missing.join(", ")}.`));
    const rows = body.map((r, i) => {
      const x = Object.fromEntries(cols.map((c, j) => [c, r[j] ?? ""])), bad = [], start = readDay(x.start_date), end = x.end_date ? readDay(x.end_date) : start;
      if (!x.name) bad.push("no name"); if (!start || !end) bad.push("dates must be like 2027-04-10 or 10/4/2027"); else if (end < start) bad.push("ends before it starts");
      const codes = (x.classes ?? x.class ?? "").split(/[;/ ]+/).filter(Boolean), ids = codes.map((c) => state.classes.find((k) => k.code.toLowerCase() === c.toLowerCase())?.id); if (ids.includes(undefined)) bad.push(`unknown class ${codes[ids.indexOf(undefined)]}`);
      const host = x.host ? find([o, ...clubs], x.host) : o; if (!host) bad.push(`unknown host ${x.host}`);
      const tier = o.type === "national" ? "national" : (x.level || x.tier || "state").toLowerCase(); if (o.type === "state" && !["state", "regional"].includes(tier)) bad.push("level must be State or Regional");
      const st = o.type === "state" ? o : x.state ? find(states, x.state) : null; if (x.state && !st) bad.push(`unknown state ${x.state}`);
      return { line: i + 2, bad, row: { org_id: host?.id, state_id: st?.id ?? null, schedule_id: plan.id, name: x.name, start_date: start, end_date: end, class_ids: ids, venue_text: x.venue || null, entry_url: x.entry_url || null, tier, source: "csv" } };
    }), good = rows.filter((r) => !r.bad.length);
    out.replaceChildren(table([["Line", (r) => String(r.line)], ["Event", (r) => r.row.name], ["Date", (r) => (r.row.start_date ? dates(r.row.start_date, r.row.end_date) : "")], ["Class", (r) => classCodes(r.row.class_ids)], ["Level", (r) => TIER[r.row.tier] ?? r.row.tier], ["Check", (r) => (r.bad.length ? badge(r.bad.join(", "), "b-withdrawn") : "Ready")]], rows, "The file has no rows."),
      good.length > 0 && h("p", null, action(`Add ${good.length} ${good.length === 1 ? "event" : "events"}`, async () => { await run(db.from("events").insert(good.map((r) => r.row)).select("id")); b.close(); toast(`${good.length} ${good.length === 1 ? "event" : "events"} added`); refresh(); }, { kind: "primary" })));
  });
  const b = modal(`Add events to ${plan.name}`, h("div", null, h("p", null, "Use a CSV file with the columns name and start_date. You can also add end_date, classes, host, venue, level, state and entry_url."), file, out));
}
