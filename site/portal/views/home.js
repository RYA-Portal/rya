// The first screen: what needs a decision, then where the person can go.
import { dates, db, state, h, run, rpc, all, live, org, panel, none, isSystem, canEdit, has, keepsMembers, runsClass, today, head, sys, icon, sail } from "../lib.js";

export async function home() {
  const renew = state.membersOpen ? (await rpc("my_renewals")).map((r) => h("li", null, icon("ticket"), h("a", { href: "#/join" }, `Renew at ${r.club} for ${r.season}`))) : [];
  const racing = (await rpc("race_days")).filter((d) => d.start_date <= today() && d.end_date >= today()).map((d) => h("li", null, icon("flag"), h("a", { href: `raceday/#/${d.id}` }, `Race day: ${d.name}`)));
  if (!state.roles.length) return [head("Welcome"), h("p", null, state.membersOpen ? "Members see and change their own details, boats and privacy choices in My sailing record." : "You are signed in, and you have no role yet."), h("ul", { class: "todo" }, racing, renew,
    state.membersOpen && h("li", null, icon("sailboat"), h("a", { href: "#/record" }, "Open My sailing record")),
    state.membersOpen && h("li", null, icon("ticket"), h("a", { href: "#/join" }, "Join a club, renew, or see your application")),
    h("li", null, icon("key-round"), h("a", { href: "#/account" }, "Ask for access to your club, or register a new one")), h("li", null, icon("life-buoy"), h("a", { href: "#/support" }, "Raise a support ticket")))];
  const locked = state.roles.filter((r) => !r.active), mine = [...new Set(live().map((r) => r.org_id))].map(org).filter(Boolean);
  const [next, apps, moves, access, tickets, members, claims, asks, admins, joins, nors, scored] = await Promise.all([
    mine.length ? run(db.from("events").select("id,name,start_date,end_date,class_ids,org_id").in("org_id", mine.map((o) => o.id)).gte("end_date", today()).neq("status", "withdrawn").order("start_date").order("start_time", { nullsFirst: true }).limit(5)) : [],
    run(db.from("approvals").select("id,to_org_id").eq("decision", "submitted")), run(db.from("event_reschedules").select("id,events(name,state_id,tier)").eq("status", "pending")),
    run(db.from("access_requests").select("id,club_id,status").in("status", ["pending", "cooling_off", "blocked", "fallback"])), run(db.from("tickets").select("id,assigned_org_id").in("status", ["new", "open", "escalated"])),
    mine.some(keepsMembers) ? all(() => db.from("memberships").select("state_id,club_id,status").in("status", ["pending", "returned"]).order("id")) : [],
    Promise.all(mine.filter((o) => keepsMembers(o) || runsClass(o)).slice(0, 10).map(async (o) => ({ o, n: (await rpc("boat_claims", { p_org_id: o.id })).length }))),
    mine.some(keepsMembers) ? Promise.all([run(db.from("change_requests").select("org_id").eq("status", "waiting")), run(db.from("record_requests").select("club_id").eq("status", "waiting"))]) : [[], []],
    Promise.all(mine.filter((o) => o.type === "club" && canEdit(o)).slice(0, 10).map(async (o) => ({ o, n: (await run(db.from("user_roles").select("id").eq("org_id", o.id).eq("role", "club_admin").is("ends_at", null))).length }))),
    mine.some((o) => o.type === "club") ? rpc("application_counts") : [], run(db.from("nors").select("status,events(state_id,org_id,tier)").in("status", ["submitted", "returned"])), run(db.from("result_sets").select("status,comment,events(state_id,org_id,tier)").or("status.eq.submitted,comment.not.is.null").in("status", ["submitted", "provisional", "draft"]))]);
  const todo = [], add = (n, one, many, href, i) => { if (n) { todo.push(h("li", null, h("a", { class: "go", href }, icon(i), sys(n), " ", h("span", null, n === 1 ? one : many)))); total += n; } }, tell = (text, href, i) => todo.push(h("li", null, h("a", { class: "go", href }, icon(i), h("span"), h("span", null, text))));
  let total = 0;
  for (const o of mine) {
    if (o.type === "state") { add(apps.filter((a) => a.to_org_id === o.id && has(o.id, "state_admin")).length, `new club to approve in ${o.name}`, `new clubs to approve in ${o.name}`, `#/org/${o.id}/approvals`, "flag");
      add(moves.filter((m) => m.events?.state_id === o.id && m.events.tier !== "national" && has(o.id, "state_admin", "regatta_officer")).length, `new event date to decide in ${o.name}`, `new event dates to decide in ${o.name}`, `#/org/${o.id}/approvals`, "calendar-clock"); }
    if (o.type === "national") { add(moves.filter((m) => m.events?.tier === "national").length, "National event date to decide", "National event dates to decide", `#/org/${o.id}/approvals`, "calendar-clock"); if (isSystem()) add(access.filter((a) => ["fallback", "blocked"].includes(a.status)).length, "access request to check", "access requests to check", `#/org/${o.id}/approvals`, "key-round"); }
    if (o.type === "club" && has(o.id, "club_admin")) add(access.filter((a) => a.club_id === o.id && ["pending", "cooling_off"].includes(a.status)).length, `person asking for access to ${o.name}`, `people asking for access to ${o.name}`, `#/org/${o.id}/approvals`, "key-round");
  }
  for (const o of mine) {
    const waiting = nors.filter((n) => n.status === "submitted" && (o.type === "national" ? n.events?.tier === "national" && has(o.id, "arya_admin", "arya_events") : n.events?.state_id === o.id && n.events.tier !== "national" && has(o.id, "state_admin", "regatta_officer")));
    add(waiting.length, `Notice of Race to check in ${o.name}`, `Notices of Race to check in ${o.name}`, `#/org/${o.id}/approvals`, "file-text");
    if (has(o.id, "club_admin", "race_officer", "class_registrar")) add(nors.filter((n) => n.status === "returned" && n.events?.org_id === o.id).length, `Notice of Race of ${o.name} sent back`, `Notices of Race of ${o.name} sent back`, `#/org/${o.id}/calendar`, "undo-2");
  }
  for (const o of mine) {
    add(scored.filter((r) => r.status === "submitted" && (o.type === "national" ? r.events?.tier === "national" && has(o.id, "arya_admin", "arya_events") : r.events?.state_id === o.id && r.events.tier !== "national" && has(o.id, "state_admin", "results_approver"))).length, `event's results to check in ${o.name}`, `events' results to check in ${o.name}`, `#/org/${o.id}/approvals`, "trophy");
    if (has(o.id, "club_admin", "race_officer", "results_officer", "class_registrar")) add(scored.filter((r) => r.status !== "submitted" && r.events?.org_id === o.id).length, `event's results at ${o.name} sent back`, `events' results at ${o.name} sent back`, `#/org/${o.id}/results`, "undo-2");
  }
  for (const o of mine.filter(keepsMembers)) {
    if (o.type === "state") add(members.filter((m) => m.state_id === o.id && m.status === "pending").length, `member to approve in ${o.name}`, `members to approve in ${o.name}`, `#/org/${o.id}/members`, "users");
    else add(members.filter((m) => m.club_id === o.id && m.status === "returned").length, `member of ${o.name} sent back by the State`, `members of ${o.name} sent back by the State`, `#/org/${o.id}/members`, "undo-2");
  }
  for (const o of mine.filter(keepsMembers)) {
    add(asks[0].filter((r) => r.org_id === o.id).length, `change a member asks for in ${o.name}`, `changes members ask for in ${o.name}`, `#/org/${o.id}/members`, "pencil");
    add(asks[1].filter((r) => r.club_id === o.id).length, `person asking to see their record in ${o.name}`, `people asking to see their records in ${o.name}`, `#/org/${o.id}/members`, "user-round");
  }
  for (const j of joins) { add(j.to_answer, `application to join ${org(j.org_id)?.name}`, `applications to join ${org(j.org_id)?.name}`, `#/org/${j.org_id}/applications`, "id-card"); add(j.to_pay, `payment to check at ${org(j.org_id)?.name}`, `payments to check at ${org(j.org_id)?.name}`, `#/org/${j.org_id}/applications`, "banknote"); }
  for (const { org_id } of await rpc("notices_to_decide")) tell(`A notice of ${org(org_id)?.name} waits for you to agree`, `#/org/${org_id}/notices`, "megaphone");
  for (const { o, n } of claims) add(n, `boat with a new owner to agree in ${o.name}`, `boats with new owners to agree in ${o.name}`, `#/org/${o.id}/boats`, "sailboat");
  add(tickets.filter((t) => mine.some((o) => o.id === t.assigned_org_id && canEdit(o))).length, "open support ticket for you", "open support tickets for you", "#/support", "life-buoy");
  for (const { o, n } of admins) if (n < 2) tell(`${o.name} has ${n === 0 ? "no admin" : "one admin"}. Add another, so the club is never locked out.`, `#/org/${o.id}/access`, "key-round");
  const setup = await Promise.all(mine.filter((o) => o.type === "club" && canEdit(o)).slice(0, 5).map(async (o) => ({ o, steps: (await rpc("club_setup", { p_club_id: o.id })) })));
  const SETUP = { details: ["details", "map-pin"], contact: ["contacts", "phone"], committee: ["officials", "award"], admins: ["access", "key-round"], members: ["members", "users"], boats: ["boats", "sailboat"] };
  const setupPanels = setup.filter(({ steps }) => steps.some((s) => !s.done)).map(({ o, steps }) => panel(`Set up ${o.name}`, h("p", null, `${steps.filter((s) => s.done).length} of ${steps.length} done.`), h("ul", { class: "todo" }, steps.map((s) => h("li", null, icon(s.done ? "circle-check" : SETUP[s.step][1]), s.done ? h("span", null, s.detail) : h("a", { href: `#/org/${o.id}/${SETUP[s.step][0]}` }, s.detail))))));
  return [head("Home"),
    locked.length > 0 && h("p", { class: "notice" }, `${locked.map((r) => r.label).join(", ")}: locked until you finish two-step login. `, h("a", { href: "#/account" }, "Set it up")),
    h("div", { class: "split" }, panel(["Needs you", total > 0 && sys(total, "Everything that waits for you")], todo.length + racing.length + renew.length ? h("ul", { class: "todo" }, racing, renew, todo) : none("Nothing is waiting for you.")),
      mine.length > 0 && h("div", { class: "stack" }, setupPanels, panel("Your clubs and groups", h("ul", { class: "todo" }, mine.map((o) => h("li", null, icon({ club: "flag", state: "map", national: "landmark", class: "ribbon" }[o.type]), h("a", { href: `#/org/${o.id}/calendar` }, o.name), h("span", { class: "push" }, live().filter((r) => r.org_id === o.id).map((r) => r.label).join(", ")))))),
        next.length > 0 && panel("Next on the water", h("ul", { class: "todo" }, next.map((e) => h("li", null, sail(state.classes.find((c) => c.id === e.class_ids?.[0])?.code), h("a", { href: `#/org/${e.org_id}/event/${e.id}` }, e.name), h("span", { class: "push" }, dates(e.start_date, e.end_date))))))))];
}
