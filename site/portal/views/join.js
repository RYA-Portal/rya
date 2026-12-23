// Joining a club: the application form, and the person's own applications. The rules are in 20261224000100_join.sql.
import { h, state, rpc, form, panel, table, action, toast, badge, date, today, refresh, go, none, base, AppError } from "../lib.js";

export const money = (n) => `$${Number(n ?? 0).toFixed(2).replace(/\.00$/, "")}`;
export const FEE = { joining: "Joining fee", club: "Club fee", state: "State fee" };
const STATUS = { draft: ["Not sent yet", "b-provisional"], submitted: ["With the club", "b-provisional"], more_info: ["The club has a question", "b-postponed"], awaiting_payment: ["Approved, please pay", "b-postponed"], state_review: ["Paid, with the State", "b-provisional"],
  approved: ["You are a member", "plain"], declined: ["Not accepted", "b-withdrawn"], withdrawn: ["Withdrawn", "b-withdrawn"], expired: ["Ended, not paid in time", "b-withdrawn"] };
const minor = (dob) => { if (!dob) return false; const t = today(); return dob > `${t.slice(0, 4) - 18}${t.slice(4)}`; };
const fullName = (p) => [p.given_name, p.family_name].filter(Boolean).join(" ");

// ------------------------------------------------------------ my applications
export async function join(clubId, appId) {
  const mine = await rpc("my_applications");
  if (clubId) return apply(clubId, mine.find((a) => a.id === appId), appId);
  const clubs = await rpc("clubs_to_join");
  const card = (a) => panel(`${a.club}, ${a.season}`,
    h("p", { class: "tags" }, badge(...STATUS[a.status])),
    h("p", null, `${a.tier} for ${a.people.filter((p) => !p.removed).map(fullName).filter(Boolean).join(", ") || "nobody yet"}. ${a.status === "draft" ? "" : `Reference ${a.ref}.`}`),
    a.people.filter((p) => p.removed).map((p) => h("p", { class: "notice" }, `${a.club} took ${fullName(p)} off this application: ${p.removed}`)),
    a.note && ["more_info", "declined"].includes(a.status) && h("p", { class: "notice" }, h("strong", null, `${a.club}: `), a.note),
    a.returned && h("p", { class: "notice" }, `${a.state} has asked ${a.club} to fix something. The club contacts you if it needs you.`),
    a.pay && [h("p", null, `Pay ${money(a.total)} by EFT by ${date(a.due_on)}. Use the reference, so the club can find your payment. After that date the application ends.`),
      h("dl", { class: "pay" }, [["Account name", a.pay.name], ["BSB", a.pay.bsb], ["Account number", a.pay.account], ["Reference", a.ref], ["Amount", money(a.total)]].map(([k, v]) => h("div", null, h("dt", null, k), h("dd", null, v))))],
    a.status === "submitted" && h("p", null, `${a.club} looks at it next. You pay nothing until the club approves it.`),
    a.status === "state_review" && !a.returned && h("p", null, `${a.club} has your payment. ${a.state} approves next, and you get an email.`),
    a.status === "approved" && h("p", null, h("a", { href: "#/record" }, "Open My sailing record")),
    ["draft", "submitted", "more_info", "awaiting_payment"].includes(a.status) && h("p", { class: "actions" },
      a.status !== "awaiting_payment" && h("a", { class: `btn ${a.status === "submitted" ? "" : "primary"}`, href: `#/join/${a.club_id}/${a.id}` }, { draft: "Continue", more_info: "Answer and send again" }[a.status] ?? "Change"),
      action(a.status === "draft" ? "Delete draft" : "Withdraw", async () => { await rpc("withdraw_application", { p_id: a.id }); toast(a.status === "draft" ? "Draft deleted" : "Application withdrawn"); refresh(); }, { confirm: a.status === "draft" ? "Delete this draft?" : `Withdraw your application to ${a.club}? You can apply again later.` })));
  return [h("h1", null, "Join a club"), mine.map(card),
    panel(mine.length ? "Apply to another club" : "Clubs that take applications here", table([["Club", (c) => h("strong", null, c.name)], ["State", (c) => c.state], ["", (c) => h("a", { class: "btn", href: `#/join/${c.club_id}` }, "Apply")]], clubs, "No club takes applications here yet. Ask your club how to join."),
      h("p", null, "Is your club not listed? It has its own form. Look for it on ", h("a", { href: `${base}/` }, "the club's page"), "."))];
}

// ------------------------------------------------------------ the form
const NAMES = [{ name: "given_name", label: "Given name", required: true, max: 80, autocomplete: "given-name" }, { name: "family_name", label: "Family name", required: true, max: 80, autocomplete: "family-name" }, { name: "dob", label: "Date of birth", type: "date", required: true, min: "1900-01-02", maxValue: today() }];
const REACH = [{ name: "email", label: "Email", type: "email", max: 200 }, { name: "phone", label: "Phone", type: "tel", max: 30, autocomplete: "tel" }, { name: "address", label: "Address", max: 300, wide: true, autocomplete: "street-address" }, { name: "arya_no", label: "ARYA number", max: 20, hint: "If you have one." }];
const GUARDIAN = [{ name: "guardian_name", label: "Parent or guardian", max: 160, hint: "The person who signs in here." }, { name: "guardian_phone", label: "Parent or guardian's phone", type: "tel", max: 30 }];
const show = (el, name, on) => { const f = el.querySelector(`[name=${name}]`)?.closest(".field"); if (f) f.hidden = !on; };

async function apply(clubId, a, wanted) {
  const info = await rpc("join_info", { p_club_id: clubId });
  if (!info) return [h("h1", null, "Join a club"), none("This club is not listed.")];
  const heading = h("h1", null, `Join ${info.club}`), back = h("p", null, h("a", { href: "#/join" }, "See your applications"));
  if (info.closed) return [heading, h("p", { class: "notice" }, `${info.closed}. Contact the club to join.`), back];
  if (!info.tiers.length) return [heading, h("p", { class: "notice" }, "The club has not set up its memberships yet. Contact the club to join."), back];
  if (wanted && !a || a && !["draft", "submitted", "more_info"].includes(a.status)) return [heading, h("p", null, "This application can no longer be changed."), back];

  const seasons = new Set(info.tiers.map((t) => t.season)), tierOf = (id) => info.tiers.find((t) => t.id === id);
  const price = (t) => Number(t.quote.joining) + Number(t.quote.club) + Number(t.quote.state), cost = h("div", { class: "cost", "aria-live": "polite" });
  const people = h("div"), list = [];
  const top = form([{ name: "tier_id", label: "Membership", type: "select", required: true, wide: true, options: info.tiers.map((t) => [t.id, `${t.name}${seasons.size > 1 ? `, ${t.season}` : ""}, ${money(price(t))}${t.type === "family" ? " and a State fee for each other person" : ""}`]) }], { tier_id: tierOf(a?.tier_id)?.id ?? info.tiers[0].id }, { change: () => redraw() });
  const tier = () => tierOf(top.read().tier_id);

  function person(v = {}) {
    const known = info.mine.find((m) => m.person_id === v.person_id);
    const el = form([...NAMES.map((f) => ({ ...f, disabled: !!known && !!known[f.name] })), ...REACH.map((f) => ({ ...f, disabled: f.name === "arya_no" && !!known?.arya_no })), { name: "home_club_id", label: "Your home club", type: "select", blank: "Choose a club", options: info.clubs, hint: "The club you belong to first." }, ...GUARDIAN], known ? { ...v, ...known } : { ...(!list.length && { email: state.user.email }), ...v }, { change: () => redraw() });
    const head = h("h2"), who = info.mine.length > 0 && h("select", { "aria-label": "Who is this?", onchange: () => { const m = info.mine.find((x) => x.person_id === who.value), next = person(m ?? {}); swap(entry, next); } }, h("option", { value: "" }, "Someone without a sailing record"), info.mine.map((m) => h("option", { value: m.person_id }, `${fullName(m)}${m.speaks === "guardian" ? ", as parent or guardian" : ""}`)));
    if (who) who.value = known?.person_id ?? "";
    const remove = h("button", { type: "button", class: "btn", onclick: () => { list.splice(list.indexOf(entry), 1); redraw(); } }, "Remove this person");
    const entry = { el, head, remove, box: h("section", { class: "panel" }, head, who && h("p", { class: "field" }, who), el, h("p", { class: "actions" }, remove)), read: () => ({ ...(known ?? {}), ...el.read(), person_id: known?.person_id ?? null }) };
    return entry;
  }
  const swap = (old, next) => { list.splice(list.indexOf(old), 1, next); redraw(); };
  const add = h("p", { class: "actions" }, h("button", { type: "button", class: "btn", onclick: () => { list.push(person({ family_name: list[0]?.read().family_name })); redraw(); list.at(-1).el.querySelector("input")?.focus(); } }, "Add a family member"));

  function redraw() {
    const t = tier(), family = t.type === "family", shown = family ? list : list.slice(0, 1);
    if ([...people.children].some((c, i) => c !== shown[i]?.box) || people.children.length !== shown.length) people.replaceChildren(...shown.map((p) => p.box));
    shown.forEach((p, i) => { const v = p.read(), young = minor(v.dob);
      p.head.textContent = family ? (i ? `Person ${i + 1}` : "First person") : "Who is joining"; p.remove.hidden = !i;
      for (const f of ["guardian_name", "guardian_phone"]) show(p.el, f, young && !i); show(p.el, "email", !young); show(p.el, "home_club_id", t.type === "affiliate"); });
    add.hidden = !family || list.length >= 8;
    const n = shown.length, rows = [[FEE.joining, t.quote.joining], [FEE.club, t.quote.club], [n > 1 ? `State fee, ${n} people` : FEE.state, t.quote.state * n]].filter(([, x]) => Number(x) > 0);
    cost.replaceChildren(h("h2", null, `Total ${money(rows.reduce((s, [, x]) => s + Number(x), 0))}`), t.description ? h("p", null, t.description) : "", h("dl", { class: "pay" }, rows.map(([k, x]) => h("div", null, h("dt", null, k), h("dd", null, money(x))))),
      h("p", null, `You pay nothing now. Once ${info.club} approves, you pay by EFT.${t.quote.part ? " This is the price for part of the season." : ""}${n ? ` Anyone who already pays the State fee this season does not pay it again.` : ""}`));
  }
  const link = (url, text) => (url ? h("a", { href: url, target: "_blank", rel: "noopener" }, text) : text);
  const agree = form([h("p", { class: "links" }, link(`${base}/${info.state_slug}/privacy/`, "Privacy policy"), info.rules_url && link(info.rules_url, "Club constitution and rules"), info.protection_url && link(info.protection_url, "Member protection policy")),
    { name: "policy", label: "I have read the privacy policy", type: "checkbox", required: true }, { name: "club_rules", label: `I agree to follow the constitution and rules of ${info.club}`, type: "checkbox", required: true }, { name: "member_protection", label: "I agree to follow the member protection policy of my State", type: "checkbox", required: true },
    { name: "photos", label: "Photos may be used by the club and the State", type: "checkbox" }, { name: "boat_owner", label: "Show the name as the owner of the boats", type: "checkbox" }, { name: "marketing", label: "Send news from the club and the State", type: "checkbox" }, { name: "sms_urgent", label: "Send a text message for urgent changes, such as a cancelled event", type: "checkbox" }], a?.answers);
  agree.classList.add("one");
  const words = form([{ name: "message", label: "Message to the club", type: "textarea", rows: 3, max: 1000, wide: true, hint: "Such as the boats you sail, or a club you belonged to before." }], a);

  const start = a?.people.length ? a.people : [info.mine.find((m) => m.speaks === "self") ?? {}];
  list.push(...start.map((p) => person(p))); redraw();

  const send = async (p_submit) => {
    const t = tier(), shown = t.type === "family" ? list : list.slice(0, 1);
    if (p_submit) { for (const f of [top, ...shown.map((p) => p.el), words, agree]) if (!f.reportValidity()) return; if (t.type === "family" && shown.length < 2) throw new AppError("Add the other members of the family first."); }
    await rpc("save_application", { p_id: a?.id ?? null, p_club_id: clubId, p_submit, p_application: { ...top.read(), ...words.read(), answers: agree.read(), people: shown.map((p) => p.read()) } });
    toast(p_submit ? `Sent to ${info.club}` : "Draft saved. It is kept for 30 days."); go("/join");
  };
  return [heading, a?.status === "more_info" && h("p", { class: "notice" }, h("strong", null, `${info.club} asks: `), a.note), top, people, add, panel("Before you send", words, agree), h("section", { class: "panel" }, cost,
    h("p", { class: "actions" }, action(a && a.status !== "draft" ? "Send again" : "Send application", () => send(true), { kind: "primary" }), (!a || a.status === "draft") && action("Save and finish later", () => send(false)))), back];
}
