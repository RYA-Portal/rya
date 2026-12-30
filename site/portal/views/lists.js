// Member and boat lists as CSV files: download, upload with a check first, and undo. The database decides what each row does: see 20261225000100_lists.sql.
// A State uploads one file for all its clubs: each club's rows are sent as that club's upload.
import { db, h, run, rpc, action, modal, confirmBox, panel, table, toast, badge, date, when, words, refresh, csv, base, state, readDay, keepsMembers, AppError, sys } from "../lib.js";

const YES = ["yes", "y", "true", "1", "x", "paid", "active"], NO = ["no", "n", "false", "0", "unpaid", "inactive", "not active"];
const yesNo = (t) => { const v = t.toLowerCase(); if (YES.includes(v)) return true; if (NO.includes(v)) return false; throw new AppError("must be Yes or No"); };
const day = (t) => { const d = readDay(t); if (!d) throw new AppError("must be like 2027-04-10 or 10/4/2027"); return d; };
const oneOf = (map) => (t) => { const v = Object.keys(map).find((k) => [k, ...map[k]].includes(t.toLowerCase())); if (!v) throw new AppError(`must be ${Object.keys(map).map(words).join(", ")}`); return v; };
// A spreadsheet drops the zero at the front of a phone number.
const phone = (t) => (/^[23478]\d{8}$/.test(t) ? `0${t}` : t);
const TYPES = { senior: ["full", "full member", "adult", "ordinary"], junior: ["youth"], family: [], social: [], life: ["life member"], affiliate: ["associate"] };
const FROM = { class: ["class association"], personal: ["arya", "arya personal number"], club: ["this club"] };

// Each column: the field, its heading, other headings that mean the same, and how to read a cell. "out" columns are in downloads only.
const LISTS = {
  memberships: { name: "members", one: "member", needs: ["given_name", "family_name"], columns: [
    ["ext_id", "Member number", ["member no", "membership number", "membership no", "member id"]], ["given_name", "Given name", ["given names", "first name", "christian name"]], ["family_name", "Family name", ["surname", "last name"]],
    ["type", "Membership", ["membership type", "member type", "type", "category"], oneOf(TYPES), words], ["status", "Status", [], (t) => t.toLowerCase(), (v) => ({ pending: "Waiting for the State", returned: "Sent back", active: "Approved", lapsed: "Ended" })[v]],
    ["paid", "Paid", [], yesNo], ["paid_on", "Paid on", ["date paid", "payment date"], day], ["arya_no", "ARYA number", ["arya", "arya no"]], ["dob", "Date of birth", ["dob", "birth date", "birthday"], day], ["email", "Email", ["email address", "e mail"]],
    ["phone", "Phone", ["mobile", "phone number", "mobile phone", "mobile number", "telephone"], phone], ["address", "Address", ["postal address", "street address", "home address"]], ["guardian_name", "Parent or guardian", ["guardian", "parent", "guardian name", "parent name"]],
    ["guardian_email", "Parent or guardian's email", ["guardian email", "parent email"]], ["guardian_phone", "Parent or guardian's phone", ["guardian phone", "parent phone"], phone], ["home_club", "Home club", []], ["news", "News by email", [], "out", (v) => (v == null ? "Not asked" : v)]] },
  boats: { name: "boats", one: "boat", needs: ["class"], columns: [
    ["ext_id", "Boat number", ["boat no", "boat id"]], ["class", "Class", ["boat class"]], ["hrn", "Hull number", ["hull no", "hrn", "hin", "hull registration number"]], ["sail_no", "Sail number", ["sail no", "sail"]], ["sail_no_type", "Sail number from", [], oneOf(FROM), words],
    ["model", "Design or model", ["design", "model"]], ["colour", "Hull colour", ["colour", "color"]], ["name", "Boat name", ["name"]], ["owner_no", "Owner's member number", ["owner number", "owner no", "member number"]], ["owner", "Owner", ["owner name", "skipper"]], ["active", "Active", [], yesNo],
    ["ended", "Off the list", [], yesNo], ["registration", "Registration", [], "out", words]] },
};
// The State's file: the same columns, after the club.
LISTS.allclubs = { ...LISTS.memberships, needs: ["club", ...LISTS.memberships.needs], columns: [["club", "Club", ["club name"]], ...LISTS.memberships.columns] };
const GONE = ["ended", "lapsed", "left", "resigned"];  // no longer in the club, so not part of the list
const plain = (t) => t.toLowerCase().replace(/[^a-z0-9]+/g, " ").trim(), count = (n, w) => `${n} ${n === 1 ? w : `${w}s`}`;

// ------------------------------------------------------------ writing a file
// A cell that starts like a formula gets a quote in front, so that a spreadsheet does not run it. Reading takes the quote off again.
const cell = (v) => { const t = v == null ? "" : v === true ? "Yes" : v === false ? "No" : String(v), safe = /^[=+\-@\t\r]/.test(t) ? `'${t}` : t; return /[",\r\n]/.test(safe) ? `"${safe.replaceAll('"', '""')}"` : safe; };
export const toCsv = (columns, rows) => "\uFEFF" + [columns.map((c) => c[1]), ...rows.map((r) => columns.map(([k, , , , show]) => (show ? show(r[k]) : r[k])))].map((r) => r.map(cell).join(",")).join("\r\n") + "\r\n";
export function saveFile(name, text) {
  const url = URL.createObjectURL(new Blob([text], { type: "text/csv;charset=utf-8" })), a = h("a", { href: url, download: name });
  document.body.append(a); a.click(); a.remove(); setTimeout(() => URL.revokeObjectURL(url), 10000);
}
/** A download button for a club's or State's list. season is for members only. */
export const downloadButton = (o, area, season) => keepsMembers(o) && action("Download", async () => {
  const L = LISTS[area], s = typeof season === "function" ? season() : season, rows = await (area === "boats" ? rpc("export_boats", { p_org_id: o.id }) : rpc("export_members", { p_org_id: o.id, p_season_id: s.id }));
  if (!rows.length) return toast(`There are no ${L.name} to download`);
  const more = o.type === "club" ? [] : area === "boats" ? [["clubs", "Clubs", []]] : [["club", "Club", []]], drop = o.type === "club" ? [] : ["owner_no", "ended"];
  saveFile([L.name, o.slug, s?.label].filter(Boolean).join("-") + ".csv", toCsv([...more, ...L.columns.filter(([k]) => !drop.includes(k))], rows));
  toast(`${count(rows.length, L.one)} downloaded. The file has personal details, so keep it safe.`);
});

// ------------------------------------------------------------ reading a file
async function readFile(file) {
  if (file.size > 5e6) throw new AppError("The file is larger than 5 MB.");
  const bytes = new Uint8Array(await file.arrayBuffer());
  if (bytes[0] === 0x50 && bytes[1] === 0x4b) throw new AppError("This is a spreadsheet. Save it as CSV first, then choose the CSV file.");
  // Excel's plain CSV is not UTF-8, so names with accents need the older alphabet.
  let text; try { text = new TextDecoder("utf-8", { fatal: true }).decode(bytes); } catch { text = new TextDecoder("windows-1252").decode(bytes); }
  const [head = [], ...body] = csv(text);
  if (!body.length) throw new AppError("The file has no rows under its headings.");
  return { head, body };
}
/** Which field each heading is, from the last upload, or else from the heading itself. */
export function matchColumns(area, head, saved = {}) {
  const used = new Set();
  return head.map((t) => {
    const known = Object.hasOwn(saved, t) ? saved[t] : LISTS[area].columns.find(([k, name, also, read]) => read !== "out" && [plain(name), ...also].includes(plain(t)) && !used.has(k))?.[0];
    if (!known || used.has(known)) return ""; used.add(known); return known;
  });
}
/** Turns the file's rows into what the database takes. A row with a cell nobody can read is kept back, with the reason. */
export function readRows(area, body, fields) {
  const { columns, needs } = LISTS[area], rows = [];
  body.forEach((cells, i) => {
    const row = { line: i + 2 }, bad = [];
    fields.forEach((k, j) => {
      const t = (cells[j] ?? "").replace(/^'(?=[=+\-@])/, "").trim(), col = columns.find((c) => c[0] === k); if (!k || !t) return;
      try { row[k] = typeof col[3] === "function" ? col[3](t) : t; } catch (e) { bad.push(`${col[1]} ${e.message}`); }
    });
    const gone = GONE.includes(row.status) || row.ended === true; delete row.status; delete row.ended;
    if (area === "boats" && row.class) row.class = row.class.toUpperCase();
    for (const k of needs) if (!row[k] && !bad.length) bad.push(`Needs a ${columns.find((c) => c[0] === k)[1].toLowerCase()}`);
    rows.push({ row, gone, bad: bad.join(". "), name: area === "boats" ? [row.class, row.sail_no ?? row.hrn].filter(Boolean).join(" ") : [row.given_name, row.family_name].filter(Boolean).join(" ") });
  });
  return rows;
}

const DOES = { created: ["New", "plain"], renewed: ["Joins this season", "plain"], back: ["Comes back", "plain"], updated: ["Changes", "plain"], possible: ["Question", "b-provisional"], rejected: ["Not saved", "b-withdrawn"] };
const label = (area, field) => LISTS[area].columns.find(([k]) => k === field)?.[1] ?? words(field);
const value = (v) => ({ true: "Yes", false: "No", "": "empty" })[v] ?? (/^\d{4}-\d\d-\d\d$/.test(v) ? date(v) : v);

/** The State's club with this name, short name or web name. Undefined when there is none, or more than one. */
function clubNamed(o, t) {
  const found = state.orgs.filter((c) => c.type === "club" && c.state_id === o.id && c.status === "active" && [c.name, c.short_name, c.slug].some((x) => x && plain(x) === plain(t)));
  return found.length === 1 ? found[0] : undefined;
}
/** Sends each club's rows as that club's own upload, one club at a time. A club that is refused keeps its reason on its own rows, and the others go on. */
async function sendByClub(rows, one) {
  const clubs = new Map(), out = { rows: [], absent: [], ended: 0 };
  for (const { club, ...row } of rows) clubs.set(club, [...(clubs.get(club) ?? []), row]);
  for (const [club, list] of clubs) {
    try { out.rows.push(...(await one(club, list)).rows); } catch (e) { if (!(e instanceof AppError)) throw e; out.rows.push(...list.map((r) => ({ line: r.line, status: "rejected", reason: e.message }))); }
  }
  return out;
}

/** Uploads a club's list, or the State's list for all its clubs: choose the file, see what each row does, then save. */
export async function uploadList(o, area, season) {
  const theState = o.type === "state", kind = theState ? "allclubs" : area, L = LISTS[kind], [config] = theState ? [] : await run(db.from("club_data_config").select("csv_mapping").eq("club_id", o.id).eq("area", area));
  const file = h("input", { type: "file", accept: ".csv,text/csv", "aria-label": "CSV file" }), columnsBox = h("div"), out = h("div", { "aria-live": "polite" });
  let data, fields, turn = 0;
  const send = (rows, p_save, p_end = []) => (theState ? sendByClub(rows, (p_club_id, p_rows) => rpc("import_list", { p_club_id, p_area: area, p_season_id: season.id, p_rows, p_save })) : rpc("import_list", { p_club_id: o.id, p_area: area, p_season_id: season?.id ?? null, p_rows: rows, p_save, p_end, p_mapping: p_save && fields.join() !== matchColumns(kind, data.head).join() ? Object.fromEntries(data.head.map((t, i) => [t, fields[i]])) : null }));
  const wrong = (e) => { if (!(e instanceof AppError)) throw e; out.replaceChildren(h("p", { class: "notice error", role: "alert" }, e.message)); };

  const clubColumn = theState ? [["Club", (r) => r.club ?? ""]] : [];
  const check = async () => {
    const me = ++turn, missing = L.needs.filter((k) => !fields.includes(k));
    if (missing.length) return out.replaceChildren(h("p", { class: "notice error", role: "alert" }, `Choose which column is ${missing.map((k) => label(kind, k).toLowerCase()).join(" and which is ")}.`));
    out.replaceChildren(h("p", null, "Checking the file…"));
    const read = readRows(kind, data.body, fields);
    if (theState) for (const r of read) { const c = r.row.club && clubNamed(o, r.row.club); r.club = c?.name ?? r.row.club; if (c) r.row.club = c.id; else if (r.row.club) r.bad = [r.bad, `${r.row.club} is not the name of an active club in this State`].filter(Boolean).join(". "); }
    const rows = read.filter((r) => !r.gone), good = rows.filter((r) => !r.bad);
    const answer = good.length ? await send(good.map((r) => r.row), false) : { rows: [], absent: [] };
    if (me !== turn) return;  // another file or column was chosen meanwhile
    const says = new Map(answer.rows.map((r) => [r.line, r])), all = rows.map((r) => ({ line: r.row.line, name: r.name, club: r.club, ...(r.bad ? { status: "rejected", reason: r.bad } : says.get(r.row.line)), row: r.row })), n = (...s) => all.filter((r) => s.includes(r.status)).length;
    for (const r of all) if (r.status === "possible") r.pick = h("select", { "aria-label": `Who is ${r.name}?` }, h("option", { value: "" }, "Choose who this is"), r.matches.map((m) => h("option", { value: m.person_id }, `Same person as ${m.name}${m.clubs?.length ? `, ${m.clubs.join(", ")}` : ""} (same ${m.why})`)), h("option", { value: "new" }, "Someone else"));
    const does = (r) => h("span", null, r.reason, r.pick, (r.changes ?? []).map((c, i) => [i > 0 && h("br"), `${label(area, c.field)}: ${value(c.old)} to ${value(c.new)}`]), r.warning && h("small", null, r.changes && h("br"), r.warning));
    // The State sends only what changes something, so that a club with nothing new has no upload on its list.
    const keep = () => all.filter((r) => !r.reason && !(theState && r.status === "unchanged") && (!r.pick || r.pick.value)).map((r) => (r.pick ? { ...r.row, ...(r.pick.value === "new" ? { new: true } : { person_id: r.pick.value }) } : r.row));
    // Offered for members only, and only with every row in order: a row nobody could read may be one of these people.
    const endAll = area === "memberships" && answer.absent.length > 0 && n("rejected") === 0 && rows.length > 0 && h("input", { type: "checkbox", onchange: (e) => { if (e.target.checked) someone.open = true; } });
    const save = async () => {
      const list = keep(), end = endAll?.checked ? answer.absent.map((x) => x.id) : []; if (!list.length) return toast("Nothing in the file can be saved yet");
      if (end.length && list.length < rows.length) throw new AppError("Answer who each person is first, so that nobody in the file loses their membership.");
      if (end.length && !(await confirmBox(`End the membership of ${count(end.length, "member")} not in the file, for ${season.label}? You can undo the upload for 7 days.`, "End and save"))) return;
      const done = await send(list, true, end), sent = new Set(list.map((r) => r.line)), left = [...all.filter((r) => !sent.has(r.line) && r.status !== "unchanged").map((r) => ({ ...r, reason: r.reason ?? "Nobody chose who this is" })), ...done.rows.filter((r) => ["rejected", "possible"].includes(r.status)).map((r) => ({ ...r, reason: r.reason ?? "May already be recorded. Upload this row again" }))];
      const saved = done.rows.filter((r) => ["created", "renewed", "back", "updated"].includes(r.status)).length;
      toast(`${count(saved, L.one)} saved${done.ended ? `, ${count(done.ended, "membership")} ended` : ""}`); refresh();
      if (left.length) modal(`${count(left.length, "row")} not saved`, h("div", null, h("p", null, "Fix these in the file and upload it again. Rows that are already saved stay as they are."), table([["Line", (r) => String(r.line)], ...clubColumn, [words(L.one), (r) => r.name], ["Why", (r) => r.reason]], left)));
    };
    const someone = h("details", null, h("summary", null, `On the list but not in the file (${answer.absent.length})`), h("ul", null, answer.absent.map((x) => h("li", null, x.name ?? x))));
    const something = endAll || n("created", "renewed", "back", "updated", "possible") > 0;
    out.replaceChildren(...[h("p", null, h("strong", null, "Nothing is saved yet. "), `${n("created", "renewed", "back")} to add, ${n("updated")} to change, ${n("unchanged")} the same, ${n("possible")} to answer, ${n("rejected")} that cannot be saved.${read.length > rows.length ? ` ${count(read.length - rows.length, "row")} left out, because the file says they have left.` : ""}`),
      all.length > n("unchanged") && table([["Line", (r) => String(r.line)], ...clubColumn, [words(L.one), (r) => h("strong", null, r.name || "No name")], ["Result", (r) => badge(...DOES[r.status])], ["Details", does]], all.filter((r) => r.status !== "unchanged")),
      answer.absent.length > 0 && [someone, endAll ? h("div", { class: "field check" }, h("label", null, endAll, `End the membership of the ${answer.absent.length} not in the file`), h("small", null, "Leave this empty if the file has only some of your members."))
        : h("p", null, area === "boats" ? "Nothing changes for boats that are not in the file. Take a boat off the list on the Boats screen if it has left the club." : "Nothing changes for members who are not in the file. To end their memberships together, fix the rows that cannot be saved first.")],
      something ? h("p", { class: "actions" }, action("Save", save, { kind: "primary" })) : h("p", null, "There is nothing to save.")].flat().filter(Boolean));
  };
  const showColumns = () => columnsBox.replaceChildren(h("details", { open: L.needs.some((k) => !fields.includes(k)) }, h("summary", null, "Which column is which"), h("div", { class: "form" }, data.head.map((t, i) => {
    const pick = h("select", { id: `col${i}`, onchange: (e) => { fields[i] = e.target.value; if (fields[i]) fields.forEach((k, j) => { if (j !== i && k === fields[i]) { fields[j] = ""; columnsBox.querySelector(`#col${j}`).value = ""; } }); check().catch(wrong); } }, h("option", { value: "" }, "Leave out"), L.columns.filter((c) => c[3] !== "out").map(([k, name]) => h("option", { value: k }, name)));
    pick.value = fields[i]; return h("div", { class: "field" }, h("label", { for: `col${i}` }, t || `Column ${i + 1}`), pick);
  }))));
  file.addEventListener("change", async () => {
    if (!file.files[0]) return;
    turn++; columnsBox.replaceChildren(); out.replaceChildren();
    try { data = await readFile(file.files[0]); fields = matchColumns(kind, data.head, config?.csv_mapping); showColumns(); await check(); } catch (e) { wrong(e); }
  });
  const sheet = theState ? "members-template-state.xlsx" : "members-template.xlsx";
  const blank = () => saveFile(`${L.name}-template${theState ? "-state" : ""}.csv`, toCsv(L.columns.filter(([k, , , read]) => read !== "out" && !["status", "ended"].includes(k)), []));
  modal(area === "boats" ? "Upload boats" : `Upload ${theState ? "all clubs' members" : "members"} for ${season.label}`, h("div", { class: "upload" }, h("p", null, "Choose a CSV file. You see what each row does before anything is saved. An empty cell never clears what is already recorded.", theState && " The Club column says which club each member belongs to. To undo a club's part, open the club's Members screen within 7 days."),
    h("p", { class: "actions" }, file, area === "memberships" && h("a", { class: "btn", href: `${base}/portal/files/${sheet}`, download: sheet }, "Get a spreadsheet to fill in"), h("button", { type: "button", class: "btn", onclick: blank }, "Get an empty file")), columnsBox, out));
}

// ------------------------------------------------------------ undo, and the log of downloads
export async function recentUploads(o, area) {
  const rows = await rpc("recent_imports", { p_club_id: o.id, p_area: area }), L = LISTS[area];
  const undo = (r) => action("Undo", async () => {
    const { removed, kept, back } = await rpc("undo_import", { p_id: r.id });
    toast([`${count(removed, L.one)} removed.`, back > 0 && `${count(back, "membership")} given back.`, kept > 0 && `${kept} stay${kept === 1 ? "s" : ""}, because the State has approved them or they are in use.`].filter(Boolean).join(" ")); refresh();
  }, { confirm: `${r.created ? `Remove the ${count(r.created, L.one)} this upload added? Anyone the State has approved stays.` : "Undo this upload?"}${r.ended ? ` The ${count(r.ended, "membership")} it ended come${r.ended === 1 ? "s" : ""} back.` : ""} Details it changed stay changed.` });
  return rows.length > 0 && panel("Uploads in the last 7 days", table([["When", (r) => sys(when(r.at))], ...(area === "boats" ? [] : [["Season", (r) => r.season]]), ["Result", (r) => `${r.created} added, ${r.updated} changed${r.ended ? `, ${r.ended} ended` : ""}`], ["", (r) => (r.undone ? "Undone" : r.created + r.ended > 0 && undo(r))]], rows));
}
export async function downloadLog(o) {
  const rows = await rpc("export_list", { p_org_id: o.id });
  return panel("Downloads", h("p", null, "Who downloaded a list with personal details."), table([["When", (r) => sys(when(r.at))], ["Who", (r) => r.who ?? "Someone whose sign-in is gone"], ...(o.type === "club" ? [] : [["List of", (r) => r.org]]), ["List", (r) => [words(r.list), r.season].filter(Boolean).join(", ")], ["Rows", (r) => String(r.row_count)]], rows, "Nobody has downloaded a list yet."));
}
