// The Notice of Race of one event: the form for the host, and the check by the State or ARYA.
import { db, h, run, rpc, form, panel, table, action, modal, toast, when, dates, badge, go, refresh, base, isSystem, isNational, has, AppError, sys, head } from "../lib.js";
import { norPaper, norDates, norDays, norTemplate } from "../../assets/nor.js";

const STATUS = { draft: "Draft", submitted: "Being checked", returned: "Sent back", published: "Published", replaced: "Replaced" };
export const norBadge = (s) => badge(STATUS[s], s === "returned" ? "b-postponed" : s === "submitted" ? "b-provisional" : "plain");
/** These mirror app.can_write_nor and app.can_decide_nor in the database, which has the final say. */
const above = (e) => isSystem() || (e.tier === "national" ? isNational("arya_admin", "arya_events") : has(e.state_id, "state_admin", "regatta_officer"));
export const writesNor = (e) => above(e) || has(e.org_id, "club_admin", "race_officer", "class_registrar");
export const decidesNor = (e) => e.tier !== "club" && (above(e) || isNational("arya_admin", "arya_events"));
const paper = (f, d) => norPaper(f, d, h, `${base}/assets/arya-logo.png`);
/** Prints the document on its own, without the Portal around it. */
export function printed(node) {
  const copy = h("div", { class: "printing" }, node); document.body.append(copy);
  addEventListener("afterprint", () => copy.remove(), { once: true }); (copy.querySelector("img")?.decode() ?? Promise.resolve()).catch(() => {}).then(() => print());
}
const printer = (f, d) => h("button", { type: "button", class: "btn", onclick: () => printed(paper(f, d())) }, "Print or save as PDF");

/** The sailing instructions, and a Notice of Race that was made before the Portal had them. */
function papers(e) {
  const mine = e.tier === "club" ? writesNor(e) : decidesNor(e);
  return panel("Papers on the web", form([{ name: "si_url", label: "Sailing instructions", type: "url", max: 500, wide: true, placeholder: "https://", hint: "The address of the page or PDF. It shows on the event's page." },
    mine && { name: "nor_url", label: "Notice of Race made somewhere else", type: "url", max: 500, wide: true, placeholder: "https://", hint: e.tier === "club" ? "Only if this event's notice was not made here." : "Only if this event's notice was not made here, such as one already on ARYA's website. It confirms the event and stops the reminders." }], e,
    { done: "Saved", submit: async (v) => { await rpc("set_event_papers", { p_event_id: e.id, p_si_url: v.si_url, p_nor_url: mine ? v.nor_url : e.nor_url }); refresh(); } }));
}

const TIMES = ["reg_from", "reg_to", "measure_from", "measure_to", "briefing", "first", "last"], YES = [["yes", "Yes"], ["no", "No"]];
/** The questions of ARYA's Notice of Race form. The event's name, dates, State, club and class come from the calendar. */
function fields(f, second) {
  const a = norTemplate(f).answers, pick = (name, label, extra) => ({ name, label, type: "select", needed: true, blank: "Choose one", options: Object.entries(a[name]).map(([k, v]) => [k, v[0].toUpperCase() + v.slice(1)]), ...extra }), days = norDays(f);
  const area = (name, label, hint, max = 1000, rows = 2) => ({ name, label, type: "textarea", rows, max, wide: true, needed: name !== "notes", hint });
  const time = (name, label, hint) => ({ name, label, type: "time", needed: true, hint });
  return [h("h2", null, "The event"), { name: "ranking", label: "Is this a ranking event?", type: "select", needed: true, blank: "Choose one", options: YES },
    h("h2", null, "Event organiser"), { name: "contact_name", label: "Name", needed: true, max: 120, hint: "Ask first: the name is on the public page." }, { name: "contact_email", label: "Email", type: "email", needed: true, max: 254 }, { name: "contact_phone", label: "Phone", type: "tel", needed: true, max: 40 },
    { name: "contact_public", label: "They agree to show this email address and phone number to the public", type: "checkbox", hint: "Without this, only the State and ARYA see them." },
    h("h2", null, "Entry"), pick("entry_method", "How to enter", { wide: true }), { name: "entry_site", label: "Website to enter at", max: 300, wide: true, hint: "Needed for online entry." },
    { name: "entry_closes", label: "Entries close", type: "date", needed: true, maxValue: f.end_date }, time("entry_closes_time", "At"), { name: "entry_final", label: "No entries after", type: "date", needed: true, maxValue: f.end_date }, time("entry_final_time", "At"),
    pick("late_entry", "Late entries", { wide: true }),
    h("h2", null, "Fees"), { name: "fee", label: "Entry fee, in dollars", type: "number", min: "0", maxValue: "9999", needed: true }, { name: "late_fee", label: "Late fee, in dollars", type: "number", min: "0", maxValue: "9999", hint: "Needed if you take late entries. It can be 0." },
    pick("other_fees", "Other fees", { wide: true }), area("payment", "How to pay", "Give the BSB and account number if people pay by bank transfer. This is public."),
    ...days.flatMap((d, i) => [h("h2", null, days.length > 1 ? `Day ${i + 1}, ${norDates({ start_date: d, end_date: d })}` : "On the day"),
      ...(i ? [] : [time("d0_reg_from", "Registration starts"), time("d0_reg_to", "Registration ends"), time("d0_measure_from", "Measurement starts"), time("d0_measure_to", "Measurement ends")]),
      time(`d${i}_briefing`, "Briefing"), time(`d${i}_first`, "Warning signal for the first race"), time(`d${i}_last`, "No heat starts after")]),
    h("h2", null, "Racing"), pick("scoring", "Scoring system"), pick("arbitration", "Use arbitration for protests?", { options: YES }),
    h("h2", null, "Venue and prizes"), area("venue_detail", "Detailed venue location", "The address, and a GPS position or map reference.", 1000, 3), pick("launching", "Launching"), pick("catering", "Catering"),
    area("presentation", "Presentation time and details", null, 500), area("prizes", "Prizes"), area("notes", "Any other notes", "Shown at the end, under Notes.", 4000, 5),
    second && h("h2", null, "This version"), second && { name: "changed", label: "What has changed", type: "textarea", rows: 2, max: 1000, wide: true, needed: true, hint: "Shown on the public page." }];
}
const flat = (d) => ({ ...d, contact_public: d?.contact_public === "yes", ...Object.fromEntries((d?.days ?? []).flatMap((x, i) => TIMES.map((t) => [`d${i}_${t}`, x[t]]))) });
function pack(v, n) {
  const { changed = null, ...d } = v;
  const days = Array.from({ length: n }, (_, i) => Object.fromEntries(TIMES.map((t) => { const k = `d${i}_${t}`, x = d[k]; delete d[k]; return [t, x]; }).filter(([, x]) => x)));
  return { details: { ...d, contact_public: d.contact_public ? "yes" : null, days }, changed };
}

export async function nor(o, id) {
  const [[e], rows, { approver, ...f }] = await Promise.all([run(db.from("events").select("*,venues(name,address),schedules(status)").eq("id", id)), run(db.from("nors").select("*").eq("event_id", id).order("version", { ascending: false })), rpc("nor_facts", { p_event_id: id })]);
  if (!e) throw new AppError("This event was not found, or your access does not open it.");
  const open = rows.find((n) => ["draft", "submitted", "returned"].includes(n.status)), out = rows.find((n) => n.status === "published"), here = `/org/${o.id}/nor/${id}`;
  const over = ["withdrawn", "completed"].includes(e.status), write = writesNor(e) && !over, starting = new URLSearchParams(location.hash.split("?")[1]).has("new");
  const direct = !approver || approver.id === e.org_id, who = approver?.name, forArya = ["state", "regional"].includes(e.tier);
  const editing = write && open?.status !== "submitted" && (open || !out || starting);
  const top = [head("Notice of Race", h("strong", null, e.name), h("p", null, `${dates(e.start_date, e.end_date)}${f.venue ? `, ${f.venue}` : ""}. Host: ${f.host}. `, h("a", { href: `#/org/${o.id}/event/${id}` }, "Open the event"))),
    out && h("p", null, `Version ${out.version} is published. `, h("a", { href: `${base}/events/${id}/nor/` }, "See the public page"), h("small", null, " A new version shows there within an hour or so.")),
    out && forArya && (out.to_arya_at ? h("p", null, "Sent to ARYA ", sys(when(out.to_arya_at)), ".") : h("p", { class: "notice" }, "Not sent to ARYA yet. ", decidesNor(e) && action("Send to ARYA", async () => { await rpc("send_nor_to_arya", { p_nor_id: out.id }); toast("Sent to ARYA"); refresh(); })))];
  if (open?.status === "returned") top.push(h("p", { class: "notice" }, h("strong", null, "Sent back: "), open.comment));
  if (e.nor_url && !out) top.push(h("p", { class: "notice" }, "This event's Notice of Race was made somewhere else. ", h("a", { href: e.nor_url, rel: "noopener" }, "Open it")));
  if (e.status === "reschedule_pending") top.push(h("p", { class: "notice" }, "A new date is waiting for a decision. The Notice of Race can go on after that."));

  let body;
  if (editing) {
    const n = norDays(f).length, first = { entry_site: e.entry_url, venue_detail: [f.venue, f.address].filter(Boolean).join("\n") }, answers = () => pack(el.read(), n);
    const store = () => { const p = answers(); return rpc("save_nor", { p_event_id: id, p_details: p.details, p_changed: p.changed }); };
    const el = form(fields(f, !!out), { ...flat((open ?? out)?.details ?? first), changed: open?.changed }, { label: "Save draft", submit: async () => { await store(); toast("Draft saved"); go(here); },
      extra: [action(direct ? "Publish" : `Send to ${who}`, async () => {
        if (!el.reportValidity()) return;
        const done = await rpc("submit_nor", { p_nor_id: await store() }); toast(done === "published" ? "Published" : "Sent"); go(here);
      }), h("button", { type: "button", class: "btn", onclick: () => { modal("Preview", h("div", null, h("p", { class: "actions" }, printer(f, () => answers().details)), paper(f, answers().details))); } }, "Preview"),
      open && action("Delete draft", async () => { await rpc("delete_nor", { p_nor_id: open.id }); toast("Draft deleted"); go(here); }, { confirm: "Delete this draft? What is published stays as it is." })] });
    body = [h("p", null, `Your answers go into the ${norTemplate(f).name}. The event's name, dates, State, club and class come from the calendar. `, direct ? "It is public as soon as you publish it." : `${who} checks it before it is public${forArya ? " and goes to ARYA" : ""}.`), el];
  } else if (open) {
    const decide = decidesNor(e) && open.status === "submitted", yes = forArya ? "Approve and send to ARYA" : "Approve";
    const back = () => { const b = modal("Send it back", form([{ name: "note", label: "What needs to change", type: "textarea", rows: 4, max: 1000, wide: true, required: true, hint: "Goes in the email to the host." }], null, { label: "Send back", submit: async (v) => { await rpc("decide_nor", { p_nor_id: open.id, p_approve: false, p_comment: v.note }); b.close(); toast("Sent back"); refresh(); } })); };
    body = panel(`Version ${open.version}`, h("p", null, norBadge(open.status), open.submitted_at && [" Sent ", sys(when(open.submitted_at)), `. ${who} checks it.`]), open.changed && h("p", null, h("strong", null, "What has changed: "), open.changed),
      h("p", { class: "actions" }, decide && action(yes, async () => { await rpc("decide_nor", { p_nor_id: open.id, p_approve: true }); toast("Published"); refresh(); }, { kind: "primary", confirm: `Approve the Notice of Race for ${e.name}? It becomes public, the event is confirmed${forArya ? ", and it goes to ARYA by email" : ""}.` }), decide && h("button", { type: "button", class: "btn", onclick: back }, "Send back"),
        write && open.status === "submitted" && action("Take it back", async () => { await rpc("take_back_nor", { p_nor_id: open.id }); toast("You can change it again"); refresh(); }), printer(f, () => open.details)),
      paper(f, open.details));
  } else if (out) body = panel(`Version ${out.version}`, h("p", { class: "actions" }, write && h("a", { class: "btn", href: `#${here}?new` }, "Write a new version"), printer(out.facts, () => out.details)), paper(out.facts, out.details));
  else body = h("p", { class: "empty" }, "No Notice of Race yet.");
  return [...top, body, write && papers(e), rows.length > 1 && h("details", null, h("summary", null, "Versions"), table([["Version", (n) => sys(n.version)], ["Status", (n) => norBadge(n.status)], ["Published", (n) => sys(when(n.published_at))], ["What changed", (n) => n.changed ?? ""]], rows))];
}
