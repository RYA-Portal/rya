// Starts the Portal: sign in, menu and page address (#/org/<id>/<screen>).
import { db, state, h, icon, run, rpc, all, problem, org, live, isSystem, isNational, has, canEdit, canCalendar, iconNames, keepsMembers, runsClass, go, showing } from "./lib.js";
import { forTitle } from "./icons.js";
import { signIn, secondStep, newPassword, account } from "./views/account.js";
import { home } from "./views/home.js";
import { details, access, clubData, website } from "./views/club.js";
import { calendar, event, eventNew } from "./views/calendar.js";
import { contacts, officials, seesContacts } from "./views/registers.js";
import { nor } from "./views/nor.js";
import { seasonNor, writesSeason } from "./views/season-nor.js";
import { results, seesResults } from "./views/results.js";
import { season, schedules } from "./views/season.js";
import { approvals, clubs, keyDates } from "./views/state.js";
import { members } from "./views/members.js";
import { states } from "./views/states.js";
import { msrCalendar } from "./views/msr.js";
import { classes } from "./views/classes.js";
import { boats } from "./views/boats.js";
import { record } from "./views/record.js";
import { join } from "./views/join.js";
import { applications } from "./views/applications.js";
import { wording } from "./views/wording.js";
import { fees } from "./views/fees.js";
import { loadLook, wear, logoAddress } from "./views/look.js";
import { stateWebsite } from "./views/state-look.js";
import { inbox } from "./views/inbox.js";
import { notices, maySend } from "./views/notices.js";
import { reports, seesReports } from "./views/reports.js";
import { support, ticket, emails, audit, help, system } from "./views/admin.js";

const main = document.getElementById("main"), side = document.getElementById("side"), nav = document.getElementById("usernav"), picker = document.getElementById("pick"), menuButton = document.getElementById("menu");
const SCREENS = {
  calendar: ["Calendar", calendar, () => true],
  season: ["Season", season, (o) => o.type === "club" && canCalendar(o) && showing(o, "racing")],
  "season-nor": ["Season notice", seasonNor, (o) => o.type === "club" && writesSeason(o) && showing(o, "racing")],
  schedules: ["Schedules", schedules, (o) => ["state", "national"].includes(o.type) && canCalendar(o)],
  msr: ["mySailingResults", msrCalendar, (o) => ["state", "national"].includes(o.type) && canCalendar(o)],
  results: ["Results", results, (o) => o.type !== "class" && seesResults(o) && showing(o, "results")],
  approvals: ["Approvals", approvals, (o) => (o.type === "club" ? canEdit(o) : canEdit(o) || has(o.id, "regatta_officer", "results_approver") || (o.type === "national" && isNational("arya_events")))],
  members: ["Members", members, (o) => ["club", "state"].includes(o.type) && (keepsMembers(o) || isSystem())],
  applications: ["Applications", applications, (o) => (o.type === "club" ? showing(o, "fees") &&  has(o.id, "club_admin", "membership_secretary", "treasurer") || state.approves.has(o.id) : o.type === "state" && keepsMembers(o))],
  fees: ["Fees and joining", fees, (o) => (o.type === "club" ? showing(o, "fees") &&  has(o.id, "club_admin", "membership_secretary", "treasurer") : o.type === "state" && keepsMembers(o))],
  boats: ["Boats", boats, (o) => (o.type === "class" ? runsClass(o) || isSystem() : ["club", "state"].includes(o.type) && (keepsMembers(o) || isSystem()))],
  clubs: ["Clubs", clubs, (o) => ["state", "national"].includes(o.type) && (canEdit(o) || has(o.id, "regatta_officer", "registrar", "viewer"))],
  states: ["States", states, (o) => o.type === "national" && isNational("arya_admin")],
  classes: ["Class associations", classes, (o) => o.type === "national" && isNational("arya_admin")],
  branches: ["State branches", classes, (o) => o.type === "class" && !o.state_id && canEdit(o)],
  keydates: ["Key dates", keyDates, (o) => o.type === "state" && canCalendar(o)],
  notices: ["Notices", notices, (o) => o.type !== "national" && maySend(o)],
  reports: ["Reports", reports, seesReports],
  website: ["Website", (o) => (o.type === "state" ? stateWebsite(o) : website(o)), (o) => ["club", "state"].includes(o.type) && canEdit(o) && showing(o, "website")],
  details: ["Details", details, (o) => canEdit(o)],
  contacts: ["Contacts", contacts, (o) => o.type !== "club" && seesContacts(o)],
  officials: ["Committee and roles", officials, (o) => o.type !== "class" && seesContacts(o)],
  access: ["Access", access, (o) => canEdit(o)],
  data: ["Data and keys", clubData, (o) => o.type === "club" && canEdit(o)],
  help: ["Help and privacy", help, (o) => o.type !== "club" && canEdit(o)],
  wording: ["Email wording", wording, (o) => ["club", "state"].includes(o.type) && canEdit(o)],
  emails: ["Email log", emails, (o) => canEdit(o)],
  audit: ["Change log", audit, (o) => o.type !== "club" && (isSystem() || (o.type === "state" && has(o.id, "state_admin")))],
  system: ["System", system, (o) => o.type === "national" && isNational("arya_admin")],
};
/** The menu, in groups. A screen that is in none of them goes in the last group, which is about the club, State or class itself. */
const GROUPS = [["Racing", ["calendar", "season", "season-nor", "schedules", "keydates", "msr", "results"]], ["People", ["members", "applications", "boats", "contacts", "officials", "access"]], ["Money", ["fees", "reports"]], ["Messages", ["notices", "wording", "emails"]]];
const GROUPED = new Set(GROUPS.flatMap(([, l]) => l)), ITSELF = { club: "Club", state: "State", national: "ARYA", class: "Class" };
let started = false, turn = 0, known;

async function loadAccount() {
  const { data: { session } } = await db.auth.getSession();
  state.user = session?.user ?? null;
  if (!state.user) { state.roles = []; state.orgs = []; return; }
  const { data: aal } = await db.auth.mfa.getAuthenticatorAssuranceLevel();
  // The sign-in saved in this browser may name a device that has since been reset, so check with the server before asking for a code.
  state.aal = aal && aal.nextLevel !== aal.currentLevel ? (await db.auth.mfa.getAuthenticatorAssuranceLevel(session.access_token)).data ?? aal : aal;
  await rpc("accept_my_invites");
  const [roles, orgs, classes, open, approves, modules] = await Promise.all([rpc("my_roles"), all(() => db.from("orgs").select("id,type,name,short_name,slug,state_id,parent_id,region_code,status,time_zone,on_site").order("name").order("id")), run(db.from("classes").select("*").order("sort")), run(db.from("feature_flags").select("key").eq("key", "members").eq("enabled", true).limit(1)), run(db.from("user_roles").select("org_id").eq("auth_user_id", state.user.id).eq("app_approve", true).is("ends_at", null)), all(() => db.from("org_modules").select("org_id,module").order("org_id").order("module"))]);
  Object.assign(state, { roles, orgs, classes, national: orgs.find((o) => o.type === "national"), membersOpen: open.length > 0, approves: new Set(approves.map((r) => r.org_id)), modules: new Set(modules.map((m) => `${m.org_id}:${m.module}`)) });
}

/** Admin roles sign in again after 12 hours and everyone else after 30 days (security-privacy.md). */
function tooOld() {
  const age = Date.now() - Date.parse(state.user.last_sign_in_at);
  return age > (state.roles.some((r) => r.mfa_required || r.role === "club_admin") ? 12 : 720) * 36e5;
}

const opened = (on) => { document.body.classList.toggle("menuopen", on); menuButton.setAttribute("aria-expanded", String(on)); };
iconNames(); menuButton.append(icon("menu")); menuButton.addEventListener("click", () => opened(!document.body.classList.contains("menuopen")));
addEventListener("keydown", (e) => { if (e.key === "Escape" && document.body.classList.contains("menuopen")) { opened(false); menuButton.focus(); } });
const noMenu = (...kids) => { nav.replaceChildren(...kids); side.replaceChildren(); picker.replaceChildren(); };

function menu(current, screen, look) {
  // With a mouse the words of the menu and the account links hide, and iconNames shows them.
  const mark = (text) => [icon(forTitle(text)), h("span", { class: "t" }, text)], mine = [...new Map(live().map((r) => [r.org_id, org(r.org_id)])).values()].filter(Boolean);
  const link = (href, text, on) => h("a", { href, "aria-current": on && "page" }, mark(text));
  nav.replaceChildren(...(state.membersOpen ? [link("#/record", "My sailing record", screen === "record"), link("#/join", "Join or renew", screen === "join")] : []), link("#/inbox", "Inbox", screen === "inbox"), link("#/support", "Support", screen === "support"), link("#/account", "My account", screen === "account"),
    h("button", { type: "button", onclick: () => { history.replaceState(null, "", "#/"); return db.auth.signOut({ scope: "local" }); } }, mark("Sign out")));
  unread();
  if (!mine.length) { side.replaceChildren(); return picker.replaceChildren(); }
  const list = current && !mine.includes(current) ? [current, ...mine] : mine;
  const pick = h("select", { "aria-label": "Working in", onchange: (e) => go(e.target.value ? `/org/${e.target.value}/calendar` : "/") }, h("option", { value: "" }, "Home"), list.map((o) => h("option", { value: o.id }, o.name)));
  pick.value = current?.id ?? "";
  const logo = current && logoAddress(look?.logo_url);
  picker.replaceChildren(h("div", { class: "club" }, logo ? h("img", { class: "clublogo", src: logo, alt: "" }) : icon(current ? "flag" : "house"), pick));
  if (!current) return side.replaceChildren();
  const open = Object.entries(SCREENS).filter(([, s]) => s[2](current)), item = ([k, [text]]) => h("li", null, h("a", { href: `#/org/${current.id}/${k}`, "aria-current": k === screen && "page" }, mark(text)));
  side.replaceChildren(...[...GROUPS.map(([name, keys]) => [name, open.filter(([k]) => keys.includes(k))]), [ITSELF[current.type], open.filter(([k]) => !GROUPED.has(k))]].filter(([, l]) => l.length).flatMap(([name, l]) => [h("h2", null, name), h("ul", null, l.map(item))]));
}

/** The number of new messages, beside Inbox in the menu. The menu does not wait for it. */
async function unread() {
  const a = nav.querySelector('a[href="#/inbox"]');
  try { const n = await rpc("my_unread"); a?.querySelector(".count")?.remove(); if (n) a?.append(h("span", { class: "count sys" }, n > 99 ? "99+" : String(n), h("span", { class: "sr" }, " new"))); } catch { /* the next screen asks again */ }
}

async function route() {
  const me = ++turn, path = location.hash.replace(/^#/, "").split("?")[0] || "/", bits = path.split("/").filter(Boolean);
  const show = (el, title) => { if (me !== turn) return; const at = main.querySelector(".board") && [scrollY, main.querySelector(".long")?.scrollTop ?? 0]; main.replaceChildren(...[el].flat(9).filter(Boolean)); main.dataset.path = path; document.title = `${[title ?? (main.querySelector(".chosen h2") ?? main.querySelector("h1"))?.textContent ?? "Portal", bits[0] === "org" && org(bits[1])?.name].filter(Boolean).join(", ")} | RYA Portal`; if (!started) { started = true; return; }
    // Opening another line of a list beside it leaves the list where it was.
    const chosen = at !== null && matchMedia("(min-width: 1100px)").matches && main.querySelector(".board.picked > .chosen"); (chosen || main).focus({ preventScroll: true }); scrollTo(0, chosen ? at[0] : 0); const long = main.querySelector(".long"); if (at && long) long.scrollTop = at[1]; };
  opened(false);
  for (const d of document.querySelectorAll("dialog")) d.close();
  try {
    // A club's screens, and its form to join, take the look the club has published. A State's screens take the State's.
    const look = bits[0] === "join" ? await loadLook({ type: "club", id: bits[1] }) : bits[0] === "org" ? await loadLook(org(bits[1])) : null;
    if (me !== turn) return;
    wear(look);
    // Someone who comes from a club's page to join signs in first, perhaps through an email, and then carries on.
    if (bits[0] === "join" && !state.user) localStorage.setItem("rya-next", path);
    if (!state.user) { noMenu(); return show(signIn(bits[0] === "join" ? "To join a club, first create an account, or sign in if you have one. The club writes to this email address." : null)); }
    if (state.aal?.nextLevel === "aal2" && state.aal.currentLevel !== "aal2") { noMenu(h("button", { type: "button", onclick: () => db.auth.signOut({ scope: "local" }) }, icon("log-out"), "Sign out")); return show(await secondStep()); }
    if (state.recovering) return show(newPassword(() => { state.recovering = false; go("/account"); }));
    const next = localStorage.getItem("rya-next"); localStorage.removeItem("rya-next");
    if (next && !bits.length) return go(next);
    const o = bits[0] === "org" ? org(bits[1]) : null, screen = bits[0] === "org" ? bits[2] ?? "calendar" : bits[0];
    menu(o, ["event", "nor"].includes(screen) ? "calendar" : ["series", "ranking"].includes(screen) ? "results" : screen, look);
    if (!bits.length) return show(await home());
    if (bits[0] === "account") return show(await account());
    if (bits[0] === "record") return show(await record());
    if (bits[0] === "join") return show(await join(bits[1], bits[2]));
    if (bits[0] === "inbox") return show(await inbox(bits[1]));
    if (bits[0] === "support") return show(bits[1] ? await ticket(bits[1]) : await support());
    if (o && screen === "event") return show(await (bits[3] === "new" ? eventNew(o) : event(o, bits[3])));
    if (o && ["results", "series", "ranking"].includes(screen) && bits[3]) return show(await results(o, bits[3], screen, bits[4]));
    if (o && screen === "nor") return show(await nor(o, bits[3]));
    if (o && SCREENS[screen]?.[2](o)) return show(await SCREENS[screen][1](o, bits[3]));
    show([h("h1", null, "Not available"), h("p", null, "This page does not exist, or your access does not open it."), h("p", null, h("a", { href: "#/" }, "Go to Home"))]);
  } catch (e) { show([h("h1", null, "This page did not load"), problem(e), h("p", null, h("button", { type: "button", class: "btn", onclick: route }, "Try again"))]); }
}

async function start(force) {
  try { await loadAccount(); } catch (e) { return main.replaceChildren(h("h1", null, "The Portal did not load"), problem(e), h("p", null, h("button", { type: "button", class: "btn", onclick: () => start(true) }, "Try again"))); }
  if (state.user && tooOld()) { await db.auth.signOut({ scope: "local" }); return; }
  // Nothing about the person changed, so leave the screen, and anything typed in it, alone.
  const now = JSON.stringify([state.user?.id, state.aal, state.roles]);
  if (now === known && started && !force) return;
  known = now;
  await route();
}

if (!db) main.replaceChildren(h("h1", null, "The Portal is not connected yet"), h("p", null, "This is the preview site. Sign in opens once the database is online."), h("p", null, h("a", { href: "../" }, "Go to the public site")));
else {
  addEventListener("hashchange", route);
  addEventListener("rya:inbox", unread);
  addEventListener("rya:reload", () => start(true));
  let last;
  // Work starts after the callback returns, because supabase-js holds a lock while it runs.
  db.auth.onAuthStateChange((type, session) => {
    const key = `${session?.user?.id}:${session?.access_token && JSON.parse(atob(session.access_token.split(".")[1].replace(/-/g, "+").replace(/_/g, "/"))).aal}`;
    if (type === "PASSWORD_RECOVERY") state.recovering = true;
    else if (key === last) return;
    if (type === "SIGNED_OUT") for (const k of Object.keys(localStorage)) if (k.startsWith("raceday:day:")) localStorage.removeItem(k);   // it holds names. Races that are not sent yet stay
    last = key; setTimeout(start, 0, type === "PASSWORD_RECOVERY");
  });
}
