// Statements of State fees: the State sends one to a club, the club pays by EFT, and the State marks it. The rules are in 20270112000100_reports.sql.
import { h, rpc, form, panel, table, action, modal, toast, badge, date, words, refresh, none, today, sys } from "../lib.js";
import { money } from "./join.js";
import { printed } from "./nor.js";
import { toCsv, saveFile } from "./lists.js";

const status = (s) => (s.status === "paid" ? badge(`Paid ${date(s.paid_on)}`) : s.status === "cancelled" ? badge("Cancelled", "b-withdrawn") : s.late ? badge("Overdue", "b-withdrawn") : badge("To pay", "b-provisional"));

async function show(s, mayMark) {
  const lines = await rpc("statement_lines", { p_id: s.id });
  const paper = () => h("div", { class: "paper statement" }, h("h1", null, `Statement ${s.ref}`), h("p", null, `From ${s.state} to ${s.club}, ${date(s.at)}. State fees for ${s.season}.`),
    s.status === "cancelled" && h("p", null, h("strong", null, "This statement is cancelled. Do not pay it.")),
    h("dl", { class: "pay" }, [["To pay", money(s.amount)], ["By", date(s.due_on)], ["Account name", s.eft.name], ["BSB", s.eft.bsb], ["Account number", s.eft.account], ["Reference", s.ref]].map(([k, v]) => h("div", null, h("dt", null, k), h("dd", null, v)))),
    s.status === "paid" && h("p", null, `Paid on ${date(s.paid_on)}.`), s.note && h("p", null, s.note),
    table([["Member", (l) => l.name], ["Membership", (l) => words(l.type)], ["Fee", (l) => (l.amount < 0 ? `Credit ${money(-l.amount)}` : money(l.amount))]], lines, "A cancelled statement covers nobody."));
  const box = modal(`Statement ${s.ref}`, h("div", null, paper(), h("p", { class: "actions" }, h("button", { type: "button", class: "btn", onclick: () => printed(paper()) }, "Print or save as PDF"),
    lines.length > 0 && h("button", { type: "button", class: "btn", onclick: () => saveFile(`${s.ref}.csv`, toCsv([["name", "Member"], ["type", "Membership"], ["amount", "Fee"]], lines)) }, "Download as CSV"),
    mayMark && s.status === "issued" && action("Cancel this statement", async () => { await rpc("cancel_statement", { p_id: s.id }); box.close(); toast("Cancelled. Its fees go on the next one"); refresh(); }, { confirm: `Cancel ${s.ref}? Tell ${s.club}, so that nobody pays it.` }),
    mayMark && s.status === "paid" && action("Mark as not paid", async () => { await rpc("mark_statement", { p_id: s.id, p_paid_on: null }); box.close(); refresh(); })),
    mayMark && s.status === "issued" && form([{ name: "p_paid_on", label: "The day the money arrived", type: "date", required: true, maxValue: today() }], { p_paid_on: today() }, { label: "Mark as paid", submit: async (v) => { await rpc("mark_statement", { p_id: s.id, ...v }); box.close(); toast("Marked as paid"); refresh(); } })));
}
const list = (rows, mayMark, club) => table([["Statement", (s) => h("button", { type: "button", class: "linkish", onclick: (e) => show(s, mayMark).catch((x) => toast(x.message)) }, sys(s.ref))], ...(club ? [] : [["Club", (s) => s.club]]), ["Amount", (s) => sys(money(s.amount))], ["Pay by", (s) => date(s.due_on)], ["Status", status]], rows, "No statements yet.");

export async function clubStatements(o, season) {
  return panel("Statements from the State", list(await rpc("statement_list", { p_org_id: o.id, p_season_id: season.id }), false, true));
}
export async function statements(o, season, admin, settings) {
  const [rows, due] = await Promise.all([rpc("statement_list", { p_org_id: o.id, p_season_id: season.id }), rpc("statements_due", { p_state_id: o.id, p_season_id: season.id })]);
  const month = new Date(Date.parse(today()) + 30 * 864e5).toISOString().slice(0, 10), ready = !!settings?.eft_account, open = rows.filter((s) => s.status === "issued").reduce((n, s) => n + Number(s.amount), 0);
  const send = (d) => { const box = modal(`Statement for ${d.club}`, h("div", null, h("p", null, `${money(d.amount)} for ${d.people} ${d.people === 1 ? "member" : "members"}. The club's admins and treasurer are told.`), form([{ name: "p_due_on", label: "Pay by", type: "date", required: true, min: today() }, { name: "p_note", label: "Note on the statement", type: "textarea", rows: 2, max: 500, wide: true }], { p_due_on: month },
    { label: "Send the statement", submit: async (v) => { await rpc("issue_statement", { p_club_id: d.club_id, p_season_id: season.id, ...v }); box.close(); toast("Statement sent"); refresh(); } }))); };
  return [panel("Statements to clubs", h("p", null, "A statement covers the fees that are not on one yet. A fee that goes away later comes off the next one."),
      !ready && admin && h("p", { class: "notice" }, "Enter the State's bank account below first."),
      due.length ? table([["Club", (d) => h("strong", null, d.club)], ["New members", (d) => sys(d.people)], ["Not on a statement yet", (d) => sys(money(d.amount))], ["", (d) => admin && ready && d.amount > 0 && h("button", { type: "button", class: "btn", onclick: () => send(d) }, "Write a statement")]], due) : none("Every fee is on a statement."),
      h("h3", null, "Sent"), rows.length > 0 && h("p", null, "Still to come: ", sys(money(open)), "."), list(rows, admin)),
    admin && panel("Bank account for State fees", h("p", null, "Clubs see this on their statements. State admins get an email when it changes."), form([{ name: "eft_name", label: "Account name", required: true, max: 80 }, { name: "eft_bsb", label: "BSB", required: true, max: 7 }, { name: "eft_account", label: "Account number", required: true, max: 14 }], settings,
      { label: "Save bank account", done: "Saved", submit: async (v) => { await rpc("save_membership_settings", { p_org_id: o.id, p_settings: v }); refresh(); } }))];
}
