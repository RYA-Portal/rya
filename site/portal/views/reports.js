// Numbers for a club, a State and ARYA, and the season's events as a file. They are worked out when the screen opens: see 20270112000100_reports.sql.
import { db, h, run, rpc, has, isSystem, isNational, panel, table, badge, date, words, refresh, none, today, STATUS, TIER } from "../lib.js";
import { toCsv, saveFile } from "./lists.js";

const clubRoles = (o) => has(o.id, "club_admin", "membership_secretary", "treasurer") || has(o.state_id, "state_admin", "registrar") || isSystem();
const stateRoles = (o) => has(o.id, "state_admin", "registrar", "results_approver", "regatta_officer", "state_results_officer") || isSystem();
export const seesReports = (o) => (o.type === "club" ? clubRoles(o) : o.type === "state" ? stateRoles(o) : o.type === "national" && isNational());
let chosen;
const facts = (rows) => h("dl", { class: "facts" }, rows.filter(Boolean).map(([k, v, href]) => h("div", null, h("dt", null, k), h("dd", null, href ? h("a", { href }, String(v)) : String(v)))));
const yes = (v) => (v ? "Yes" : badge("No", "b-provisional"));
const change = (now, before) => (before ? `${now} (${before} last season)` : String(now));
const missing = (rows) => panel("Coming events with no Notice of Race", table([["Event", (e) => h("a", { href: `#/org/${e.org_id}/nor/${e.id}` }, e.name)], ["Starts", (e) => date(e.start_date)], ["", (e) => (e.waiting ? badge("Waiting for approval", "b-provisional") : "")]], rows, "Every event in the next 60 days has one."));

export async function reports(o) {
  const title = h("h1", null, "Reports", h("small", null, o.name));
  if (o.type === "national") {
    const r = await rpc("national_report");
    return [title, panel("States", table([["State", (s) => h("strong", null, s.name)], ["Public", (s) => yes(s.status === "active")], ["Clubs", (s) => String(s.clubs)], ["Clubs with an admin", (s) => String(s.clubs_run)], ["State admins", (s) => String(s.admins)], ["Coming State events", (s) => String(s.events)], ["No Notice of Race", (s) => String(s.no_notice)], ["Season notices", (s) => String(s.season_notices)],
      ["Open", (s) => [s.members_open && "Members", s.results_open && "Results", s.email_on && "Email"].filter(Boolean).join(", ") || "Calendar only"]], r.states)), missing(r.no_notice)];
  }
  const seasons = await run(db.from("seasons").select("id,label,start_date,end_date").eq("org_id", o.type === "club" ? o.state_id : o.id).order("start_date", { ascending: false }));
  const season = seasons.find((s) => s.id === chosen) ?? seasons.find((s) => s.start_date <= today() && today() <= s.end_date) ?? seasons[0];
  if (!season) return [title, none("There is no season yet.")];
  const pick = h("select", { "aria-label": "Season", onchange: (e) => { chosen = e.target.value; refresh(); } }, seasons.map((s) => h("option", { value: s.id }, s.label))); pick.value = season.id;
  const events = panel("Events of the season", h("p", null, "Every event with its date, class, venue and notice, for an insurer or a committee. No names."), h("p", { class: "actions" }, h("button", { type: "button", class: "btn", onclick: async (e) => {
    const b = e.currentTarget; b.disabled = true;
    try { const rows = await rpc("event_report", { p_org_id: o.id, p_season_id: season.id }); saveFile(`events-${o.slug}-${season.label}.csv`, toCsv([["event", "Event"], ["start_date", "Starts"], ["end_date", "Ends"], ["classes", "Classes"], ["venue", "Venue"], ["host", "Host"], ["tier", "Level", , , (v) => TIER[v]], ["status", "Status", , , (v) => STATUS[v]], ["notice", "Notice of Race"], ["boats", "Boats in the results"]], rows)); } finally { b.disabled = false; }
  } }, "Download as CSV")));
  const at = (s) => `#/org/${o.id}/${s}`;
  if (o.type === "club") {
    const r = await rpc("club_report", { p_club_id: o.id, p_season_id: season.id }), sum = (k) => r.members.reduce((n, m) => n + m[k], 0);
    return [title, h("p", { class: "actions" }, pick),
      panel("Members", facts([["Approved", change(sum("active"), r.before), at("members")], ["Waiting for the State", sum("waiting")], ["Last season, not back yet", r.not_back], r.applications > 0 && ["Applications under way", r.applications, at("applications")]]),
        r.members.length > 0 && table([["Membership", (m) => words(m.type)], ["Approved", (m) => String(m.active)], ["Not marked as paid", (m) => String(m.unpaid)], ["Waiting", (m) => String(m.waiting)], ["Ended", (m) => String(m.lapsed)]], r.members)),
      panel("Details to complete", facts([["Members with no ARYA number", r.gaps.arya_no], ["No date of birth", r.gaps.dob], ["No email address", r.gaps.email], ["Emails that bounce", r.gaps.bounced], ["Boats", r.boats.all, at("boats")], ["Boats with no hull number", r.boats.no_hull]])),
      panel("Racing", facts([["Season notice published", r.season_notice ? "Yes" : "No", at("season-nor")], r.results_due != null && ["Finished events with no results, last 60 days", r.results_due, at("results")]])), missing(r.no_notice), events];
  }
  const r = await rpc("state_report", { p_state_id: o.id, p_season_id: season.id }), w = r.waiting;
  return [title, h("p", { class: "actions" }, pick),
    panel("The State", facts([["Members", change(r.people, r.people_before)], ["Members waiting up to a week", w.week, at("members")], ["One to two weeks", w.fortnight], ["Longer", w.longer], ["Results waiting for approval", r.results_waiting, at("approvals")], ["Open support tickets", `${r.tickets.open}${r.tickets.late ? `, ${r.tickets.late} overdue` : ""}`, "#/support"]])),
    panel("Clubs", h("p", null, "A member of two clubs counts in both."), table([["Club", (c) => h("strong", null, c.name)], ["Members", (c) => change(c.members, c.before)], ["Boats", (c) => String(c.boats)], ["Events", (c) => String(c.events)], ["Season notice", (c) => yes(c.season_notice)], ["Club admins", (c) => (c.admins ? String(c.admins) : badge("None", "b-provisional"))]], r.clubs, "No clubs yet.")),
    missing(r.no_notice), events];
}
