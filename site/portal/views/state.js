// Approvals, the State's club list, and key dates.
import { db, state, h, run, rpc, save, form, panel, table, action, modal, toast, badge, when, dates, words, refresh, org, isSystem, isNational, has, classOptions, classCodes, none, AppError } from "../lib.js";
import { clashList } from "./calendar.js";
import { decidesNor } from "./nor.js";

/** Asks for an optional comment, then runs the decision. */
function decide(label, title, work, kind) { return h("button", { type: "button", class: `btn ${kind ?? ""}`, onclick: () => { const b = modal(title, form([{ name: "note", label: "Comment", type: "textarea", rows: 3, max: 1000, wide: true, hint: "Goes in the email to the person who asked." }], null, { label, submit: async (v) => { await work(v.note); b.close(); toast("Done"); refresh(); } })); } }, label); }

export async function approvals(o) {
  const [apps, moves, asks, sent] = await Promise.all([o.type === "state" ? run(db.from("approvals").select("*").eq("to_org_id", o.id).eq("process_code", "NEW_CLUB").order("created_at", { ascending: false }).limit(50)) : [], o.type === "club" ? [] : run(db.from("event_reschedules").select("*,events(id,name,tier,state_id,org_id)").eq("status", "pending").order("created_at")),
    run(db.from("access_requests").select("*").in("status", ["pending", "cooling_off", "fallback", "blocked"]).order("created_at")), o.type === "club" ? [] : run(db.from("nors").select("id,version,submitted_at,events(id,name,tier,state_id,org_id,start_date,end_date)").eq("status", "submitted").order("submitted_at"))]);
  const mine = moves.filter((m) => (o.type === "national" ? m.events?.tier === "national" : m.events?.state_id === o.id && m.events.tier !== "national"));
  const papers = sent.filter((n) => n.events && decidesNor(n.events) && (o.type === "national" ? n.events.tier === "national" : n.events.state_id === o.id && n.events.tier !== "national"));
  const people = asks.filter((a) => (o.type === "club" ? a.club_id === o.id : o.type === "state" ? org(a.club_id)?.state_id === o.id : isSystem()));
  const waiting = apps.filter((a) => a.decision === "submitted"), boss = o.type === "state" && (has(o.id, "state_admin") || isSystem());
  const [settings] = o.type === "state" ? await run(db.from("state_calendar_settings").select("*").eq("org_id", o.id)) : [];
  return [h("h1", null, "Approvals", h("small", null, o.name)),
    o.type === "state" && panel("New clubs", table([["Club", (a) => h("span", null, h("strong", null, org(a.entity_id)?.name ?? "Club"), a.payload?.message && h("br"), a.payload?.message)], ["Asked by", (a) => a.payload?.applicant_email ?? words(a.payload?.source ?? "")], ["When", (a) => when(a.created_at)],
      ["", (a) => boss && h("span", { class: "actions" }, decide("Approve", `Approve ${org(a.entity_id)?.name}?`, (note) => rpc("decide_new_club", { p_approval_id: a.id, p_approve: true, p_comment: note }), "primary"), decide("Reject", `Reject ${org(a.entity_id)?.name}?`, (note) => rpc("decide_new_club", { p_approval_id: a.id, p_approve: false, p_comment: note })))]], waiting, "No new clubs are waiting.")),
    o.type !== "club" && panel("New event dates", settings?.auto_accept_days && h("p", null, `Dates are accepted after ${settings.auto_accept_days} days if nobody decides.`), mine.length ? mine.map((m) => h("div", { class: "decision" }, h("h3", null, h("a", { href: `#/org/${o.id}/event/${m.events.id}` }, m.events.name)), h("p", null, `From ${dates(m.from_start, m.from_end)}`, h("br"), `To ${dates(m.to_start, m.to_end)}`), m.reason && h("p", null, m.reason), m.clashes?.length > 0 && clashList(m.clashes),
      h("p", { class: "actions" }, decide("Accept", "Accept the new date?", (note) => rpc("decide_reschedule", { p_id: m.id, p_accept: true, p_note: note }), "primary"), decide("Reject", "Keep the original date?", (note) => rpc("decide_reschedule", { p_id: m.id, p_accept: false, p_note: note }))))) : none("No new dates are waiting.")),
    o.type !== "club" && panel("Notices of Race", table([["Event", (n) => h("a", { href: `#/org/${o.id}/nor/${n.events.id}` }, n.events.name)], ["Date", (n) => dates(n.events.start_date, n.events.end_date)], ["Host", (n) => org(n.events.org_id)?.name ?? ""], ["Version", (n) => String(n.version)], ["Sent", (n) => when(n.submitted_at)]], papers, "No Notices of Race are waiting.")),
    panel("Access to clubs", table([["Person", (a) => a.email], ["Club", (a) => org(a.club_id)?.name], ["Message", (a) => a.message ?? ""], ["Status", (a) => (a.status === "cooling_off" ? `Starts ${when(a.cooling_off_until)}` : a.status === "pending" ? "Waiting for a club admin" : "With the system admin")],
      ["", (a) => { const admin = has(a.club_id, "club_admin"), act = (label, p_action, opt) => action(label, async () => { await rpc("decide_access_request", { p_id: a.id, p_action }); toast("Done"); refresh(); }, opt);
        return h("span", { class: "actions" }, admin && a.status === "pending" && act("Approve", "approve", { kind: "primary", confirm: `Approve ${a.email}? Access starts after 72 hours, and the officials are told.` }), admin && ["pending", "cooling_off"].includes(a.status) && act("Block", "block", { confirm: `Block ${a.email}? The system admin then checks the request.` }), isSystem() && ["fallback", "blocked", "pending"].includes(a.status) && act("Grant access", "grant", { confirm: `Give ${a.email} club admin access to ${org(a.club_id)?.name}? Check who they are first.` })); }]], people, "Nobody is asking for access."))];
}

export async function clubs(o) {
  const list = state.orgs.filter((c) => c.type === "club" && (o.type === "national" || c.state_id === o.id)), boss = isSystem() || has(o.id, "state_admin");
  const status = (c, s, q) => action(words(s === "active" ? "Make active" : s === "lapsed" ? "Mark as lapsed" : "Suspend"), async () => { await save(db.from("orgs").update({ status: s }).eq("id", c.id)); toast("Saved"); dispatchEvent(new Event("rya:reload")); }, { confirm: q });
  const manage = (c) => { modal(c.name, h("div", null, h("p", null, `Status: ${words(c.status)}`), h("p", { class: "actions" }, c.status !== "active" && c.status !== "pending" && status(c, "active", `Make ${c.name} active?`), c.status === "active" && status(c, "lapsed", `Mark ${c.name} as lapsed? It stays in the list with a note.`), ["active", "lapsed"].includes(c.status) && status(c, "suspended", `Suspend ${c.name}? It leaves the public site and its keys stop working.`)))); };
  const body = h("div"), find = h("input", { type: "search", placeholder: "Name or suburb", "aria-label": "Find a club" });
  const draw = () => body.replaceChildren(table([["Club", (c) => h("a", { href: `#/org/${c.id}/details` }, c.name)], ...(o.type === "national" ? [["State", (c) => org(c.state_id)?.short_name]] : []), ["Status", (c) => badge(words(c.status), c.status === "active" ? "plain" : "b-provisional")], ["", (c) => boss && h("button", { type: "button", class: "btn", onclick: () => manage(c) }, "Change status")]], list.filter((c) => c.name.toLowerCase().includes(find.value.trim().toLowerCase())), "No clubs match."));
  find.addEventListener("input", draw); draw();
  return [h("h1", null, "Clubs", h("small", null, o.name)), h("p", null, `${list.filter((c) => c.status === "active").length} active clubs.`), h("p", null, find), body];
}

/** Days before an event for each reminder. A State without its own uses ARYA's. */
const REMINDERS = [["NOR_EARLY", "First notice, to the host and the State"], ["NOR_REQUEST", "Ask the host for the Notice of Race"], ["NOR_WARNING", "Warn the host and the State"], ["NOR_OVERDUE", "Late: the host, the State and ARYA are told, and the public page says so"], ["SI_DUE", "Ask the host for the sailing instructions"]];
export async function reminders(o) {
  const rows = await rpc("reminder_days", { p_org_id: o.id }), by = Object.fromEntries(rows.map((r) => [r.trigger_code, r])), own = rows.some((r) => r.own), now = Object.fromEntries(rows.map((r) => [r.trigger_code, r.active ? r.days : null]));
  return panel("Notice of Race reminders", h("p", null, `Days before each ${o.type === "national" ? "" : "State or Regional "}event starts. Empty turns a reminder off.${o.type === "state" && !own ? " These are ARYA's days, until you save your own." : ""}`),
    form(REMINDERS.map(([c, label]) => ({ name: c, label, type: "number", min: "1", maxValue: "180" })), now, { done: "Saved", submit: async (v) => { await run(db.from("event_trigger_rules").upsert(REMINDERS.map(([c]) => ({ org_id: o.id, trigger_code: c, days: v[c] ?? by[c].days, active: v[c] != null }))).select("trigger_code")); refresh(); },
      extra: o.type === "state" && own && action("Use ARYA's days", async () => { await run(db.from("event_trigger_rules").delete().eq("org_id", o.id).select("trigger_code")); toast("Saved"); refresh(); }) }));
}

export async function keyDates(o) {
  const [rows, [settings]] = await Promise.all([run(db.from("state_key_dates").select("*").eq("org_id", o.id).order("start_date")), run(db.from("state_calendar_settings").select("*").eq("org_id", o.id))]);
  const F = [{ name: "label", label: "Name", required: true, max: 120, wide: true }, { name: "start_date", label: "First day", type: "date", required: true }, { name: "end_date", label: "Last day", type: "date" }, { name: "kind", label: "Kind", type: "select", required: true, options: [["info", "For information"], ["closed", "Closed, warn clubs about events in it"]] }, { name: "class_ids", label: "Only for these classes", type: "checks", options: classOptions(), hint: "Leave all empty for every class." }];
  const open = (r) => { const fix = (v) => ({ ...v, end_date: v.end_date ?? v.start_date }), b = modal(r ? "Change key date" : "Add a key date", form(F, r ?? { kind: "info" }, { submit: async (v) => { await save(r ? db.from("state_key_dates").update(fix(v)).eq("id", r.id) : db.from("state_key_dates").insert({ ...fix(v), org_id: o.id })); b.close(); toast("Saved"); refresh(); }, extra: r && action("Delete", async () => { await save(db.from("state_key_dates").delete().eq("id", r.id)); b.close(); refresh(); }, { confirm: `Delete ${r.label}?` }) })); };
  return [h("h1", null, "Key dates", h("small", null, o.name)), h("p", null, "Holidays, meetings and closed periods. They show on the State page, and closed periods warn anyone who plans an event in them."),
    table([["Name", (r) => r.label], ["Date", (r) => dates(r.start_date, r.end_date)], ["Kind", (r) => (r.kind === "closed" ? "Closed" : "Information")], ["Classes", (r) => classCodes(r.class_ids) || "All"], ["", (r) => h("button", { type: "button", class: "btn", onclick: () => open(r) }, "Change")]], rows, "No key dates yet."),
    h("p", null, h("button", { type: "button", class: "btn primary", onclick: () => open() }, "Add a key date")),
    settings && (isSystem() || has(o.id, "state_admin")) && panel("New event dates", form([{ name: "auto_accept_days", label: "Accept a new date after this many days if nobody decides", type: "number", min: "1", maxValue: "90", hint: "Leave empty to always decide by hand." }], settings, { done: "Saved", submit: (v) => save(db.from("state_calendar_settings").update(v).eq("org_id", o.id)) })),
    await reminders(o)];
}
