// Boats for a club, a State and a class association. The database decides who sees and changes what: see 0900_boats.sql.
import { small, db, h, run, rpc, all, form, panel, table, action, modal, toast, badge, when, today, refresh, has, state, keepsMembers, runsClass, head, sys, right, icon, sail } from "../lib.js";
import { downloadButton, uploadList, recentUploads } from "./lists.js";

export const REG = { registered: ["Registered", "plain"], owner_not_approved: ["Owner not approved by the State", "b-provisional"], no_hull_number: ["No hull number", "b-provisional"], no_owner: ["No owner", "b-provisional"], sent_back: ["Sent back by the class", "b-postponed"], retired: ["Retired", "b-withdrawn"] };
const OWNER = { waiting: "Waiting for the current owner's club or the class to agree", refused: "The current owner's club or the class refused the change", other: "Someone in another club", none: "None" };
export const HRN = { name: "hrn", label: "Hull registration number", max: 20, hint: "From the class association. Without it the boat is not registered." };
export const FACTS = [{ name: "model", label: "Design or model", max: 80 }, { name: "colour", label: "Hull colour", max: 60 }, { name: "name", label: "Boat name", max: 60 }];
const act = (label, work, done, opt) => action(label, async () => { await work(); toast(done); refresh(); }, opt);

/** New owners that wait for this club, State or class to answer. */
const claimPanel = (rows) => rows.length > 0 && panel("New owners to agree", h("p", null, "Another club says the boat has a new owner. Agree only once the current owner has confirmed it."),
  table([["Boat", (c) => [c.class, c.sail_no, c.hrn && `hull ${c.hrn}`].filter(Boolean).join(", ")], ["Owner now", (c) => c.owner], ["New owner", (c) => `${c.new_owner}, ${c.new_club}`], ["Asked", (c) => sys(when(c.asked_at))],
    ["", (c) => h("span", { class: "actions" }, act("Agree", () => rpc("decide_owner", { p_claim_id: c.claim_id, p_agree: true }), "The boat has its new owner", { kind: "primary", confirm: `Move this boat from ${c.owner} to ${c.new_owner}?` }),
      act("Refuse", () => rpc("decide_owner", { p_claim_id: c.claim_id, p_agree: false }), "Refused"))]], rows));
const retire = (b, box) => act(b.registration === "retired" ? "Bring back" : "Retire", async () => { await rpc("retire_boat", { p_boat_id: b.boat_id, p_retired: b.registration !== "retired" }); box.close(); }, "Saved",
  { confirm: b.registration === "retired" ? "Bring this boat back?" : "Retire this boat for every club? Its hull number stays taken, so nobody can use it again." });

export async function boats(o) {
  const mayAct = keepsMembers(o) || runsClass(o), stateId = o.type === "club" ? o.state_id : o.type === "state" ? o.id : null;
  const [list, claims, flags, [config], seasons] = await Promise.all([all(() => db.rpc("boat_list", { p_org_id: o.id })), mayAct ? all(() => db.rpc("boat_claims", { p_org_id: o.id })) : [],
    stateId ? run(db.from("feature_flags").select("enabled").eq("key", "members").eq("scope_org_id", stateId)) : [{ enabled: true }],
    o.type === "club" ? run(db.from("club_data_config").select("source").eq("club_id", o.id).eq("area", "boats")) : [], o.type === "club" ? run(db.from("seasons").select("id,start_date,end_date").eq("org_id", o.state_id).lte("start_date", today()).gte("end_date", today())) : []]);
  const open = flags[0]?.enabled ?? false, feed = config?.source === "feed", mayChange = mayAct && open && !feed;
  const members = o.type === "club" && mayChange && seasons[0] ? await all(() => db.rpc("club_members", { p_club_id: o.id, p_season_id: seasons[0].id })) : [];

  // ---------------------------------------------------------- a club's own list
  const edit = (b) => {
    const mine = !b || b.may_change || has(o.state_id, "state_admin", "registrar"), owners = [...new Map([...members.filter((m) => m.status !== "lapsed").map((m) => [m.state_member_id, m.name]), ...(b?.owner_id ? [[b.owner_id, b.owner]] : [])])];
    const fields = [{ name: "class", label: "Class", type: "select", required: true, options: state.classes.filter((c) => c.active || c.code === b?.class).map((c) => [c.code, c.name]) }, HRN, { name: "sail_no", label: "Sail number", max: 12 },
      { name: "sail_no_type", label: "Who gave the sail number", type: "select", required: true, options: [["class", "Class association"], ["personal", "ARYA personal number"], ["club", "This club"]] }, ...FACTS].map((f) => ({ ...f, disabled: !mine || (b?.checked && ["class", "hrn"].includes(f.name)), hint: b?.checked && f.name === "hrn" ? "Checked by the class association." : f.hint }));
    const box = modal(b ? [b.class, b.sail_no].filter(Boolean).join(" ") : "Add a boat", h("div", null, b?.note && h("p", { class: "notice" }, h("strong", null, "The class association sent this back: "), b.note),
      b && !mine && h("p", { class: "notice" }, "Another club's member owns this boat, so only that club changes its details."),
      form([...fields, { name: "owner", label: "Owner", type: "select", options: owners, blank: b && ["other", "waiting", "refused"].includes(b.owner_status) ? OWNER[b.owner_status] : "None", hint: "Someone from this club's members." }, { name: "ext_id", label: "Your boat number", max: 60 }, { name: "active", label: "Active in this club", type: "checkbox" }],
        b ? { ...b, owner: b.owner_id, sail_no_type: b.sail_no_type ?? "class" } : { active: true, sail_no_type: "class" }, { label: b ? "Save" : "Add boat", submit: async ({ owner, ...v }) => {
          // The number is sent only when it changed, so a class or personal number is not sent back as something else.
          if (b && v.sail_no === (b.sail_no ?? null) && v.sail_no_type === (b.sail_no_type ?? "class")) { delete v.sail_no; delete v.sail_no_type; }
          await rpc("save_boat", { p_club_id: o.id, p_club_boat_id: b?.club_boat_id ?? null, p_boat: v, p_owner: owner, p_no_owner: !owner && b?.owner_status === "ours" });
          box.close(); toast(b ? "Saved" : "Boat added"); refresh();
        }, extra: b && [mine && retire(b, { close: () => box.close() }), !b.ended && act("Take off the list", () => rpc("end_club_boat", { p_club_boat_id: b.club_boat_id }), "Taken off the list", { confirm: "Take this boat off the club's list? Its record stays." })] })));
  };

  // ---------------------------------------------------------- the class registrar's check
  const check = (b) => {
    const box = modal([b.class, b.sail_no].filter(Boolean).join(" "), h("div", null, h("p", null, `Clubs: ${b.clubs ?? "none"}. Owner: ${b.owner ?? "none"}.`),
      form([{ ...HRN, required: true, hint: null }, { name: "class_no", label: "Class sail number", max: 12 }], { hrn: b.hrn, class_no: b.sail_no_type === "class" ? b.sail_no : null }, { label: "Mark as checked", submit: async (v) => { await rpc("check_boat", { p_boat_id: b.boat_id, p_ok: true, p_note: null, p_hrn: v.hrn, p_sail_no: v.class_no }); box.close(); toast("Checked"); refresh(); }, extra: retire(b, { close: () => box.close() }) }),
      panel("Send it back", form([{ name: "note", label: "What the club needs to fix", type: "textarea", required: true, rows: 3, max: 500, wide: true, hint: "Goes in an email to the club, so leave out names." }], null, { label: "Send back", submit: async (v) => { await rpc("check_boat", { p_boat_id: b.boat_id, p_ok: false, p_note: v.note }); box.close(); toast("Sent back"); refresh(); } }))));
  };

  const find = h("input", { type: "search", placeholder: "Sail number, hull number or owner", "aria-label": "Find a boat" }), body = h("div");
  const only = h("select", { "aria-label": "Show" }, h("option", { value: "" }, "All boats"), Object.entries(REG).map(([k, [t]]) => h("option", { value: k }, t)));
  const draw = () => { const q = find.value.trim().toLowerCase();
    body.replaceChildren(table([["Sail number", (b) => h("strong", null, b.sail_no ?? "None")], ["Class", (b) => (b.class ? h("span", { class: "iw" }, sail(b.class), b.class) : "")], ["Hull number", (b) => h("span", null, b.hrn ?? "", b.checked && h("small", { class: "aft" }, "Checked"))], ["Boat", (b) => [b.name, b.model, b.colour].filter(Boolean).join(", ")],
      ...(o.type === "club" ? [] : [["Clubs", (b) => b.clubs]]), ["Owner", (b) => b.owner ?? OWNER[b.owner_status] ?? "In another State"], ["Status", (b) => h("span", null, badge(...(b.ended ? ["Off the list", "b-withdrawn"] : REG[b.registration])), !b.ended && !b.active && h("small", { class: "aft" }, "Not active"), b.note && h("small", { class: "aft" }, b.note))],
      ["", (b) => (o.type === "club" ? mayChange && h("button", { type: "button", class: "btn", onclick: () => edit(b) }, "Change") : o.type === "class" && mayAct && h("button", { type: "button", class: "btn", onclick: () => check(b) }, "Check"))]],
      list.filter((b) => (!only.value || b.registration === only.value) && [b.sail_no, b.hrn, b.owner, b.name].some((x) => (x ?? "").toLowerCase().includes(q))), list.length ? "No boats match." : "No boats yet.")); };
  find.addEventListener("input", draw); only.addEventListener("change", draw); draw();
  const n = (r) => list.filter((b) => b.registration === r && !b.ended).length;
  return [head("Boats", h("span", { class: "find" }, icon("search"), find), only, h("p", { class: "dim" }, sys(n("registered")), " registered, ", sys(list.filter((b) => !b.ended && !["registered", "retired"].includes(b.registration)).length), " with something missing."),
      right(small(o.type === "club" && mayChange && action("Upload a list", () => uploadList(o, "boats"))), small(o.type !== "class" && list.length > 0 && downloadButton(o, "boats")), o.type === "club" && mayChange && h("button", { type: "button", class: "btn primary", onclick: () => edit() }, "Add a boat"))),
    !open && h("p", { class: "notice" }, "Member and boat records are not open in this State yet. Nothing can be added until they are."),
    feed && h("p", { class: "notice" }, "Your club's own system sends its boats. Change them there."),
    o.type === "state" && h("p", null, "A boat is registered here once it has a hull number and its owner is an approved member. You do not approve boats one by one."),
    claimPanel(claims),
    body,
    o.type === "club" && mayChange && await recentUploads(o, "boats")];
}
