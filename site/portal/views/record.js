// My sailing record: a member's own details, boats and privacy choices, and the same for a parent. See 1000_my_record.sql.
import { h, state, rpc, form, panel, table, action, modal, toast, badge, date, today, words, refresh, none, base, head } from "../lib.js";
import { REG, HRN, FACTS } from "./boats.js";
import { KIND, cardBadge } from "./cards.js";

const LABEL = { given_name: "Given name", family_name: "Family name", dob: "Date of birth", email: "Email", phone: "Phone", address: "Address", arya_no: "ARYA number", guardian_name: "Parent or guardian", guardian_email: "Parent or guardian's email", guardian_phone: "Parent or guardian's phone",
  class: "Class", hrn: "Hull number", sail_no: "Sail number", name: "Boat name", model: "Design or model", colour: "Hull colour" };
/** Old and new values, one line each. */
export const changesText = (changes, old) => (changes.gone ? "No longer the member's boat" : Object.entries(changes).map(([k, v], i) => { const say = (x) => (x == null ? "empty" : k === "dob" ? date(x) : x);
  return [i > 0 && h("br"), `${LABEL[k] ?? words(k)}: ${old ? `${say(old[k])} to ` : ""}`, h("strong", null, say(v))]; }));

const WHO = [{ name: "given_name", label: "Given name", required: true, max: 80, autocomplete: "given-name" }, { name: "family_name", label: "Family name", required: true, max: 80, autocomplete: "family-name" }, { name: "dob", label: "Date of birth", type: "date", min: "1900-01-02", maxValue: today() }];
const PARENT = [{ name: "guardian_name", label: "Parent or guardian", required: true, max: 160 }, { name: "guardian_email", label: "Parent or guardian's email", type: "email", required: true, max: 200, hint: "Whoever signs in with this email sees this record." }, { name: "guardian_phone", label: "Parent or guardian's phone", type: "tel", max: 30 }];
const MEMBER = { pending: ["Not active yet", "b-provisional"], returned: ["Not active. Contact your State", "b-postponed"], active: ["Active", "plain"], lapsed: ["Ended", "b-withdrawn"] };
const NAMES = [["full", "Full name"], ["initial", "Initial and family name"], ["hidden", "Name withheld, sail number only"]];
const CONSENTS = [["photos", "Photos may be used by the club and the State"], ["boat_owner", "Show the name as the owner of the boats"], ["marketing", "Send news from the club and the State"], ["sms_urgent", "Send a text message for urgent changes, such as a cancelled event"]];

function details(r) {
  const feed = r.members_in === "feed";
  const said = { saved: "Saved", same: "Nothing changed", asked: feed ? `Sent to ${r.club}` : `Sent to ${r.state} to check`, both: `Saved. ${r.state} checks the name or date of birth` };
  return [h("h3", null, "Details"),
    h("p", null, feed ? `${r.club} keeps its members in its own system, so a change here goes to the club first.` : r.confirmed ? `Changes apply straight away, except a name or date of birth, which ${r.state} checks first.` : "Changes apply straight away, and your club can see them."),
    form([...WHO, { name: "email", label: "Email", type: "email", max: 200, hint: r.speaks === "self" ? `Where your club writes to you. You still sign in with ${state.user.email}.` : null }, { name: "phone", label: "Phone", type: "tel", max: 30, autocomplete: "tel" }, { name: "address", label: "Address", max: 300, wide: true, autocomplete: "street-address" }, ...(r.minor ? PARENT : [])],
      r.details, { label: feed ? "Send to the club" : "Save details", submit: async (v) => { toast(said[await rpc("save_my_details", { p_state_member_id: r.state_member_id, p_details: v })]); refresh(); } })];
}

function boats(r) {
  const feed = r.boats_in === "feed", send = async (box, id, boat, gone) => { const s = await rpc("save_my_boat", { p_state_member_id: r.state_member_id, p_club_boat_id: id, p_boat: boat, p_gone: gone ?? false }); box.close();
    toast({ saved: "Saved", same: "Nothing changed", asked: `Sent to ${r.club}`, waiting: "This hull has another owner, who is asked to agree" }[s]); refresh(); };
  const edit = (b) => {
    const fields = [{ name: "class", label: "Class", type: "select", required: true, blank: "Choose a class", options: state.classes.filter((c) => c.active || c.code === b?.class).map((c) => [c.code, c.name]), disabled: b?.checked }, { ...HRN, disabled: b?.checked, hint: b?.checked ? "Checked by the class association." : HRN.hint },
      { name: "sail_no", label: "Sail number", max: 12, disabled: b?.personal_no || b?.checked, hint: b?.personal_no ? "An ARYA personal number. Ask your club to change it." : b?.checked ? "Checked by the class association." : null }, ...FACTS];
    const box = modal(b ? [b.class, b.sail_no].filter(Boolean).join(" ") : "Add a boat", h("div", null, b?.note && h("p", { class: "notice" }, h("strong", null, "The class association sent this back: "), b.note), feed && h("p", { class: "notice" }, `${r.club} keeps its boats in its own system, so this goes to the club first.`),
      form(fields, b, { label: feed ? "Send to the club" : b ? "Save" : "Add boat", submit: (v) => send(box, b?.club_boat_id ?? null, v),
        extra: b && action("No longer mine", () => send(box, b.club_boat_id, {}, true), { confirm: "Take this boat off your record? Use this when you have sold it or given it away." }) })));
  };
  const answer = (c, yes) => async () => { await rpc("decide_owner", { p_claim_id: c.claim_id, p_agree: yes }); toast(yes ? "The boat has its new owner" : "Refused"); refresh(); };
  return [h("h3", null, "Boats"),
    ...r.boats.flatMap((b) => b.claims.map((c) => h("div", { class: "notice" }, h("p", null, h("strong", null, `Has ${[b.class, b.sail_no].filter(Boolean).join(" ")} changed hands?`), ` ${c.club} has recorded one of its members as the new owner.`),
      h("p", { class: "actions" }, action("Yes, it has a new owner", answer(c, true), { kind: "primary", confirm: "Agree? The boat leaves this record." }), action("No, it is still ours", answer(c, false)))))),
    table([["Sail number", (b) => h("strong", null, b.sail_no ?? "None")], ["Class", (b) => b.class], ["Hull number", (b) => b.hrn ?? ""], ["Boat", (b) => [b.name, b.model, b.colour].filter(Boolean).join(", ")], ["Status", (b) => h("span", null, badge(...REG[b.registration]), b.note && h("small", { class: "aft" }, b.note))],
      ["", (b) => b.club_boat_id && b.registration !== "retired" && h("button", { type: "button", class: "btn", onclick: () => edit(b) }, "Change boat")]], r.boats, "No boats yet."),
    h("p", { class: "actions" }, h("button", { type: "button", class: "btn", onclick: () => edit() }, "Add a boat"))];
}

function privacy(r) {
  const now = (k) => r.consents[k]?.given ?? false, args = { p_state_member_id: r.state_member_id }, policy = h("a", { href: `${base}/${r.state_slug}/privacy/`, target: "_blank", rel: "noopener" }, `Read the ${r.state} privacy policy`);
  return [h("h3", null, "Privacy"),
    form([{ name: "mode", label: "Name in public results", type: "select", required: true, options: NAMES }], { mode: r.name_mode ?? (r.minor ? "initial" : "full") }, { label: "Save name choice", submit: async (v) => { await rpc("set_my_name_mode", { ...args, p_mode: v.mode }); toast("Saved"); refresh(); } }),
    r.policy ? form([h("p", null, policy), { name: "policy", label: r.speaks === "self" ? "I have read the privacy policy" : "I have read the privacy policy for them", type: "checkbox", required: true, disabled: now("policy") }, ...CONSENTS.map(([name, label]) => ({ name, label, type: "checkbox" }))],
      Object.fromEntries(["policy", ...CONSENTS.map(([k]) => k)].map((k) => [k, now(k)])), { label: "Save choices", submit: async (v) => { for (const [k, given] of Object.entries(v)) if (given !== (r.consents[k]?.given ?? null)) await rpc("record_consent", { ...args, p_kind: k, p_given: given }); toast("Saved"); refresh(); } })
      : h("p", null, `${r.state} has not published its privacy policy yet. The other choices open when it does.`)];
}

const requests = (r) => r.requests.length > 0 && [h("h3", null, "Changes you asked for"), table([["Change", (q) => h("span", null, changesText(q.changes))], ["With", (q) => q.org], ["Status", (q) => h("span", null, badge(...{ waiting: ["Waiting", "b-provisional"], done: ["Done", "plain"], refused: ["Not made", "b-postponed"] }[q.status]), q.note && h("small", { class: "aft" }, q.note))]], r.requests)];

function findMine(r) {
  const waiting = r.asked?.status === "waiting";
  return panel(r.records.length ? "Your own record" : "Find your record",
    waiting ? h("p", { class: "notice" }, `${r.asked.club} has your request. You get an email when it answers.`) : h("p", null, `No single member has the email ${r.email}. This happens when a family shares an email, or your club has a different one. Ask your club to match you.`),
    r.asked?.status === "refused" && h("p", { class: "notice" }, `${r.asked.club} could not match you to a member. Talk to the club, or ask again with your full name.`),
    !waiting && form([{ name: "p_club_id", label: "Your club", type: "select", required: true, blank: "Choose a club", options: r.clubs }, { name: "p_name", label: "Your full name", required: true, max: 160, autocomplete: "name" }, { name: "p_message", label: "Anything that helps the club", type: "textarea", rows: 2, max: 500, wide: true }], null,
      { label: "Ask the club", submit: async (v) => { await rpc("ask_for_my_record", v); toast("Sent to your club"); refresh(); } }));
}

export async function record() {
  const [r, cards] = await Promise.all([rpc("my_record"), rpc("my_cards")]), heading = head("My sailing record");
  if (!r.clubs.length) return [heading, none("Member records are not open in your State yet.")];
  return [heading, !r.has_own && findMine(r), ...r.records.map((m) => panel(`${m.details.given_name} ${m.details.family_name}`,
    h("p", null, m.speaks === "guardian" && "You are the parent or guardian. ", [m.club, m.state, m.state_no && `State number ${m.state_no}`, m.arya_no && `ARYA number ${m.arya_no}`].filter(Boolean).join(", "), "."),
    requests(m), details(m), boats(m), h("h3", null, "Memberships"),
    table([["Club", (x) => x.club], ["Season", (x) => x.season], ["Membership", (x) => words(x.type)], ["Paid", (x) => (x.paid ? "Yes" : "No")], ["Status", (x) => badge(...MEMBER[x.status])]], m.memberships, "No memberships."), ((mine) => mine.length > 0 && [h("h3", null, "Cards"), table([["Date", (c) => date(c.date)], ["Event", (c) => c.event], ["Race", (c) => `R${c.race}`], ["Card", (c) => KIND[c.kind]], ["Penalty", (c) => (c.taken == null ? "Not known yet" : c.taken ? "Taken" : "Not taken")], ["Status", (c) => [cardBadge(c), c.reason && h("small", { class: "aft" }, c.reason)]]], mine)])(cards.filter((c) => c.person_id === m.person_id)), privacy(m)))];
}
