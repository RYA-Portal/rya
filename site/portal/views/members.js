// A club's members, and the State's approvals and duplicates. The database decides who sees whom: see 0700_members.sql.
import { db, h, run, rpc, all, form, panel, table, action, modal, toast, badge, date, today, words, refresh, org, has, keepsMembers, none, when } from "../lib.js";
import { changesText } from "./record.js";
import { downloadButton, uploadList, recentUploads } from "./lists.js";

export const members = (o) => (o.type === "state" ? stateMembers(o) : clubMembers(o));

const TYPES = ["senior", "junior", "family", "social", "life", "affiliate"].map((t) => [t, words(t)]);
const STATUS = { pending: ["Waiting for the State", "b-provisional"], returned: ["Sent back", "b-postponed"], active: ["Approved", "plain"], lapsed: ["Ended", "b-withdrawn"] };
const shown = (s) => badge(...STATUS[s]);
const seasonsOf = (stateId) => run(db.from("seasons").select("id,label,start_date,end_date").eq("org_id", stateId).order("start_date", { ascending: false }));
const isOpen = async (stateId) => (await run(db.from("feature_flags").select("enabled").eq("key", "members").eq("scope_org_id", stateId)))[0]?.enabled ?? false;
const under18 = (dob, season) => !!dob && !!season && dob > `${season.start_date.slice(0, 4) - 18}${season.start_date.slice(4)}`;
/** What the State still needs to know about someone. */
const missing = (m, season) => [!m.dob && "date of birth", !m.email && "email", !m.phone && "phone", !m.arya_no && "ARYA number", (m.type === "junior" || under18(m.dob, season)) && !(m.guardian_name && m.guardian_email) && "parent or guardian"].filter(Boolean);
const missingText = (list) => { const t = list.join(", "); return t && t.charAt(0).toUpperCase() + t.slice(1); };

// ------------------------------------------------------------ what members ask for
/** Changes that a club makes in its own system, or that the State decides. */
function askedPanel(rows, theState) {
  const answer = async (r, p_ok, p_note) => { await rpc("decide_change", { p_id: r.request_id, p_ok, p_note: p_note ?? null }); toast(p_ok ? "Done" : "The member has been told"); refresh(); };
  const refuse = (r) => { const box = modal("Do not make this change", form([{ name: "note", label: "Why", type: "textarea", required: true, rows: 3, max: 500, wide: true, hint: "Goes in an email to the member." }], null, { label: "Tell the member", submit: async (v) => { await answer(r, false, v.note); box.close(); } })); };
  return rows.length > 0 && panel("Changes members ask for", h("p", null, theState ? "These members are confirmed, so the State checks a new name or date of birth." : "Make these changes in your club's own system. A change of details closes by itself once your system sends it."),
    table([["Member", (r) => h("span", null, h("strong", null, r.member), h("small", null, h("br"), [r.member_no, theState && r.club].filter(Boolean).join(", ")))], ["Change", (r) => h("span", null, r.boat && [r.boat, h("br")], changesText(r.changes, r.old))], ["Asked", (r) => when(r.asked_at)],
      ["", (r) => h("span", { class: "actions" }, action(theState ? "Make the change" : "Done in our system", () => answer(r, true), { kind: "primary" }), h("button", { type: "button", class: "btn", onclick: () => refuse(r) }, "Refuse"))]], rows));
}
/** People whose email did not lead to one member. The club says who they are. */
function matchPanel(rows, list) {
  const people = list.filter((m) => m.keeps_details && m.status !== "lapsed"), tidy = (s) => s.trim().toLowerCase();
  const row = (r) => { const pick = h("select", { "aria-label": `Member for ${r.name}` }, h("option", { value: "" }, "Choose the member"), people.map((m) => h("option", { value: m.state_member_id }, m.name))); pick.value = people.find((m) => tidy(m.name) === tidy(r.name))?.state_member_id ?? "";
    const decide = async (id) => { await rpc("decide_record_request", { p_id: r.id, p_state_member_id: id }); toast(id ? "They can see their record" : "They have been told"); refresh(); };
    return { r, pick, yes: action("Open their record", async () => { if (!pick.value) return toast("Choose the member first"); await decide(pick.value); }, { kind: "primary" }), no: action("Not a member", () => decide(null), { confirm: `Tell ${r.name} that the club could not match them?` }) }; };
  return rows.length > 0 && panel("People asking to see their record", h("p", null, "Their email is shared or is not on a member's record. Make sure you know who is asking, because they will see and change that member's details."),
    table([["Name", (x) => h("span", null, h("strong", null, x.r.name), h("small", null, h("br"), x.r.email))], ["Message", (x) => x.r.message ?? ""], ["Member", (x) => x.pick], ["", (x) => h("span", { class: "actions" }, x.yes, x.no)]], rows.map(row)));
}
/** What changed in a member's details, with a way back. */
async function history(m, mayRestore) {
  const [rows, [link]] = await Promise.all([rpc("member_history", { p_membership_id: m.membership_id }), run(db.from("state_members").select("people(auth_user_id)").eq("id", m.state_member_id))]);
  const box = modal(`Changes to ${m.name}`, h("div", null, table([["When", (c) => when(c.at)], ["Who", (c) => c.who], ["Change", (c) => h("span", null, changesText(c.new, c.old))],
    ["", (c) => mayRestore && action("Put back", async () => { await rpc("restore_change", { p_membership_id: m.membership_id, p_change_id: c.change_id }); box.close(); toast("Old details are back"); refresh(); }, { confirm: "Put the old details of this change back?" })]], rows, "No changes yet."),
    link?.people?.auth_user_id && h("p", { class: "actions" }, action("Stop this sign-in", async () => { await rpc("disconnect_record", { p_state_member_id: m.state_member_id }); box.close(); toast("They no longer see this record"); }, { confirm: "Use this when the wrong person sees this record. If their email is still on the record, change that first, or they get back in." }))));
}

// ------------------------------------------------------------ a club's list
const WHO = [{ name: "given_name", label: "Given name", required: true, max: 80 }, { name: "family_name", label: "Family name", required: true, max: 80 }, { name: "dob", label: "Date of birth", type: "date", min: "1900-01-02", maxValue: today() }, { name: "arya_no", label: "ARYA number", max: 20 }];
const CONTACT = [{ name: "email", label: "Email", type: "email", max: 200 }, { name: "phone", label: "Phone", type: "tel", max: 30 }, { name: "address", label: "Address", max: 300, wide: true },
  { name: "guardian_name", label: "Parent or guardian", max: 160, hint: "Needed for anyone under 18." }, { name: "guardian_email", label: "Parent or guardian's email", type: "email", max: 200 }, { name: "guardian_phone", label: "Parent or guardian's phone", type: "tel", max: 30 }];
const OURS = [{ name: "type", label: "Membership", type: "select", required: true, options: TYPES }, { name: "ext_id", label: "Your member number", max: 60 }, { name: "paid", label: "Paid", type: "checkbox" }, { name: "paid_on", label: "Paid on", type: "date" }];
const locked = (fields, off) => fields.map((f) => ({ ...f, disabled: off, required: f.required && !off }));

let chosen;  // the season stays put while the person moves between clubs
async function clubMembers(o) {
  const [seasons, open, [config], returned] = await Promise.all([seasonsOf(o.state_id), isOpen(o.state_id), run(db.from("club_data_config").select("source").eq("club_id", o.id).eq("area", "memberships")),
    run(db.from("approvals").select("entity_id,comment").eq("process_code", "MEMBER_REG").eq("decision", "returned").eq("from_org_id", o.id).order("decided_at", { ascending: false }).limit(1000))]);
  const season = seasons.find((s) => s.id === chosen) ?? seasons.find((s) => s.start_date <= today() && today() <= s.end_date) ?? seasons[0];
  const heading = h("h1", null, "Members", h("small", null, o.name)), stateName = org(o.state_id)?.name ?? "The State";
  if (!season) return [heading, none(`${stateName} has not set up a season yet.`)];
  const list = await all(() => db.rpc("club_members", { p_club_id: o.id, p_season_id: season.id })), feed = config?.source === "feed";
  const mayAct = keepsMembers(o), theState = has(o.state_id, "state_admin", "registrar"), mayAdd = mayAct && open && !feed;
  const [asked, people, uploads] = mayAct ? await Promise.all([rpc("change_list", { p_org_id: o.id }), run(db.from("record_requests").select("id,name,email,message").eq("club_id", o.id).eq("status", "waiting").order("created_at")), !feed && recentUploads(o, "memberships")]) : [[], []];

  const pick = h("select", { "aria-label": "Season", onchange: (e) => { chosen = e.target.value; refresh(); } }, seasons.map((s) => h("option", { value: s.id }, s.label))); pick.value = season.id;
  const find = h("input", { type: "search", placeholder: "Name or number", "aria-label": "Find a member" }), body = h("div");
  const why = (m) => m.status === "returned" && returned.find((a) => a.entity_id === m.membership_id)?.comment;

  const change = (m) => {
    // The person belongs to their parent club and the State. The membership belongs to this club, unless its own system sends it.
    const who = !theState && (feed || !m.keeps_details || m.confirmed), contact = feed || (!theState && !m.keeps_details);
    const box = modal(m.name, h("div", null, why(m) && h("p", { class: "notice" }, h("strong", null, `${stateName} sent this back: `), why(m)),
      feed && h("p", { class: "notice" }, theState ? "The club's own system keeps the rest, so only the name, date of birth and ARYA number change here. Once you change them, the club's system cannot change them back." : "Change this member in your club's own system."),
      !feed && !theState && !m.keeps_details && h("p", { class: "notice" }, m.details_hidden ? `${m.parent_club} keeps this member's details. You see them once the State approves the membership.` : `${m.parent_club} keeps this member's details.`),
      !feed && !theState && m.keeps_details && m.confirmed && h("p", { class: "notice" }, "The State has confirmed this person. Ask the State registrar to change their name, date of birth or ARYA number."),
      form([...locked(WHO, who), ...locked(CONTACT, contact), ...locked(OURS, feed)], m, { label: "Save", submit: async (v) => { await rpc("update_member", { p_membership_id: m.membership_id, p_member: v }); box.close(); toast("Saved"); refresh(); },
        extra: !feed && (m.status === "lapsed" ? open && action("Take back", async () => { await rpc("end_membership", { p_membership_id: m.membership_id, p_ended: false }); box.close(); toast("Sent to the State"); refresh(); })
          : action("End membership", async () => { await rpc("end_membership", { p_membership_id: m.membership_id, p_ended: true }); box.close(); toast("Membership ended"); refresh(); }, { confirm: `End ${m.name}'s membership for ${season.label}? You can take them back later.` })) })));
    if (who && contact && feed) box.querySelector(".form .actions")?.remove();
    if (theState || m.keeps_details) box.append(h("p", { class: "links" }, h("button", { type: "button", class: "linkish", onclick: () => history(m, !feed).catch((e) => toast(e.message)) }, "See what changed")));
  };

  const added = (box) => { box.close(); toast("Added. The State approves next."); refresh(); };
  const add = () => {
    const box = modal("Add a member", h("div", null, h("p", null, `For ${season.label}. ${stateName} approves each new member.`), form([...WHO, ...CONTACT, ...OURS], { type: "senior" }, { label: "Add member", submit: async (v) => {
      const send = (more) => rpc("add_member", { p_club_id: o.id, p_season_id: season.id, p_member: v, ...more }), r = await send();
      if (r.status === "added") return added(box);
      const ask = modal("Is this the same person?", h("div", null, h("p", null, "Someone with matching details is already recorded. Choose them if it is the same person, so that each person has one record."),
        table([["Name", (p) => p.name], ["ARYA number", (p) => p.arya_no ?? ""], ["Parent club", (p) => (p.clubs ?? []).join(", ")], ["Same", (p) => words(p.why)],
          ["", (p) => action("Same person", async () => { await send({ p_person_id: p.person_id }); ask.close(); added(box); })]], r.matches),
        h("p", { class: "actions" }, action("Someone else", async () => { await send({ p_new: true }); ask.close(); added(box); }))));
    } })));
  };

  const draw = () => { const q = find.value.trim().toLowerCase();
    body.replaceChildren(table([["Member", (m) => h("span", null, h("strong", null, m.name), m.parent_club !== o.name && h("small", null, h("br"), `Parent club: ${m.parent_club}`))], ["Number", (m) => m.ext_id ?? ""], ["Membership", (m) => words(m.type)], ["ARYA number", (m) => m.arya_no ?? ""], ["Paid", (m) => (m.paid ? (m.paid_on ? date(m.paid_on) : "Yes") : "No")],
      ["Status", (m) => h("span", null, shown(m.status), why(m) && h("small", null, h("br"), why(m)))], ["Missing", (m) => (m.details_hidden || m.status === "lapsed" ? "" : missingText(missing(m, season)))], ["", (m) => mayAct && h("button", { type: "button", class: "btn", onclick: () => change(m) }, feed && !theState ? "Open" : "Change")]],
      list.filter((m) => [m.name, m.ext_id, m.arya_no].some((x) => x?.toLowerCase().includes(q))), list.length ? "No members match." : `No members for ${season.label} yet.`)); };
  find.addEventListener("input", draw); draw();
  const n = (s) => list.filter((m) => m.status === s).length;
  return [heading,
    !open && h("p", { class: "notice" }, "Member records are not open in this State yet. Nothing can be added until they are."),
    feed && h("p", { class: "notice" }, "Your club's own system sends its members. Change them there."),
    matchPanel(people, list), askedPanel(asked, false),
    h("p", { class: "actions" }, pick, find, mayAdd && h("button", { type: "button", class: "btn primary", onclick: add }, "Add a member"),
      mayAdd && season.end_date >= today() && action("Upload a list", () => uploadList(o, "memberships", season)), list.length > 0 && downloadButton(o, "memberships", season)),
    h("p", null, `${n("active")} approved, ${n("pending")} waiting for the State, ${n("returned")} sent back.`), body, uploads];
}

// ------------------------------------------------------------ the State's part
const FIELDS = "id,type,status,paid,ext_id,club_id,season_id,source,state_members(phone,guardian_name,guardian_email,people(id,given_name,family_name,arya_no,dob,email))";
async function stateMembers(o) {
  const mayAct = keepsMembers(o);
  const [seasons, open, rows, counts, twins, asked] = await Promise.all([seasonsOf(o.id), isOpen(o.id), all(() => db.from("memberships").select(FIELDS).eq("state_id", o.id).eq("status", "pending").order("created_at").order("id")),
    all(() => db.from("memberships").select("club_id,season_id,status").eq("state_id", o.id).order("id")), mayAct ? all(() => db.rpc("possible_duplicates", { p_state_id: o.id })) : [], mayAct ? rpc("change_list", { p_org_id: o.id }) : []]);
  const season = (id) => seasons.find((s) => s.id === id), again = new Set(twins.flatMap((t) => [t.person_a, t.person_b]));
  const waiting = rows.map((r) => { const { people: p, ...sm } = r.state_members; return { ...sm, ...p, ...r, person: p.id, name: `${p.given_name} ${p.family_name}` }; }), ticks = new Map();

  const tell = (r, done) => { toast(`${r.decided} ${done}`); refresh(); if (r.skipped.length) modal(`${r.skipped.length} not ${done}`, h("ul", { class: "todo" }, r.skipped.map((s) => h("li", null, h("strong", null, s.name), `: ${s.reason}`)))); };
  const ids = () => { const list = waiting.filter((m) => ticks.get(m.id)?.checked).map((m) => m.id); if (!list.length) toast("Choose at least one member first"); return list; };
  const decide = async (list, p_approve, p_comment) => tell(await rpc("decide_members", { p_ids: list, p_approve, p_comment: p_comment ?? null }), p_approve ? "approved" : "sent back");
  const sendBack = () => { const list = ids(); if (!list.length) return; const box = modal(`Send back ${list.length}`, form([{ name: "note", label: "What the club needs to fix", type: "textarea", required: true, rows: 3, max: 1000, wide: true, hint: "Goes in an email to the club, so leave out names and personal details." }], null, { label: "Send back", submit: async (v) => { await decide(list, false, v.note); box.close(); } })); };
  const change = (m) => { const box = modal(m.name, form(WHO, m, { submit: async (v) => { await rpc("update_member", { p_membership_id: m.id, p_member: v }); box.close(); toast("Saved"); refresh(); } })); };
  const tick = (m) => { const i = h("input", { type: "checkbox", "aria-label": `Choose ${m.name}` }); ticks.set(m.id, i); return i; };
  const everyone = h("input", { type: "checkbox", onchange: (e) => ticks.forEach((i) => { i.checked = e.target.checked; }) });

  const facts = (p) => h("span", null, [p.arya_no && `ARYA ${p.arya_no}`, p.dob && `Born ${date(p.dob)}`, p.email, p.phone, (p.clubs ?? []).join(", ")].filter(Boolean).map((t, i) => [i > 0 && h("br"), t]));
  const merge = (t) => action("Merge", async () => { await rpc("merge_people", { p_keep: t.person_a, p_drop: t.person_b }); toast("Merged into one record"); refresh(); }, { confirm: `Merge both records of ${t.name} into the first one? This cannot be undone, so check first that they are the same person.` });

  const now = seasons.find((s) => s.start_date <= today() && today() <= s.end_date) ?? seasons[0], here = counts.filter((c) => c.season_id === now?.id);
  const clubIds = [...new Set(here.map((c) => c.club_id))].sort((a, b) => (org(a)?.name ?? "").localeCompare(org(b)?.name ?? "")), n = (club, s) => String(here.filter((c) => c.club_id === club && c.status === s).length);
  const which = h("select", { "aria-label": "Season to download" }, seasons.map((s) => h("option", { value: s.id }, s.label))); if (now) which.value = now.id;
  return [h("h1", null, "Members", h("small", null, o.name)),
    !open && h("p", { class: "notice" }, "Member records are not open in this State yet. A system admin opens them."),
    panel("Waiting for approval", waiting.length > 0 && mayAct && h("div", { class: "field check" }, h("label", null, everyone, `Choose all ${waiting.length}`)),
      table([...(mayAct ? [["Choose", tick]] : []), ["Member", (m) => h("span", null, h("strong", null, m.name), again.has(m.person) && h("small", null, h("br"), "May be a duplicate. Check below first."))], ["Club", (m) => org(m.club_id)?.name], ["Season", (m) => season(m.season_id)?.label], ["Membership", (m) => words(m.type)], ["ARYA number", (m) => m.arya_no ?? ""], ["Missing", (m) => missingText(missing(m, season(m.season_id)))],
        ["", (m) => mayAct && h("button", { type: "button", class: "btn", onclick: () => change(m) }, "Change")]], waiting, "No members are waiting."),
      waiting.length > 0 && mayAct && h("p", { class: "actions" }, action("Approve chosen", async () => { const list = ids(); if (list.length) await decide(list, true); }, { kind: "primary" }), h("button", { type: "button", class: "btn", onclick: sendBack }, "Send back chosen"))),
    askedPanel(asked, true),
    mayAct && panel("Possible duplicates", h("p", null, "Records with the same name. Merging keeps the first record, fills its gaps from the second, and moves the memberships across."),
      table([["Name", (t) => t.name], ["First record", (t) => facts(t.a)], ["Second record", (t) => facts(t.b)], ["", merge]], twins, "No possible duplicates.")),
    panel(now ? `Clubs in ${now.label}` : "Clubs", table([["Club", (c) => h("a", { href: `#/org/${c}/members` }, org(c)?.name ?? "Club")], ["Approved", (c) => n(c, "active")], ["Waiting", (c) => n(c, "pending")], ["Sent back", (c) => n(c, "returned")], ["Ended", (c) => n(c, "lapsed")]], clubIds, "No club has sent members yet."),
      mayAct && clubIds.length > 0 && h("p", { class: "actions" }, which, downloadButton(o, "memberships", () => season(which.value))))];
}
