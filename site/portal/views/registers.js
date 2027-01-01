// Committee and roles, and contacts. A club's committee is also what the State has as its contacts, so a club has no list of contacts of its own.
import { all, state, sail, classSails, csv, db, h, run, rpc, save, form, panel, table, action, modal, toast, badge, date, today, words, refresh, canEdit, keepsMembers, chips, icon, isSystem, has, AppError, sys, head, right } from "../lib.js";
import { saveFile, toCsv } from "./lists.js";
import { areaSource, edit, fromFeed } from "./club.js";

const lowEmail = (v) => ({ ...v, email: v.email?.toLowerCase() ?? null }), mailto = (e) => e && h("a", { href: `mailto:${e}` }, e), tel = (t) => t && h("a", { href: `tel:${t.replace(/[^+\d]/g, "")}` }, t);
/** Mirrors app.can_read_contacts in the database, which has the final say. */
export const seesContacts = (o) => canEdit(o) || (o.type === "club" ? has(o.id, "membership_secretary") || has(o.state_id, "registrar", "regatta_officer") : o.type === "state" && has(o.id, "registrar", "regatta_officer"));
/** Mirrors public.club_register. */
export const seesRegister = (o) => o.type === "state" && (isSystem() || has(o.id, "state_admin", "registrar", "regatta_officer", "viewer"));

const FILES = { contacts: [["org", "Club"], ["name", "Name"], ["email", "Email"], ["phone", "Phone"], ["role", "For"], ["classes", "Classes"], ["is_primary", "Primary Contact"]],
  committee: [["org", "Club"], ["name", "Name"], ["title", "Title"], ["position", "Position"], ["email", "Email"], ["phone", "Phone"], ["from_date", "From"]],
  clubs: [["club", "Club"], ["status", "Status", , , words], ["location", "Where they sail"], ["website_url", "Website"], ["contact", "Primary Contact"], ["contact_email", "Email"], ["contact_phone", "Phone"], ["contacts", "Contacts"], ["committee", "Committee and roles"], ["admins", "Club admins"], ["members", "Members this season"], ["boats", "Boats"]] };
/** Downloads one of the lists, and the database keeps a record of it. */
export const downloadRegister = (o, list, change = (r) => r) => keepsMembers(o) && action("Download", async () => {
  const rows = await rpc("export_register", { p_org_id: o.id, p_list: list });
  if (!rows.length) return toast("There is nothing to download yet");
  saveFile(`${list}-${o.slug}.csv`, toCsv(FILES[list], rows.map(change))); toast(`${rows.length} ${rows.length === 1 ? "row" : "rows"} downloaded. The file has personal details, so keep it safe.`);
});
/** A list with a search box and buttons that narrow it: [[key, name, row => bool], ...]. classes adds a second set of buttons, one for each class that a row has. */
function narrowed(cols, rows, kinds, text, blank, classes = false) {
  const body = h("div"), find = h("input", { type: "search", placeholder: "Club or name", "aria-label": "Find a club or name" }); let kind = kinds[0], cls = "";
  const found = classes ? state.classes.filter((c) => rows.some((r) => r.classes.includes(c.code))).map((c) => c.code) : [];
  const draw = () => { const q = find.value.trim().toLowerCase(); body.replaceChildren(table(cols, rows.filter((r) => kind[2](r) && (!cls || r.classes.includes(cls)) && text(r).toLowerCase().includes(q)), blank)); };
  find.addEventListener("input", draw); draw();
  return [h("div", { class: "pagehead" }, chips("Show", kinds.map((k) => [k[0], k[1], rows.filter(k[2]).length]).filter(([, , n], i) => !i || n), (key) => { kind = kinds.find((k) => k[0] === key); draw(); }), h("span", { class: "find" }, icon("search"), find)),
    found.length > 0 && h("div", { class: "pagehead" }, chips("Class", [["", "All classes"], ...found.map((c) => [c, c, rows.filter((r) => r.classes.includes(c)).length, sail(c)])], (c) => { cls = c; draw(); })), body];
}

/** The club's members this season, for whoever may see them. */
async function clubPeople(o) {
  if (o.type !== "club" || !keepsMembers(o)) return [];
  const [season] = await run(db.from("seasons").select("id").eq("org_id", o.state_id).lte("start_date", today()).gte("end_date", today()).limit(1));
  return season ? (await all(() => db.rpc("club_members", { p_club_id: o.id, p_season_id: season.id }))).filter((m) => m.status === "active") : [];
}
/** Choosing a member fills in their name, email and phone. They can still be changed, and someone who is not a member is typed in. */
function memberField(people) {
  if (!people.length) return null;
  const pick = h("select", { id: "pick-member", "aria-describedby": "pick-member-hint", onchange: () => { const m = people[pick.value], at = pick.form.elements; if (!m) return; at.person_name.value = m.name; at.email.value = m.email ?? ""; at.phone.value = m.phone ?? ""; } },
    h("option", { value: "" }, "Choose a member"), people.map((m, i) => h("option", { value: String(i) }, m.name)));
  return h("div", { class: "field wide" }, h("label", { for: "pick-member" }, "Member"), pick, h("small", { id: "pick-member-hint" }, "Fills in the name, email and phone. For someone who is not a member, leave this and type them in."));
}

// ------------------------------------------------------------ the State's contacts file
const HEADS = { club: ["club", "club name"], name: ["name", "contact", "contact name", "person"], email: ["email", "email address"], phone: ["phone", "mobile", "phone number", "telephone"], role: ["for", "role", "contact role", "position"] };
const COLUMNS = [["club", "Club"], ["name", "Name"], ["email", "Email"], ["phone", "Phone"], ["role", "For"]];
const RESULT = { created: ["Will add", "good"], updated: ["Will change", "plain"], unchanged: ["The same", "plain"], rejected: ["Not saved", "b-provisional"] };
/** One file of contacts for all of a State's clubs: choose it, see what each row does, then save. */
function uploadContacts(o) {
  const file = h("input", { type: "file", accept: ".csv,text/csv", "aria-label": "CSV file" }), out = h("div", { "aria-live": "polite" });
  let rows = [], turn = 0;
  const show = (answer, saved) => {
    const all = answer.rows, n = (s) => all.filter((r) => r.status === s).length;
    out.replaceChildren(h("p", null, h("strong", null, saved ? "Saved. " : "Nothing is saved yet. "), `${n("created")} to add, ${n("updated")} to change, ${n("unchanged")} the same, ${n("rejected")} that cannot be saved.`),
      all.length > n("unchanged") && table([["Line", (r) => String(r.line)], ["Club", (r) => r.club ?? ""], ["Name", (r) => r.name ?? ""], ["Result", (r) => badge(...RESULT[r.status])], ["Why", (r) => r.reason ?? ""]], all.filter((r) => r.status !== "unchanged")),
      !saved && n("created") + n("updated") > 0 && h("p", { class: "actions" }, action("Save", async () => { const done = await rpc("import_contacts", { p_state_id: o.id, p_rows: rows, p_save: true }); show(done, true); toast("Contacts saved"); refresh(); }, { kind: "primary" })));
  };
  file.addEventListener("change", async () => {
    const me = ++turn; out.replaceChildren();
    try {
      const f = file.files[0]; if (!f) return; if (f.size > 2e6) throw new AppError("The file is larger than 2 MB.");
      const bytes = new Uint8Array(await f.arrayBuffer()); if (bytes[0] === 0x50 && bytes[1] === 0x4b) throw new AppError("This is a spreadsheet. Save it as CSV first, then choose the CSV file.");
      let text; try { text = new TextDecoder("utf-8", { fatal: true }).decode(bytes); } catch { text = new TextDecoder("windows-1252").decode(bytes); }
      const [head = [], ...body] = csv(text), at = Object.fromEntries(Object.entries(HEADS).map(([k, names]) => [k, head.findIndex((t) => names.includes(t.trim().toLowerCase()))]));
      if (!body.length) throw new AppError("The file has no rows under its headings.");
      for (const k of ["club", "name"]) if (at[k] < 0) throw new AppError(`The file needs a column headed ${HEADS[k][0]}. Use Get an empty file for the headings.`);
      if (body.length > 300) throw new AppError("A file has 1 to 300 rows. Split a longer one.");
      // A spreadsheet drops the zero at the front of a phone number.
      rows = body.map((r, i) => { const x = Object.fromEntries(Object.keys(HEADS).map((k) => [k, at[k] < 0 ? null : r[at[k]]?.trim() || null])); if (/^[23478]\d{8}$/.test(x.phone ?? "")) x.phone = `0${x.phone}`; return { line: i + 2, ...x }; });
      out.replaceChildren(h("p", null, "Checking the file…"));
      const answer = await rpc("import_contacts", { p_state_id: o.id, p_rows: rows, p_save: false }); if (me === turn) show(answer);
    } catch (e) { if (!(e instanceof AppError)) throw e; out.replaceChildren(h("p", { class: "notice error", role: "alert" }, e.message)); }
  });
  modal("Upload contacts for the clubs", h("div", { class: "upload" }, h("p", null, "Choose a CSV file with one row for each contact: Club, Name, Email, Phone, For. You see what each row does before anything is saved. For is the person's role, such as President, Secretary, Treasurer or Race officer. Someone with two roles has a row for each. Uploading a file again changes nothing that is the same. The first contact with an email becomes the club's Primary Contact."),
    h("p", { class: "actions" }, h("label", { class: "btn" }, "Choose a file", file), action("Get an empty file", async () => saveFile("contacts-template.csv", toCsv(COLUMNS, [])))), out));
}

// ------------------------------------------------------------ contacts
const codes = (list) => classSails(state.classes.filter((c) => list.includes(c.code)).map((c) => c.id));
export async function contacts(o) {
  const [rows, positions] = await Promise.all([rpc("contact_list", { p_org_id: o.id }), run(db.from("positions").select("code,label").order("sort"))]), role = (r) => positions.find((p) => p.code === r.position_code)?.label ?? r.title ?? "", mine = rows.filter((r) => r.org_id === o.id), theirs = rows.filter((r) => r.org_id !== o.id), may = canEdit(o);
  const F = [{ name: "name", label: "Name", required: true, max: 120 }, { name: "email", label: "Email", type: "email" }, { name: "phone", label: "Phone", type: "tel", max: 30 }, { name: "position_code", label: "For", type: "select", blank: "No role yet", options: positions.map((p) => [p.code, p.label]), hint: "Their role in the club. Someone with two roles has a contact for each." }];
  const read = (v) => { if (!v.email && !v.phone) throw new AppError("Add an email or a phone number."); return lowEmail(v); };
  const remove = (r, close) => action("Delete", async () => { await save(db.from("org_contacts").delete().eq("id", r.id)); close(); toast("Deleted"); refresh(); }, { confirm: `Delete ${r.name}?` });
  const primary = (r) => action("Make primary", async () => { await rpc("set_primary_contact", { p_id: r.id }); toast(`${r.name} is the Primary Contact`); refresh(); }, { confirm: `Make ${r.name} the Primary Contact? Emails to ${o.name} then go to ${r.email}.` });
  const cols = [["Name", (r) => [r.name, r.is_primary && [" ", badge("Primary Contact", "good")]]], ["Email", (r) => mailto(r.email)], ["Phone", (r) => tel(r.phone)], ["For", role]];
  // A State with no contacts of its own goes straight to those of its clubs.
  const own = mine.length > 0 || o.type !== "state";
  return [head("Contacts", right(downloadRegister(o, "contacts", (r) => ({ ...r, role: role(r), classes: r.classes.join(" ") })), o.type === "state" && (isSystem() || has(o.id, "state_admin")) && h("button", { type: "button", class: "btn", onclick: () => uploadContacts(o) }, "Upload contacts"), may && h("button", { type: "button", class: "btn primary", onclick: () => edit("Add a contact", F, {}, (v) => save(db.from("org_contacts").insert({ ...read(v), org_id: o.id }))) }, "Add a contact"))),
    h("p", null, o.type === "state" ? "The State's own contacts, and the committee and roles of every club. They are never public." : "Who to call or write to. This list is never public."), own && !mine.some((r) => r.is_primary) && h("p", { class: "notice" }, "There is no Primary Contact yet. The first contact with an email becomes it."),
    own && table([...cols, ["", (r) => may && h("span", { class: "actions" }, h("button", { type: "button", class: "btn", onclick: () => edit("Change contact", F, r, (v) => save(db.from("org_contacts").update(read(v)).eq("id", r.id)), (close) => !r.is_primary && remove(r, close)) }, "Change"), !r.is_primary && r.email && primary(r))]], mine, "No contacts yet."),
    o.type === "state" && panel("Contacts of the clubs", narrowed([["Club", (r) => h("a", { href: `#/org/${r.org_id}/officials` }, r.org)], ...cols, ["Classes", (r) => codes(r.classes)]], theirs, [["all", "All", () => true], ["primary", "Primary Contacts", (r) => r.is_primary], ...positions.map((p) => [p.code, p.label, (r) => r.position_code === p.code])], (r) => `${r.org} ${r.name}`, "No contacts match.", true))];
}

// ------------------------------------------------------------ committee and roles
export async function officials(o) {
  const club = o.type === "club", may = canEdit(o), [rows, src, positions, grants, access, lists, people, reach, sails] = await Promise.all([run(db.from("officials").select("id,person_name,title,position_code,email,show_public,sort,from_date,to_date,class_ids").eq("org_id", o.id).order("sort").order("person_name")), areaSource(o, "officials"), run(db.from("positions").select("*").order("sort")),
    club && may ? rpc("grantable_roles", { p_org_id: o.id }) : [], club && may ? rpc("org_access", { p_org_id: o.id }) : [], o.type === "state" && seesContacts(o) ? rpc("committee_list", { p_org_id: o.id }) : [], may ? clubPeople(o) : [], club ? rpc("contact_list", { p_org_id: o.id }) : [], club ? run(db.from("org_classes").select("class_id").eq("org_id", o.id)) : []]);
  const theirClasses = state.classes.filter((c) => sails.some((s) => s.class_id === c.id)).map((c) => [c.id, c.code]), someClasses = theirClasses.length > 0;
  const pos = (code) => positions.find((p) => p.code === code), open = may && src === "portal", now = rows.filter((r) => !r.to_date || r.to_date >= today()), past = rows.filter((r) => !now.includes(r)), at = new Map(reach.filter((r) => r.on_committee).map((r) => [r.id, r])), others = reach.filter((r) => !r.on_committee);
  const F = (many) => [memberField(people), { name: "person_name", label: "Name", required: true, max: 120 }, many ? { name: "codes", label: "Positions", type: "checks", options: positions.map((p) => [p.code, p.label]), hint: "Tick every position they hold. For something else, tick none and write a title." } : { name: "position_code", label: "Position", type: "select", blank: "Something else", options: positions.map((p) => [p.code, p.label]) }, { name: "title", label: "Title your club uses", max: 80, placeholder: "Such as Commodore", hint: many ? "For one position only. Leave empty to use the name of the position." : "Leave empty to use the name of the position." },
    club && (someClasses ? { name: "class_ids", label: "Classes they look after", type: "checks", options: theirClasses, hint: "Only the Portal shows these. To add a class here, tick it under Classes you sail in Details." } : h("p", { class: "wide" }, "To link this person to classes, first tick the classes your club sails in ", h("a", { href: `#/org/${o.id}/details` }, "Details"), ".")),
    { name: "email", label: "Email", type: "email", hint: "Private. It also lets this person recover access to the club." }, club && { name: "phone", label: "Phone", type: "tel", max: 30, hint: "Private. Your club admins, your membership secretary and the State see it." }, { name: "show_public", label: "Show name and title on the public site", type: "checkbox" }, { name: "sort", label: "Order in the list", type: "number", min: "0", required: true }, { name: "from_date", label: "From", type: "date", required: true }, { name: "to_date", label: "Until", type: "date", hint: "Leave empty while they hold the position." }];
  const read = (v) => { const title = v.title ?? pos(v.position_code)?.label.split(" or ")[0]; if (!title) throw new AppError("Choose a position, or write a title."); return lowEmail({ ...v, title }); };
  const addAll = async ({ codes, ...v }) => { if (codes.length > 1 && v.title) throw new AppError("Your own title is for one position. Add that one by itself, or leave the title empty."); await save(db.from("officials").insert((codes.length ? codes : [null]).map((position_code, i) => ({ ...read({ ...v, position_code }), sort: v.sort + i, org_id: o.id }))), "id"); };
  // A position gives no access by itself, so the list offers the role that goes with it.
  const portal = (r) => {
    const held = access.filter((a) => r.email && a.email?.toLowerCase() === r.email), role = grants.find((g) => g.code === pos(r.position_code)?.suggested_access);
    if (held.length) return held.map((a) => (a.kind === "role" ? a.label : `${a.label}, invited`)).join(", ");
    return role && r.email ? action("Give access", async () => { await rpc("grant_role", { p_email: r.email, p_org_id: o.id, p_role: role.code }); toast(`${r.person_name} has the role ${role.label}, or gets it at first sign in`); refresh(); }, { confirm: `Give ${r.person_name} the role ${role.label} in the Portal?` }) : "None";
  };
  const list = (l, blank, current) => table([["Name", (r) => [r.person_name, current && at.get(r.id)?.is_primary && [" ", badge("Primary Contact", "good")]]], ["Title", (r) => r.title], ["Position", (r) => pos(r.position_code)?.label ?? "Something else"], ...(club && (someClasses || l.some((r) => r.class_ids.length)) ? [["Classes", (r) => classSails(r.class_ids)]] : []), ...(club && current ? [["Email", (r) => mailto(at.get(r.id)?.email)], ["Phone", (r) => tel(at.get(r.id)?.phone)]] : []), ["Public", (r) => (r.show_public ? "Yes" : "No"), "opt"], ["Term", (r) => `${date(r.from_date)}${r.to_date ? ` to ${date(r.to_date)}` : ""}`, "opt"], ...(club && current && may ? [["Portal access", portal]] : []),
    ["", (r) => may && h("span", { class: "actions" }, open && h("button", { type: "button", class: "btn", onclick: () => edit("Change this person", F(false), { ...r, email: at.get(r.id)?.email ?? r.email, phone: at.get(r.id)?.phone }, (v) => save(db.from("officials").update(read(v)).eq("id", r.id), "id"), (close) => action("Delete", async () => { await save(db.from("officials").delete().eq("id", r.id), "id"); close(); refresh(); }, { confirm: `Delete ${r.person_name}? To keep the history, set an Until date instead.` })) }, "Change"), club && current && r.email && at.has(r.id) && !at.get(r.id).is_primary && primary("set_primary_official", r.id, r.person_name, r.email))]], l, blank);
  const primary = (fn, p_id, name, email) => action("Make primary", async () => { await rpc(fn, { p_id }); toast(`${name} is the Primary Contact`); refresh(); }, { confirm: `Make ${name} the Primary Contact? Emails to ${o.name} then go to ${email}.` });
  const kind = (r) => pos(r.position_code)?.kind ?? "role", empty = ["president", "secretary", "treasurer"].filter((c) => !now.some((r) => r.position_code === c)).map((c) => pos(c).label.toLowerCase());
  const theirs = lists.filter((r) => r.org_id !== o.id), used = positions.filter((p) => theirs.some((r) => r.position_code === p.code));
  return [head("Committee and roles", right(downloadRegister(o, "committee", (r) => ({ ...r, position: pos(r.position_code)?.label })), open && h("button", { type: "button", class: "btn primary", onclick: () => edit("Add a person", F(true), { show_public: true, sort: now.length, from_date: today() }, addAll) }, "Add a person"))),
    h("p", null, club ? "Who does what. The State has these people as your club's contacts. Names and titles marked public are on the public site. A position gives no access to the Portal by itself." : "Who does what. Names and titles marked public are on the public site. A position gives no access to the Portal by itself."), may && !open && fromFeed("this list"), club && !reach.some((r) => r.is_primary) && h("p", { class: "notice" }, "There is no Primary Contact yet. The first person with an email becomes it."),
    club && now.length > 0 && empty.length > 0 && h("p", { class: "notice" }, `Not filled in yet: ${empty.join(", ")}.`),
    panel("Committee", list(now.filter((r) => kind(r) === "committee"), "Nobody is on the committee list yet.", true)), panel("Roles", list(now.filter((r) => kind(r) === "role"), "No other roles are listed yet.", true)),
    others.length > 0 && panel("Not on the committee", h("p", null, "The State also has these contacts for your club."), table([["Name", (r) => [r.name, r.is_primary && [" ", badge("Primary Contact", "good")]]], ["Email", (r) => mailto(r.email)], ["Phone", (r) => tel(r.phone)], ["For", (r) => pos(r.position_code)?.label ?? ""],
      ["", (r) => may && !r.is_primary && h("span", { class: "actions" }, r.email && primary("set_primary_contact", r.id, r.name, r.email), action("Delete", async () => { await save(db.from("org_contacts").delete().eq("id", r.id)); toast("Deleted"); refresh(); }, { confirm: `Delete ${r.name}?` }))]], others)),
    past.length > 0 && h("details", null, h("summary", null, `Before now (${past.length})`), list(past)),
    o.type === "state" && panel("Committees of the clubs", narrowed([["Club", (r) => h("a", { href: `#/org/${r.org_id}/officials` }, r.org)], ["Name", (r) => r.name], ["Title", (r) => r.title], ["Position", (r) => pos(r.position_code)?.label ?? "Something else"], ["Email", (r) => mailto(r.email)], ["Phone", (r) => tel(r.phone)]], theirs, [["all", "All", () => true], ...used.map((p) => [p.code, p.label, (r) => r.position_code === p.code])], (r) => `${r.org} ${r.name}`, "Nobody matches."))];
}
