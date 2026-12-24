// A club's events as mySailingResults lists them: by month, coming events first. Read from there when someone looks. The Portal keeps no copy.
import { db, state, h, all, rpc, chips, badge, none, sys, sail } from "../lib.js";
import { msrId, openResults } from "./results.js";

const SITE = "https://mysailingresults.com", PAGE = 200, MONTH = new Intl.DateTimeFormat("en-AU", { month: "long", year: "numeric", timeZone: "UTC" });
const part = (d, o) => new Intl.DateTimeFormat("en-AU", { ...o, timeZone: "UTC" }).format(new Date(`${d}T00:00:00Z`));
let last = {};

/** Every event of one kind: upcoming, live or results. */
async function read(club, period) {
  const out = [];
  for (let page = 0; page < 10; page++) {
    const q = new URLSearchParams({ club_id: club, period, limit: PAGE, offset: page * PAGE, ...(period === "results" && { include: "winner" }) });
    const res = await fetch(`${SITE}/api/events.php?${q}`, { credentials: "omit", referrerPolicy: "no-referrer", signal: AbortSignal.timeout(15e3) }), body = await res.json();
    if (!body.ok || !Array.isArray(body.events)) throw new Error("Not in the expected form");
    out.push(...body.events); if (!body.hasMore) break;
  }
  return out.filter((e) => Number(e.clubId) === club).map((e) => ({ id: Number(e.id), name: String(e.title), day: String(e.startDate).slice(0, 10), time: String(e.startTime), code: state.classes.find((c) => c.code === e.classCode)?.code ?? "", type: e.type, venue: e.venueName, off: e.cancelled === true, late: e.postponed === true, moved: e.venueChanged === true, live: period === "live", done: period === "results", winner: [e.winners ?? []].flat().join(", "), races: Number(e.racesCompleted) || null }));
}
/** One answer serves the screen for five minutes. */
const ask = (club) => {
  if (last.club === club && Date.now() - last.at < 3e5) return last.answer;
  const answer = Promise.all(["live", "upcoming", "results"].map((p) => read(club, p))); last = { club, at: Date.now(), answer }; answer.catch(() => { last = {}; }); return answer;
};

export async function msrList(o) {
  const club = await rpc("msr_club_number", { p_club_id: o.id });
  if (!club) return none("Your club's number on mySailingResults is not set yet. A club admin adds it on the Data and keys screen.");
  const box = h("div", { class: "msrlist", role: "status" }, h("p", null, "Reading the events from mySailingResults.")), kept = await all(() => db.from("events").select("id,ext_id,results_url,msr_event_links(msr_event_id)").eq("org_id", o.id).neq("status", "withdrawn").order("id"));
  const ours = new Map(kept.flatMap((e) => [e.ext_id?.match(/^msr:(\d+)$/)?.[1], msrId(e.results_url), ...(e.msr_event_links ?? []).map((l) => l.msr_event_id)].filter(Boolean).map((n) => [Number(n), e.id])));
  ask(club).then(([live, next, done]) => draw(box, o, ours, [...live, ...next.filter((e) => !live.some((l) => l.id === e.id))], done), () => box.replaceChildren(h("p", { class: "notice" }, "mySailingResults did not answer. Try again in a few minutes.")));
  return box;
}

function draw(box, o, ours, next, done) {
  const out = h("div", { class: "msrmonths" }), kinds = h("span"), found = [...new Set([...next, ...done].map((e) => e.code))].sort((a, b) => state.classes.findIndex((c) => c.code === a) - state.classes.findIndex((c) => c.code === b)).filter(Boolean);
  let list = next.length ? next : done, only = "";
  const show = () => {
    const rows = list.filter((e) => !only || e.code === only).sort((a, b) => (a.day + a.time).localeCompare(b.day + b.time) * (list === done ? -1 : 1)), months = [...new Set(rows.map((e) => e.day.slice(0, 7)))];
    out.replaceChildren(...(months.length ? months.map((m, i) => h("details", { open: i === 0 }, h("summary", null, h("strong", null, MONTH.format(new Date(`${m}-01T00:00:00Z`))), sys(rows.filter((e) => e.day.startsWith(m)).length, "Events this month")), h("ul", null, rows.filter((e) => e.day.startsWith(m)).map((e) => line(o, e, ours.get(e.id)))))) : [none(list === done ? "No results yet." : "No coming events.")]));
  };
  const pick = chips("List", [["next", "Coming events", next.length], ["done", "Results", done.length]], (k) => { list = k === "done" ? done : next; show(); }); if (list === done) for (const [i, b] of [...pick.children].entries()) b.setAttribute("aria-pressed", String(i === 1));
  box.removeAttribute("role"); box.replaceChildren(h("div", { class: "pick" }, pick, found.length > 1 && chips("Class", [["", "All classes"], ...found.map((c) => [c, c, null, sail(c)])], (c) => { only = c; show(); })), out); show();
}

function line(o, e, here) {
  const to = e.done ? "results" : "event", text = e.done ? "Results" : "Details", there = `${SITE}/${to}/${e.id}`;
  return h("li", { class: e.off ? "off" : "" }, h("time", { datetime: e.day }, h("small", null, part(e.day, { weekday: "short" })), h("b", null, Number(e.day.slice(8))), h("small", null, part(e.day, { month: "short" }))),
    h("span", { class: "what" }, h("strong", null, e.name), h("small", null, e.venue)), h("span", { class: "kind" }, sail(e.code || undefined, e.code || undefined), h("small", null, e.type)),
    e.done && h("span", { class: "won" }, e.winner && h("span", null, h("small", null, "Winner"), h("b", null, e.winner)), e.races && h("span", null, h("small", null, "Races"), sys(e.races))),
    h("span", { class: "end" }, e.live && badge("Live", "good"), e.late && badge("Postponed", "b-postponed"), e.moved && badge("Venue changed"), e.off ? badge("Cancelled", "b-withdrawn") : here ? h("a", { class: "btn", href: `#/org/${o.id}/${to}/${here}`, "aria-label": `${text}, ${e.name}, ${e.day}` }, text) : openResults(there, "btn", text)));
}
