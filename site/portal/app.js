// Starts the Portal: sign in, menu and page address (#/org/<id>/<screen>).
import { db, state, h, run, rpc, all, problem, org, live, isSystem, isNational, has, canEdit, canCalendar, keepsMembers, go } from "./lib.js";
import { signIn, secondStep, newPassword, account } from "./views/account.js";
import { home } from "./views/home.js";
import { details, officials, access, clubData, website } from "./views/club.js";
import { calendar, event, eventNew } from "./views/calendar.js";
import { season, schedules } from "./views/season.js";
import { approvals, clubs, keyDates } from "./views/state.js";
import { members } from "./views/members.js";
import { boats } from "./views/boats.js";
import { record } from "./views/record.js";
import { support, ticket, emails, audit, help, system } from "./views/admin.js";

const main = document.getElementById("main"), side = document.getElementById("side"), nav = document.getElementById("usernav");
const SCREENS = {
  calendar: ["Calendar", calendar, () => true],
  season: ["Season", season, (o) => o.type === "club" && canCalendar(o)],
  schedules: ["Schedules", schedules, (o) => ["state", "national"].includes(o.type) && canCalendar(o)],
  approvals: ["Approvals", approvals, (o) => (o.type === "club" ? canEdit(o) : canEdit(o) || has(o.id, "regatta_officer") || (o.type === "national" && isNational("arya_events")))],
  members: ["Members", members, (o) => ["club", "state"].includes(o.type) && (keepsMembers(o) || isSystem())],
  boats: ["Boats", boats, (o) => (o.type === "class" ? has(o.id, "class_registrar") || isSystem() : ["club", "state"].includes(o.type) && (keepsMembers(o) || isSystem()))],
  clubs: ["Clubs", clubs, (o) => o.type !== "club" && (canEdit(o) || has(o.id, "regatta_officer", "registrar", "viewer"))],
  keydates: ["Key dates", keyDates, (o) => o.type === "state" && canCalendar(o)],
  website: ["Website", website, (o) => o.type === "club" && canEdit(o)],
  details: ["Details", details, (o) => canEdit(o)],
  officials: ["Officials", officials, (o) => o.type !== "class" && canEdit(o)],
  access: ["Access", access, (o) => canEdit(o)],
  data: ["Data and keys", clubData, (o) => o.type === "club" && canEdit(o)],
  help: ["Help and privacy", help, (o) => o.type !== "club" && canEdit(o)],
  emails: ["Email log", emails, (o) => canEdit(o)],
  audit: ["Change log", audit, (o) => o.type !== "club" && (isSystem() || (o.type === "state" && has(o.id, "state_admin")))],
  system: ["System", system, (o) => o.type === "national" && isNational("arya_admin")],
};
let started = false, turn = 0, known;

async function loadAccount() {
  const { data: { session } } = await db.auth.getSession();
  state.user = session?.user ?? null;
  if (!state.user) { state.roles = []; state.orgs = []; return; }
  const { data } = await db.auth.mfa.getAuthenticatorAssuranceLevel();
  state.aal = data;
  await rpc("accept_my_invites");
  const [roles, orgs, classes, open] = await Promise.all([rpc("my_roles"), all(() => db.from("orgs").select("id,type,name,short_name,slug,state_id,parent_id,region_code,status,time_zone").order("name").order("id")), run(db.from("classes").select("*").order("sort")), run(db.from("feature_flags").select("key").eq("key", "members").eq("enabled", true).limit(1))]);
  Object.assign(state, { roles, orgs, classes, national: orgs.find((o) => o.type === "national"), membersOpen: open.length > 0 });
}

/** Admin roles sign in again after 12 hours and everyone else after 30 days (security-privacy.md). */
function tooOld() {
  const age = Date.now() - Date.parse(state.user.last_sign_in_at);
  return age > (state.roles.some((r) => r.mfa_required || r.role === "club_admin") ? 12 : 720) * 36e5;
}

function menu(current, screen) {
  const link = (href, text, on) => h("a", { href, "aria-current": on && "page" }, text);
  const mine = [...new Map(live().map((r) => [r.org_id, org(r.org_id)])).values()].filter(Boolean);
  nav.replaceChildren(...(state.membersOpen ? [link("#/record", "My sailing record", screen === "record")] : []), link("#/support", "Support", screen === "support"), link("#/account", "My account", screen === "account"), h("button", { type: "button", class: "btn", onclick: () => { history.replaceState(null, "", "#/"); return db.auth.signOut({ scope: "local" }); } }, "Sign out"));
  if (!mine.length) return side.replaceChildren();
  const list = current && !mine.includes(current) ? [current, ...mine] : mine;
  const pick = h("select", { "aria-label": "Working in", onchange: (e) => go(e.target.value ? `/org/${e.target.value}/calendar` : "/") }, h("option", { value: "" }, "Home"), list.map((o) => h("option", { value: o.id }, o.name)));
  pick.value = current?.id ?? "";
  side.replaceChildren(h("label", { class: "pick" }, h("span", null, "Working in"), pick), ...(current ? [h("ul", null, Object.entries(SCREENS).filter(([, s]) => s[2](current)).map(([k, s]) => h("li", null, link(`#/org/${current.id}/${k}`, s[0], k === screen))))] : []));
}

async function route() {
  const me = ++turn, path = location.hash.replace(/^#/, "").split("?")[0] || "/", bits = path.split("/").filter(Boolean);
  const show = (el, title) => { if (me !== turn) return; main.replaceChildren(...[el].flat(9).filter(Boolean)); main.dataset.path = path; document.title = `${title ?? main.querySelector("h1")?.textContent ?? "Portal"} | RYA Portal`; if (started) { main.focus({ preventScroll: true }); scrollTo(0, 0); } started = true; };
  for (const d of document.querySelectorAll("dialog")) d.close();
  try {
    if (!state.user) { nav.replaceChildren(); side.replaceChildren(); return show(signIn()); }
    if (state.aal?.nextLevel === "aal2" && state.aal.currentLevel !== "aal2") { nav.replaceChildren(h("button", { type: "button", class: "btn", onclick: () => db.auth.signOut({ scope: "local" }) }, "Sign out")); side.replaceChildren(); return show(await secondStep()); }
    if (state.recovering) return show(newPassword(() => { state.recovering = false; go("/account"); }));
    const o = bits[0] === "org" ? org(bits[1]) : null, screen = bits[0] === "org" ? bits[2] ?? "calendar" : bits[0];
    menu(o, screen === "event" ? "calendar" : screen);
    if (!bits.length) return show(await home());
    if (bits[0] === "account") return show(await account());
    if (bits[0] === "record") return show(await record());
    if (bits[0] === "support") return show(bits[1] ? await ticket(bits[1]) : await support());
    if (o && screen === "event") return show(await (bits[3] === "new" ? eventNew(o) : event(o, bits[3])));
    if (o && SCREENS[screen]?.[2](o)) return show(await SCREENS[screen][1](o));
    show([h("h1", null, "Not available"), h("p", null, "This page does not exist, or your role does not open it."), h("p", null, h("a", { href: "#/" }, "Go to Home"))]);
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
  addEventListener("rya:reload", () => start(true));
  let last;
  // Work starts after the callback returns, because supabase-js holds a lock while it runs.
  db.auth.onAuthStateChange((type, session) => {
    const key = `${session?.user?.id}:${session?.access_token && JSON.parse(atob(session.access_token.split(".")[1].replace(/-/g, "+").replace(/_/g, "/"))).aal}`;
    if (type === "PASSWORD_RECOVERY") state.recovering = true;
    else if (key === last) return;
    last = key; setTimeout(start, 0, type === "PASSWORD_RECOVERY");
  });
}
