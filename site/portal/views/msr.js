// Regional, State and National events on mySailingResults, beside the calendar here. The matching is in 20270114000100_msr_state_events.sql.
import { db, h, run, rpc, form, panel, table, action, modal, toast, badge, when, date, dates, refresh, today, TIER, head, right, sys, sail } from "../lib.js";

const MODE = [["match", "Compare it with our calendar", "What is missing here is listed below, for you to add."], ["add", "Take our calendar from there", "Missing events are added every day, and follow their dates there."], ["off", "Do not read it", "Nothing is compared or added."]];
const THERE = { postponed: ["Postponed there", "b-postponed"], cancelled: ["Cancelled there", "b-withdrawn"], gone: ["No longer there", "b-withdrawn"] };
const link = (f) => h("a", { href: `https://mysailingresults.com/${f.results ? "results" : "event"}/${f.id}`, rel: "noopener" }, f.title);

export async function msrCalendar(o) {
  const { settings: set, rows, may } = await rpc("msr_calendar", { p_org_id: o.id }), mode = set?.mode ?? "off";
  const decide = (f, what, done, event) => async () => { await rpc("decide_msr_event", { p_id: f.id, p_do: what, p_event_id: event ?? null }); toast(done); refresh(); };
  const free = rows.filter((f) => !f.event && !f.left_out && !["cancelled", "gone"].includes(f.status)), coming = free.filter((f) => f.end_date >= today()), past = free.filter((f) => f.end_date < today()), out = rows.filter((f) => f.left_out);
  const differs = (f) => { const e = f.event; if (!e || e.status === "withdrawn") return null; if (f.status !== "on" && e.status !== "postponed" && f.end_date >= today()) return THERE[f.status][0]; return e.start_date !== f.start_date || e.end_date !== f.end_date ? `${dates(f.start_date, f.end_date)} there` : null; };
  const same = async (f) => {
    let q = db.from("events").select("id,name,start_date").neq("status", "withdrawn").gte("start_date", `${+f.start_date.slice(0, 4) - 1}-07-01`).lte("start_date", `${+f.start_date.slice(0, 4) + 1}-06-30`).order("start_date").limit(1000);
    q = o.type === "national" ? q.eq("tier", "national") : q.eq("state_id", o.id).in("tier", ["state", "regional"]);
    const taken = new Set(rows.map((r) => r.event?.id)), list = (await run(q)).filter((e) => !taken.has(e.id));
    const box = modal("Which event is it?", list.length ? form([{ name: "event", label: "Event on this calendar", type: "select", required: true, wide: true, options: list.map((e) => [e.id, `${date(e.start_date)}, ${e.name}`]) }], null, { label: "It is this one", submit: async (v) => { box.close(); await decide(f, "same", "Matched", v.event)(); } }) : h("p", null, "Every event on this calendar is matched already."));
  };
  const cols = [["Date", (f) => dates(f.start_date, f.end_date)], ["Event", (f) => h("span", null, link(f), h("small", { class: "aft" }, [f.club, o.type === "national" && f.region].filter(Boolean).join(", ")))], ["Level", (f) => TIER[f.tier]], ["Class", (f) => (f.class ? h("span", { class: "iw" }, sail(f.class), f.class) : "")]];
  const missing = (list) => table([...cols, ["", (f) => may && h("span", { class: "actions" }, action("Add", decide(f, "add", "Added to the calendar"), { kind: "primary" }), h("button", { type: "button", class: "btn", onclick: () => same(f) }, "It is here already"), action("Leave out", decide(f, "out", "Left out")))]], list);
  const addAll = (list) => may && list.length > 1 && h("p", { class: "actions" }, action(`Add all ${list.length}`, async () => { for (const f of list) await rpc("decide_msr_event", { p_id: f.id, p_do: "add", p_event_id: null }); toast(`${list.length} events added`); refresh(); }, { confirm: `Add these ${list.length} events to the calendar? The public site shows them within an hour or so.` }));
  const odd = rows.filter(differs), matched = rows.filter((f) => f.event);
  return [head("mySailingResults"), h("p", null, `${o.type === "national" ? "National" : "Regional and State"} events there and here. An event that is in both shows once on the calendar.`),
    may && panel("How the list is used", form([{ name: "mode", label: "Their list of events", type: "choice", options: MODE }, { name: "results", label: "Also read the results of these events", type: "checkbox", hint: "They wait in Approvals before they are final or count in a ranking. Results the host has entered here are never replaced." }], { mode, results: set?.results ?? true }, { done: "Saved", submit: async (v) => { await rpc("set_msr_calendar", { p_org_id: o.id, p_mode: v.mode, p_results: v.results }); refresh(); },
      extra: mode !== "off" && action("Read it now", async () => { await rpc("read_msr_calendar", { p_org_id: o.id }); toast("It is read within the hour"); refresh(); }) }), h("p", null, set?.last_read_at ? ["Last read ", sys(when(set.last_read_at)), "."] : mode === "off" ? "Not read." : "Not read yet. It is read within the hour.")),
    odd.length > 0 && panel("Different there", h("p", null, "Change the event here if they are right."), table([["Here", (f) => h("a", { href: `#/org/${o.id}/event/${f.event.id}` }, f.event.name)], ["Date here", (f) => dates(f.event.start_date, f.event.end_date)], ["There", (f) => h("span", null, link(f), h("small", { class: "aft" }, differs(f)))]], odd)),
    mode !== "off" && panel("Not on this calendar", coming.length ? [missing(coming), addAll(coming)] : h("p", null, "Every coming event there is on this calendar.")),
    past.length > 0 && h("details", null, h("summary", null, `Past events not on this calendar (${past.length})`), h("p", null, "Add one to have its results here, so it can count in a ranking."), missing(past), addAll(past)),
    out.length > 0 && h("details", null, h("summary", null, `Left out (${out.length})`), table([...cols, ["", (f) => may && action("Put back", decide(f, "back", "Put back"))]], out)),
    matched.length > 0 && h("details", null, h("summary", null, `Matched (${matched.length})`), table([["Date", (f) => dates(f.event.start_date, f.event.end_date)], ["Here", (f) => h("a", { href: `#/org/${o.id}/event/${f.event.id}` }, f.event.name)], ["There", (f) => h("span", null, link(f), " ", THERE[f.status] && badge(...THERE[f.status]))], ["Results", (f) => (f.results ? "Yes" : "")], ["", (f) => may && f.event.source !== "msr" && action("Not the same", decide(f, "back", "No longer matched"))]], matched)),
  ];
}
