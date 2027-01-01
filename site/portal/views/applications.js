// Applications to join, for the club that answers them and the State that sees them. The database decides who sees what.
import { h, rpc, form, panel, table, action, modal, toast, badge, date, today, when, refresh, none, has, words, head, sys } from "../lib.js";
import { money, FEE, renewal } from "./join.js";
import { matchText } from "./members.js";

const STATUS = { submitted: ["To answer", "b-provisional"], more_info: ["With the applicant", "b-postponed"], awaiting_payment: ["Waiting for payment", "b-postponed"], state_review: ["Rejected by the State", "b-withdrawn"], approved: ["Approved", "plain"], declined: ["Not accepted", "b-withdrawn"], withdrawn: ["Withdrawn", "b-withdrawn"], expired: ["Not paid in time", "b-withdrawn"] };
const EVENT = { submitted: "Sent by the applicant", approved: "Approved", asked: "Question to the applicant", removed: "Person taken off", declined: "Declined", withdrawn: "Withdrawn", accepted: "Asked to pay", paid: "Payment marked", state_approved: "Membership is active", expired: "Ended, not paid in time", ended: "Ended by the club" };
const SAID = { photos: "photos", boat_owner: "name as boat owner", marketing: "news", sms_urgent: "urgent text messages" };
const personName = (p) => `${p.given_name} ${p.family_name}`;

async function open(a, club) {
  // Only what is waiting for the club needs a check for people who are already recorded.
  const answers = club && a.status === "submitted", found = answers ? await rpc("application_matches", { p_id: a.id }) : {}, picks = new Map();
  const act = async (p_action, p_note) => { const said = await rpc("answer_application", { p_id: a.id, p_action, p_note: p_note ?? null, p_matches: Object.fromEntries([...picks].map(([k, s]) => [k, s.value]).filter(([, v]) => v)) });
    box.close(); toast(said === "accepted" ? "Approved. The applicant is asked to pay" : said === "counted" ? "Your approval counts. Another person needs to approve too" : "The applicant has been told"); refresh(); };
  const say = (title, label, work) => { const ask = modal(title, form([{ name: "note", label, type: "textarea", required: true, rows: 3, max: 900, wide: true, hint: "The applicant reads this." }], null, { label: "Send", submit: async (v) => { await work(v.note); ask.close(); } })); };
  const who = (p) => { const like = found[p.id];
    const pick = like && h("select", { "aria-label": `Is ${personName(p)} already recorded?` }, h("option", { value: "" }, "Choose who this is"), like.map((m) => h("option", { value: m.person_id }, `${[m.name, m.state_no, matchText(m), ...(m.clubs ?? [])].filter(Boolean).join(", ")} (same ${m.why})`)), h("option", { value: "new" }, "Someone new"));
    if (pick) picks.set(p.id, pick);
    return h("li", null, h("strong", null, personName(p)), p.removed && h("p", null, `Taken off: ${p.removed}`), h("p", null, [p.dob && `Born ${date(p.dob)}`, p.email, p.phone, p.address, p.arya_no && `ARYA ${p.arya_no}`, p.guardian_name && `Parent or guardian: ${[p.guardian_name, p.guardian_phone].filter(Boolean).join(", ")}`, p.home_club && `Home club: ${p.home_club}`].filter(Boolean).map((t, i) => [i > 0 && h("br"), t])),
      p.person_id && h("p", null, "Already has a sailing record."), like && h("div", { class: "notice" }, h("p", null, "Someone with matching details is already recorded. Choose them if it is the same person, so that each person has one record."), pick),
      answers && a.people.filter((x) => !x.removed).length > 1 && !p.removed && h("p", null, h("button", { type: "button", class: "linkish", onclick: () => say(`Take ${personName(p)} off`, "Why", async (p_note) => { await rpc("remove_applicant", { p_application_person_id: p.id, p_note }); box.close(); toast("Taken off. The total has changed"); refresh(); }) }, "Take this person off"))); };
  const yes = Object.entries(SAID).filter(([k]) => a.answers[k]).map(([, v]) => v);
  const renews = a.kind === "renewal", agreed = !renews || a.answers.policy;
  const box = modal(`${a.ref}, ${a.tier}`, h("div", null, h("p", { class: "tags" }, badge(...STATUS[a.status])),
    a.note && h("p", { class: "notice" }, a.note), h("ul", { class: "todo" }, a.people.map(who)),
    a.message && [h("h3", null, "Message"), h("p", null, a.message)],
    h("p", null, `${renews ? (a.answers.policy ? `A renewal for ${a.season}, sent from ${a.email}.` : `The club renewed this membership for ${a.season}.`) : `Applied from ${a.email} for ${a.season}.`} ${agreed ? "Agreed to the privacy policy, the club's rules and the member protection policy." : ""} ${renews ? "" : yes.length ? `Also said yes to ${yes.join(", ")}.` : "Said no to the optional choices."}`),
    h("p", null, h("strong", null, `Total ${money(a.total)}`), a.fees.length > 0 && `: ${a.fees.map((f) => `${FEE[f.kind].toLowerCase()} ${money(f.amount)}`).join(", ")}`),
    a.before.length > 0 && h("div", { class: "notice" }, h("p", null, h("strong", null, "Earlier applications")), a.before.map((b) => h("p", null, `${date(b.at)}, ${b.club}: ${STATUS[b.status][0].toLowerCase()}${b.note ? `, "${b.note}"` : ""}`))),
    answers && a.needed > 1 && h("p", null, `${a.yes} of ${a.needed} approvals so far.`),
    h("p", { class: "actions" }, answers && !a.mine && action("Approve", () => act("approve"), { kind: "primary" }), answers && a.mine && badge("You have approved"),
      answers && !renews && h("button", { type: "button", class: "btn", onclick: () => say("Ask the applicant", "Your question", (n) => act("ask", n)) }, "Ask a question"),
      club && ["submitted", "more_info", "awaiting_payment"].includes(a.status) && h("button", { type: "button", class: "btn", onclick: () => say("Decline", "Why the club says no", (n) => act("decline", n)) }, "Decline")),
    h("details", null, h("summary", null, "History"), h("ul", { class: "todo" }, (a.events ?? []).map((e) => h("li", null, `${when(e.at)}: ${EVENT[e.action]}${e.by && e.action !== "submitted" ? `, ${e.by}` : ""}`, e.note && h("p", null, e.note)))))));
}

// Last season's members who have not renewed. The club renews those who pay without signing in.
function renewals(o, r) {
  const open = (m) => { const box = modal(`Renew ${m.name}`, renewal({ ...r, people: r.left.filter((p) => p === m || p.type === "family" || p.family_name === m.family_name) }, [m.person_id], [{ name: "paid_on", label: "Paid on", type: "date", required: true, maxValue: today() }], { label: "Renew", submit: async (v) => {
    const said = await rpc("renew_for_members", { p_club_id: o.id, p_tier_id: v.tier, p_person_ids: v.people, p_paid_on: v.paid_on }); box.close(); toast(said === "approved" ? "Renewed" : "Payment marked. The State has rejected this membership"); refresh(); } })); };
  return panel(`Renewals for ${r.season}`, h("p", null, `${r.renewed} renewed, ${r.left.length} still to renew. The last day is ${date(r.lapses_on)}. The Portal reminds members by email. If someone paid you without signing in, renew them here.`),
    r.left.length > 0 && h("details", null, h("summary", null, `Still to renew (${r.left.length})`), table([["Name", (m) => h("strong", null, m.name)], ["Last season", (m) => words(m.type)], ["Email", (m) => (m.told ? "Yes" : badge("No email address", "b-postponed"))], ["", (m) => h("button", { type: "button", class: "btn", onclick: () => open(m) }, "Renew")]], r.left)));
}

export async function applications(o) {
  const club = o.type === "club", [rows, renew] = await Promise.all([rpc("application_list", { p_org_id: o.id }), club ? rpc("renewal_list", { p_club_id: o.id }) : null]), list = (...s) => rows.filter((a) => s.includes(a.status)), pays = club && has(o.id, "club_admin", "membership_secretary", "treasurer");
  const pay = (a) => { const box = modal(`Payment from ${a.name}`, h("div", null, h("p", null, `Check that ${money(a.total)} with the reference ${a.ref} is in the club's account. Marking it ${a.kind === "renewal" ? "renews the membership" : "makes the membership active"}.`), form([{ name: "p_paid_on", label: "Paid on", type: "date", required: true, maxValue: today() }], { p_paid_on: today() }, { label: "Mark as paid", submit: async (v) => { await rpc("mark_application_paid", { ...v, p_id: a.id }); box.close(); toast(a.kind === "renewal" ? "Payment marked" : "Paid"); refresh(); } }))); };
  const show = (list, more, blank) => table([["Name", (a) => h("span", null, h("strong", null, a.name), h("small", { class: "aft" }, sys(a.ref), a.kind === "renewal" && ", renewal"))], !club && ["Club", (a) => a.club], ["Membership", (a) => `${a.tier}, ${a.season}`], ...more, ["", (a) => h("span", { class: "actions" }, pays && a.status === "awaiting_payment" && h("button", { type: "button", class: "btn primary", onclick: () => pay(a) }, "Mark as paid"), a.people && action("Open", () => open(a, club)))]].filter(Boolean), list, blank);
  const status = ["Status", (a) => badge(...STATUS[a.status])], total = ["Total", (a) => sys(money(a.total))];
  const closed = list("approved", "declined", "withdrawn", "expired");
  return [head("Applications"), h("p", null, club ? "People who ask to join online. You approve, they pay by EFT, you mark the payment, and the membership is active." : "People who ask to join a club online. The club answers, and the membership is active once it is paid."),
    renew && renewals(o, renew),
    panel(club ? "To answer" : "With the club", show(list("submitted"), [["Sent", (a) => sys(when(a.submitted_at))], total, club && ["Approvals", (a) => (a.needed > 1 ? sys(`${a.yes} of ${a.needed}`) : "")]].filter(Boolean), "Nothing is waiting for the club.")),
    panel("Waiting for payment", show(list("awaiting_payment"), [total, ["Due", (a) => sys(date(a.due_on))]], "No payment is due.")),
    panel("With the applicant or the State", show(list("more_info", "state_review"), [status, ["Paid", (a) => (a.paid_on ? date(a.paid_on) : "No")]], "None.")),
    closed.length > 0 ? h("details", { class: "panel" }, h("summary", null, `Finished in the last 12 months (${closed.length})`), show(closed, [status, ["Finished", (a) => sys(when(a.closed_at))]])) : none("")].filter((x) => x && x.textContent !== "");
}
