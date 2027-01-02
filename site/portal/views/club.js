// Club settings: details, venues, access, keys and links, and the club website.
import { icon, db, h, run, rpc, save, form, panel, table, action, modal, toast, badge, date, when, words, refresh, base, apiUrl, isSystem, isNational, has, classOptions, showOnce, today, AppError, sys, head, right } from "../lib.js";
import { downloadLog } from "./lists.js";
import { forgetLook, sectionPicker, sitePreview, styleGuide } from "./look.js";
import { APPEARANCES, DEFAULTS, FONTS, ICON_STYLES, LAYOUTS, PAGES, SPACINGS, THEMES, inState, settings } from "../../assets/theme.js";

export const areaSource = async (o, area) => (o.type !== "club" ? "portal" : (await run(db.from("club_data_config").select("source").eq("club_id", o.id).eq("area", area)))[0]?.source ?? "portal");
export const fromFeed = (what) => h("p", { class: "notice" }, `Your club's own system sends ${what}. Change them there. The State admin can switch this back to the Portal in Data and keys.`);
/** Opens a form in a box, and closes it when the save works. */
export function edit(name, fields, values, submit, extra) { const box = modal(name, form(fields, values, { submit: async (v) => { await submit(v); box.close(); toast("Saved"); refresh(); }, extra: extra?.(() => box.close()) })); }

// ------------------------------------------------------------ status and parts
const PARTS = [["racing", "Racing: Season and Season notice"], ["results", "Results"], ["fees", "Fees and joining, and Applications"], ["website", "Website"]];
const runsState = (c) => isSystem() || has(c.state_id, "state_admin");
/** Mirrors app.guard_orgs and set_club_modules. */
export const canManage = (c) => c.type === "club" && (runsState(c) || has(c.id, "club_admin"));
/** A club's status, and the parts of the Portal it sees. Its own admin switches between active and inactive. The State does the rest. */
export async function manageClub(c) {
  const have = (await run(db.from("org_modules").select("module").eq("org_id", c.id))).map((m) => m.module), boss = runsState(c), reload = () => dispatchEvent(new Event("rya:reload"));
  const to = (label, status, q) => action(label, async () => { await save(db.from("orgs").update({ status }).eq("id", c.id), "id"); toast("Saved"); box.close(); reload(); }, { confirm: q });
  const box = modal(c.name, h("div", null, h("p", null, `Status: ${words(c.status)}`), !boss && !["active", "inactive"].includes(c.status) && h("p", null, "Your State changes this."),
    h("p", { class: "actions" }, (boss ? ["lapsed", "inactive", "suspended"] : ["inactive"]).includes(c.status) && to("Make active", "active", `Make ${c.name} active?`),
      boss && c.status === "active" && to("Mark as lapsed", "lapsed", `Mark ${c.name} as lapsed? It stays in the list with a note.`),
      (boss ? ["active", "lapsed"] : ["active"]).includes(c.status) && to("Make inactive", "inactive", `Make ${c.name} inactive? It leaves the public club list and the calendar. Its final results stay and still count in rankings. Its admins can still sign in.`),
      boss && ["active", "lapsed", "inactive"].includes(c.status) && to("Suspend", "suspended", `Suspend ${c.name}? It leaves the public site, its admins lose access and its keys stop working.`)),
    form([{ name: "p_modules", label: "Parts of the Portal this club sees", type: "checks", options: PARTS, hint: "A new club has registers and email only. This hides screens and changes nobody's access." }], { p_modules: have }, { label: "Save", submit: async (v) => { await rpc("set_club_modules", { p_club_id: c.id, ...v }); toast("Saved"); box.close(); reload(); } })));
}

// ------------------------------------------------------------ details and venues
export async function details(o) {
  const [[row], venues, picked] = await Promise.all([run(db.from("orgs").select("name,short_name,legal_name,location,website_url").eq("id", o.id)), run(db.from("venues").select("*").eq("org_id", o.id).order("name")), run(db.from("org_classes").select("class_id").eq("org_id", o.id))]);
  const canRename = isSystem() || (o.type === "club" ? has(o.state_id, "state_admin") : isNational("arya_admin")), have = picked.map((p) => p.class_id);
  const VENUE = [{ name: "name", label: "Venue name", required: true, max: 120 }, { name: "address", label: "Address", max: 300 }, { name: "waterway", label: "Lake or waterway", max: 120 }, { name: "lat", label: "Latitude", type: "number", step: "any", min: "-90", maxValue: "90", hint: "Optional. Right-click the spot in an online map to copy it." }, { name: "lng", label: "Longitude", type: "number", step: "any", min: "-180", maxValue: "180" }, { name: "active", label: "In use", type: "checkbox" }];
  return [head("Details", canManage(o) && right(h("button", { type: "button", class: "btn", onclick: () => manageClub(o) }, "Manage"))),
    o.status === "inactive" && h("p", { class: "notice" }, "This club is inactive, so it is not on the public site. Press Manage to make it active."),
    form([{ name: "name", label: "Name", required: true, max: 120, disabled: !canRename, hint: canRename ? null : "The level above you can change this." }, { name: "short_name", label: "Short name", max: 20 }, o.type === "state" && { name: "legal_name", label: "Full name of the association", max: 160, wide: true, hint: "Used in each Notice of Race." }, { name: "location", label: "Where you sail", max: 200, wide: true, hint: "Shown in the club list, such as Rowland Reserve, Bayview." },
      { name: "website_url", label: "Own website", type: "url", placeholder: "https://" }, h("p", null, "Email addresses and phone numbers are in ", o.type === "club" ? h("a", { href: `#/org/${o.id}/officials` }, "Committee and roles") : h("a", { href: `#/org/${o.id}/contacts` }, "Contacts"), ".")], row,
      { done: "Details saved", submit: (v) => save(db.from("orgs").update(v).eq("id", o.id), "id") }),
    o.type === "club" && panel("Classes you sail", form([{ name: "ids", label: "Classes", type: "checks", options: classOptions(), hint: "Taking a class off also takes it off the people on your committee list who look after it." }], { ids: have }, { label: "Save classes", done: "Classes saved", submit: async ({ ids }) => {
      const add = ids.filter((i) => !have.includes(i)), drop = have.filter((i) => !ids.includes(i));
      if (add.length) await run(db.from("org_classes").insert(add.map((class_id) => ({ org_id: o.id, class_id }))));
      if (drop.length) await run(db.from("org_classes").delete().eq("org_id", o.id).in("class_id", drop));
      refresh();
    } })),
    panel(["Venues", h("button", { type: "button", class: "btn", onclick: () => edit("Add a venue", VENUE, { active: true }, (x) => save(db.from("venues").insert({ ...x, org_id: o.id }))) }, "Add a venue")], table([["Name", (v) => v.name], ["Address", (v) => v.address ?? ""], ["Status", (v) => (v.active ? "In use" : "Not in use")], ["", (v) => h("button", { type: "button", class: "btn", onclick: () => edit("Change venue", VENUE, v, (x) => save(db.from("venues").update(x).eq("id", v.id))) }, "Change")]], venues, "Add the places you sail, so events can use them."))];
}

// ------------------------------------------------------------ access
export async function access(o) {
  const [rows, roles, sends] = await Promise.all([rpc("org_access", { p_org_id: o.id }), rpc("grantable_roles", { p_org_id: o.id }), rpc("sends_email", { p_org_id: o.id })]);
  const admins = rows.filter((r) => r.kind === "role" && r.role === "club_admin").length;
  const give = () => { const box = modal("Give access", form([{ name: "p_email", label: "Email address", type: "email", required: true, wide: true }, { name: "p_role", label: "Access", type: "select", required: true, options: roles.map((r) => [r.code, r.label]) }], null, { label: "Give access", submit: async (v) => { await rpc("grant_role", { ...v, p_org_id: o.id }); box.close(); toast(`${v.p_email} now has this access, or gets it at first sign in`); refresh(); } })); };
  return [head("Access", right(roles.length > 0 && h("button", { type: "button", class: "btn primary", onclick: give }, "Give access"))), h("p", null, "Who can work in the Portal here. Someone without an account gets access when they first sign in with that address."),
    !sends && h("p", { class: "notice" }, "Email is switched off, so nobody is told when you give them access. Tell them yourself, and ask them to create an account with the same address."),
    o.type === "club" && admins < 2 && h("p", { class: "notice" }, "Keep at least two club admins, so the club is never locked out."),
    table([["Email", (r) => r.email], ["Access", (r) => r.label], ["Status", (r) => (r.kind === "role" ? ["Since ", sys(date(r.since))] : badge("Invited"))],
      ["", (r) => (r.kind === "role" ? action("End access", async () => { await rpc("end_role", { p_id: r.id }); toast("Access ended"); refresh(); }, { confirm: `End ${r.label} for ${r.email}? It stops at once.` }) : action("Withdraw invitation", async () => { await rpc("revoke_invite", { p_id: r.id }); refresh(); }))]], rows, "Nobody has access yet.")];
}

// ------------------------------------------------------------ where data comes from
const KEPT = { portal: "Portal", feed: "Club's own system (Feed)", msr: "mySailingResults" };
const SWITCH = { portal: ["Switch to Portal", (a) => `Switch ${a} to the Portal? Nothing else can then change it.`], feed: ["Switch to Feed", (a) => `Switch ${a} to Feed? It can then no longer be edited here.`], msr: ["Read from mySailingResults", (a) => `Read ${a} from mySailingResults? It can then no longer be edited here.`] };
const AREAS = { club: "Club details", officials: "Committee and roles", events: "Club events", memberships: "Members", boats: "Boats", results: "Results of club events" };
export async function clubData(o) {
  const [config, keys, syncs, faults, [msr], queue] = await Promise.all([run(db.from("club_data_config").select("*").eq("club_id", o.id)), run(db.from("sync_keys").select("id,label,prefix,scopes,last_used_at,expires_at,revoked_at").eq("club_id", o.id).is("revoked_at", null).order("created_at")),
    run(db.from("sync_log").select("*").eq("club_id", o.id).order("at", { ascending: false }).limit(20)), rpc("my_club_faults", { p_club_id: o.id }), run(db.from("club_msr_config").select("*").eq("club_id", o.id)), run(db.from("msr_sync_queue").select("status").eq("club_id", o.id).neq("status", "done").limit(1000))]);
  const reads = (a) => config.find((c) => c.area === a)?.source === "msr", src = (a) => config.find((c) => c.area === a)?.source ?? "portal", mayset = isSystem() || has(o.state_id, "state_admin");
  const newKey = () => { const box = modal("Create a key", form([{ name: "p_label", label: "Name", required: true, max: 60, placeholder: "Such as Club website" }, { name: "p_scopes", label: "What it may send", type: "checks", options: [["club", "Club details"], ["officials", "Committee and roles"], ["events", "Events"], ["memberships", "Members"], ["boats", "Boats"], ["results", "Results"], ["status", "Read status"]] }, { name: "p_expires_months", label: "Expires after", type: "select", required: true, options: [[12, "12 months"], [6, "6 months"], [24, "24 months"]] }], { p_scopes: ["events", "status"] }, { label: "Create key", submit: async (v) => { if (!v.p_scopes.length) throw new AppError("Choose at least one thing the key may send."); const r = await rpc("issue_sync_key", { ...v, p_club_id: o.id, p_expires_months: Number(v.p_expires_months) }); box.close(); refresh(); setTimeout(() => showOnce("Your new key", r.key, "Copy it now and keep it in your own system's settings. It is not shown again.")); } })); };
  return [head("Data and keys"),
    panel("Where each area is kept", h("p", null, mayset ? "Portal means people edit it here. Feed means the club's own system sends it. A club that already sends its events or results to mySailingResults can have them read from there." : "Your State admin can switch an area between the Portal, your own system and mySailingResults."),
      table([["Area", (a) => AREAS[a]], ["Kept in", (a) => KEPT[src(a)]], ["", (a) => mayset && ["portal", "feed", ...(a === "events" || (a === "results" && reads("events")) ? ["msr"] : [])].filter((s) => s !== src(a)).flatMap((s) => [action(SWITCH[s][0], async () => { await save(db.from("club_data_config").upsert({ club_id: o.id, area: a, source: s, effective_from: today() })); refresh(); }, { confirm: SWITCH[s][1](AREAS[a]) }), " "])]], Object.keys(AREAS))),
    panel(["Feed keys", h("button", { type: "button", class: "btn", onclick: newKey }, "Create a key")], h("p", null, "A key lets the club's own system send data. ", h("a", { href: `${base}/help/api/` }, "Read the Feed API guide"), "."), h("p", null, "Address: ", h("code", null, `${apiUrl}/functions/v1/feed/v1`)),
      table([["Name", (k) => k.label], ["Starts with", (k) => sys(`rya_${k.prefix}`)], ["May send", (k) => k.scopes.map(words).join(", ")], ["Last used", (k) => (k.last_used_at ? sys(when(k.last_used_at)) : "Never")], ["Expires", (k) => (Date.parse(k.expires_at) < Date.now() ? badge("Expired", "b-withdrawn") : sys(date(k.expires_at)))],
        ["", (k) => [action("Replace", async () => { const r = await rpc("regenerate_sync_key", { p_id: k.id }); refresh(); setTimeout(() => showOnce("Your new key", r.key, "Copy it now. The old key keeps working for 7 days.")); }, { confirm: "Create a new key in place of this one? The old key works for 7 more days." }), " ", action("Revoke", async () => { await rpc("revoke_sync_key", { p_id: k.id }); toast("Key revoked"); refresh(); }, { confirm: "Revoke this key? Your system stops being able to send data at once." })]]], keys, "No keys yet.")),
    panel("Recent uploads", table([["When", (s) => sys(when(s.at))], ["Area", (s) => words(s.area)], ["Result", (s) => sys(`${s.created} created, ${s.updated} updated, ${s.unchanged} unchanged, ${s.rejected} rejected`)], ["Reasons", (s) => [...new Set((s.reasons ?? []).map((r) => r.reason))].slice(0, 3).join(" ")]], syncs, "Nothing has been sent yet.")),
    await downloadLog(o),
    faults.length > 0 && panel("Problems", table([["Last seen", (f) => sys(when(f.last_seen))], ["Problem", (f) => f.message], ["Times", (f) => sys(f.count)], ["Status", (f) => words(f.status)]], faults)),
    panel("mySailingResults", h("p", null, reads("events") ? `Your club events, and ${reads("results") ? "their results" : "links to their results"}, are read from mySailingResults every hour.` : "Sends your club events to mySailingResults, so you do not enter them twice."), src("events") === "feed" && h("p", { class: "notice" }, "Your club's own system sends its events, so the Portal does not send them to mySailingResults."),
      src("events") === "msr" && h("p", null, "Last read: ", sys(msr?.last_read_at ? when(msr.last_read_at) : "never"), "."), src("events") === "msr" && !msr?.msr_club_id && h("p", { class: "notice" }, "Add the club number to start."),
      src("events") === "msr" && form([{ name: "p_msr_club_id", label: "mySailingResults club number", type: "number", min: "1", required: true }], { p_msr_club_id: msr?.msr_club_id }, { done: "Saved", submit: async (v) => { await rpc("set_msr_config", { ...v, p_enabled: false, p_draft: msr?.push_provisional_as_draft ?? true, p_api_key_ref: null, p_club_id: o.id }); refresh(); } }),
      src("events") === "portal" && msr?.enabled && h("p", null, `Key: ${words(msr.key_status ?? "missing")}. Last sent: `, sys(msr.last_ok_at ? when(msr.last_ok_at) : "never"), ". Waiting: ", sys(queue.filter((q) => ["pending", "working"].includes(q.status)).length), ". Needs a look: ", sys(queue.filter((q) => ["failed", "needs_review"].includes(q.status)).length), "."),
      src("events") === "portal" && form([{ name: "p_enabled", label: "Send our events to mySailingResults", type: "checkbox", hint: "Final results of club days follow, once the State has opened results." }, { name: "p_msr_club_id", label: "mySailingResults club number", type: "number", min: "1" }, { name: "p_draft", label: "Send provisional events as drafts", type: "checkbox" }],
        { p_enabled: msr?.enabled, p_msr_club_id: msr?.msr_club_id, p_draft: msr?.push_provisional_as_draft ?? true }, { done: "Saved", submit: async (v) => { await rpc("set_msr_config", { ...v, p_api_key_ref: null, p_club_id: o.id }); refresh(); }, extra: msr?.enabled && action("Send all coming events now", async () => toast(`${await rpc("msr_push_season", { p_club_id: o.id })} events are queued`)) }))];
}

// ------------------------------------------------------------ website
const PLAIN = "A web address that starts with https://.";
export async function website(o) {
  const [[site], [joining], [st], [spot], states] = await Promise.all([run(db.from("club_site").select("*").eq("club_id", o.id)), run(db.from("membership_settings").select("is_open").eq("org_id", o.id)), run(db.from("states_public").select("slug").eq("id", o.state_id)), run(db.from("venues").select("id").eq("org_id", o.id).eq("active", true).not("lat", "is", null).not("lng", "is", null).limit(1)), run(db.from("state_sites_public").select("published").eq("state_id", o.state_id))]), v = site ?? { mode: "listing", tiers: [] };
  // Read from the public view: a club's own admin cannot open the State's record. No row means the State is not on the public site yet.
  const url = st && `${location.origin}${base}/${st.slug}/c/${o.slug}/`;
  let saved = site, before, added;   // before: what the form held when it was last the same as the draft
  const { published, published_at } = site ?? {}, plain = (x) => JSON.stringify(sorted(x));
  const waiting = () => { const { published, published_at, updated_at, club_id, ...draft } = saved ?? {}; return !published || plain(draft) !== plain(published); };
  const stateLook = states[0]?.published, tiers = tierEditor(v.tiers);
  // While the club has its State's colours, its own two are out of the way.
  const pickers = (on) => { for (const k of ["brand_colour", "accent_colour"]) el.elements[k].closest(".field").hidden = on && !!stateLook; };
  const now = settings(v), sections = sectionPicker(now.home_sections), preview = sitePreview(o), guide = styleGuide();
  const read = (x) => ({ ...x, home_sections: sections.read(), tiers: tiers.read() });
  const parts = Object.fromEntries(TABS.map(([k]) => [k, h("div", { class: "form", "data-part": k })]));
  const el = form([
    parts.look, { name: "theme", label: "Theme", type: "choice", options: THEMES }, { name: "appearance", label: "Background", type: "choice", options: APPEARANCES }, { name: "font", label: "Lettering", type: "choice", options: FONTS },
    stateLook ? { name: "state_colours", label: "Use our State's colours", type: "checkbox", hint: "Take the tick off to pick your own." } : [], { name: "brand_colour", label: "Club colour", type: "color" }, { name: "accent_colour", label: "Button colour", type: "color" }, h("small", null, "Shades are adjusted where needed, so text is always easy to read."),
    { name: "spacing", label: "Spacing in the Portal", type: "choice", options: SPACINGS }, { name: "icons", label: "Icons in the Portal", type: "choice", options: ICON_STYLES },
    { name: "logo_url", label: "Logo address", wide: true, hint: PLAIN }, { name: "hero_url", label: "Main photo address", wide: true, hint: `${PLAIN} Only use photos you have permission to show.` },
    parts.pages, { name: "mode", label: "What the club uses", type: "select", required: true, options: [["full", "Full club website"], ["embed", "Calendar or weather on our own website"], ["listing", "Club listing only"]], wide: true, hint: "The look is also used on this club's Portal screens, whichever you choose." },
    { name: "home_layout", label: "Home page layout", type: "choice", options: LAYOUTS }, sections.el, !spot && h("p", { class: "notice" }, "Wind and weather needs the latitude and longitude of your venue. Add them in ", h("a", { href: `#/org/${o.id}/details` }, "Details"), "."), { name: "pages", label: "Other pages", type: "checks", options: PAGES, hint: "The home page is always there." },
    h("details", null, h("summary", null, "Show the calendar on your own website"), h("p", null, "Paste this where the calendar should go."), h("pre", { tabindex: "0" }, h("code", null, `<script src="${location.origin}${base}/embed/calendar.js" data-club="${o.slug}" data-scope="club"></script>`))),
    h("details", null, h("summary", null, "Show the weather on your own website"), h("p", null, "Paste this where the forecast should go. It starts a few minutes after your venue has a latitude and longitude, and then updates every hour."), h("pre", { tabindex: "0" }, h("code", null, `<script src="${location.origin}${base}/embed/weather.js" data-club="${o.slug}"></script>`))),
    parts.words, { name: "headline", label: "Headline", max: 80, placeholder: "Such as Season 26/27" }, { name: "eyebrow", label: "Line under the headline", max: 80, placeholder: "Such as Established 1998" }, { name: "intro", label: "Introduction", type: "textarea", max: 600, rows: 3, wide: true },
    { name: "about_md", label: "About the club", type: "textarea", rows: 14, max: 20000, wide: true, hint: "Start a line with ## for a heading, or - for a list." },
    parts.membership, { name: "membership_intro", label: "Membership introduction", type: "textarea", max: 600, rows: 2, wide: true }, joining?.is_open && h("p", { class: "notice" }, "You take applications online, so your page shows the memberships and prices in ", h("a", { href: `#/org/${o.id}/fees` }, "Fees and joining"), ". The list and the join form address below are not used."), tiers.el, { name: "join_url", label: "Join form address", type: "url", placeholder: "https://" }, { name: "constitution_url", label: "Constitution address", type: "url", placeholder: "https://" }], { ...v, ...now },
  { label: "Save draft", submit: async () => { await store(); toast("Draft saved. Publish when you are ready."); },
    // A membership type with no name yet stops a save, but not the preview.
    change: (x) => { pickers(x.state_colours); guide.show(inState(x, stateLook)); try { preview.show(read(x), added); added = null; } catch (e) { if (!(e instanceof AppError)) throw e; } } });
  /** What the form holds. A membership type with no name counts as a change. */
  const held = () => { try { return plain(read(el.read())); } catch (e) { if (e instanceof AppError) return null; throw e; } };
  async function store() { const row = { ...read(el.read()), club_id: o.id }, now = held(); saved = await save(saved ? db.from("club_site").update(row).eq("club_id", o.id) : db.from("club_site").insert(row)); before = now; say(); }
  const publish = action("Publish changes", async () => {
    if (!el.reportValidity()) return;
    if (!saved || held() !== before) await store();
    await rpc("publish_club_site", { p_club_id: o.id }); forgetLook(); toast("Published. The Portal has the new look now, and the public site has it in a few minutes."); refresh();
  }, { kind: "primary" });
  // Whether the live site has what was published. Its address changes with each update, so the browser does not show an old copy.
  const status = h("span", { role: "status" }), live = h("span"), link = url && h("a", { href: url }, "See the live site");
  async function follow() {
    for (let i = 0; i < 40; i++) {
      const built = await fetch(`${base}/built.json`, { cache: "no-store" }).then((r) => (r.ok ? r.json() : null)).catch(() => null), done = built && Date.parse(built.at) > Date.parse(published_at);
      live.textContent = done ? "The live site has it. " : "The live site has it in a few minutes. ";
      if (done) { link.href = `${url}?v=${Date.parse(built.at).toString(36)}`; return; }
      await new Promise((ok) => setTimeout(ok, 15000)); if (!live.isConnected) return;
    }
  }
  if (published && url) follow();
  function say() {
    const typed = before !== undefined && held() !== before, wait = waiting(); publish.disabled = !!saved && !typed && !wait;
    status.replaceChildren(...(typed ? ["This screen has changes that are not saved yet. "] : !saved ? ["Fill this in, then publish it, or save a draft first. "] : !wait ? ["Published ", sys(when(published_at)), ". "] : [published ? "Your draft is saved, and not published yet. " : "Saved as a draft. Nothing is public yet. "])); live.hidden = typed || wait;
  }
  el.addEventListener("input", say); before = held(); say();
  el.addEventListener("change", (e) => { const li = e.target.closest(".order li"); if (li && e.target.checked) added = li.dataset.key; });
  // One form in four parts. Every field after a part's box goes into it, so a save always has them all.
  let into; for (const x of [...el.children]) if (x.dataset.part) into = x; else if (into && (x.matches(".field, small, details, .notice"))) into.append(x);
  // The save button sits with the others, at the top right.
  const saver = el.querySelector(":scope > .actions .btn"); el.id = "site"; saver.setAttribute("form", "site"); saver.classList.remove("primary"); el.querySelector(":scope > .actions").remove();
  const pressed = (box, key) => { for (const b of box.children) b.setAttribute("aria-pressed", String(b.dataset.key === key)); };
  const side = h("div", { class: "chips", role: "group", "aria-label": "Beside the form" }, [["guide", "Style guide", "palette"], ["site", "Your website", "monitor"]].map(([k, t, i]) => h("button", { type: "button", class: "chip", "data-key": k, onclick: () => { beside[tab] = k; open(tab); } }, icon(i), t)));
  const tabs = h("div", { class: "chips slide", role: "group", "aria-label": "Part" }, TABS.map(([k, t, i]) => h("button", { type: "button", class: "chip", "data-key": k, onclick: () => open(k) }, icon(i), t)));
  const box = h("div", { class: "lookout" }, h("section", { class: "panel" }, h("header", null, icon("sliders-horizontal"), h("h2", null, "Your club's look"), h("button", { type: "button", class: "btn", onclick: () => { for (const k of ["theme", "appearance", "font", "spacing", "icons", "brand_colour", "accent_colour"]) el.elements[k].value = DEFAULTS[k]; if (stateLook) el.elements.state_colours.checked = true; el.dispatchEvent(new Event("input")); } }, "Reset")), el), h("div", { class: "beside-form" }, side, guide.el, preview.el));
  function open(k) {
    tab = k; pressed(tabs, k); pressed(side, beside[k]); for (const [p, x] of Object.entries(parts)) x.hidden = p !== k;
    const [title, reset] = box.querySelectorAll("header > h2, header > .btn"); title.textContent = TABS.find(([x]) => x === k)[3]; reset.hidden = k !== "look"; box.classList.toggle("words", ["words", "membership"].includes(k));
    guide.el.hidden = beside[k] !== "guide"; preview.el.hidden = beside[k] !== "site";
  }
  el.addEventListener("invalid", (e) => { const p = e.target.closest("[data-part]")?.dataset.part; if (p && parts[p].hidden) open(p); }, true); open(tab);
  return [head("Website", tabs, right(saver, publish)), h("p", null, status, live, published && (link || "Your State is not on the public site yet.")), box];
}
const TABS = [["look", "Look and style guide", "palette", "Your club's look"], ["pages", "Pages", "layout-grid", "Pages and layout"], ["words", "Words", "pen-line", "Words"], ["membership", "Membership", "ticket", "Membership"]];
let tab = "look"; const beside = { look: "guide", pages: "site", words: "site", membership: "site" };   // they stay put after a save
const sorted = (x) => (Array.isArray(x) ? x.map(sorted) : x && typeof x === "object" ? Object.fromEntries(Object.keys(x).sort().map((k) => [k, sorted(x[k])])) : x);

function tierEditor(start) {
  const list = h("div"), input = (label, cls, value, props) => { const i = h(props?.rows ? "textarea" : "input", { class: cls, ...props }); i.value = value ?? ""; return h("label", null, label, i); };
  const feeRow = (f = {}) => { const kind = h("select", { class: "kind" }, [["club", "Club fee"], ["state", "State fee"], ["joining", "Joining fee"]].map(([v, t]) => h("option", { value: v }, t))); kind.value = f.kind ?? "club"; const r = h("div", { class: "fee" }, input("Fee", "label", f.label, { maxlength: "60" }), input("Amount ($)", "amount", f.amount, { type: "number", min: "0", step: "0.01" }), h("label", null, "Kind", kind), h("button", { type: "button", class: "btn", onclick: () => r.remove() }, "Remove fee")); return r; };
  const tierRow = (t = {}) => { const fees = h("div", { class: "fees" }, (t.fees ?? []).map(feeRow)); const r = h("div", { class: "tier" }, input("Membership type", "name", t.name, { maxlength: "60" }), input("Description", "description", t.description, { maxlength: "300" }), input("What it includes, one on each line", "includes", (t.includes ?? []).join("\n"), { rows: "3" }), fees, h("p", { class: "actions" }, h("button", { type: "button", class: "btn", onclick: () => fees.append(feeRow()) }, "Add a fee"), h("button", { type: "button", class: "btn", onclick: () => r.remove() }, "Remove this type"))); return r; };
  list.append(...(start ?? []).map(tierRow));
  const val = (el, c) => el.querySelector("." + c).value.trim();
  return { el: h("fieldset", { class: "field wide", onclick: (e) => e.target.closest("button") && list.dispatchEvent(new Event("input", { bubbles: true })) }, h("legend", null, "Membership types"), list, h("p", null, h("button", { type: "button", class: "btn", onclick: () => list.append(tierRow()) }, "Add a membership type"))),
    read: () => [...list.children].map((t) => { if (!val(t, "name")) throw new AppError("Give every membership type a name, or remove it."); return { name: val(t, "name"), description: val(t, "description"), includes: val(t, "includes").split("\n").map((s) => s.trim()).filter(Boolean), fees: [...t.querySelectorAll(".fee")].map((f) => ({ label: val(f, "label") || "Fee", amount: Number(val(f, "amount") || 0), kind: val(f, "kind") })) }; }) };
}
