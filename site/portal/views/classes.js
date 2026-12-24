// Class associations and their branches in a State. ARYA sets up an association, and the association opens its own branches.
import { state, h, rpc, form, panel, table, action, modal, toast, badge, isSystem, isNational, classOptions, classCodes } from "../lib.js";

const reload = () => dispatchEvent(new Event("rya:reload"));
const open = (c) => h("a", { href: `#/org/${c.id}/calendar` }, c.name);
const registrars = (c) => (c.registrars ? String(c.registrars) : badge("None", "b-provisional"));

export async function classes(o) {
  const [rows, states] = await Promise.all([rpc("class_associations"), rpc("state_names")]), arya = isSystem() || isNational("arya_admin");
  const main = rows.filter((c) => !c.state_id), branches = rows.filter((c) => c.state_id && (o.type === "national" || c.parent_id === o.id) && c.status === "active");
  const free = (c) => state.classes.filter((k) => !main.some((m) => m.id !== c?.id && m.class_ids.includes(k.id))).map((k) => k.id);
  const edit = (c) => { const may = free(c), box = modal(c ? c.name : "Add a class association", form([
    { name: "p_name", label: "Name", required: true, max: 120, wide: true, placeholder: "Such as Australian IOM Class Association" }, { name: "p_short_name", label: "Short name", required: !c, max: 16 },
    { name: "p_class_ids", label: "Classes it looks after", type: "checks", options: classOptions().filter(([id]) => may.includes(id)), hint: "A class that another association looks after is not in this list." }], c && { p_name: c.name, p_short_name: c.short_name, p_class_ids: c.class_ids },
    { label: c ? "Save" : "Add association", submit: async (v) => { await rpc("save_class_association", { p_org_id: c?.id ?? null, ...v }); box.close(); toast(c ? "Saved" : "Association added. Give its registrar access next."); reload(); } })); };
  const branch = () => { const box = modal("Open a branch", form([o.type === "national" && { name: "p_org_id", label: "Class association", type: "select", required: true, options: main.filter((c) => c.status === "active").map((c) => [c.id, c.name]) },
    { name: "p_state_id", label: "State", type: "select", required: true, options: states.map((s) => [s.id, s.name]) }], null, { label: "Open branch", submit: async (v) => { await rpc("open_class_branch", { p_org_id: o.id, ...v }); box.close(); toast("Branch open. Give its registrar access next."); reload(); } })); };
  const close = (c) => action("Close", async () => { await rpc("close_class_branch", { p_org_id: c.id }); toast("Branch closed"); reload(); }, { confirm: `Close ${c.name}? Its people lose access. Its past events stay.` });
  return [h("h1", null, o.type === "national" ? "Class associations" : "State branches", h("small", null, o.name)),
    o.type === "national" && [h("p", null, "A class association keeps its own events, checks hull numbers for its classes and writes to its boat owners."),
      table([["Association", open], ["Classes", (c) => classCodes(c.class_ids)], ["Registrars", registrars], ["Coming events", (c) => String(c.coming)], ["", (c) => arya && h("button", { type: "button", class: "btn", onclick: () => edit(c) }, "Change")]], main, "No class associations yet."),
      arya && h("p", { class: "actions" }, h("button", { type: "button", class: "btn primary", onclick: () => edit() }, "Add an association"))],
    panel("State branches", h("p", null, "A branch is optional. It has its own events and registrar, and checks the class's boats in that State. The association's registrar can do everything its branches can, except send their notices."),
      table([["Branch", open], ["Registrars", registrars], ["Coming events", (c) => String(c.coming)], ["", close]], branches, "No branches yet."),
      (o.type === "class" || main.length > 0) && h("p", { class: "actions" }, h("button", { type: "button", class: "btn", onclick: branch }, "Open a branch")))];
}
