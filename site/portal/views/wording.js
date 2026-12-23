// The words of the emails a club or a State sends. The rules are in 20261228000100_email_wording.sql.
import { h, rpc, form, panel, table, action, modal, toast, badge, refresh, none } from "../lib.js";

const SOURCE = { standard: ["Standard", "plain"], state: ["The State's", "b-provisional"], own: ["Your own", "b-postponed"] };
const tag = (f) => `{{${f}}}`;
const fill = (text, sample) => String(text ?? "").replace(/\{\{(\w+)\}\}/g, (all, k) => sample[k] ?? all);

export async function wording(o) {
  const { emails, sample, feed } = await rpc("email_wording_list", { p_org_id: o.id }), club = o.type === "club";
  const open = (e) => {
    const preview = h("div", { class: "preview", "aria-live": "polite" });
    let last;   // the box where a word goes: the one the person was in
    const word = (f) => h("button", { type: "button", class: "btn", "aria-label": `Add ${f.replaceAll("_", " ")}`, onclick: () => { const at = last ?? el.querySelector("[name=p_body]"); at.setRangeText(tag(f), at.selectionStart, at.selectionEnd, "end"); at.focus(); at.dispatchEvent(new Event("input", { bubbles: true })); } }, tag(f));
    const el = form([{ name: "p_subject", label: "Subject", required: true, max: 200, wide: true }, { name: "p_body", label: "Text", type: "textarea", required: true, rows: 9, max: 5000, wide: true, hint: `The Portal fills in the words in brackets.${e.needs.length ? ` Keep ${e.needs.map(tag).join(", ")}.` : ""} An empty line starts a new paragraph.` },
      h("p", { class: "words" }, "Add: ", e.fields.map(word))], { p_subject: e.subject, p_body: e.body }, { submit: async (v) => { await rpc("save_email_wording", { p_org_id: o.id, p_code: e.code, ...v }); box.close(); toast("Saved. New emails use these words"); refresh(); },
      extra: [action("Send me a test", async () => { const to = await rpc("test_email_wording", { p_org_id: o.id, p_code: e.code, ...el.read() }); toast(to ? `Test on its way to ${to}` : "Email is not switched on. The test is in the Email log"); }),
        e.own && action(club ? "Remove our wording" : "Use the standard wording", async () => { await rpc("save_email_wording", { p_org_id: o.id, p_code: e.code }); box.close(); toast("Removed"); refresh(); }, { confirm: `New emails will say: ${fill(e.back.subject, sample)}` })],
      change: (v) => preview.replaceChildren(h("p", null, h("strong", null, fill(v.p_subject, sample))), h("p", null, fill(v.p_body, sample))) });
    el.addEventListener("focusin", (x) => { if (x.target.matches("input, textarea")) last = x.target; });
    const box = modal(e.name, h("div", null, h("p", null, `Goes to: ${e.about}`), el, h("h3", null, "How it looks, with made-up details"), preview,
      h("p", null, "The Portal adds a button, your name and a link to the privacy policy."), e.own && h("details", null, h("summary", null, "Without your own wording"), h("div", { class: "preview" }, h("p", null, h("strong", null, e.back.subject)), h("p", null, e.back.body)))));
  };
  const areas = [...new Set(emails.map((e) => e.area))];
  return [h("h1", null, "Email wording", h("small", null, o.name)),
    h("p", null, club ? "The emails the Portal sends for your club. Without your own wording, an email uses the State's, or the standard one." : "The emails the Portal sends in your State. Clubs use your wording unless they write their own."),
    feed && h("p", { class: "notice" }, "Your members are kept in the club's own system, so the Portal does not send these emails for you."),
    areas.length ? areas.map((a) => panel(a, table([["Email", (e) => h("span", null, h("strong", null, e.name), h("small", null, h("br"), e.about))], ["Subject", (e) => e.subject],
      ["Wording", (e) => h("span", null, badge(...SOURCE[e.own ? "own" : e.source]), e.clubs?.length > 0 && h("small", null, h("br"), `Own wording: ${e.clubs.join(", ")}`))],
      ["", (e) => h("button", { type: "button", class: "btn", onclick: () => open(e) }, "Change")]], emails.filter((e) => e.area === a)))) : none("There are no emails to change.")];
}
