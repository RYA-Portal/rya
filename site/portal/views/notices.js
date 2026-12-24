// Writing to a club's members, a State's clubs or a class's owners. The rules are in 20270110000100_notices.sql.
import { h, rpc, has, form, panel, table, action, modal, confirmBox, toast, badge, when, refresh, words, classOptions, state } from "../lib.js";

export const maySend = (o) => has(o.id, "club_admin", "state_admin", "class_registrar");
const TYPES = [["senior", "Senior"], ["junior", "Junior"], ["family", "Family"], ["social", "Social"], ["life", "Life"], ["affiliate", "Affiliate"]];
const AUDIENCE = { members: "Members", clubs: "Clubs and their admins", owners: "Boat owners" };
const people = (n) => `${n} ${n === 1 ? "person" : "people"}`;

export async function notices(o) {
  const [rows, sends] = await Promise.all([rpc("notice_list", { p_org_id: o.id }), rpc("sends_email", { p_org_id: o.id })]), count = h("p", { class: "notice", "aria-live": "polite" }), only = o.type === "club" ? "members" : o.type === "class" ? "owners" : null;
  const args = (v) => { const audience = only ?? v.audience, narrow = audience !== "clubs"; return { p_org_id: o.id, p_audience: audience, p_types: narrow ? v.types ?? [] : [], p_class_id: narrow ? v.class_id ?? null : null }; };
  const who = (n) => [AUDIENCE[n.audience], n.types.length ? n.types.map(words).join(", ") : null, state.classes.find((c) => c.id === n.class_id)?.code].filter(Boolean).join(", ");
  let asked = 0, last;
  const el = form([
    !only && { name: "audience", label: "Send to", type: "select", required: true, options: [["clubs", AUDIENCE.clubs], ["members", "Members of clubs in the State"]] },
    { name: "types", label: "Kinds of membership", type: "checks", options: TYPES, hint: "Choose none to write to all of them." },
    o.type !== "class" && { name: "class_id", label: "Only owners of this class", type: "select", blank: "Any class, or no boat", options: classOptions() },
    { name: "subject", label: "Subject", required: true, max: 150, wide: true },
    { name: "body", label: "Text", type: "textarea", required: true, rows: 10, max: 5000, wide: true, hint: "Plain text. An empty line starts a new paragraph." }, h("div", { class: "wide" }, count)], null, {
    label: "Send the notice",
    change: async (v, f) => {
      const a = args(v), key = JSON.stringify(a); if (key === last) return; last = key;
      for (const n of ["types", "class_id"]) { const box = f.querySelector(`[name=${n}]`)?.closest(".field"); if (box) box.hidden = a.p_audience === "clubs"; }
      const me = ++asked;
      try { const n = await rpc("notice_count", a); if (me === asked) count.textContent = n ? `Goes to ${people(n)}.${n > 500 ? " A second admin has to agree before it is sent." : ""}` : "Nobody would get this. A member needs an approved membership and an email address, and must not have stopped notices."; }
      catch (e) { if (me === asked) count.textContent = e.message; }
    },
    submit: async (v) => {
      const n = await rpc("notice_count", args(v));
      if (n && !(await confirmBox(`Send "${v.subject}" to ${people(n)}? It cannot be called back.`, "Send it"))) return;
      const done = await rpc("send_notice", { ...args(v), p_subject: v.subject, p_body: v.body });
      toast(done.status === "waiting" ? "Saved. It goes out when a second admin agrees" : `On its way to ${people(done.count)}`); refresh();
    },
    extra: action("Send me a test", async () => { const v = el.read(), to = await rpc("test_notice", { p_org_id: o.id, p_subject: v.subject, p_body: v.body }); toast(to ? `Test on its way to ${to}` : "Email is not switched on. The test is in your Inbox"); }),
  });
  const open = (n) => { const b = modal(n.subject, h("div", null, h("p", null, `${who(n)}. Written by ${n.by ?? "someone who has left"}, ${when(n.at)}.`), h("pre", { class: "mail" }, n.body),
    n.status === "waiting" && h("p", { class: "actions" }, !n.mine && action("Agree and send", async () => { const c = await rpc("decide_notice", { p_id: n.id, p_send: true }); b.close(); toast(`On its way to ${people(c)}`); refresh(); }, { kind: "primary" }),
      action(n.mine ? "Take it back" : "Do not send", async () => { await rpc("decide_notice", { p_id: n.id, p_send: false }); b.close(); toast("It will not be sent"); refresh(); })))); };
  const how = (n) => (n.status === "waiting" ? badge("Waits for a second admin", "b-provisional") : n.status === "refused" ? "Not sent" : [`${n.gone} of ${n.recipients} ${sends ? "sent" : "written"}`, n.waiting > 0 && `${n.waiting} still to go`, n.failed > 0 && `${n.failed} not delivered`].filter(Boolean).join(", "));
  return [h("h1", null, "Notices", h("small", null, o.name)),
    h("p", null, "For news about racing, meetings and membership. You can send two in 7 days. Replies go to the contact email in Details, and everyone can stop notices with a link in the email."),
    !sends && h("p", { class: "notice" }, "Email is switched off. A notice goes to the Inbox of people who have an account, and nobody gets an email."),
    panel("Write a notice", el),
    panel("Sent notices", table([["When", (n) => when(n.at)], ["Subject", (n) => h("button", { type: "button", class: "linkish", onclick: () => open(n) }, n.subject)], ["To", who], ["Sent", how]], rows, "No notices yet."))];
}
