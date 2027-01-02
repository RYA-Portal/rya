// Drives the Portal in a real browser against the local stack. Needs: npx supabase start, npm start
import { test, before, after } from "node:test";
import assert from "node:assert/strict";
import { createHmac } from "node:crypto";
import { inflateRawSync } from "node:zlib";
import { readFile } from "node:fs/promises";
import { chromium } from "playwright";
import { makeUser, PASSWORD, sql, stack } from "./stack.mjs";

const PORTAL = process.env.PORTAL_URL ?? "http://127.0.0.1:3000/portal/",
  // Letters only, and no "r": a sail number or "R2" that a test looks for must not turn up in a name.
  run = [...String(Date.now()).slice(-9)].map((d) => "bcdfghjkmn"[d]).join(""), mail = (n) => `${n}-${run}@example.test`;
const id = (slug) => sql(`select id from public.orgs where slug = '${slug}'`), club = id("smmc"), nsw = id("nsw"), faults = [];
let browser;
before(async () => { browser = await chromium.launch(process.env.CHROME ? { executablePath: process.env.CHROME } : {}); });
after(() => browser?.close());

function code(secret) {
  const bits = [...secret].map((c) => "ABCDEFGHIJKLMNOPQRSTUVWXYZ234567".indexOf(c).toString(2).padStart(5, "0")).join("");
  const t = Buffer.alloc(8); t.writeBigUInt64BE(BigInt(Math.floor(Date.now() / 30000)));
  const mac = createHmac("sha1", Buffer.from(bits.match(/.{8}/g).map((b) => parseInt(b, 2)))).update(t).digest();
  return String((mac.readUInt32BE(mac[19] & 15) & 0x7fffffff) % 1e6).padStart(6, "0");
}
async function open(email) {
  const page = await (await browser.newContext({ viewport: { width: 1280, height: 900 } })).newPage();
  page.setDefaultTimeout(8000);
  page.on("pageerror", (e) => faults.push(`${email}: ${e.message}`));
  await page.goto(PORTAL); await page.fill("[name=email]", email); await page.fill("[name=password]", PASSWORD);
  await page.getByRole("button", { name: "Sign in", exact: true }).click(); await page.locator("#usernav button").waitFor();
  return page;
}
async function twoStep(page) {
  await go(page, "/account"); await page.getByRole("button", { name: "Set up two-step login" }).click();
  const secret = await page.locator("code").innerText();
  await page.fill("[name=code]", code(secret)); await page.getByRole("button", { name: "Turn on two-step login" }).click();
  await page.getByText("Two-step login is on. Add").waitFor();
  return secret;
}
const at = (page, path) => page.locator(`#main[data-path="${path}"]`).waitFor();
const go = async (page, path) => { await page.goto(PORTAL + "#" + path); await at(page, path); };
/** Waits for the message, then takes it away, so the next wait cannot find this one. It stays for 5 seconds. */
const toast = async (page, text) => { const t = page.locator("#toast.on", { hasText: text }); await t.waitFor(); await page.locator("#toast").evaluate((el) => el.classList.remove("on")); };
/** Members of a club this season, by name, to choose from on the committee page. */
const members = (org, ...people) => people.forEach(([name, email = "", phone = ""]) => { const [given, ...family] = name.split(" "); sql(`with p as (insert into public.people (given_name, family_name, email) values ('${given}', '${family.join(" ")}', nullif('${email}', '')) returning id), m as (insert into public.state_members (person_id, state_id, parent_club_id, phone) select id, '${nsw}', '${org}', nullif('${phone}', '') from p returning id) insert into public.memberships (state_member_id, state_id, club_id, season_id, status) select m.id, '${nsw}', '${org}', s.id, 'active' from m, public.seasons s where s.org_id = '${nsw}' and current_date between s.start_date and s.end_date`); });
const noMembers = (org) => sql(`delete from public.memberships where club_id = '${org}' and state_member_id in (select m.id from public.state_members m join public.people p on p.id = m.person_id where p.family_name like '%${run}')`);
const press = (at, name) => at.getByRole("button", { name, exact: true }).click();

test("a club admin runs the club", async () => {
  await makeUser(mail("club"), "smmc", "club_admin");
  const p = await open(mail("club")), dialog = p.locator("dialog").last();
  members(club, [`Test Person ${run}`]); await go(p, `/org/${club}/officials`); await press(p, "Add a person");
  await dialog.locator("#pick-member").selectOption({ label: `Test Person ${run}` }); await dialog.getByLabel("President", { exact: true }).check(); await press(dialog, "Save");
  await p.getByRole("cell", { name: `Test Person ${run}` }).waitFor(); noMembers(club);

  await go(p, `/org/${club}/event/new`);
  assert.equal(await p.locator("#main .req").count(), 2); assert.match(await p.locator("#main").evaluate((e) => getComputedStyle(e, "::after").content), /\* Required/, "the page says what the star means");
  const name = `<img src=x onerror=alert(1)> ${run}`;
  await p.locator("[name=name]").fill(name); await p.locator("[name=start_date]").fill("2027-02-17"); await p.getByLabel("IOM").check();
  await p.locator(".clashes").getByText("International One Metre Class Australian Championship").waitFor();
  await press(p, "Add event"); await p.getByRole("heading", { name }).waitFor();
  assert.equal(await p.locator("#main img").count(), 0, "a name is shown as text");
  await p.locator("[name=start_date]").fill("2027-02-24"); await p.locator("[name=end_date]").fill("2027-02-24"); await press(p, "Save"); await toast(p, "Event saved");
  await press(p, "Cancel event"); await press(dialog, "Cancel event"); await toast(p, "Event cancelled");
  assert.equal(sql(`select status || ' ' || start_date from public.events where name like '%${run}'`), "withdrawn 2027-02-24");

  await go(p, `/org/${club}/season`); await p.locator(".roll select").selectOption({ label: "2026-27" }); await press(p, "Preview");
  const day = p.locator(".daylist label").filter({ hasText: "27 Mar 2027" }); await day.getByRole("checkbox").uncheck();
  await press(p, "Update the calendar"); await toast(p, "2 cancelled");
  await p.locator(".roll select").selectOption({ label: "2026-27" }); await press(p, "Preview"); await day.getByRole("checkbox").check(); await press(p, "Update the calendar"); await toast(p, "2 put back");

  await go(p, `/org/${club}/website`); await press(p, "Words"); await p.locator("[name=headline]").fill(`Season ${run}`); await press(p, "Membership"); await press(p, "Add a membership type");
  await p.locator(".tier .name").last().fill("Full member"); await press(p.locator(".tier").last(), "Add a fee"); await p.locator(".fee .label").last().fill("Annual"); await p.locator(".fee .amount").last().fill("85.50");
  await press(p, "Save draft"); await toast(p, "Draft saved");
  assert.notEqual(sql(`select published ->> 'headline' from public.club_site where club_id = '${club}'`), `Season ${run}`);
  await press(p, "Publish changes"); await p.getByText("Published", { exact: false }).first().waitFor(); await toast(p, "Published");
  assert.match(await p.getByRole("link", { name: "See the live site" }).getAttribute("href"), /\/nsw\/c\/smmc\/$/, "a club admin gets the State's part of the address");
  assert.equal(sql(`select published ->> 'headline' || (published #>> '{tiers,-1,fees,0,amount}') from public.club_site where club_id = '${club}'`), `Season ${run}85.5`);

  const page = p.frameLocator(".frame iframe"), body = p.locator("body");
  await press(p, "Look and style guide"); await press(p, "Style guide"); await p.getByLabel("Regatta").check(); await p.getByLabel("Light", { exact: true }).check(); await p.getByLabel("Roomy").check(); await p.getByLabel("Outline").check();
  await p.locator(".guide[data-theme=regatta][data-appearance=light][data-spacing=roomy][data-icons=outline]").waitFor(); assert.match(await p.locator(".guide .sys").first().evaluate((e) => getComputedStyle(e).fontFamily), /Special Elite/, "system values are typewritten");
  await press(p, "Pages"); const asks = p.getByText("Wind and weather needs the latitude and longitude"); await asks.waitFor();
  await go(p, `/org/${club}/details`); await press(p.locator("tr", { hasText: "Norwest Lake" }), "Change"); await dialog.locator("[name=lat]").fill("-33.73"); await dialog.locator("[name=lng]").fill("150.96"); await press(dialog, "Save"); await toast(p, "Saved");
  await go(p, `/org/${club}/website`); await press(p, "Pages"); await p.getByRole("checkbox", { name: "Wind and weather" }).check(); assert.equal(await asks.count(), 0, "a venue with a place is enough");
  await p.getByText("Show the weather on your own website").click(); await p.getByText(/embed\/weather\.js" data-club="smmc"/).waitFor(); sql(`update public.venues set lat = null, lng = null where org_id = '${club}'`);
  await press(p, "Look and style guide"); await p.getByLabel("Regatta").check(); await p.getByLabel("Light", { exact: true }).check(); await p.getByLabel("Roomy").check(); await p.getByLabel("Outline").check(); await press(p, "Pages");
  await p.getByRole("checkbox", { name: "Where we sail" }).check(); for (let i = 0; i < 6; i++) await press(p, "Move Where we sail up");
  await page.locator("body[data-theme=regatta][data-appearance=light]").waitFor(); await page.locator("main h2:text-is('Where we sail')").and(page.locator("main h2").first()).waitFor();   // the preview shows what is on the screen
  assert.ok(await page.locator("[data-next] > li").count() <= 3);
  assert.equal(await body.getAttribute("data-theme"), "harbour", "the Portal waits until it is published");
  await press(p, "Save draft"); await toast(p, "Draft saved"); await press(p, "Publish changes"); await p.locator("body.clubsite[data-theme=regatta][data-spacing=roomy][data-icons=outline]").waitFor();
  // Publishing needs no save first. A section with nothing in it says why, in the preview only, and the preview goes to it.
  await press(p, "Pages"); const publish = p.getByRole("button", { name: "Publish changes" }), line = p.locator("#main [role=status]").first(); await line.getByText(/^Published /).waitFor(); assert.ok(await publish.isDisabled(), "nothing is waiting");
  await page.locator("[data-section=weather]").getByText("It needs the latitude and longitude of your venue").waitFor();
  await p.getByRole("checkbox", { name: "Officials" }).check(); await line.getByText("not saved yet").waitFor(); await page.locator("[data-section=officials]").waitFor();
  const y = () => p.locator(".frame iframe").evaluate((f) => { const r = f.contentDocument.querySelector("[data-section=officials]")?.getBoundingClientRect(); return !!r && r.top >= 0 && r.top < f.contentWindow.innerHeight; }); await p.waitForTimeout(300); assert.ok(await y(), "in view");
  await press(p, "Save draft"); await line.getByText("not published yet").waitFor(); assert.ok(await y(), "a save leaves the preview where it was");
  await p.getByRole("checkbox", { name: "Classes we sail" }).check(); await line.getByText("not saved yet").waitFor(); await publish.click(); await line.getByText(/^Published /).waitFor(); await p.getByText("The live site has it in a few minutes").waitFor();
  assert.match(sql(`select published ->> 'home_sections' from public.club_site where club_id = '${club}'`), /classes.*officials/); assert.equal(sql("select wanted_at > asked_at from app.site_build"), "t", "a site build is asked for");
  await go(p, "/account"); assert.equal(await body.getAttribute("style"), "", "screens outside a club keep the standard look");
  sql(`update public.club_site set theme = 'harbour', appearance = 'dark', spacing = 'compact', icons = 'filled', home_sections = default where club_id = '${club}'; update public.club_site s set published = published || jsonb_build_object('theme', s.theme, 'appearance', s.appearance, 'spacing', s.spacing, 'icons', s.icons, 'home_sections', s.home_sections) where club_id = '${club}'`);

  await go(p, `/org/${club}/data`); await press(p, "Create a key"); await dialog.locator("[name=p_label]").fill(`Key ${run}`); await press(dialog, "Create key");
  const key = await p.locator("dialog .copy input").inputValue(); assert.match(key, /^rya_/);
  const res = await fetch(`${stack().API_URL}/functions/v1/feed/v1/status`, { headers: { "x-club-key": key } }); assert.equal(res.status, 200);
  await p.locator("dialog").getByRole("button", { name: "Close" }).click();
  await press(p.locator("tr", { hasText: `Key ${run}` }), "Revoke"); await press(dialog, "Revoke"); await toast(p, "Key revoked");
  assert.equal((await fetch(`${stack().API_URL}/functions/v1/feed/v1/status`, { headers: { "x-club-key": key } })).status, 401);

  await go(p, `/org/${nsw}/approvals`); await p.getByRole("heading", { name: "Not available" }).waitFor();
});

test("a State admin needs two-step login, then approves clubs, dates and a schedule", async () => {
  await makeUser(mail("new")); await makeUser(mail("state"), "nsw", "state_admin");
  const n = await open(mail("new")); await n.getByRole("heading", { name: "Welcome" }).waitFor();
  await go(n, "/account"); const apply = n.locator("section", { hasText: "Register a new club" });
  await apply.locator("[name=p_state_id]").selectOption({ label: "New South Wales" }); await apply.locator("[name=p_name]").fill(`Test Lake ${run}`); await press(apply, "Send application"); await toast(n, "Application sent");

  const p = await open(mail("state")), dialog = p.locator("dialog").last();
  await go(p, "/"); await p.getByText("locked until you finish two-step login").waitFor();
  const secret = await twoStep(p);
  await go(p, `/org/${nsw}/approvals`); await press(p.locator("tr", { hasText: `Test Lake ${run}` }), "Approve"); await press(dialog, "Approve"); await toast(p, "Done");
  await n.reload(); await go(n, "/"); await n.getByRole("link", { name: `Test Lake ${run}`, exact: true }).waitFor();

  await go(p, `/org/${nsw}/schedules`); await press(p, "Add a schedule"); await dialog.locator("[name=name]").fill(`Draft ${run}`); await press(dialog, "Save");
  const row = p.locator("tr", { hasText: `Draft ${run}` }); await press(row, "Add from CSV");
  await p.locator("input[type=file]").setInputFiles({ name: "x.csv", mimeType: "text/csv", buffer: Buffer.from(`Name,Start date,End date,Classes,Host,Level\n"Cup, ${run}",12/6/2027,13/6/2027,IOM;DF95,SMMC,State\nBad ${run},2027-02-31,,XYZ,,State\n`) });
  await p.getByText("unknown class XYZ").waitFor(); await press(dialog, "Add 1 event"); await toast(p, "1 event added");
  const eventId = sql(`select id from public.events where name = 'Cup, ${run}'`), seen = () => sql(`select count(*) from public.calendar_public where id = '${eventId}'`);
  assert.equal(seen(), "0", "a draft is private");
  await press(row, "Publish"); await press(dialog, "Publish"); await toast(p, "Published with 1 event"); assert.equal(seen(), "1");

  await makeUser(mail("race"), "smmc", "race_officer"); const r = await open(mail("race"));
  await go(r, `/org/${club}/event/${eventId}`); await press(r, "Ask for a new date"); await r.locator("dialog [name=start_date]").fill("2027-06-19"); await r.locator("dialog [name=reason]").fill("Lake closed"); await press(r.locator("dialog"), "Send request"); await toast(r, "Request sent");
  await go(p, `/org/${nsw}/approvals`); await press(p.locator(".decision", { hasText: `Cup, ${run}` }), "Accept"); await press(dialog, "Accept"); await toast(p, "Done");
  assert.equal(sql(`select start_date || ' ' || status from public.events where id = '${eventId}'`), "2027-06-19 provisional");

  await press(p, "Sign out"); await p.fill("[name=email]", mail("state")); await p.fill("[name=password]", PASSWORD); await press(p, "Sign in");
  await p.getByRole("heading", { name: "Enter your code" }).waitFor(); await p.getByText("The Portal does not send it").waitFor(); await p.fill("[name=code]", "000000"); await press(p, "Continue"); await p.getByText("did not match").waitFor();
  await p.fill("[name=code]", code(secret)); await press(p, "Continue"); await p.getByRole("heading", { name: "Home", exact: true }).waitFor();

  // A reset takes effect on the next load, even though this browser still remembers the old device.
  await press(p, "Sign out"); await p.fill("[name=email]", mail("state")); await p.fill("[name=password]", PASSWORD); await press(p, "Sign in"); await p.getByRole("button", { name: "Sign out and start again" }).waitFor();
  sql(`delete from auth.mfa_factors where user_id = (select id from auth.users where email = '${mail("state")}')`);
  await p.reload(); await p.getByText("locked until you finish two-step login").waitFor();
});

test("a club adds members, and the State merges them and rejects someone who is not in good standing", async () => {
  sql(`update public.feature_flags set enabled = false where key = 'members'; insert into public.orgs (type, name, slug, state_id, status) select 'club', x || ' ${run}', x || '-${run}', '${nsw}', 'active' from unnest(array['memone','memtwo']) x`);
  const one = id(`memone-${run}`), two = id(`memtwo-${run}`), who = (n) => `${n}${run}`;
  await makeUser(mail("sec"), `memone-${run}`, "membership_secretary"); await makeUser(mail("sec2"), `memtwo-${run}`, "membership_secretary"); await makeUser(mail("reg"), "nsw", "registrar");
  try {
    const c = await open(mail("sec")), box = c.locator("dialog").last(), row = (p, n) => p.locator("#main section, #main").first().locator("tr", { hasText: who(n) }).first();
    await go(c, `/org/${one}/members`); await c.getByText("not open in this State yet").waitFor(); assert.equal(await c.getByRole("button", { name: "Add a member" }).count(), 0);
    sql(`update public.feature_flags set enabled = true where key = 'members' and scope_org_id = '${nsw}'`);
    const add = async (p, given, family, more = {}) => { await press(p, "Add a member"); const d = p.locator("dialog").last(); for (const [k, v] of Object.entries({ given_name: given, family_name: who(family), ...more })) await d.locator(`[name=${k}]`).fill(v); await press(d, "Add member"); };
    await c.reload(); await add(c, "Ann", "Adult", { dob: "1970-02-03", email: mail("ann"), phone: "0400 000 000" }); await toast(c, "Added"); await row(c, "Adult").getByText("Active", { exact: true }).waitFor(); await row(c, "Adult").getByText(/^NSW-\d{4,}$/).waitFor();
    await add(c, "Joe", "Junior", { dob: "2015-02-03" }); await row(c, "Junior").getByText("parent or guardian").waitFor();
    await add(c, "Ann", "Adult", { dob: "1970-02-03" }); await box.getByText("name and date of birth", { exact: false }).waitFor(); await box.getByText(mail("ann")).waitFor(); await box.getByText("You entered:").waitFor(); if (process.env.SHOTS) await c.screenshot({ path: `${process.env.SHOTS}/same-person.png` }); await press(box, "Someone else"); await c.getByRole("button", { name: "Active 3" }).waitFor();
    // On a wide screen a record opens beside the list, and the list stays in use.
    await c.setViewportSize({ width: 1440, height: 900 }); await press(row(c, "Adult"), "Change"); await box.locator("[name=given_name]").waitFor(); await press(row(c, "Junior"), "Change"); assert.equal(await box.locator("[name=given_name]").inputValue(), "Joe"); assert.equal(await c.locator("dialog").count(), 1);
    await press(box, "Close"); await c.getByRole("button", { name: "Active 3" }).click(); await row(c, "Junior").waitFor(); await c.setViewportSize({ width: 1280, height: 900 });

    const s = await open(mail("reg")); await twoStep(s); await go(s, `/org/${nsw}/members`);
    const ask = s.locator("dialog").last(), mine = (n) => s.locator("section", { hasText: "Everyone in" }).locator("tr", { hasText: who(n) });
    const twin = s.locator("section", { hasText: "Possible duplicates" }).locator("tr", { hasText: who("Adult") }); await press(twin, "Merge"); await press(ask, "Merge"); await toast(s, "Merged"); await twin.waitFor({ state: "detached" });
    assert.equal(sql(`select count(*) from public.people where family_name = '${who("Adult")}'`), "1");
    await press(mine("Adult"), "Change"); await ask.locator("[name=arya_no]").fill(`T${run}`); await press(ask, "Save"); await toast(s, "Saved");
    // The State rejects one person, for the one reason there is, and puts it right again.
    await press(mine("Junior"), "Change"); await ask.getByText("Not in good standing", { exact: true }).click(); await ask.locator("[name=p_with]").selectOption("arya"); await ask.locator("[name=p_note]").fill("Ask ARYA first"); if (process.env.SHOTS) await s.screenshot({ path: `${process.env.SHOTS}/standing.png`, fullPage: true });
    await press(ask, "Reject memberships"); await toast(s, "Memberships rejected"); await mine("Junior").getByText("Not in good standing").waitFor();
    await go(c, "/"); await c.getByRole("link", { name: /rejected by the State/ }).click(); await row(c, "Junior").getByText("Not in good standing with ARYA: Ask ARYA first").waitFor(); if (process.env.SHOTS) await c.screenshot({ path: `${process.env.SHOTS}/rejected.png` });
    await press(row(c, "Junior"), "Change"); await box.locator("[name=guardian_name]").fill("Pat Parent"); await press(box, "Save"); await toast(c, "Saved"); await c.getByRole("button", { name: "Rejected 1" }).waitFor();
    await press(mine("Junior"), "Change"); await press(ask, "In good standing again"); await press(ask, "In good standing again"); await toast(s, "active again");
    await c.reload(); await c.getByRole("button", { name: "Active 2" }).waitFor();
    await press(row(c, "Adult"), "Change"); assert.equal(await box.locator("[name=family_name]").isDisabled(), true, "the State has confirmed who this is"); assert.equal(await box.locator("[name=phone]").isDisabled(), false); await press(box, "Close");
    await press(row(c, "Junior"), "Change"); await press(box, "End membership"); await press(box, "End membership"); await toast(c, "Membership ended"); await row(c, "Junior").getByText("Ended").waitFor();

    // A second club links the same person by ARYA number, and sees the State's details at once. The parent club keeps them.
    const d = await open(mail("sec2")); await go(d, `/org/${two}/members`); await add(d, "Ann", "Adult", { arya_no: `t${run}` }); await row(d, "Adult").getByText(`Parent club: memone ${run}`).waitFor();
    await press(row(d, "Adult"), "Change"); await d.getByText("keeps this member's details").waitFor(); assert.equal(await d.locator("dialog [name=phone]").inputValue(), "0400 000 000"); assert.equal(await d.locator("dialog [name=phone]").isDisabled(), true); await press(d.locator("dialog").last(), "Close");
    await go(d, `/org/${one}/members`); await d.getByRole("heading", { name: "Not available" }).waitFor();
    sql(`insert into public.club_data_config (club_id, area, source) values ('${two}', 'memberships', 'feed')`); await go(d, `/org/${two}/members`); await d.getByText("own system sends its members").waitFor(); assert.equal(await d.getByRole("button", { name: "Add a member" }).count(), 0);
    for (const p of [c, s]) { await p.setViewportSize({ width: 390, height: 844 }); assert.ok(await p.evaluate(() => document.documentElement.scrollWidth <= innerWidth), "fits a phone"); }
  } finally { sql("update public.feature_flags set enabled = false where key = 'members'"); }
});

test("a club adds boats, the class registrar checks them, and a new owner waits", async () => {
  const was = sql("select coalesce(org_id::text, '') from public.classes where code = 'IOM'"), hull = `Z9${run.slice(-5)}`.toUpperCase();
  sql(`insert into public.orgs (type, name, slug, state_id, status) select 'club', x || ' ${run}', x || '-${run}', '${nsw}', 'active' from unnest(array['boatone','boattwo']) x; insert into public.orgs (type, name, slug, status) values ('class', 'IOM class ${run}', 'iomc-${run}', 'active');
    update public.classes set org_id = (select id from public.orgs where slug = 'iomc-${run}') where code = 'IOM'; update public.feature_flags set enabled = true where key = 'members' and scope_org_id = '${nsw}'`);
  const one = id(`boatone-${run}`), two = id(`boattwo-${run}`), cls = id(`iomc-${run}`), season = sql(`select id from public.seasons where org_id = '${nsw}' and current_date between start_date and end_date`);
  for (const [n, c] of [["Ann", one], ["Bob", two]]) sql(`with p as (insert into public.people (given_name, family_name) values ('${n}', 'Boat${run}') returning id), s as (insert into public.state_members (person_id, state_id, parent_club_id) select id, '${nsw}', '${c}' from p returning id) insert into public.memberships (state_member_id, state_id, club_id, season_id, status) select id, '${nsw}', '${c}', '${season}', 'active' from s`);
  await makeUser(mail("bsec"), `boatone-${run}`, "membership_secretary"); await makeUser(mail("bsec2"), `boattwo-${run}`, "membership_secretary"); await makeUser(mail("bcls"), `iomc-${run}`, "class_registrar"); await makeUser(mail("breg"), "nsw", "registrar");
  try {
    const row = (p) => p.locator("tr", { hasText: hull }).first(), box = (p) => p.locator("dialog").last();
    const add = async (p, org, owner, more) => { await go(p, `/org/${org}/boats`); await press(p, "Add a boat"); await box(p).locator("[name=class]").selectOption("IOM"); await box(p).locator("[name=owner]").selectOption({ label: owner }); for (const [k, v] of Object.entries(more)) await box(p).locator(`[name=${k}]`).fill(v); await press(box(p), "Add boat"); await toast(p, "Boat added"); };
    const a = await open(mail("bsec")); await add(a, one, `Ann Boat${run}`, { hrn: hull, sail_no: "07", model: "Britpop" }); await row(a).getByText("Registered", { exact: true }).waitFor(); await row(a).getByText("07").waitFor();

    const c = await open(mail("bcls")); await twoStep(c); await go(c, `/org/${cls}/boats`); await row(c).getByText(`Ann Boat${run}`).waitFor();
    await press(row(c), "Check"); await box(c).locator("[name=note]").fill("Send the certificate"); await press(box(c), "Send back"); await toast(c, "Sent back"); await row(c).getByText("Send the certificate").waitFor();
    await press(row(c), "Check"); await press(box(c), "Mark as checked"); await toast(c, "Checked"); await row(c).getByText("Checked", { exact: true }).waitFor();
    await a.reload(); await press(row(a), "Change"); assert.equal(await box(a).locator("[name=hrn]").isDisabled(), true); await box(a).locator("[name=colour]").fill("Red"); await press(box(a), "Save"); await toast(a, "Saved"); await row(a).getByText("Britpop, Red").waitFor();

    const b = await open(mail("bsec2")); await add(b, two, `Bob Boat${run}`, { hrn: hull }); await row(b).getByText("Waiting for the current owner").waitFor(); assert.equal(await b.getByText(`Ann Boat${run}`).count(), 0, "the other club's owner is not named");
    await press(row(b), "Change"); await b.getByText("only that club changes its details").waitFor(); assert.equal(await box(b).locator("[name=model]").isDisabled(), true); await press(box(b), "Close");
    await go(a, "/"); await a.getByRole("link", { name: /with a new owner to agree/ }).click(); await press(a, "Agree"); await press(box(a), "Agree"); await toast(a, "The boat has its new owner"); await row(a).getByText("Someone in another club").waitFor();
    await b.reload(); await row(b).getByText(`Bob Boat${run}`).waitFor();

    const s = await open(mail("breg")); await twoStep(s); await go(s, `/org/${nsw}/boats`); await row(s).getByText(`Bob Boat${run}`).waitFor(); await s.getByLabel("Find a boat").fill(hull); assert.equal(await s.locator("#main table").last().locator("tbody tr").count(), 1);
    await press(row(b), "Change"); await press(box(b), "Retire"); await press(box(b), "Retire"); await toast(b, "Saved"); await row(b).getByText("Retired").waitFor();
    for (const p of [a, c, s]) { await p.setViewportSize({ width: 390, height: 844 }); assert.ok(await p.evaluate(() => document.documentElement.scrollWidth <= innerWidth), "fits a phone"); }
  } finally { sql(`update public.feature_flags set enabled = false where key = 'members'; update public.classes set org_id = ${was ? `'${was}'` : "null"} where code = 'IOM'`); }
});

test("members see and change their own record, and the club answers, matches and puts back", async () => {
  sql(`insert into public.orgs (type, name, slug, state_id, status) select 'club', x || ' ${run}', x || '-${run}', '${nsw}', 'active' from unnest(array['recone','recfeed']) x; insert into public.club_data_config (club_id, area, source) select id, a, 'feed' from public.orgs, unnest(array['memberships','boats']) a where slug = 'recfeed-${run}';
    update public.feature_flags set enabled = true where key = 'members' and scope_org_id = '${nsw}'`);
  const one = id(`recone-${run}`), feed = id(`recfeed-${run}`), season = sql(`select id from public.seasons where org_id = '${nsw}' and current_date between start_date and end_date`);
  const person = (given, club, email, more = {}) => sql(`with p as (insert into public.people (given_name, family_name, email, dob) values ('${given}', 'Rec${run}', '${email}', ${more.dob ?? "null"}) returning id), s as (insert into public.state_members (person_id, state_id, parent_club_id, guardian_name, guardian_email) select id, '${nsw}', '${club}', ${more.parent ? `'Pat', '${more.parent}'` : "null, null"} from p returning id) insert into public.memberships (state_member_id, state_id, club_id, season_id, status) select id, '${nsw}', '${club}', '${season}', 'active' from s`);
  person("Ann", one, mail("rann")); person("May", one, mail("pair")); person("Max", one, mail("pair")); person("Joe", one, mail("rann"), { dob: "current_date - interval '10 years'", parent: mail("rann") }); person("Fay", feed, mail("rfay"));
  for (const n of ["rann", "pair", "rfay"]) await makeUser(mail(n)); await makeUser(mail("rsec"), `recone-${run}`, "membership_secretary"); await makeUser(mail("fsec"), `recfeed-${run}`, "membership_secretary");
  try {
    const box = (p) => p.locator("dialog").last(), rec = (p, n) => p.locator("section.panel", { has: p.getByRole("heading", { name: `${n} Rec${run}` }) });
    const a = await open(mail("rann")); await a.getByRole("link", { name: "Open My sailing record" }).click(); await rec(a, "Ann").waitFor(); await rec(a, "Joe").getByText("You are the parent or guardian").waitFor();
    await rec(a, "Ann").locator("[name=phone]").fill("0400 000 123"); await press(rec(a, "Ann"), "Save details"); await toast(a, "Saved");
    await press(rec(a, "Joe"), "Add a boat"); await box(a).locator("[name=class]").selectOption("DF65"); await box(a).locator("[name=sail_no]").fill("42"); await press(box(a), "Add boat"); await toast(a, "Saved"); await rec(a, "Joe").getByText("No hull number").waitFor();
    await rec(a, "Joe").locator("[name=mode]").selectOption("hidden"); await press(rec(a, "Joe"), "Save name choice"); await toast(a, "Saved"); assert.equal(sql(`select public_name_mode from public.people where given_name = 'Joe' and family_name = 'Rec${run}'`), "hidden");

    const m = await open(mail("pair")); await go(m, "/record"); await m.getByRole("heading", { name: "Find your record" }).waitFor(); assert.equal(await m.getByText(`Rec${run}`).count(), 0, "a shared email opens nothing");
    await m.locator("[name=p_club_id]").selectOption({ label: `recone ${run}` }); await m.locator("[name=p_name]").fill(`max rec${run}`); await press(m, "Ask the club"); await m.getByText("has your request").waitFor();

    const s = await open(mail("rsec")); await s.getByRole("link", { name: /asking to see their record/ }).click(); const ask = s.locator("section", { hasText: "People asking" });
    assert.equal(await ask.locator("select option:checked").innerText(), `Max Rec${run}`, "the name picks the member"); await press(ask, "Open their record"); await toast(s, "They can see their record");
    await m.reload(); await rec(m, "Max").waitFor(); assert.equal(await rec(m, "May").count(), 0, "and only that one");
    const row = s.locator("tr", { hasText: `Ann Rec${run}` }).first(); await press(row, "Change"); await press(box(s), "See what changed"); await box(s).getByText("0400 000 123").waitFor(); await box(s).getByText("The member", { exact: true }).waitFor();
    await press(box(s), "Put back"); await press(box(s), "Put back"); await toast(s, "Old details are back"); assert.equal(sql(`select phone is null from public.state_members s join public.people p on p.id = s.person_id where p.given_name = 'Ann' and p.family_name = 'Rec${run}'`), "t");

    const f = await open(mail("rfay")); await go(f, "/record"); await rec(f, "Fay").locator("[name=address]").fill("9 Lake Rd"); await press(rec(f, "Fay"), "Send to the club"); await toast(f, `Sent to recfeed ${run}`); await rec(f, "Fay").getByText("Waiting", { exact: true }).waitFor();
    const c = await open(mail("fsec")); await go(c, `/org/${feed}/members`); const asked = c.locator("section", { hasText: "Changes members ask for" }); await asked.getByText("9 Lake Rd").waitFor(); await press(asked, "Refuse"); await box(c).locator("[name=note]").fill("Use the street number"); await press(box(c), "Tell the member"); await toast(c, "The member has been told");
    await f.reload(); await rec(f, "Fay").getByText("Use the street number").waitFor(); assert.equal(sql(`select address is null from public.state_members s join public.people p on p.id = s.person_id where p.given_name = 'Fay' and p.family_name = 'Rec${run}'`), "t");
    for (const p of [a, s, f]) { await p.setViewportSize({ width: 390, height: 844 }); assert.ok(await p.evaluate(() => document.documentElement.scrollWidth <= innerWidth), "fits a phone"); }
    if (process.env.SHOTS) { await a.screenshot({ path: `${process.env.SHOTS}/phone.png`, fullPage: true }); await a.setViewportSize({ width: 1280, height: 900 }); await a.screenshot({ path: `${process.env.SHOTS}/wide.png`, fullPage: true }); }
  } finally { sql("update public.feature_flags set enabled = false where key = 'members'"); }
});

/** The first row of the first sheet in a spreadsheet. */
function headings(xlsx) {
  const part = (name) => { for (let at = xlsx.indexOf("PK\x01\x02", 0, "latin1"); at >= 0; at = xlsx.indexOf("PK\x01\x02", at + 4, "latin1")) if (xlsx.toString("utf8", at + 46, at + 46 + xlsx.readUInt16LE(at + 28)) === name) {
    const from = xlsx.readUInt32LE(at + 42), start = from + 30 + xlsx.readUInt16LE(from + 26) + xlsx.readUInt16LE(from + 28); return inflateRawSync(xlsx.subarray(start, start + xlsx.readUInt32LE(at + 20))).toString("utf8"); } };
  return [...part("xl/worksheets/sheet1.xml").match(/<row r="1".*?<\/row>/s)[0].matchAll(/<t[^>]*>([^<]*)/g)].map((m) => m[1].replaceAll("&apos;", "'").replaceAll("&amp;", "&"));
}
test("a club uploads, undoes and downloads its lists, and the State downloads them all", async () => {
  sql(`insert into public.orgs (type, name, slug, state_id, status) values ('club', 'listone ${run}', 'listone-${run}', '${nsw}', 'active'); update public.feature_flags set enabled = true where key = 'members' and scope_org_id = '${nsw}'`);
  const one = id(`listone-${run}`), fam = `List${run}`;
  await makeUser(mail("lsec"), `listone-${run}`, "membership_secretary"); await makeUser(mail("lreg"), "nsw", "registrar"); await makeUser(mail("ladm"), "nsw", "state_admin");
  const box = (p) => p.locator("dialog").last(), choose = (p, lines, enc = "utf8") => box(p).locator("input[type=file]").setInputFiles({ name: "list.csv", mimeType: "text/csv", buffer: Buffer.from(lines.join("\r\n"), enc) });
  const download = async (p) => { const [d] = await Promise.all([p.waitForEvent("download"), press(p, "Download")]); return { name: d.suggestedFilename(), text: await (await import("node:fs/promises")).readFile(await d.path(), "utf8") }; };
  try {
    const a = await open(mail("lsec")); await go(a, `/org/${one}/members`); await press(a, "Upload a list");
    await box(a).locator("input[type=file]").setInputFiles({ name: "list.xlsx", mimeType: "", buffer: Buffer.from("PK..") }); await box(a).getByText("Save it as CSV first").waitFor();
    // The spreadsheet to fill in has the same headings as the empty file. When this fails, run scripts/member-template.py.
    const take = async (what) => { const [d] = await Promise.all([a.waitForEvent("download"), what.click()]); return readFile(await d.path()); };
    assert.deepEqual(headings(await take(box(a).getByRole("link", { name: "Get a spreadsheet to fill in" }))), (await take(box(a).getByRole("button", { name: "Get an empty file" }))).toString("utf8").replace("\uFEFF", "").trim().split(","));
    // The club's own headings, an older alphabet, a lost zero, and columns the Portal does not know.
    await choose(a, ["First name,Clan,Email address,Mobile,DOB,Paid,Shoe size", `Zo\u00eb,${fam},zoe-${run}@example.test,400000001,1/2/1970,Yes,9`, `Max,${fam},zoe-${run}@example.test,,31/2/1970,,9`, `Kim,${fam},,'+61 400 000 002,,No,9`], "latin1");
    await box(a).getByText("Choose which column is family name").waitFor(); await box(a).getByLabel("Clan").selectOption({ label: "Family name" });
    await box(a).getByText("2 to add, 0 to change, 0 the same, 0 to answer, 1 that cannot be saved").waitFor(); await box(a).getByText("Date of birth must be like").waitFor();
    assert.equal(sql(`select count(*) from public.people where family_name = '${fam}'`), "0", "the check saves nothing");
    await press(box(a), "Save"); await toast(a, "2 members saved"); await box(a).getByText("1 row not saved").waitFor(); await press(box(a), "Close");
    assert.equal(sql(`select string_agg(given_name || ' ' || phone || coalesce(' ' || dob, ''), ', ' order by given_name) from public.people p join public.state_members s on s.person_id = p.id where family_name = '${fam}'`), "Kim +61 400 000 002, Zo\u00eb 0400000001 1970-02-01");
    // The columns are remembered, a shared email is a question, and those left out are named.
    await press(a, "Upload a list"); await choose(a, ["First name,Clan,Email address,Mobile", `Zo\u00eb,${fam},,0400 000 009`, `Max,${fam},zoe-${run}@example.test,`]);
    await box(a).getByText("0 to add, 1 to change, 0 the same, 1 to answer").waitFor(); await box(a).getByText("Phone: 0400000001 to 0400 000 009").waitFor(); await box(a).getByText("On the list but not in the file (1)").waitFor();
    await box(a).getByLabel(`Who is Max ${fam}?`).selectOption("new"); await press(box(a), "Save"); await toast(a, "2 members saved"); await a.locator("#main").getByText(`Max ${fam}`).waitFor();
    const uploads = a.locator("section", { hasText: "Uploads in the last 7 days" }); await press(uploads.locator("tbody tr").first(), "Undo"); await press(box(a), "Undo"); await toast(a, "1 member removed."); await uploads.getByText("Undone").waitFor();
    assert.equal(sql(`select string_agg(given_name, ' ' order by given_name) from public.people where family_name = '${fam}'`), "Kim Zo\u00eb");
    // A full list can end everyone who is not in it, and undo gives them back.
    await press(a, "Upload a list"); await choose(a, ["First name,Clan", `Kim,${fam}`]); await box(a).getByLabel("End the membership of the 1 not in the file").check(); await box(a).getByText(`Zo\u00eb ${fam}`).waitFor();
    await press(box(a), "Save"); await press(box(a), "End and save"); await toast(a, "0 members saved, 1 membership ended"); await a.locator("#main tr", { hasText: `Zo\u00eb ${fam}` }).getByText("Ended").waitFor();
    await press(uploads.locator("tbody tr").first(), "Undo"); await press(box(a), "Undo"); await toast(a, "1 membership given back."); await a.locator("#main tr", { hasText: `Zo\u00eb ${fam}` }).getByText("Active", { exact: true }).waitFor();
    await press(a, "Upload a list"); await choose(a, ["First name,Clan,DOB", `Kim,${fam},soon`, `Kim,${fam},`]); await box(a).getByText("fix the rows that cannot be saved first").waitFor(); assert.equal(await box(a).getByRole("checkbox").count(), 0); await press(box(a), "Close");
    // What comes out goes back in with nothing to do.
    const file = await download(a); assert.match(file.name, new RegExp(`^members-listone-${run}-\\d{4}-\\d\\d\\.csv$`)); assert.match(file.text, /^\uFEFFMember number,Given name,Family name,/); assert.match(file.text, /,'\+61 400 000 002,/, "a cell that looks like a formula is made safe");
    await press(a, "Upload a list"); await choose(a, [file.text]); await box(a).getByText("0 to add, 0 to change, 2 the same").waitFor(); await box(a).getByText("There is nothing to save").waitFor(); await press(box(a), "Close");
    // Boats.
    await go(a, `/org/${one}/boats`); await press(a, "Upload a list"); await choose(a, ["Class,Sail no,Hull no,Owner", `iom,07,L1${run},Kim ${fam}`, "tugboat,1,,"]); await box(a).getByText("1 to add").waitFor(); await box(a).getByText("That class is not in the Portal").waitFor();
    await press(box(a), "Save"); await toast(a, "1 boat saved"); await press(box(a), "Close"); await a.locator("#main tr", { hasText: `Kim ${fam}` }).getByText("07").waitFor(); assert.match((await download(a)).text, new RegExp(`IOM,L1${run.toUpperCase()},07,Class,`));
    await a.setViewportSize({ width: 390, height: 800 }); await press(a, "Upload a list"); await choose(a, ["Class,Sail no,Colour", "IOM,07,Red"]); await box(a).getByText("1 to change").waitFor(); assert.ok(await box(a).evaluate((d) => d.scrollWidth <= d.clientWidth + 1), "the check fits a phone");

    const s = await open(mail("lreg")); await twoStep(s); await go(s, `/org/${nsw}/members`); assert.match((await download(s)).text, new RegExp(`listone ${run},,Kim,${fam}`));
    const b = await open(mail("ladm")); await twoStep(b); await go(b, `/org/${nsw}/audit`); const log = b.locator("section", { hasText: "Who downloaded a list" }); await log.getByText(mail("lreg")).waitFor(); assert.equal(await log.locator("tr", { hasText: `listone ${run}` }).count(), 2);
  } finally { sql("update public.feature_flags set enabled = false where key = 'members'"); }
});

test("a system admin opens and closes a State's member records, after the checks", async () => {
  const st = id("tas"), on = () => sql(`select enabled from public.feature_flags where key = 'members' and scope_org_id = '${st}'`);
  await makeUser(mail("opener"), "arya", "system_admin");
  const others = sql(`select coalesce(string_agg(quote_literal(r.id), ','), 'null') from public.user_roles r join auth.users u on u.id = r.auth_user_id where r.role = 'system_admin' and r.ends_at is null and u.email <> '${mail("opener")}'`);
  const s = await open(mail("opener")), line = s.locator("section", { hasText: "nobody can add members or boats there" }).locator("tr", { hasText: "Tasmania" }), box = s.locator("dialog").last();
  try {
    if (others !== "null") sql(`update public.user_roles set ends_at = now() where id in (${others})`);
    await twoStep(s); await go(s, `/org/${id("arya")}/system`); await press(line, "Open records"); await box.getByText("Tasmania needs a published privacy policy first.").waitFor(); assert.equal(await box.getByRole("button", { name: "Open member records" }).count(), 0); await press(box, "Close");
    sql(`insert into public.privacy_policies (org_id, version, body_md, status, effective_from) values ('${st}', 't-${run}', 'Text', 'published', current_date)`);
    await press(line, "Open records"); await box.getByText(`version t-${run}`).waitFor(); await box.getByText("There is only one system admin").waitFor(); await box.locator("[name=policy]").check(); await press(box, "Open member records"); assert.equal(await box.locator("[name=told]:invalid").count(), 1, "every check has to be ticked"); assert.equal(on(), "f");
    await box.locator("[name=told]").check(); if (process.env.SHOTS) await s.screenshot({ path: `${process.env.SHOTS}/open-members.png` });
    await press(box, "Open member records"); await toast(s, "Saved"); await line.getByText("Open", { exact: true }).first().waitFor(); assert.equal(on(), "t"); await s.locator("#usernav").getByText("My sailing record").waitFor();
    if (process.env.SHOTS) await s.screenshot({ path: `${process.env.SHOTS}/members-switch.png` });
    await press(line, "Close records"); await press(box, "Close records"); await toast(s, "Saved"); await line.getByText("Closed").waitFor(); assert.equal(on(), "f"); assert.equal(await s.locator("#usernav").getByText("My sailing record").count(), 0);
    assert.equal(sql(`select count(*) from public.audit_log where table_name = 'feature_flags' and org_id = '${st}'`) !== "0", true, "the change log has it");
  } finally { sql(`update public.feature_flags set enabled = false where key = 'members'; delete from public.privacy_policies where version = 't-${run}'`); if (others !== "null") sql(`update public.user_roles set ends_at = null where id in (${others})`); }
});

test("a system admin opens and closes a State's results, after the checks", async () => {
  const st = id("tas"), on = () => sql(`select enabled from public.feature_flags where key = 'results' and scope_org_id = '${st}'`), before = on();
  await makeUser(mail("resopen"), "arya", "system_admin"); await makeUser(mail("resread"), "arya", "arya_admin");
  const s = await open(mail("resopen")), part = (p) => p.locator("section", { hasText: "nobody can save results there" }), line = part(s).locator("tr", { hasText: "Tasmania" }), box = s.locator("dialog").last();
  try {
    sql(`update public.feature_flags set enabled = false where key = 'results' and scope_org_id = '${st}'`);
    await twoStep(s); await go(s, `/org/${id("arya")}/system`); await part(s).locator("tr", { hasText: "Australian Radio Yachting" }).getByRole("button", { name: "Open results" }).waitFor();
    await press(line, "Open results"); await box.getByText("Tasmania needs a published privacy policy first.").waitFor(); assert.equal(await box.getByRole("button", { name: "Open results" }).count(), 0); await press(box, "Close");
    sql(`insert into public.privacy_policies (org_id, version, body_md, status, effective_from) values ('${st}', 'r-${run}', 'Text', 'published', current_date)`);
    await press(line, "Open results"); await box.getByText(`version r-${run}`).waitFor(); await box.locator("[name=policy]").check(); await press(box, "Open results"); assert.equal(await box.locator("[name=approver]:invalid").count(), 1, "every check has to be ticked"); assert.equal(on(), "f");
    await box.locator("[name=approver]").check(); if (process.env.SHOTS) await s.screenshot({ path: `${process.env.SHOTS}/open-results.png` });
    await press(box, "Open results"); await toast(s, "Saved"); await line.getByText("Open", { exact: true }).first().waitFor(); assert.equal(on(), "t");
    if (process.env.SHOTS) await part(s).screenshot({ path: `${process.env.SHOTS}/results-switch.png` });
    const n = await open(mail("resread")); await twoStep(n); await go(n, `/org/${id("arya")}/system`); await part(n).locator("tr", { hasText: "Tasmania" }).waitFor(); assert.equal(await part(n).getByRole("button").count(), 0, "only a system admin has the buttons");
    await press(line, "Close results"); await press(box, "Close results"); await toast(s, "Saved"); await line.getByText("Closed").waitFor(); assert.equal(on(), "f");
  } finally { sql(`update public.feature_flags set enabled = ${before === "t"} where key = 'results' and scope_org_id = '${st}'; delete from public.privacy_policies where version = 'r-${run}'`); }
});

test("the State uploads one member file for all its clubs", async () => {
  sql(`insert into public.orgs (type, name, slug, state_id, status) select 'club', 'State list ' || k || ' ${run}', 'st' || k || '-${run}', '${nsw}', 'active' from unnest(array['a','b','c']) k; update public.feature_flags set enabled = true where key = 'members' and scope_org_id = '${nsw}'`);
  const [ca, cb, cc] = ["a", "b", "c"].map((k) => id(`st${k}-${run}`)), fam = `State${run}`, who = `select string_agg(o.slug || ' ' || p.given_name || ' ' || m.status, ', ' order by o.slug, p.given_name) from public.memberships m join public.orgs o on o.id = m.club_id join public.state_members s on s.id = m.state_member_id join public.people p on p.id = s.person_id where p.family_name = '${fam}'`;
  sql(`insert into public.club_data_config (club_id, area, source) values ('${cc}', 'memberships', 'feed')`);
  await makeUser(mail("stup"), "nsw", "registrar");
  const box = (p) => p.locator("dialog").last(), choose = (p, lines) => box(p).locator("input[type=file]").setInputFiles({ name: "all.csv", mimeType: "text/csv", buffer: Buffer.from(lines.join("\r\n")) });
  try {
    const s = await open(mail("stup")); await twoStep(s); await go(s, `/org/${nsw}/members`); await press(s, "Upload a list");
    const take = async (what) => { const [d] = await Promise.all([s.waitForEvent("download"), what.click()]); return readFile(await d.path()); };
    assert.deepEqual(headings(await take(box(s).getByRole("link", { name: "Get a spreadsheet to fill in" }))), (await take(box(s).getByRole("button", { name: "Get an empty file" }))).toString("utf8").replace("\uFEFF", "").trim().split(","));
    // By name, in any capitals, or web name. A club that is not there, or keeps its own list, stops only its own rows.
    const file = ["Club,Given name,Family name,Email,Person,Home club", `STATE LIST A ${run},Ann,${fam},upload-${run}@example.test,,`, `stb-${run},Ben,${fam},,,`, `stb-${run},Bea,${fam},,1,sta-${run}`, `Nowhere ${run},Cam,${fam},,,`, `stc-${run},Dee,${fam},,,`, `,Eve,${fam},,,`, `stb-${run},Ann,${fam},upload-${run}@example.test,,`, `sta-${run},Bea,${fam},bea-${run}@example.test,1,sta-${run}`];
    await choose(s, file); await box(s).getByText("4 to add, 0 to change, 0 the same, 0 to answer, 4 that cannot be saved").waitFor();
    await box(s).getByText(`Nowhere ${run} is not the name of an active club in this State`).waitFor(); await box(s).getByText("own system keeps this list").waitFor(); await box(s).getByText("Needs a club").waitFor();
    assert.equal(sql(`select count(*) from public.people where family_name = '${fam}'`), "0", "the check saves nothing");
    await press(box(s), "Save"); await toast(s, "4 members saved"); await box(s).getByText("4 rows not saved").waitFor(); await box(s).getByText(`May be Ann ${fam}, who is also in this file`).waitFor(); await press(box(s), "Close");
    assert.equal(sql(who), `sta-${run} Ann active, sta-${run} Bea active, stb-${run} Bea active, stb-${run} Ben active`, "the Person column makes one record of rows that differ");
    // The same file again changes nothing. Someone the Portal knows from another club is a question.
    await press(s, "Upload a list"); await choose(s, [...file.slice(0, 4), file[7]]); await box(s).getByText("0 to add, 0 to change, 3 the same, 1 to answer").waitFor();
    await box(s).getByLabel(`Who is Ann ${fam}?`).selectOption({ index: 1 }); await press(box(s), "Save"); await toast(s, "1 member saved"); assert.equal(sql(`select count(*) from public.people where family_name = '${fam}'`), "3", "one person, two clubs");
    // Each club's part is an upload of that club, and is undone there.
    await go(s, `/org/${cb}/members`); const uploads = s.locator("section", { hasText: "Uploads in the last 7 days" }); await press(uploads.locator("tbody tr").last(), "Undo"); await press(box(s), "Undo"); await toast(s, "2 members removed.");
    assert.equal(sql(who), `sta-${run} Ann active, sta-${run} Bea active, stb-${run} Ann active`); assert.equal(sql(`select count(*) from public.sync_log where club_id = '${ca}'`), "1", "a club with nothing new has no extra upload");
    // Each person has a State number. The State changes a parent club and adds someone to another club.
    sql(`delete from public.club_data_config where club_id = '${cc}'`); await go(s, `/org/${nsw}/members`);
    const all = s.locator("section", { hasText: "Everyone in" }), ann = all.locator("tbody tr", { hasText: `Ann ${fam}` }), cell = (t) => ann.getByText(t); await all.getByLabel("Find someone").fill(fam); await cell(/^NSW-\d{4}$/).waitFor(); await cell(`State list a ${run} *`).waitFor();
    if (process.env.SHOTS) await all.screenshot({ path: `${process.env.SHOTS}/everyone.png` });
    await press(ann, "Change"); await box(s).getByLabel("Parent club", { exact: false }).selectOption({ label: `State list b ${run}` }); await box(s).getByLabel("Phone", { exact: true }).fill("0400 000 010"); if (process.env.SHOTS) await box(s).screenshot({ path: `${process.env.SHOTS}/edit-member.png` }); await press(box(s), "Save"); await toast(s, "Saved"); await all.getByLabel("Find someone").fill(fam); await cell(`State list b ${run} *`).waitFor();
    assert.equal(sql(`select s.phone || ' ' || o.slug from public.state_members s join public.orgs o on o.id = s.parent_club_id join public.people p on p.id = s.person_id where p.family_name = '${fam}' and p.given_name = 'Ann'`), `0400 000 010 stb-${run}`);
    await press(ann, "Change"); await box(s).getByLabel(`Membership at State list a ${run}`).selectOption("affiliate"); await toast(s, "Saved"); await all.getByLabel("Find someone").fill(fam); await press(ann, "Change"); await box(s).locator("select[name=club]").selectOption({ label: `State list c ${run}` }); await press(box(s), "Add"); await toast(s, "Added"); assert.equal(sql(who).includes(`stc-${run} Ann active`), true);
  } finally { sql("update public.feature_flags set enabled = false where key = 'members'"); }
});

test("someone joins a club online: fees, application, approval, payment and the State", async () => {
  sql(`insert into public.orgs (type, name, slug, state_id, status) values ('club', 'joinone ${run}', 'joinone-${run}', '${nsw}', 'active'); insert into public.org_modules (org_id, module) select id, 'fees' from public.orgs where slug = 'joinone-${run}'; update public.feature_flags set enabled = true where key = 'members' and scope_org_id = '${nsw}';
    insert into public.privacy_policies (org_id, version, body_md, status, effective_from) values ('${nsw}', 'join-${run}', 'Policy', 'published', current_date); delete from public.state_fees where org_id = '${nsw}'; delete from public.membership_dates where org_id = '${nsw}'`);
  const one = id(`joinone-${run}`); await makeUser(mail("jadm"), `joinone-${run}`, "club_admin"); await makeUser(mail("jtre"), `joinone-${run}`, "treasurer"); await makeUser(mail("jst"), "nsw", "state_admin"); await makeUser(mail("jann")); await makeUser(mail("jfam"));
  const box = (p) => p.locator("dialog").last(), section = (p, n) => p.locator("section.panel", { has: p.getByRole("heading", { name: n, exact: true }) }), fill = async (at, v) => { for (const [k, x] of Object.entries(v)) await at.locator(`[name=${k}]`).fill(x); };
  try {
    const s = await open(mail("jst")); await twoStep(s); await go(s, `/org/${nsw}/fees`);
    for (const [type, amount, arya] of [["senior", "60", "35"], ["family", "50", "35"]]) { await press(s, "Add a fee"); await box(s).locator("[name=type]").selectOption(type); await fill(box(s), { amount, arya_amount: arya }); await press(box(s), "Save"); await s.locator("dialog").waitFor({ state: "detached" }); await s.locator("td", { hasText: `$${amount}` }).first().waitFor(); }

    const day = section(s, "Dates for 2026-27"); assert.equal(await day.locator("[name=lapses_on]").inputValue(), "2026-07-31"); await fill(day, { lapses_on: "2026-08-31", pay_days: "21" }); await press(day, "Save dates"); await toast(s, "Dates saved"); await day.getByText("These dates are set for this season").waitFor();

    const c = await open(mail("jadm")); await go(c, `/org/${one}/fees`);
    for (const [name, type, club_fee, joining_fee] of [["Full", "senior", "85.50", "20"], ["Family", "family", "120", "0"]]) { await press(c, "Add a membership"); await box(c).locator("[name=type]").selectOption(type); await fill(box(c), { name, club_fee, joining_fee }); await press(box(c), "Save"); await c.locator("dialog").waitFor({ state: "detached" }); await c.getByRole("cell", { name: new RegExp(`^${name}`) }).first().waitFor(); }
    await c.getByText("$165.50").waitFor(); await press(c, "Open the form"); await c.getByText("Enter the bank account").waitFor();
    await fill(c, { eft_name: "Join One", eft_bsb: "123 456", eft_account: "12345678" }); await press(c, "Save bank account"); await toast(c, "Saved"); await c.getByRole("cell", { name: "Full Senior" }).waitFor(); await press(c, "Open the form"); await toast(c, "The form is open"); await c.getByText("Taking applications", { exact: true }).waitFor();

    // A visitor comes from the club's page, signs in, and lands on the form.
    const a = await (await browser.newContext({ viewport: { width: 1280, height: 900 } })).newPage(); a.setDefaultTimeout(8000); a.on("pageerror", (e) => faults.push(`applicant: ${e.message}`));
    await a.goto(`${PORTAL}#/join/${one}`); await a.getByText("To join a club, first create an account").waitFor(); await press(a, "I have an account"); await fill(a, { email: mail("jann"), password: PASSWORD }); await press(a, "Sign in");
    await a.getByRole("heading", { name: `Join joinone ${run}` }).waitFor(); await a.getByRole("heading", { name: "Total $165.50" }).waitFor(); assert.equal(await a.locator("[name=guardian_name]").isVisible(), false); assert.equal(await a.getByRole("button", { name: "Add a family member" }).isVisible(), false);
    await fill(a, { given_name: "Ann" }); await press(a, "Save and finish later"); await toast(a, "Draft saved"); await a.getByRole("link", { name: "Continue" }).click();
    await a.getByRole("heading", { name: "Who is joining" }).waitFor(); assert.equal(await a.locator("[name=given_name]").inputValue(), "Ann"); await fill(a, { family_name: `Join${run}`, dob: "1980-02-03", phone: "0400 000 000", address: "1 Lake Rd" });
    for (const n of ["policy", "club_rules", "member_protection"]) await a.locator(`[name=${n}]`).check(); await press(a, "Send application"); await a.getByText("With the club", { exact: true }).waitFor(); assert.equal(await a.getByText("BSB").count(), 0, "no bank account before the club says yes");

    // A parent applies for a family, and the children need no email.
    const f = await open(mail("jfam")); await go(f, `/join/${one}`); await f.locator("[name=tier_id]").selectOption({ index: 1 }); await fill(f, { given_name: "Fi", family_name: `Fam${run}`, dob: "1982-02-03", phone: "0400 000 001", address: "2 Lake Rd" });
    await press(f, "Add a family member"); const kid = section(f, "Person 2"); assert.equal(await kid.locator("[name=family_name]").inputValue(), `Fam${run}`); await fill(kid, { given_name: "Lil", dob: "2016-02-03" }); await f.getByRole("heading", { name: "Total $220" }).waitFor(); await kid.locator("[name=email]").waitFor({ state: "hidden" });
    if (process.env.SHOTS) await f.screenshot({ path: `${process.env.SHOTS}/join-form.png`, fullPage: true });
    for (const n of ["policy", "club_rules", "member_protection"]) await f.locator(`[name=${n}]`).check(); await press(f, "Send application"); await f.getByText("With the club", { exact: true }).waitFor();

    await go(c, "/"); await c.getByRole("link", { name: `2 applications to join joinone ${run}` }).click(); const row = (p, n) => p.locator("tr", { hasText: `${n}${run}` }).first();
    await press(row(c, "Join"), "Open"); await press(box(c), "Ask a question"); await fill(box(c), { note: "Which class do you sail?" }); await press(box(c), "Send"); await toast(c, "The applicant has been told");
    await a.reload(); await a.getByText("Which class do you sail?").waitFor(); await a.getByRole("link", { name: "Answer and send again" }).click(); await fill(a, { message: "IOM" }); await press(a, "Send again"); await a.getByText("With the club", { exact: true }).waitFor();
    await c.reload(); await press(row(c, "Join"), "Open"); await box(c).getByText("IOM", { exact: true }).waitFor(); if (process.env.SHOTS) await c.screenshot({ path: `${process.env.SHOTS}/review.png` }); await press(box(c), "Approve"); await toast(c, "The applicant is asked to pay");
    await press(row(c, "Fam"), "Open"); await press(box(c), "Approve"); await toast(c, "The applicant is asked to pay");
    await a.reload(); await a.getByText("123-456").waitFor(); await a.getByText("Approved, please pay").waitFor(); if (process.env.SHOTS) await a.screenshot({ path: `${process.env.SHOTS}/pay.png`, fullPage: true });

    const t = await open(mail("jtre")); await t.getByRole("link", { name: `2 payments to check at joinone ${run}` }).click(); assert.equal(await row(t, "Join").getByRole("button", { name: "Open" }).count(), 0, "a treasurer sees no details");
    for (const n of ["Join", "Fam"]) { await press(row(t, n), "Mark as paid"); await press(box(t), "Mark as paid"); await toast(t, "Paid"); await row(t, n).waitFor({ state: "detached" }); }
    await go(s, `/org/${nsw}/members`); for (const n of ["Ann Join", "Fi Fam", "Lil Fam"]) await s.locator("tr", { hasText: `${n}${run}` }).first().getByText(/^NSW-\d{4,}$/).waitFor();
    await a.reload(); await a.getByText("You are a member").waitFor(); await a.getByRole("link", { name: "Open My sailing record" }).click(); await a.getByRole("heading", { name: `Ann Join${run}` }).waitFor();
    await f.goto(`${PORTAL}#/record`); await f.getByRole("heading", { name: `Lil Fam${run}` }).waitFor();
    await go(s, `/org/${nsw}/fees`); await s.locator("tr", { hasText: `joinone ${run}` }).getByText("$160").first().waitFor(); if (process.env.SHOTS) await s.screenshot({ path: `${process.env.SHOTS}/state-fees.png`, fullPage: true });
    assert.equal(sql(`select count(*) from public.join_public where club_id = '${one}'`), "2"); await go(c, `/org/${one}/fees`); if (process.env.SHOTS) await c.screenshot({ path: `${process.env.SHOTS}/club-fees.png`, fullPage: true });
    for (const [p, path] of [[a, "/join"], [f, `/join/${one}`], [c, `/org/${one}/fees`], [c, `/org/${one}/applications`], [s, `/org/${nsw}/fees`]]) { await p.setViewportSize({ width: 390, height: 844 }); await go(p, path); assert.ok(await p.evaluate(() => document.documentElement.scrollWidth <= innerWidth), `${path} fits a phone`); }
    if (process.env.SHOTS) await f.screenshot({ path: `${process.env.SHOTS}/join-phone.png`, fullPage: true });

    // Next season opens for renewals, earlier than a State may choose, so that the test does not depend on the day it runs.
    for (const p of [a, c, f, s]) await p.setViewportSize({ width: 1280, height: 900 });
    const year = Number(sql(`select extract(year from end_date) from public.seasons where org_id = '${nsw}' and current_date between start_date and end_date`)), next = `${year}-${(year + 1) % 100}`, isNext = `label = '${next}' and org_id = '${nsw}'`;
    sql(`insert into public.seasons (org_id, label, start_date, end_date) select org_id, to_char(end_date + 1, 'YYYY-') || to_char(end_date + 366, 'YY'), end_date + 1, (end_date + interval '1 year')::date from public.seasons where org_id = '${nsw}' and current_date between start_date and end_date on conflict (org_id, label) do nothing;
      insert into public.membership_tiers (club_id, season_id, name, type, club_fee, joining_fee, sort) select t.club_id, n.id, t.name, t.type, t.club_fee, t.joining_fee, t.sort from public.membership_tiers t, public.seasons n where t.club_id = '${one}' and n.label = '${next}' and n.org_id = '${nsw}';
      insert into public.state_fees (org_id, season_id, type, amount) select '${nsw}', id, x.type, x.amount from public.seasons, (values ('senior', 60), ('family', 50)) x(type, amount) where ${isNext};
      begin; set local session_replication_role = replica; insert into public.membership_dates (season_id, org_id, opens_on, lapses_on, pay_days) select id, org_id, current_date - 1, start_date + 30, 30 from public.seasons where ${isNext}; commit`);
    await a.goto(`${PORTAL}#/`); await a.getByRole("link", { name: `Renew at joinone ${run}` }).click(); await a.getByRole("heading", { name: `Renew at joinone ${run} for ${next}` }).waitFor(); await press(a, "Renew");
    await box(a).getByText("Total $145.50").waitFor(); assert.equal(await box(a).locator("[name=people]").count(), 1); assert.equal(await box(a).locator("[name=people]").isVisible(), false, "one person needs no list");
    for (const n of ["policy", "club_rules", "member_protection"]) await box(a).locator(`[name=${n}]`).check(); if (process.env.SHOTS) await a.screenshot({ path: `${process.env.SHOTS}/renew.png` });
    await press(box(a), "Renew"); await a.getByText("Please pay to renew").waitFor(); await a.getByText("123-456").waitFor(); if (process.env.SHOTS) await a.screenshot({ path: `${process.env.SHOTS}/renew-pay.png`, fullPage: true });
    await go(t, "/"); await t.getByRole("link", { name: `1 payment to check at joinone ${run}` }).click(); await press(row(t, "Join"), "Mark as paid"); await press(box(t), "Mark as paid"); await toast(t, "Payment marked");
    await a.reload(); await a.getByText("Renewed", { exact: true }).waitFor();
    // The family paid the club without signing in.
    await go(f, "/join"); await f.getByRole("heading", { name: "Join or renew" }).waitFor(); await press(f, "Renew"); await box(f).getByText("Total $220").waitFor(); assert.equal(await box(f).locator("[name=people]:checked").count(), 2); await press(box(f), "Close");
    await c.reload(); await c.getByText("1 renewed, 2 still to renew.").waitFor(); await c.getByText("Still to renew (2)").click(); if (process.env.SHOTS) await c.screenshot({ path: `${process.env.SHOTS}/renewals-club.png`, fullPage: true });
    await press(row(c, "Fi Fam"), "Renew"); await box(c).getByText("Total $170").waitFor(); await box(c).getByLabel(`Lil Fam${run}`).check(); await box(c).getByText("Total $220").waitFor(); await box(c).locator("[name=paid_on]").fill(new Date(Date.now() - 864e5).toISOString().slice(0, 10)); await press(box(c), "Renew"); await toast(c, "Renewed");
    await c.getByText("3 renewed, 0 still to renew.").waitFor(); await f.reload(); assert.equal(await f.getByRole("button", { name: "Renew" }).count(), 0);
    assert.equal(sql(`select string_agg(m.status, ' ') from public.memberships m join public.seasons s on s.id = m.season_id where m.club_id = '${one}' and s.label = '${next}'`), "active active active");
    for (const [p, path] of [[a, "/join"], [c, `/org/${one}/applications`]]) { await p.setViewportSize({ width: 390, height: 844 }); await go(p, path); assert.ok(await p.evaluate(() => document.documentElement.scrollWidth <= innerWidth), `${path} fits a phone`); }
  } finally { sql(`delete from public.membership_dates where org_id = '${nsw}'; update public.feature_flags set enabled = false where key = 'members'; delete from public.privacy_policies where version = 'join-${run}' and not exists (select 1 from public.applications x where x.policy_id = privacy_policies.id)`); }
});

test("a club keeps its committee, and the State has them as contacts", async () => {
  await makeUser(mail("keeper"), "smmc", "club_admin"); await makeUser(mail("overview"), "nsw", "state_admin");
  sql(`delete from public.org_contacts where org_id = '${club}' and not is_primary; update public.orgs set contact_email = null where id = '${club}'; delete from public.org_contacts where org_id = '${club}'`);
  const p = await open(mail("keeper")), dialog = p.locator("dialog").last(), line = (at, name) => at.locator("tr", { hasText: name });
  // A club enters each person once, on its committee page. It has no page of contacts.
  await go(p, `/org/${club}/officials`); await p.getByText("There is no Primary Contact yet").waitFor(); assert.equal(await p.locator(`a[href="#/org/${club}/contacts"]`).count(), 0, "no Contacts in the menu of a club");
  await press(p, "Add a person"); await dialog.getByText("your club has no members in the Portal this season").waitFor(); await press(dialog, "Close");
  members(club, [`Ann ${run}`], [`Bob ${run}`, mail("bob"), "0400 000 001"], [`Mem Two${run}`, mail("mem"), "0400 000 077"]); await go(p, `/org/${club}/calendar`); await go(p, `/org/${club}/officials`);
  const add = async (name, role, email, phone) => { await press(p, "Add a person"); await dialog.locator("#pick-member").selectOption({ label: name }); await dialog.getByLabel(role, { exact: true }).check(); await dialog.locator("[name=email]").fill(email); await dialog.locator("[name=phone]").fill(phone); await press(dialog, "Save"); await toast(p, "Saved"); await line(p, name).getByText(role).first().waitFor(); };
  await add(`Ann ${run}`, "Race officer", mail("ann").toUpperCase(), ""); await line(p, `Ann ${run}`).getByText("Primary Contact").waitFor();
  await add(`Bob ${run}`, "Treasurer", mail("bob"), "0400 000 001"); await line(p, `Bob ${run}`).getByText("0400 000 001").waitFor();
  await press(line(p, `Bob ${run}`), "Make primary"); await press(dialog, "Make primary"); await toast(p, "is the Primary Contact"); await line(p, `Bob ${run}`).getByText("Primary Contact").waitFor(); if (process.env.SHOTS) await p.screenshot({ path: `${process.env.SHOTS}/committee.png` });
  assert.equal(sql(`select contact_email from public.orgs where id = '${club}'`), mail("bob"), "the club's emails go to the new one");

  // Someone looks after classes that the club sails, and no others are offered.
  assert.equal(sql(`select count(*) from public.org_classes where org_id = '${club}'`), "4");
  await press(line(p, `Ann ${run}`), "Change"); const ticks = dialog.locator("fieldset", { hasText: "Classes they look after" }); assert.equal(await ticks.getByRole("checkbox").count(), 4);
  await ticks.getByLabel("SOL", { exact: true }).check(); await ticks.getByLabel("IOM", { exact: true }).check(); if (process.env.SHOTS) await p.screenshot({ path: `${process.env.SHOTS}/person-classes.png` }); await press(dialog, "Save"); await toast(p, "Saved"); await line(p, `Ann ${run}`).getByText("SOL").waitFor(); if (process.env.SHOTS) await p.screenshot({ path: `${process.env.SHOTS}/committee-classes.png` });

  // The access that goes with the role is one press away.
  const bob = line(p.locator("section", { hasText: "Committee" }).first(), `Bob ${run}`); assert.match(await bob.innerText(), /Treasurer/);
  await press(bob, "Give access"); await press(dialog, "Give access"); await toast(p, "has Treasurer access"); await bob.getByText("Treasurer, invited").waitFor();
  const [file] = await Promise.all([p.waitForEvent("download"), press(p, "Download")]); assert.match(await readFile(await file.path(), "utf8"), new RegExp(`Bob ${run},Treasurer,Treasurer,[^,]+,[^,]+,${mail("bob")},0400 000 001`));
  await go(p, `/org/${club}/details`); assert.equal(await p.locator("[name=contact_email]").count(), 0); await p.locator("[name=location]").fill(`Lake ${run}`); await press(p, "Save"); await toast(p, "Details saved");

  // A member is chosen from the club's list, and has two roles.
  await go(p, `/org/${club}/officials`); await press(p, "Add a person"); await dialog.locator("#pick-member").selectOption({ label: `Mem Two${run}` }); assert.equal(await dialog.locator("[name=email]").inputValue(), mail("mem")); assert.equal(await dialog.locator("[name=phone]").inputValue(), "0400 000 077"); await dialog.getByLabel("Secretary", { exact: true }).check(); await dialog.getByLabel("Measurer", { exact: true }).check();
  if (process.env.SHOTS) await p.screenshot({ path: `${process.env.SHOTS}/two-positions.png` }); await p.setViewportSize({ width: 390, height: 800 }); assert.ok(await dialog.evaluate((d) => d.scrollWidth <= d.clientWidth + 1), "fits a phone"); if (process.env.SHOTS) await p.screenshot({ path: `${process.env.SHOTS}/two-positions-phone.png` }); await p.setViewportSize({ width: 1280, height: 900 });
  await press(dialog, "Save"); await toast(p, "Saved");
  assert.equal(sql(`select string_agg(title || ' ' || phone, ', ' order by title) from public.officials where person_name = 'Mem Two${run}'`), "Measurer 0400 000 077, Secretary 0400 000 077");
  // Someone who has left the club keeps their line, and can still be changed.
  noMembers(club); members(club, [`New ${run}`]); await p.reload(); await press(line(p, `Bob ${run}`), "Change"); assert.equal(await dialog.locator("#pick-member").inputValue(), "kept"); await dialog.locator("[name=phone]").fill("0400 000 002"); await press(dialog, "Save"); await toast(p, "Saved"); await line(p, `Bob ${run}`).getByText("0400 000 002").waitFor(); sql(`update public.officials set phone = '0400 000 001' where person_name = 'Bob ${run}'`); noMembers(club);

  const s = await open(mail("overview")); await twoStep(s);
  await go(s, `/org/${nsw}/contacts`); const clubs = s.locator("section", { hasText: "Contacts of the clubs" }); await line(clubs, `Ann ${run}`).waitFor(); for (const t of ["There is no Primary Contact yet", "No contacts yet."]) assert.equal(await s.getByText(t).count(), 0, "a State with no contacts of its own sees only its clubs'"); assert.equal(await line(clubs, `Mem Two${run}`).count(), 2, "a line for each role"); await line(clubs, `Bob ${run}`).getByText("0400 000 001").waitFor();
  await clubs.getByRole("button", { name: /^Race officer/ }).click(); await line(clubs, `Ann ${run}`).waitFor(); assert.equal(await line(clubs, `Bob ${run}`).count(), 0); if (process.env.SHOTS) await s.screenshot({ path: `${process.env.SHOTS}/state-contacts.png` }); await clubs.getByRole("button", { name: /^Primary Contacts/ }).click(); assert.equal(await line(clubs, `Ann ${run}`).count(), 0); await line(clubs, `Bob ${run}`).waitFor();
  await clubs.getByRole("button", { name: /^All \d/ }).click(); await clubs.getByRole("group", { name: "Class" }).getByRole("button", { name: /^SOL/ }).click(); await line(clubs, `Ann ${run}`).getByText("IOM").waitFor(); assert.equal(await line(clubs, `Bob ${run}`).count(), 0, "only the contacts for that class"); if (process.env.SHOTS) await s.screenshot({ path: `${process.env.SHOTS}/state-classes.png` });
  const [sheet] = await Promise.all([s.waitForEvent("download"), press(s, "Download")]); assert.match(await readFile(await sheet.path(), "utf8"), new RegExp(`Ann ${run},[^\\n]*,Race officer,IOM SOL,`));
  await go(s, `/org/${nsw}/officials`); await line(s.locator("section", { hasText: "Committees of the clubs" }), `Bob ${run}`).getByText("0400 000 001").waitFor();
  await go(s, `/org/${nsw}/clubs`); await s.locator("tr", { hasText: mail("bob") }).getByText(`Bob ${run}`).waitFor();
  await s.getByRole("button", { name: /^No Primary Contact/ }).click(); assert.equal(await s.locator("tr", { hasText: mail("bob") }).count(), 0);
  await Promise.all([s.waitForEvent("download"), press(s, "Download")]); assert.equal(sql(`select string_agg(list, ',' order by id desc) from (select id, list from public.export_log where org_id = '${nsw}' order by id desc limit 1) x`), "clubs", "the download is logged");
});

test("a club keeps its own roles, with or without a person", async () => {
  sql(`insert into public.orgs (type, name, slug, state_id, parent_id, status) values ('club', 'Roles ${run}', 'roles-${run}', '${nsw}', '${nsw}', 'active')`);
  const own = id(`roles-${run}`); await makeUser(mail("roles"), `roles-${run}`, "club_admin"); await makeUser(mail("rolestate"), "nsw", "state_admin");
  const p = await open(mail("roles")), dialog = p.locator("dialog").last(), box = (name) => p.locator("section.panel").filter({ has: p.getByRole("heading", { name, exact: true }) }), line = (at, name) => at.locator("tbody tr", { hasText: name }).first();
  await go(p, `/org/${own}/officials`); assert.equal(await box("Committee").getByText(/vacant/i).count(), 6, "the committee shows before anyone is in it"); await line(box("Roles"), "Every member").getByLabel("Filled").waitFor();
  await line(box("Roles"), "Committee member").getByText("0/3").waitFor(); await line(box("Committee"), "Committee member").getByText("3 vacant").waitFor(); members(own, [`Cam ${run}`, mail("cam"), "0400 000 031"], [`Con ${run}`]); await go(p, `/org/${own}/calendar`); await go(p, `/org/${own}/officials`);
  await press(line(box("Roles"), "President"), "Change"); await dialog.locator("[name=name]").fill("Commodore"); assert.equal(await dialog.getByLabel("Standard position").inputValue(), "president"); assert.ok(await dialog.getByLabel("Executive position").isChecked()); if (process.env.SHOTS) await p.screenshot({ path: `${process.env.SHOTS}/change-role.png` }); await press(dialog, "Save"); await toast(p, "Saved");
  await press(box("Roles"), "Add a role"); await dialog.locator("[name=name]").fill("Barbecue cook"); await dialog.locator("[name=purpose]").fill("Feeds everyone."); await dialog.getByLabel("Committee position").check(); await press(dialog, "Save"); await toast(p, "Saved");
  // A vacant role is filled from its own line.
  await press(line(box("Committee"), "Commodore"), "Fill this role"); assert.equal(await dialog.locator("[name=role]").inputValue(), "Commodore"); assert.ok(await dialog.locator("[name=role]").isDisabled(), "the role is the one on the line"); assert.equal(await dialog.locator("[name=roles]").count(), 0); await dialog.locator("#pick-member").selectOption({ label: `Cam ${run}` }); assert.equal(await dialog.locator("[name=phone]").inputValue(), "0400 000 031"); if (process.env.SHOTS) await p.screenshot({ path: `${process.env.SHOTS}/fill-role.png` }); await press(dialog, "Save"); await toast(p, "Saved"); await line(box("Committee"), `Cam ${run}`).getByText("0400 000 031").waitFor();
  await line(box("Committee"), "Commodore").getByText(`Cam ${run}`).waitFor(); await line(box("Roles"), "Commodore").getByLabel("Filled").waitFor(); assert.equal(await box("Roles").getByText(`Cam ${run}`).count(), 0, "no names in the list of roles");
  const exec = (name) => line(box("Committee"), name).locator("td").nth(1).getByLabel("Yes"); await box("Committee").getByRole("columnheader", { name: "Executive" }).waitFor(); assert.equal(await exec("Commodore").count(), 1, "an executive has a tick"); assert.equal(await exec("Club captain").count(), 0);
  // Two of the three committee members, then a role for two.
  for (const who of [`Cam ${run}`, `Con ${run}`]) { await press(box("Committee").locator("tbody tr", { hasText: "Committee member" }).last(), "Fill this role"); await dialog.locator("#pick-member").selectOption({ label: who }); await press(dialog, "Save"); await toast(p, "Saved"); } await line(box("Roles"), "Committee member").getByText("2/3").waitFor();
  await press(line(box("Roles"), "Committee member"), "Change"); await dialog.locator("[name=positions]").fill("2"); await press(dialog, "Save"); await toast(p, "Saved"); await line(box("Roles"), "Committee member").getByLabel("Filled").waitFor();
  await line(box("Committee"), "Barbecue cook").getByText("Vacant").waitFor();
  // A role in use is listed with or without a person, and one not in use is only in the list of roles. Nobody is added to Member.
  await line(box("Other roles"), "Measurer").getByText("Vacant").waitFor(); assert.equal(await box("Other roles").locator("tbody tr", { hasText: "Every member" }).count(), 0); await press(line(box("Other roles"), "Measurer"), "Fill this role"); assert.equal(await dialog.locator("[name=role]").inputValue(), "Measurer"); await dialog.locator("#pick-member").selectOption({ label: `Con ${run}` }); await press(dialog, "Save"); await toast(p, "Saved"); await line(box("Other roles"), "Measurer").getByText(`Con ${run}`).waitFor();
  await press(line(box("Roles"), "Class captain"), "Change"); await dialog.getByLabel("In use").uncheck(); await press(dialog, "Save"); await toast(p, "Saved"); await box("Other roles").getByText("Class captain").waitFor({ state: "detached" }); assert.equal(await box("Other roles").getByText("Class captain").count(), 0);
  await press(p, "Add a person"); assert.equal(await dialog.getByLabel("Member", { exact: true }).count(), 0, "nobody is added to the Member role"); await press(dialog, "Close");
  if (process.env.SHOTS) await p.screenshot({ path: `${process.env.SHOTS}/roles.png`, fullPage: true });
  await press(line(box("Roles"), "Commodore"), "Change"); await press(dialog, "Delete"); await press(p.locator("dialog").last(), "Delete"); await p.getByText("Someone has this role, or had it before").first().waitFor(); await go(p, `/org/${own}/calendar`); await go(p, `/org/${own}/officials`);
  await p.setViewportSize({ width: 390, height: 844 }); assert.ok(await p.evaluate(() => document.documentElement.scrollWidth <= innerWidth), "fits a phone"); if (process.env.SHOTS) await p.screenshot({ path: `${process.env.SHOTS}/roles-phone.png`, fullPage: true });
  // The State finds the Commodore under President, and has roles of its own.
  const s = await open(mail("rolestate")); await twoStep(s); await go(s, `/org/${nsw}/officials`); const clubs = s.locator("section", { hasText: "Committees of the clubs" });
  await clubs.getByRole("button", { name: /^President/ }).click(); await line(clubs, `Cam ${run}`).getByText("Commodore").waitFor(); await clubs.getByRole("button", { name: /^Executive/ }).click(); await line(clubs, `Cam ${run}`).waitFor();
  await s.locator("section", { hasText: "Roles" }).locator("tbody tr", { hasText: "Regatta officer" }).first().waitFor();
  await s.getByRole("button", { name: "Add a person", exact: true }).click(); await s.locator("dialog").last().locator("#pick-member").selectOption({ label: `Cam ${run}, Roles ${run}` }); assert.equal(await s.locator("dialog").last().locator("[name=email]").inputValue(), mail("cam"), "the State chooses from the members of its clubs"); await press(s.locator("dialog").last(), "Close"); if (process.env.SHOTS) await s.screenshot({ path: `${process.env.SHOTS}/state-roles.png`, fullPage: true });
});

test("a State loads its clubs' contacts from a file and invites their first admins, and a new club sees a short menu", async () => {
  sql(`insert into public.orgs (type, name, slug, state_id, parent_id, status) values ('club', 'Setup ${run}', 'setup-${run}', '${nsw}', '${nsw}', 'active')`);
  const fresh = id(`setup-${run}`); await makeUser(mail("setstate"), "nsw", "state_admin");
  const s = await open(mail("setstate")); await twoStep(s); const dialog = s.locator("dialog").last(), line = (at, name) => at.locator("tr", { hasText: name });
  await go(s, `/org/${nsw}/contacts`); await press(s, "Upload contacts");
  await dialog.locator("input[type=file]").setInputFiles({ name: "contacts.csv", mimeType: "text/csv", buffer: Buffer.from(["Club,Name,Email,Phone,For", `Setup ${run},Ann ${run},Ann-${run}@example.test,400000001,Commodore`, `No Such Club ${run},Bob,bob@example.test,,`].join("\r\n")) });
  await dialog.getByText("1 to add, 0 to change, 0 the same, 1 that cannot be saved").waitFor(); await dialog.getByText("No club with this name in this State").waitFor();
  assert.equal(sql(`select count(*) from public.org_contacts where org_id = '${fresh}'`), "0", "nothing is saved by the check");
  await press(dialog, "Save"); await toast(s, "Contacts saved");
  assert.equal(sql(`select name || ' ' || email || ' ' || phone || ' ' || is_primary || ' ' || position_code from public.org_contacts where org_id = '${fresh}'`), `Ann ${run} ann-${run}@example.test 0400000001 true president`, "the first contact is the Primary Contact, in lower case, with its zero");
  await go(s, `/org/${nsw}/clubs`); await line(s, `Setup ${run}`).getByText(`Ann ${run}`).waitFor();
  await press(s, "Invite first admins"); await press(dialog, "Invite first admins"); await toast(s, "invited");
  assert.equal(sql(`select count(*) from public.role_invites where org_id = '${fresh}' and role = 'club_admin' and email = 'ann-${run}@example.test'`), "1", "the Primary Contact is invited");
  // The club has registers and email only, and a list of what to do.
  await makeUser(mail("setclub"), `setup-${run}`, "club_admin");
  const c = await open(mail("setclub")); await go(c, "/");
  await c.getByRole("heading", { name: `Set up Setup ${run}` }).waitFor(); await c.getByRole("link", { name: "Where you sail" }).waitFor(); assert.equal(await c.getByRole("link", { name: "A Primary Contact" }).count(), 0, "a step that is done is not a link");
  await go(c, `/org/${fresh}/calendar`); const menu = c.locator("#side"); await menu.getByRole("link", { name: "Committee and roles" }).waitFor();
  for (const hidden of ["Contacts", "Season", "Results", "Fees and joining", "Website"]) assert.equal(await menu.getByRole("link", { name: hidden, exact: true }).count(), 0, `${hidden} is not in a new club's menu`);
  await go(c, `/org/${fresh}/website`); await c.getByRole("heading", { name: "Not available" }).waitFor();
  // The State switches a part on.
  await go(s, `/org/${nsw}/clubs`); await press(line(s, `Setup ${run}`), "Manage"); await dialog.getByLabel("Website").check(); await press(dialog, "Save"); await toast(s, "Saved");
  assert.equal(sql(`select string_agg(module, ',') from public.org_modules where org_id = '${fresh}'`), "website");
  await go(c, `/org/${fresh}/calendar`); await c.reload(); await at(c, `/org/${fresh}/calendar`); await c.locator("#side").getByRole("link", { name: "Website", exact: true }).waitFor();
  // The club's own admin has Manage too, for its parts and for inactive. Suspend and lapsed are the State's.
  const mine = c.locator("dialog").last(), status = () => sql(`select status from public.orgs where id = '${fresh}'`);
  await go(c, `/org/${fresh}/details`); await press(c, "Manage"); await mine.getByText("Status: Active").waitFor();
  for (const no of ["Suspend", "Mark as lapsed"]) assert.equal(await mine.getByRole("button", { name: no }).count(), 0, `a club admin has no ${no}`);
  await mine.getByLabel("Results").check(); await press(mine, "Save"); await toast(c, "Saved"); await c.locator("#side").getByRole("link", { name: "Results", exact: true }).waitFor();
  await go(c, `/org/${fresh}/details`); await press(c, "Manage"); await press(mine, "Make inactive"); await press(mine, "Make inactive"); await c.getByText("This club is inactive").waitFor(); assert.equal(status(), "inactive");
  await press(c, "Manage"); await press(mine, "Make active"); await press(mine, "Make active"); await c.getByText("This club is inactive").waitFor({ state: "detached" }); assert.equal(status(), "active");
  await go(s, `/org/${nsw}/clubs`); await press(line(s, `Setup ${run}`), "Manage"); await dialog.getByRole("button", { name: "Suspend" }).waitFor(); await press(dialog, "Make inactive"); await press(s.locator("dialog").last(), "Make inactive"); await line(s, `Setup ${run}`).getByText("Inactive").waitFor(); assert.equal(status(), "inactive");
});

test("a club writes its own email wording over the State's", async () => {
  sql(`insert into public.orgs (type, name, slug, state_id, status) values ('club', 'wordone ${run}', 'wordone-${run}', '${nsw}', 'active'); delete from public.email_wording where org_id = '${nsw}'`);
  const one = id(`wordone-${run}`); await makeUser(mail("wadm"), `wordone-${run}`, "club_admin"); await makeUser(mail("wst"), "nsw", "state_admin");
  const row = (p) => p.locator("tr", { hasText: "Welcome" }).first(), box = (p) => p.locator("dialog").last();
  try {
    const s = await open(mail("wst")); await twoStep(s); await go(s, `/org/${nsw}/wording`); await press(row(s), "Change"); await box(s).locator("[name=p_subject]").fill("Hello from the State"); await press(box(s), "Save"); await toast(s, "Saved"); await row(s).getByText("Your own").waitFor();
    await s.getByText("Event cancelled").waitFor();
    const c = await open(mail("wadm")); await go(c, `/org/${one}/wording`); assert.equal(await c.getByText("Event cancelled").count(), 0, "calendar emails are the State's"); await row(c).getByText("The State's").waitFor(); await row(c).getByText("Hello from the State").waitFor();
    await press(row(c), "Change"); const text = box(c).locator("[name=p_body]"); await text.fill("Hi {{nobody}}"); await press(box(c), "Save"); await box(c).getByText("The Portal cannot fill in {{nobody}} in this email").waitFor();
    await text.fill("Good to have you at "); await press(box(c), "Add club"); assert.equal(await text.inputValue(), "Good to have you at {{club}}"); await box(c).locator(".preview").getByText(`Good to have you at wordone ${run}`).waitFor();
    if (process.env.SHOTS) await c.screenshot({ path: `${process.env.SHOTS}/wording.png` });
    await press(box(c), "Send me a test"); await toast(c, "The test is in the Email log"); await press(box(c), "Save"); await toast(c, "Saved"); await row(c).getByText("Your own").waitFor();
    if (process.env.SHOTS) await c.screenshot({ path: `${process.env.SHOTS}/wording-list.png`, fullPage: true });
    await s.reload(); await row(s).getByText(`Own wording: wordone ${run}`).waitFor();
    await press(row(c), "Change"); await press(box(c), "Remove our wording"); await press(box(c), "Remove our wording"); await toast(c, "Removed"); await row(c).getByText("The State's").waitFor();
    assert.equal(sql(`select recipient || ' ' || subject from public.email_outbox where org_id = '${one}'`), `${mail("wadm")} Test: Hello from the State`);
    await c.setViewportSize({ width: 390, height: 844 }); await go(c, `/org/${one}/wording`); await press(row(c), "Change"); assert.ok(await c.evaluate(() => document.documentElement.scrollWidth <= innerWidth && document.querySelector("dialog").scrollWidth <= document.querySelector("dialog").clientWidth), "fits a phone");
  } finally { sql(`delete from public.email_wording where org_id = '${nsw}'`); }
});

test("a club sends a notice, and a member reads it in the inbox", async () => {
  sql(`insert into public.orgs (type, name, slug, state_id, status) values ('club', 'noteone ${run}', 'noteone-${run}', '${nsw}', 'active');
    update public.feature_flags set enabled = true where key = 'members' and scope_org_id = '${nsw}'`);
  const one = id(`noteone-${run}`); await makeUser(mail("nadm"), `noteone-${run}`, "club_admin"); await makeUser(mail("nmem"));
  try {
    const c = await open(mail("nadm")), send = c.locator("form").first(); await go(c, `/org/${one}/notices`); await c.getByText("Nobody would get this.").waitFor();
    sql(`with p as (insert into public.people (given_name, family_name, email) values ('Nota', '${run}', '${mail("nmem")}') returning id), m as (insert into public.state_members (person_id, state_id, parent_club_id) select id, '${nsw}', '${one}' from p returning id)
      insert into public.memberships (state_member_id, state_id, club_id, season_id, status) select m.id, '${nsw}', '${one}', s.id, 'active' from m, public.seasons s where s.org_id = '${nsw}' and current_date between s.start_date and s.end_date`);
    await send.getByLabel("Social").check(); await send.getByLabel("Social").uncheck(); await c.reload(); await c.getByText("Goes to 1 person.").waitFor();
    await send.locator("[name=subject]").fill("Working bee"); await send.locator("[name=body]").fill("Come on <b>Sunday</b>.\n\nSee https://example.org/map."); await press(c, "Send the notice");
    await press(c.locator("dialog").last(), "Send it"); await toast(c, "On its way to 1 person"); await c.getByText("1 of 1 written").waitFor();
    if (process.env.SHOTS) await c.screenshot({ path: `${process.env.SHOTS}/notices.png`, fullPage: true });
    const m = await open(mail("nmem")); await m.locator("#usernav .count", { hasText: "1" }).waitFor(); await go(m, "/inbox"); await m.getByText("Working bee").click();
    await m.getByText("Come on <b>Sunday</b>.").waitFor(); assert.equal(await m.locator(".message a[href^=http]").getAttribute("href"), "https://example.org/map"); await m.locator("#usernav .count").waitFor({ state: "detached" });
    if (process.env.SHOTS) await m.screenshot({ path: `${process.env.SHOTS}/inbox.png` });
    await m.setViewportSize({ width: 390, height: 844 }); assert.ok(await m.evaluate(() => document.documentElement.scrollWidth <= innerWidth), "the inbox fits a phone"); await c.setViewportSize({ width: 390, height: 844 }); assert.ok(await c.evaluate(() => document.documentElement.scrollWidth <= innerWidth), "notices fit a phone");
    await press(m, "Archive"); await m.getByText("No messages.").waitFor(); await go(m, "/inbox/archived"); await m.getByText("Working bee").waitFor();
  } finally { sql(`update public.feature_flags set enabled = false where key = 'members' and scope_org_id = '${nsw}'`); }
});
test("the State sends a club a statement, and each level reads its report", async () => {
  sql(`insert into public.orgs (type, name, slug, state_id, status) values ('club', 'repone ${run}', 'repone-${run}', '${nsw}', 'active'); insert into public.org_modules (org_id, module) select id, 'fees' from public.orgs where slug = 'repone-${run}'; update public.feature_flags set enabled = true where key = 'members' and scope_org_id = '${nsw}'; delete from public.membership_settings where org_id = '${nsw}'`);
  const one = id(`repone-${run}`), season = sql(`select id from public.seasons where org_id = '${nsw}' and current_date between start_date and end_date`);
  sql(`with p as (insert into public.people (given_name, family_name) values ('Repa', '${run}') returning id), m as (insert into public.state_members (person_id, state_id, parent_club_id) select id, '${nsw}', '${one}' from p returning id), n as (insert into public.memberships (state_member_id, state_id, club_id, season_id, status) select id, '${nsw}', '${one}', '${season}', 'active' from m returning id)
    insert into public.fees (line, kind, state_id, club_id, season_id, membership_id, amount) select l, k, '${nsw}', '${one}', '${season}', n.id, a from n, (values ('club_state', 'state', 45), ('state_arya', 'arya', 20)) v(l, k, a)`);
  await makeUser(mail("rst"), "nsw", "state_admin"); await makeUser(mail("rtr"), `repone-${run}`, "treasurer"); await makeUser(mail("rar"), "arya", "arya_admin");
  const phone = async (p, what) => { await p.setViewportSize({ width: 390, height: 844 }); assert.ok(await p.evaluate(() => document.documentElement.scrollWidth <= innerWidth), `${what} fits a phone`); await p.setViewportSize({ width: 1280, height: 900 }); };
  try {
    const s = await open(mail("rst")); await twoStep(s); await go(s, `/org/${nsw}/fees`); const bank = s.locator("section", { hasText: "Bank account for State fees" }), box = s.locator("dialog").last();
    await bank.locator("[name=eft_name]").fill("Test State"); await bank.locator("[name=eft_bsb]").fill("123-456"); await bank.locator("[name=eft_account]").fill("12345678"); await press(bank, "Save bank account"); await toast(s, "Saved");
    await press(s.locator("tr", { hasText: `repone ${run}` }).filter({ hasText: "Write a statement" }), "Write a statement"); await press(box, "Send the statement"); await toast(s, "Statement sent"); await phone(s, "fees");
    const t = await open(mail("rtr")); await go(t, `/org/${one}/fees`); await t.locator("tr", { hasText: "$45" }).getByRole("button").click(); await t.locator("dialog").getByRole("cell", { name: `Repa ${run}` }).waitFor(); await t.locator("dialog").getByText("12345678").waitFor();
    if (process.env.SHOTS) await t.screenshot({ path: `${process.env.SHOTS}/statement.png` });
    assert.equal(await t.getByRole("button", { name: "Mark as paid" }).count(), 0, "a club does not mark it");
    await s.locator("tr", { hasText: `repone ${run}` }).getByRole("button", { name: /^NSW-S/ }).click(); await press(box, "Mark as paid"); await toast(s, "Marked as paid"); await s.locator("tr", { hasText: `repone ${run}` }).getByText(/^Paid/).waitFor();
    await go(t, `/org/${one}/reports`); await t.getByText("Details to complete").waitFor(); await phone(t, "a club's report");
    const [file] = await Promise.all([t.waitForEvent("download"), press(t, "Download as CSV")]); assert.match(file.suggestedFilename(), /^events-repone/);
    await go(s, `/org/${nsw}/reports`); await s.locator("tr", { hasText: `repone ${run}` }).waitFor(); await phone(s, "a State's report"); if (process.env.SHOTS) await s.screenshot({ path: `${process.env.SHOTS}/report.png` });
    const a = await open(mail("rar")); await twoStep(a); await go(a, `/org/${id("arya")}/reports`); await a.locator("tr", { hasText: "Western Australia" }).waitFor(); await phone(a, "ARYA's report");
  } finally { sql(`update public.feature_flags set enabled = false where key = 'members' and scope_org_id = '${nsw}'`); }
});
test("ARYA adds a class association, which opens a State branch with its own events", async () => {
  const was = sql("select coalesce(org_id::text, '') from public.classes where code = 'SOL'"), name = `Soling ${run}`; sql("update public.classes set org_id = null where code = 'SOL'");
  await makeUser(mail("carya"), "arya", "arya_admin");
  try {
    const box = (p) => p.locator("dialog").last(), a = await open(mail("carya")); await twoStep(a); await go(a, `/org/${id("arya")}/classes`);
    await press(a, "Add an association"); await box(a).locator("[name=p_name]").fill(name); await box(a).locator("[name=p_short_name]").fill(`S${run.slice(-6)}`); await box(a).getByLabel("SOL").check(); await press(box(a), "Add association"); await toast(a, "Association added");
    const cls = sql(`select id from public.orgs where name = '${name}'`); await a.locator("tr", { hasText: name }).getByText("SOL", { exact: true }).waitFor();
    await makeUser(mail("creg"), sql(`select slug from public.orgs where id = '${cls}'`), "class_registrar");
    const c = await open(mail("creg")); await twoStep(c); await go(c, `/org/${cls}/branches`); await press(c, "Open a branch"); await box(c).locator("[name=p_state_id]").selectOption({ label: "New South Wales" }); await press(box(c), "Open branch"); await toast(c, "Branch open");
    if (process.env.SHOTS) await c.screenshot({ path: `${process.env.SHOTS}/branches.png` });
    await c.getByRole("link", { name: `${name}, New South Wales` }).click(); await c.getByRole("link", { name: "Add an event" }).click(); assert.equal(await c.getByLabel("SOL").isChecked(), true, "the class is chosen already");
    await c.locator("[name=name]").fill(`Soling day ${run}`); await c.locator("[name=start_date]").fill("2027-03-17"); await press(c, "Add event"); await toast(c, "Event added"); await c.locator("#main").getByText("Class", { exact: true }).waitFor();
    if (process.env.SHOTS) await c.screenshot({ path: `${process.env.SHOTS}/branch-event.png` });
    assert.equal(sql(`select state_slug || ' ' || show_on_state || ' ' || host_type from public.calendar_public where name = 'Soling day ${run}'`), "nsw true class");
    await go(a, `/org/${id("arya")}/classes`); await a.setViewportSize({ width: 390, height: 844 }); assert.ok(await a.evaluate(() => document.documentElement.scrollWidth <= innerWidth), "fits a phone");
  } finally { sql(`update public.events set status = 'withdrawn' where name = 'Soling day ${run}'; update public.classes set org_id = ${was ? `'${was}'` : "null"} where code = 'SOL'`); }
});

test("ARYA gives a State its admin, who works in it, and puts it on the public site when it agrees", async () => {
  const tas = sql("select id from public.orgs where type = 'state' and region_code = 'TAS'"), seen = () => sql("select count(*) from public.clubs_public where state_slug = 'tas'");
  sql(`update public.orgs set on_site = false where id = '${tas}'`); await makeUser(mail("sarya"), "arya", "arya_admin"); await makeUser(mail("stas"), "tas", "state_admin");
  try {
    const s = await open(mail("stas")); await twoStep(s); await go(s, `/org/${tas}/calendar`); await s.getByText("Tasmania is not on the public site yet").waitFor();
    const a = await open(mail("sarya")); await twoStep(a); await go(a, `/org/${id("arya")}/states`); const row = a.locator("tr", { hasText: "Tasmania" }); await row.getByText("Not yet").waitFor();
    if (process.env.SHOTS) await a.screenshot({ path: `${process.env.SHOTS}/states.png`, fullPage: true });
    assert.equal(seen(), "0"); await press(row, "Put on the site"); await a.locator("dialog").last().getByText("Has Tasmania agreed?").waitFor(); await press(a.locator("dialog").last(), "Put on the site");
    await row.getByRole("button", { name: "Take off the site" }).waitFor(); assert.equal(seen(), "5");
    await a.setViewportSize({ width: 390, height: 844 }); assert.ok(await a.evaluate(() => document.documentElement.scrollWidth <= innerWidth), "fits a phone");
  } finally { sql(`update public.orgs set on_site = false where id = '${tas}'`); }
});

test("a State compares its calendar with mySailingResults, adds what is missing and says which are the same", async () => {
  const cls = sql("select id from public.classes where code = 'IOM'"), n = 7e6 + Number(sql("select (random() * 900000)::int")), was = sql(`select mode from public.msr_calendars where org_id = '${nsw}'`);
  sql(`update public.msr_calendars set mode = 'match', last_read_at = now() where org_id = '${nsw}'; insert into public.events (org_id, state_id, name, start_date, end_date, tier, status, class_ids) values ('${nsw}', '${nsw}', 'Lake Cup ${run}', '2027-11-03', '2027-11-03', 'regional', 'sanctioned', array['${cls}'::uuid]);
    insert into public.msr_found (msr_event_id, org_id, state_id, region, tier, title, class_id, start_date, end_date, club_name, venue) select ${n} + i, '${nsw}', '${nsw}', 'NSW', 'regional', x || ' ${run}', '${cls}', d::date, d::date, 'Some Club', 'Some Lake' from (values (1, 'New Cup', '2027-11-01'), (2, 'Cup at the Lake', '2027-11-04'), (3, 'Not Ours', '2027-11-05')) v(i, x, d)`);
  await makeUser(mail("rego"), "nsw", "regatta_officer");
  try {
    const p = await open(mail("rego")), row = (t) => p.locator("tr", { hasText: `${t} ${run}` }).first(), box = p.locator("dialog").last(); await twoStep(p); await go(p, `/org/${nsw}/msr`);
    if (process.env.SHOTS) await p.screenshot({ path: `${process.env.SHOTS}/msr.png`, fullPage: true });
    await press(row("New Cup"), "Add"); await toast(p, "Added to the calendar"); assert.equal(sql(`select tier || ' ' || status || ' ' || start_date from public.events where name = 'New Cup ${run}'`), "regional sanctioned 2027-11-01");
    await press(row("Cup at the Lake"), "It is here already"); await box.locator("[name=event]").selectOption({ label: `Wed, 3 Nov 2027, Lake Cup ${run}` }); await press(box, "It is this one"); await toast(p, "Matched"); await p.locator("section.panel", { hasText: "Different there" }).getByText("Thu, 4 Nov 2027 there").waitFor();
    await press(row("Not Ours"), "Leave out"); await toast(p, "Left out"); await p.getByText("Left out (").click(); await row("Not Ours").getByRole("button", { name: "Put back" }).waitFor();
    await p.getByLabel("Do not read it").check(); await press(p, "Save"); await toast(p, "Saved"); await p.getByText("Not on this calendar").waitFor({ state: "detached" });
    await p.setViewportSize({ width: 390, height: 844 }); assert.ok(await p.evaluate(() => document.documentElement.scrollWidth <= innerWidth), "fits a phone");
  } finally { sql(`update public.msr_calendars set mode = '${was}' where org_id = '${nsw}'; delete from public.msr_found where msr_event_id between ${n} and ${n} + 5; update public.events set status = 'withdrawn' where name like '%Cup ${run}'`); }
});

test("the State names the host, the club writes the Notice of Race, and the State checks it and sends it to ARYA", async () => {
  const name = `Champs ${run}`, email = mail("nor-club"), ev = sql(`insert into public.events (org_id, state_id, name, start_date, end_date, tier, venue_text, class_ids) select '${nsw}', '${nsw}', '${name}', '2027-08-07', '2027-08-08', 'state', 'Test Lake', array[id] from public.classes where code = 'IOM' returning id`).split("\n")[0];
  await makeUser(email, "smmc", "race_officer"); await makeUser(mail("nor-state"), "nsw", "regatta_officer"); await makeUser(mail("nor-arya"), "arya", "arya_events");
  const s = await open(mail("nor-state")), dialog = s.locator("dialog").last(); await twoStep(s);
  await go(s, `/org/${nsw}/event/${ev}`); await s.locator("[name=org_id]").selectOption({ value: club }); await press(s, "Save"); await toast(s, "Event saved");

  const c = await open(email), box = c.locator("dialog").last(), set = (k, v) => c.locator(`[name=${k}]`).fill(v), pick = (k, v) => c.locator(`[name=${k}]`).selectOption(v);
  await go(c, `/org/${club}/event/${ev}`); await c.getByRole("link", { name: "Write the Notice of Race" }).click(); await at(c, `/org/${club}/nor/${ev}`);
  await set("fee", "25"); await press(c, "Save draft"); await toast(c, "Draft saved"); await press(c, "Send to New South Wales"); await c.locator(".error", { hasText: "Still needed: the event organiser's name" }).waitFor();
  for (const [k, v] of Object.entries({ ranking: "yes", entry_method: "online", late_entry: "none", other_fees: "none", scoring: "hms", launching: "wet", arbitration: "yes", catering: "drinks" })) await pick(k, v);
  for (const [k, v] of Object.entries({ contact_name: "Pat Example", contact_email: "pat@example.test", contact_phone: "0400 000 000", entry_site: "https://enter.example", entry_closes: "2027-08-06", entry_closes_time: "17:00", entry_final: "2027-08-07", entry_final_time: "09:00", payment: "Cash on the day", presentation: "After the last race", prizes: "First three",
    d0_reg_from: "08:30", d0_reg_to: "09:30", d0_measure_from: "08:30", d0_measure_to: "09:30", d0_briefing: "09:45", d0_first: "10:00", d0_last: "16:00", d1_briefing: "09:45", d1_first: "10:00", d1_last: "15:00" })) await set(k, v);
  await press(c, "Preview"); await box.getByText("This is an ARYA Ranking Event").waitFor(); await box.getByText("No heat will commence after 1500 hours").waitFor(); await box.getByText("pat@example.test").waitFor();
  await press(box, "Close"); await press(c, "Send to New South Wales"); await toast(c, "Sent"); await c.getByText("Being checked").first().waitFor();

  await go(s, "/"); await s.getByRole("link", { name: /Notices? of Race to check in New South Wales/ }).click(); await s.getByRole("link", { name }).click(); await at(s, `/org/${nsw}/nor/${ev}`);
  await press(s, "Send back"); await dialog.locator("[name=note]").fill("Say who may enter"); await press(dialog, "Send back"); await toast(s, "Sent back");
  await go(c, "/"); await go(c, `/org/${club}/nor/${ev}`); await c.getByText("Say who may enter").waitFor(); assert.equal(await c.locator("[name=d1_last]").inputValue(), "15:00"); await set("notes", "Members only"); await press(c, "Send to New South Wales"); await toast(c, "Sent");
  await go(s, "/"); await go(s, `/org/${nsw}/nor/${ev}`); await press(s, "Approve and send to ARYA"); await press(dialog, "Approve and send to ARYA"); await toast(s, "Published"); await s.getByText("Sent to ARYA").waitFor();
  assert.equal(sql(`select status from public.events where id = '${ev}'`), "sanctioned"); assert.equal(sql(`select count(*) from public.nor_public n where event_id = '${ev}' and n::text like '%pat@example.test%'`), "0");
  assert.equal(sql(`select count(*) from public.email_outbox where code = 'NOR_TO_ARYA' and recipient = '${mail("nor-arya")}' and entity_id = '${ev}'`), "1");
  await go(c, "/"); await go(c, `/org/${club}/nor/${ev}`); await c.getByRole("link", { name: "Write a new version" }).click(); await c.locator("[name=changed]").waitFor(); assert.equal(await c.locator("[name=fee]").inputValue(), "25");
});

test("a club publishes its season notice, and the State chooses the reminder days", async () => {
  const season = sql(`select id from public.seasons where org_id = '${nsw}' and label = '2026-27'`), email = mail("season-club");
  await makeUser(email, "smmc", "club_admin"); await makeUser(mail("season-state"), "nsw", "state_admin");
  const c = await open(email), box = c.locator("dialog").last(), set = (k, v) => c.locator(`[name=${k}]`).fill(v);
  await go(c, `/org/${club}/season-nor`); await set("eligibility", "Members"); await press(c, "Publish and send to ARYA"); await press(box, "Publish and send to ARYA"); await c.locator(".error", { hasText: "Still needed: a contact's name" }).waitFor();
  await set("contact_name", "Pat Example"); await set("contact_email", "pat@example.test"); await set("instructions", "On the notice board");
  await press(c, "Preview"); await box.getByText("Season Notice of Race 2026-27").waitFor(); await box.getByText("The 1st Saturday", { exact: false }).first().waitFor(); await press(box, "Close");
  await press(c, "Publish and send to ARYA"); await press(box, "Publish and send to ARYA"); await toast(c, "Published"); await c.getByRole("link", { name: "Write a new version" }).waitFor();
  assert.equal(sql(`select count(*) from public.season_nor_public where club_id = '${club}' and facts->>'season' = '2026-27'`), "1");
  const s = await open(mail("season-state")); await twoStep(s); await go(s, `/org/${nsw}/keydates`); const f = s.locator("section", { hasText: "Event reminders" });
  assert.equal(await f.locator("[name=NOR_REQUEST]").inputValue(), "42"); await f.locator("[name=NOR_REQUEST]").fill("45"); await f.locator("[name=NOR_EARLY]").fill(""); await press(f, "Save"); await toast(s, "Saved");
  await f.getByRole("button", { name: "Use ARYA's days" }).waitFor(); assert.equal(await f.locator("[name=NOR_EARLY]").inputValue(), ""); await press(f, "Use ARYA's days"); await f.getByText("These are ARYA's days").waitFor();
  await f.getByText("Reminders are switched off for the whole Portal").waitFor();
  assert.ok(season); sql(`delete from public.season_nors where club_id = '${club}'`);
});

test("race day: boats, races with no signal, two scorers at once and the first results", async () => {
  sql(`update public.feature_flags set enabled = true where key = 'results' and scope_org_id = '${nsw}'`);
  const day = new Date().toLocaleDateString("sv-SE", { timeZone: "Australia/Sydney" }), helms = ["Ann Able", "Bob Baker", "Cat Cole", "Dan Dee", "Eve East"].map((n) => `${n}${run}`), sails = ["11", "22", "33", "44", "55"];
  const own = sql(`insert into public.events (org_id, state_id, name, start_date, end_date, tier, status, venue_text, class_ids) select '${club}', '${nsw}', 'Lake day ${run}', '${day}', '${day}', 'club', 'sanctioned', 'Test Lake', array[id] from public.classes where code = 'IOM' returning id`).split("\n")[0];
  const recorded = (no) => sql(`select string_agg(coalesce(t.place::text, t.code) || ':' || n.sail_no, ' ' order by t.place, t.code, n.sail_no) from public.races c join public.results t on t.race_id = c.id join public.result_entries n on n.id = t.entry_id join public.result_sets s on s.id = c.set_id where s.event_id = '${own}' and s.status = 'draft' and c.race_no = ${no}`);
  const phone = async (email) => { await makeUser(email, "smmc", "race_officer"); const p = await open(email); await p.setViewportSize({ width: 390, height: 800 }); return p; };
  const a = await phone(mail("lake-a")), b = await phone(mail("lake-b")), box = a.locator("dialog").last(), tap = async (p, ...list) => { for (const s of list) await p.locator(".tile", { has: p.getByText(s, { exact: true }) }).click(); }, sent = (p) => p.locator("#sync", { hasText: "All sent" }).waitFor();
  await go(a, "/"); await a.getByRole("link", { name: `Race day: Lake day ${run}` }).click(); await a.getByRole("heading", { name: `Lake day ${run}` }).waitFor();
  for (const [i, n] of helms.entries()) { await press(a, "Add a boat"); await box.locator("[name=helm]").fill(n); await box.locator("[name=sail_no]").fill(sails[i]); await press(box, "Add"); await box.waitFor({ state: "detached" }); }
  await a.locator(".format select").selectOption({ label: "Handicap" }); await press(a, "Save entries"); await a.getByRole("heading", { name: /^Race 1/ }).waitFor();
  await a.locator(".starts").waitFor(); await press(a, "Start race"); await tap(a, "11", "33", "22"); await a.locator(".slot", { hasText: "33" }).click(); await tap(a, "33"); await a.getByRole("button", { name: "Move 33 up to 2" }).click(); await a.getByRole("button", { name: /^DNF/ }).click(); await tap(a, "44");
  await press(a, "Finish race"); await press(box, "They were not there"); await sent(a); assert.equal(recorded(1), "1:11 2:33 3:22 DNF:44");

  await b.goto(`${PORTAL}raceday/#/${own}`); await b.getByRole("heading", { name: /^Race 2/ }).waitFor(); await b.evaluate(() => navigator.serviceWorker.ready); await b.waitForTimeout(500);
  await a.context().setOffline(true); await press(a, "Start race"); await tap(a, "22", "11", "33", "44", "55"); await press(a, "Save race 2"); await a.locator("#sync.wait", { hasText: "1 race to send" }).waitFor();
  assert.ok(await a.locator(".starts").innerText().then((t) => t.includes("22")), "the next start is worked out on the phone"); assert.equal(recorded(2), "");
  await press(b, "Start race"); await tap(b, "11", "22", "33", "44", "55"); await press(b, "Save race 2"); await sent(b); assert.equal(recorded(2), "1:11 2:22 3:33 4:44 5:55");
  await a.context().setOffline(false); await box.getByRole("heading", { name: "Race 2 has been saved by someone else" }).waitFor(); assert.equal(recorded(2), "1:11 2:22 3:33 4:44 5:55", "nothing is lost quietly"); await press(box, "Use mine"); await sent(a);
  assert.equal(recorded(2), "1:22 2:11 3:33 4:44 5:55"); assert.equal(await a.evaluate(() => document.documentElement.scrollWidth), 390);

  await a.context().setOffline(true); await a.reload(); await a.getByRole("heading", { name: `Lake day ${run}` }).waitFor(); await a.context().setOffline(false); await sent(a);   // it opens with no signal
  await press(a, "Results"); await a.locator(".sheet").getByText("R2").waitFor(); assert.equal(await a.locator(".sheet tbody tr").count(), 5); await a.locator("[name=report]").fill("Light wind."); await press(a, "Show as provisional"); await a.getByText("marked provisional").waitFor();
  assert.equal(sql(`select status || ' ' || report from public.result_sets where event_id = '${own}'`), "provisional Light wind.");
  await press(a, "Record more races"); await a.getByRole("heading", { name: /^Race 3/ }).waitFor(); await a.goto(`${PORTAL}raceday/#/practice`); await tap(a, "12"); await a.getByText("Nothing is saved").waitFor();
  await b.goto(PORTAL); await press(b, "Menu"); await b.locator("#usernav").getByRole("button", { name: "Sign out" }).click(); await b.locator("[name=email]").waitFor(); assert.equal(await b.evaluate(() => Object.keys(localStorage).filter((k) => k.startsWith("raceday:day")).length), 0, "names leave the phone");
  sql(`update public.feature_flags set enabled = false where key = 'results' and scope_org_id = '${nsw}'`);
});

test("cards: a judge gives one with no signal, the scores follow, and the race officer overturns it", async () => {
  sql(`update public.feature_flags set enabled = true where key = 'results' and scope_org_id = '${nsw}'`);
  const day = new Date().toLocaleDateString("sv-SE", { timeZone: "Australia/Sydney" }), entries = JSON.stringify([1, 2, 3, 4].map((n) => ({ sail_no: `7${n}`, helm: `Card Helm${n}${run}` }))), races = JSON.stringify([1, 2].map((no) => ({ no, results: [0, 1, 2, 3].map((e) => ({ e, place: e + 1 })) })));
  const own = sql(`insert into public.events (org_id, state_id, name, start_date, end_date, tier, status, class_ids) select '${club}', '${nsw}', 'Card day ${run}', '${day}', '${day}', 'club', 'sanctioned', array[id] from public.classes where code = 'IOM' returning id`).split("\n")[0];
  sql(`select app.save_results('${own}', '{"entries":${entries},"races":${races}}', 'typed')`);
  await makeUser(mail("judge"), "smmc", "judge"); await makeUser(mail("card-ro"), "smmc", "race_officer");
  const j = await open(mail("judge")), box = j.locator("dialog").last(), sent = () => j.locator("#sync", { hasText: "All sent" }).waitFor(), row = (n) => j.locator(".sheet tbody tr", { hasText: `7${n}` }).innerText();
  await j.setViewportSize({ width: 390, height: 800 }); await go(j, "/"); await j.getByRole("link", { name: `Race day: Card day ${run}` }).click(); await j.getByRole("button", { name: "Give a card" }).waitFor();
  assert.deepEqual(await j.locator(".tabs button").allInnerTexts(), ["Cards", "Results"], "a judge records no races");
  await j.context().setOffline(true); await press(j, "Give a card"); await box.locator("[name=boat]").selectOption({ label: `71 Card Helm1${run}` }); await box.locator("[name=race]").fill("2"); await box.locator("[name=taken]").selectOption("false"); await press(box, "Give card");
  await j.locator("#sync.wait", { hasText: "1 card to send" }).waitFor(); await j.getByText("To send", { exact: true }).waitFor(); assert.equal(await j.evaluate(() => document.documentElement.scrollWidth), 390); await j.context().setOffline(false); await sent();
  await j.getByText("DSQ").waitFor(); await press(j, "Results"); assert.match(await row(1), /5 DSQ Y/); assert.match(await row(2), /\t2\t1\t3/);

  const p = await open(mail("card-ro")), top = p.locator("dialog").last(), panel = p.locator(".panel", { has: p.getByRole("heading", { name: "Cards" }) }), here = `/org/${club}/results/${own}`;
  await go(p, here); await p.locator(".sheet").getByText("5 DSQ").waitFor(); await p.locator("input[accept='.csv,text/csv']").setInputFiles({ name: "jury.csv", mimeType: "text/csv", buffer: Buffer.from("Sail no,Race,Taken\n71,2,No\n72,1,\n") });
  await toast(p, "1 added, 1 were there already"); await p.getByText("say if the boat took its penalty").waitFor();
  await panel.getByRole("row", { name: /72/ }).getByRole("button", { name: "Change" }).click(); await top.locator("[name=taken]").selectOption("true"); await press(top, "Save card"); await toast(p, "Card saved");
  await panel.getByRole("row", { name: /71/ }).getByRole("button", { name: "Contested" }).click(); await p.getByText("it is contested. Say if it stands").waitFor(); await press(panel, "Overturn"); await top.locator("[name=reason]").fill("The judge saw another boat"); await press(top, "Overturn");
  await panel.getByText("The judge saw another boat").waitFor(); assert.equal(await p.locator(".sheet").getByText("DSQ").count(), 0);
  await go(p, `/org/${club}/results`); await p.getByText(/Cards in the last 12 months/).click(); await p.getByRole("cell", { name: "Overturned" }).first().waitFor();
  sql(`update public.feature_flags set enabled = false where key = 'results' and scope_org_id = '${nsw}'`);
});

test("results kept on mySailingResults open beside the list, or there in a new tab", async () => {
  const url = "https://mysailingresults.com/results/1", own = sql(`insert into public.events (org_id, state_id, name, start_date, end_date, tier, status, results_url, class_ids) select '${club}', '${nsw}', 'Away day ${run}', current_date - 3, current_date - 3, 'club', 'completed', '${url}', array[id] from public.classes where code = 'IOM' returning id`).split("\n")[0];
  await makeUser(mail("away"), "smmc", "club_admin");
  const p = await open(mail("away"));
  const boat = (n, results) => ({ comppos: String(n), compsailno: String(n * 10), compname: `Away Helm${n}`, compclubname: "", fleet: "", grossScore: "4.0", nettScore: "2.0", results, racecodes: {}, compemail: "x@example.test" });
  let answer = { ok: true, results: [boat(1, { r1: "1.0", r2: "(3.0)" }), boat(2, { r1: "2.0", r2: "1.0" })] };
  await p.context().route("https://mysailingresults.com/**", (r) => (r.request().url().includes("/api/") ? (answer ? r.fulfill({ json: answer, headers: { "access-control-allow-origin": "*" } }) : r.abort()) : r.fulfill({ contentType: "text/html", body: "<title>Their results</title>" })));
  const newTab = async (link, path) => { const [tab] = await Promise.all([p.waitForEvent("popup"), link.click()]); await tab.waitForLoadState(); assert.equal(tab.url(), url); await tab.close(); await at(p, path); };
  await go(p, `/org/${club}/event/${own}`); await newTab(p.getByRole("link", { name: "Open results (opens in a new tab)" }), `/org/${club}/event/${own}`);
  // From the list they open beside it, as mySailingResults has them.
  const here = `/org/${club}/results/${own}`, line = p.locator(".lists tr", { hasText: `Away day ${run}` });
  await go(p, `/org/${club}/results`); await line.getByRole("link", { name: "Open results" }).click(); await at(p, here); await p.locator(".lists tr.on", { hasText: `Away day ${run}` }).waitFor();
  assert.deepEqual(await p.locator(".chosen .sheet tbody tr").allInnerTexts(), ["1\t10\tAway Helm1\t1\t3\t4\t2", "2\t20\tAway Helm2\t2\t1\t4\t2"]); assert.equal(await p.locator(".chosen .sheet s").innerText(), "3"); assert.equal(sql(`select count(*) from public.result_sets where event_id = '${own}'`), "0", "no copy is kept");
  if (process.env.SHOTS) await p.screenshot({ path: `${process.env.SHOTS}/results-open.png` });
  await newTab(p.getByRole("link", { name: "See them on mySailingResults (opens in a new tab)" }), here);
  // A series counts them too, and they are still not kept.
  const four = (list) => ({ ok: true, results: list.map((n, i) => ({ ...boat(n, { r1: `${i + 1}.0` }), nettScore: `${i + 1}.0` })) }); answer = four([3, 1, 2, 4]); await p.reload(); await at(p, here);
  const sum = sql(`insert into public.series (org_id, season_id, name, slug, format_id, min_races, restrictions) select '${club}', n.id, 'Away series ${run}', 'away-${run}', f.id, 1, '{}' from public.seasons n, public.racing_formats f where n.org_id = '${nsw}' and current_date between n.start_date and n.end_date and f.org_id is null and f.name = 'Scratch' returning id`).split("\n")[0];
  sql(`insert into public.series_events (series_id, event_id) values ('${sum}', '${own}')`);
  await go(p, `/org/${club}/series/${sum}`); await p.locator(".chosen .sheet tbody tr").nth(3).waitFor(); 
  assert.deepEqual((await p.locator(".chosen .sheet tbody tr").allInnerTexts()).map((x) => x.split("\t").slice(0, 3).join(" ")), ["1 30 Away Helm3", "2 10 Away Helm1", "3 20 Away Helm2", "4 40 Away Helm4"]); assert.equal(sql(`select count(*) from public.result_sets where event_id = '${own}'`), "0");
  // So does the ranking of the class: its helms are in it, or left out because they are not members.
  const iom = sql("select id from public.classes where code = 'IOM'"); sql(`delete from public.ranking_rules where org_id = '${club}'; insert into public.ranking_rules (org_id, level, best_n) values ('${club}', 'club', 8)`);
  await go(p, `/org/${club}/ranking/${iom}`); await p.locator(".chosen").getByText(/Away Helm3/).first().waitFor(); await p.locator(".chosen tr", { hasText: `Away day ${run}` }).getByRole("cell", { name: "Yes", exact: true }).waitFor(); assert.equal(sql("select count(*) from public.people where family_name = 'Helm3'"), "0");
  sql(`delete from public.ranking_rules where org_id = '${club}'`);
  answer = null; await p.reload(); await go(p, `/org/${club}/results`); await go(p, `/org/${club}/series/${sum}`); await p.getByText("1 race day could not be read").waitFor();
  await go(p, `/org/${club}/results`); await go(p, here); await p.getByText("mySailingResults did not answer").waitFor();
  await p.context().close();
});
test("a race officer enters results, posts them, reads a file and runs a series, and the State approves a State event", async () => {
  const day = new Date(Date.now() - 2 * 864e5).toLocaleDateString("sv-SE", { timeZone: "Australia/Sydney" }), helms = ["Ann Able", "Bob Baker", "Cat Cole", "Dan Dee"].map((n) => `${n}${run}`);
  const event = (name, tier) => sql(`insert into public.events (org_id, state_id, name, start_date, end_date, tier, status, venue_text, class_ids) select '${club}', '${nsw}', '${name}', '${day}', '${day}', '${tier}', 'sanctioned', 'Test Lake', array[id] from public.classes where code = 'IOM' returning id`).split("\n")[0];
  const own = event(`Club day ${run}`, "club"), big = event(`State day ${run}`, "state"), race = mail("results-club"), page = `/org/${club}/results/`;
  await makeUser(race, "smmc", "race_officer"); await makeUser(mail("results-state"), "nsw", "results_approver");
  const c = await open(race), box = c.locator("dialog").last(); await go(c, page + own); await c.getByText("Results are not open in this State yet").waitFor();
  sql(`update public.feature_flags set enabled = true where key = 'results' and scope_org_id = '${nsw}'`);
  await go(c, `/org/${club}/results`); await c.getByRole("link", { name: `Club day ${run}` }).click(); await at(c, page + own); await c.getByRole("link", { name: "Enter the results" }).click(); await press(c, "Add a race");
  const cells = [["1", "2"], ["2", "1"], ["3", "DNF"], ["4", "3"]];
  for (const [i, n] of helms.entries()) { await c.getByLabel(`Helm, line ${i + 1}`, { exact: true }).fill(n); await c.locator(".sheet.edit tbody tr").nth(i).locator("[aria-label^='Sail number']").fill(String(i + 10)); for (const r of [1, 2]) await c.locator(".sheet.edit tbody tr").nth(i).locator(`[aria-label^='Race ${r},']`).fill(cells[i][r - 1]); }
  await c.locator(".sheet.edit tbody tr").nth(3).locator("[aria-label^='Race 1,']").fill("4th"); await press(c, "Save draft"); await c.locator(".error", { hasText: 'race 1: "4th" is not a place or a code' }).waitFor();
  await c.locator(".sheet.edit tbody tr").nth(3).locator("[aria-label^='Race 1,']").fill("4"); await press(c, "Save draft"); await toast(c, "Draft saved");
  await c.getByText("To do before they are final").waitFor(); await press(c, "Show as provisional"); await toast(c, "They are public"); assert.equal(sql(`select status from public.results_public where event_id = '${own}'`), "provisional");
  await press(c, "Mark the unmatched as guests"); await toast(c, "Marked as guests"); await press(c, "Finish and publish"); await press(box, "Finish and publish"); await toast(c, "Published");
  assert.equal(sql(`select string_agg(rank || ' ' || nett::float, ', ' order by rank) from public.result_lines_public where set_id = (select id from public.results_public where event_id = '${own}')`), "1 3, 2 3, 3 7, 4 8");

  await go(c, `/org/${club}/series/new`); await c.locator("[name=name]").fill(`Series ${run}`); await press(c, "Add series"); await toast(c, "Saved"); await press(c, "Choose race days"); await box.getByLabel(`Club day ${run}`).check(); await press(box, "Save"); await c.getByRole("row", { name: helms[1] }).first().waitFor();
  assert.equal(sql(`select count(*) from public.series_lines_public l join public.series_public s on s.id = l.series_id where s.name = 'Series ${run}'`), "4");

  await go(c, page + big); await c.getByRole("link", { name: "Enter the results" }).click(); await c.locator("input[type=file]").setInputFiles({ name: "results.csv", mimeType: "text/csv", buffer: Buffer.from(["Sail no,Skipper,Club,R1,R2", ...helms.map((n, i) => `${i + 10},${n},Lake,${i + 1},${4 - i}`)].join("\n")) });
  await toast(c, "4 boats and 2 races read"); await press(c, "Save draft"); await toast(c, "Draft saved"); await press(c, "Mark the unmatched as guests"); await toast(c, "Marked as guests"); await press(c, "Finish and send to New South Wales"); await press(box, "Finish and send to New South Wales"); await toast(c, "Sent"); await c.getByText("Being checked").first().waitFor();
  const s = await open(mail("results-state")), dialog = s.locator("dialog").last(); await twoStep(s); await go(s, "/"); await go(s, `/org/${nsw}/approvals`); await s.getByRole("link", { name: `State day ${run}` }).click(); await at(s, `/org/${nsw}/results/${big}`);
  await press(s, "Send back"); await dialog.locator("[name=note]").fill("Race 2 looks reversed"); await press(dialog, "Send back"); await toast(s, "Done");
  await go(c, "/"); await go(c, page + big); await c.getByText("Race 2 looks reversed").waitFor(); await press(c, "Finish and send to New South Wales"); await press(box, "Finish and send to New South Wales"); await toast(c, "Sent");
  await go(s, "/"); await go(s, `/org/${nsw}/results/${big}`); await press(s, "Approve"); await press(dialog, "Approve"); await toast(s, "Published"); assert.equal(sql(`select status from public.results_public where event_id = '${big}'`), "published");
  sql(`update public.feature_flags set enabled = false where key = 'results' and scope_org_id = '${nsw}'`);
});

test("a club says how many races its rankings count, and sees who is left out", async () => {
  sql(`update public.feature_flags set enabled = true where key = 'results' and scope_org_id = '${nsw}'`);
  const iom = sql("select id from public.classes where code = 'IOM'"), helms = ["Ida", "Jon", "Kay", "Lou"].map((n) => `${n} Rank${run}`), rule = () => sql(`select string_agg(coalesce(k.code, 'all') || ' ' || r.best_n, ', ' order by k.code nulls first) from public.ranking_rules r left join public.classes k on k.id = r.class_id where r.org_id = '${club}'`);
  sql(`delete from public.ranking_rules where org_id = '${club}'`);
  sql(`do $$ declare e uuid; s uuid; begin insert into public.events (org_id, state_id, name, start_date, end_date, tier, status, class_ids) values ('${club}', '${nsw}', 'Rank day ${run}', current_date - 1, current_date - 1, 'club', 'completed', array['${iom}'::uuid]) returning id into e;
    s := app.save_results(e, '${JSON.stringify({ entries: helms.map((helm, i) => ({ helm, sail_no: String(i + 60) })), races: [{ no: 1, results: helms.map((_, i) => ({ e: i, place: i + 1 })) }] })}', 'typed');
    insert into public.people (given_name, family_name, dob) values ('Ida', 'Rank${run}', '1970-01-01'); insert into public.state_members (person_id, state_id, parent_club_id) select id, '${nsw}', '${club}' from public.people where family_name = 'Rank${run}';
    insert into public.memberships (state_member_id, club_id, season_id, state_id, status) select m.id, '${club}', n.id, '${nsw}', 'active' from public.state_members m join public.people p on p.id = m.person_id and p.family_name = 'Rank${run}', public.seasons n where n.org_id = '${nsw}' and current_date between n.start_date and n.end_date;
    update public.result_entries set person_id = (select id from public.people where family_name = 'Rank${run}') where set_id = s and helm like 'Ida%'; perform app.publish_results(s); end $$`);
  await makeUser(mail("ranker"), "smmc", "race_officer"); const p = await open(mail("ranker")), rank = p.locator(".panel", { has: p.getByRole("heading", { name: "Class rankings" }) });
  await go(p, `/org/${club}/results`); assert.equal(await p.getByLabel("Best rounds of the season").count(), 0);
  await rank.getByRole("link", { name: "Settings for class rankings" }).click(); await at(p, `/org/${club}/ranking/settings`); const box = p.locator(".chosen"); await box.getByLabel("Best rounds of the season").fill("12"); assert.equal(await box.getByLabel("General").count(), 0); await box.getByLabel("Dragonflite 65").fill("0"); await box.getByLabel("Make big rounds worth more").check(); await box.getByLabel("A helm who comes and finishes no race").selectOption("last"); await press(box, "Save"); await toast(p, "Saved"); assert.equal(rule(), "all 12, DF65 0");
  assert.equal(sql(`select string_agg(distinct weighted || ' ' || dnf_last, ', ') from public.ranking_rules where org_id = '${club}'`), "true true"); assert.equal(await box.getByLabel("Make big rounds worth more").isChecked(), true);
  await rank.locator("tr", { hasText: "IOM" }).getByRole("cell", { name: /^Ida Rank/ }).waitFor(); assert.deepEqual(await rank.locator("td a").allTextContents(), ["IOM", "DF95", "SOL"]);
  await rank.getByRole("link", { name: "IOM" }).click(); await at(p, `/org/${club}/ranking/${iom}`); await p.locator(".chosen").getByRole("cell", { name: `Ida Rank${run}` }).waitFor(); await p.locator(".chosen tr", { hasText: `Ida Rank${run}` }).getByTitle("Place 1 of 4").waitFor(); await p.getByText("The best 12 rounds count. A round gives 100", { exact: false }).waitFor(); await p.locator(".chosen tr", { hasText: `Jon Rank${run}` }).getByText(/Not (matched to|on|a member)/).waitFor();
  await p.setViewportSize({ width: 390, height: 800 }); assert.equal(await p.evaluate(() => document.documentElement.scrollWidth), 390); sql(`update public.feature_flags set enabled = false where key = 'results' and scope_org_id = '${nsw}'`);
});
test("the Season page lists a club's events as mySailingResults does, for a race officer too", async () => {
  sql(`insert into public.orgs (type, name, slug, state_id, status) values ('club', 'msrclub ${run}', 'msrclub-${run}', '${nsw}', 'active'); insert into public.org_modules (org_id, module) select id, 'racing' from public.orgs where slug = 'msrclub-${run}'`);
  const far = id(`msrclub-${run}`), n = 900000 + Math.floor(Math.random() * 9e4), ev = (i, more) => ({ id: i, title: `Event ${i}`, startDate: "2027-02-06 00:00:00", startTime: "11:00:00", clubId: n, classCode: "IOM", type: "Club Racing (SCR)", venueName: "The Lake", winners: [], ...more });
  sql(`insert into public.club_data_config (club_id, area, source) values ('${far}', 'events', 'msr') on conflict (club_id, area) do update set source = 'msr'`);
  await makeUser(mail("msrlist"), `msrclub-${run}`, "race_officer"); const p = await open(mail("msrlist")), rows = p.locator(".msrmonths details[open] li"), lists = { live: [], upcoming: [ev(2, { startTime: "14:00:00", classCode: "DF95", cancelled: true }), ev(1), ev(3, { startDate: "2027-03-06 00:00:00" }), ev(9, { clubId: 1 })], results: [ev(4, { startDate: "2026-11-28 00:00:00", winners: ["Win Ner"], racesCompleted: 6 }), ev(5, { startDate: "2026-11-21 00:00:00" })] };
  let up = true; await p.context().route("https://mysailingresults.com/api/events.php**", (r) => up ? r.fulfill({ json: { ok: true, hasMore: false, events: lists[new URL(r.request().url()).searchParams.get("period")] }, headers: { "access-control-allow-origin": "*" } }) : r.abort());
  await go(p, `/org/${far}/season`); await p.getByText("number on mySailingResults is not set yet", { exact: false }).waitFor();
  sql(`insert into public.club_msr_config (club_id, enabled, msr_club_id) values ('${far}', false, ${n}) on conflict (club_id) do update set msr_club_id = ${n}`); const own = sql(`insert into public.events (org_id, state_id, name, start_date, end_date, tier, status, ext_id, results_url) select '${far}', '${nsw}', 'Event 4', '2026-11-28', '2026-11-28', 'club', 'completed', 'msr:4', 'https://mysailingresults.com/results/4' returning id`).split("\n")[0];
  up = false; await p.reload(); await p.getByText("mySailingResults did not answer", { exact: false }).waitFor(); up = true; await p.reload(); await rows.first().waitFor();
  assert.deepEqual(await p.locator(".msrmonths summary strong").allInnerTexts(), ["February 2027", "March 2027"]); assert.deepEqual(await rows.locator(".what strong").allInnerTexts(), ["Event 1", "Event 2"], "in order of time, and only this club's"); await rows.nth(1).getByText("Cancelled").waitFor();
  assert.equal(await rows.first().getByRole("link").getAttribute("href"), "https://mysailingresults.com/event/1", "what the Portal does not have opens there");
  await p.getByRole("button", { name: "DF95" }).click(); assert.deepEqual(await rows.locator(".what strong").allInnerTexts(), ["Event 2"]); await p.getByRole("button", { name: "All classes" }).click();
  await p.getByRole("button", { name: "Results 2" }).click(); assert.deepEqual(await rows.locator(".what strong").allInnerTexts(), ["Event 4", "Event 5"]); await rows.first().getByText("Win Ner").waitFor();
  assert.equal(await rows.first().getByRole("link").getAttribute("href"), `#/org/${far}/results/${own}`); await p.setViewportSize({ width: 390, height: 800 }); assert.ok(await p.evaluate(() => document.documentElement.scrollWidth <= 390), "fits a phone"); await p.context().close();
});
test("icons stand alone with a mouse and show their name under it or with the Tab key, and a touch screen keeps the words", async () => {
  await makeUser(mail("strip"), "smmc", "club_admin"); const p = await open(mail("strip")), side = p.locator("#side"), tip = p.locator("#tip"), named = async (l, text) => { await l.hover(); await p.waitForFunction((t) => { const el = document.getElementById("tip"); return !el.hidden && el.textContent === t; }, text); };
  await go(p, `/org/${club}/officials`); const add = p.locator(".pagehead").getByRole("button", { name: "Add a person" }); await add.waitFor(); assert.ok((await add.boundingBox()).width < 40, "a button is its icon");
  await named(side.getByRole("link", { name: "Boats" }), "Boats"); assert.equal((await side.boundingBox()).width, 48, "the menu stays a strip"); await named(p.locator("#usernav").getByRole("link", { name: "Inbox" }), "Inbox"); await named(add, "Add a person");
  await add.click(); assert.equal(await tip.isVisible(), false); const box = p.getByRole("dialog"); assert.ok((await box.getByRole("button", { name: "Close" }).boundingBox()).width > 50, "a box over the page keeps its words"); await box.getByRole("button", { name: "Close" }).click();
  await p.mouse.move(700, 600); await side.getByRole("link", { name: "Calendar" }).focus(); await p.keyboard.press("Tab"); await tip.waitFor(); if (process.env.SHOTS) { await named(add, "Add a person"); await p.screenshot({ path: `${process.env.SHOTS}/icons.png` }); } await p.keyboard.press("Escape"); assert.equal(await tip.isVisible(), false);
  await p.setViewportSize({ width: 390, height: 800 }); assert.equal(await side.isVisible(), false); assert.ok((await add.boundingBox()).width > 60, "a phone keeps the words"); await p.getByRole("button", { name: "Menu" }).click(); await side.getByRole("link", { name: "Boats" }).waitFor(); await p.context().close();
});
test("the Results page: lists on the left, and the race, series or class that is open on the right", async () => {
  const names = Array.from({ length: 40 }, (_, i) => `Long list ${i} ${run}`), iom = sql("select id from public.classes where code = 'IOM'");
  sql(`insert into public.events (org_id, state_id, name, start_date, end_date, tier, status) values ${names.map((n) => `('${club}', '${nsw}', '${n}', current_date - 20, current_date - 20, 'club', 'completed')`).join(",")}`);
  const own = sql(`insert into public.series (org_id, season_id, name, slug, format_id) select '${club}', s.id, 'Beside ${run}', 'beside-${run}', f.id from public.seasons s, public.racing_formats f where s.org_id = '${nsw}' and current_date between s.start_date and s.end_date and f.org_id is null and f.name = 'Scratch' returning id`).split("\n")[0];
  await makeUser(mail("columns"), "smmc", "race_officer"); const p = await open(mail("columns")), lists = p.locator(".lists"), chosen = p.locator(".chosen"), box = (l) => l.boundingBox();
  await go(p, `/org/${club}/results`); await chosen.getByText("Choose a race, a series or a class").waitFor(); assert.deepEqual(await lists.locator("header h2").allInnerTexts(), ["Race results", "Series", "Class rankings"]);
  assert.equal(await p.getByText("Handicap start times").count() + (await p.getByRole("heading", { name: "Formats" }).count()), 0);
  // A click anywhere on a line opens it, and the list stays where it was.
  const row = lists.locator("tr", { hasText: "Long list" }).last(), name = await row.locator("td a").first().innerText(); await row.scrollIntoViewIfNeeded(); const down = () => p.locator(".long").evaluate((el) => el.scrollTop), y = await down(); await row.locator("td").first().click(); await chosen.getByRole("heading", { name }).waitFor();
  assert.ok(y > 0); assert.equal(await down(), y); await lists.getByRole("heading", { name: "Class rankings" }).waitFor(); assert.ok((await box(chosen)).x > (await box(lists)).x + (await box(lists)).width - 1); await chosen.getByRole("heading", { name }).click({ trial: true }); assert.equal(await lists.locator("tr.on").count(), 1);
  await lists.getByRole("link", { name: `Beside ${run}` }).click(); await at(p, `/org/${club}/series/${own}`); await chosen.getByRole("heading", { name: `Beside ${run}` }).waitFor(); await chosen.getByText("No results yet. Post the results of a race day").waitFor();
  await lists.getByRole("link", { name: "Settings for series" }).click(); await at(p, `/org/${club}/series/setup`); const times = p.locator(".panel", { has: p.getByRole("heading", { name: "Handicap start times" }) });
  await times.locator("[name=recalc]").selectOption("per_event"); await press(times, "Save"); await toast(p, "Saved"); assert.equal(sql(`select recalc from public.club_handicap_settings where club_id = '${club}'`), "per_event"); sql(`delete from public.club_handicap_settings where club_id = '${club}'`);
  await p.getByRole("link", { name: `Beside ${run}` }).click(); await at(p, `/org/${club}/series/${own}/setup`); await p.locator("[name=min_races]").fill("7"); await press(p, "Save"); await toast(p, "Saved"); await at(p, `/org/${club}/series/${own}`); assert.equal(sql(`select min_races from public.series where id = '${own}'`), "7");
  if (process.env.SHOTS) for (const [n, path] of [["none", "results"], ["series", `series/${own}`], ["setup", "series/setup"], ["ranks", "ranking/settings"]]) { await go(p, `/org/${club}/${path}`); await p.screenshot({ path: `${process.env.SHOTS}/${n}.png` }); }
  // On a phone it is one or the other.
  await p.setViewportSize({ width: 390, height: 800 }); assert.equal(await lists.isVisible(), false); await chosen.getByRole("link", { name: "Back to the lists" }).click(); await at(p, `/org/${club}/results`); assert.equal(await chosen.isVisible(), false);
  for (const path of ["results", "series/setup", `series/${own}`, `series/${own}/setup`, "ranking/settings", `ranking/${iom}`]) { await go(p, `/org/${club}/${path}`); assert.equal(await p.evaluate(() => document.documentElement.scrollWidth), 390, path); }
  sql(`delete from public.series where id = '${own}'; delete from public.events where name like 'Long list % ${run}'`);
});
test("a ticket goes to the State and back", async () => {
  await makeUser(mail("asker"), "smmc", "club_admin"); await makeUser(mail("helper"), "nsw", "state_admin");
  const a = await open(mail("asker")); await go(a, "/support");
  await a.locator("[name=p_subject]").fill(`Wrong lake ${run}`); await a.locator("[name=p_body]").fill("The address is old."); await press(a, "Send ticket"); await a.getByRole("cell", { name: `Wrong lake ${run}` }).waitFor();
  const s = await open(mail("helper")); await twoStep(s); await go(s, "/support"); await s.locator("tr", { hasText: `Wrong lake ${run}` }).getByRole("link").click(); await s.getByText("The address is old.").waitFor();
  await s.locator("[name=p_body]").fill("Secret note"); await s.locator("[name=p_internal]").check(); await press(s, "Send reply"); await s.getByText("Secret note").waitFor();
  await s.locator("[name=p_body]").fill("Fixed now"); await press(s, "Send reply"); await s.getByText("Fixed now").waitFor();
  await go(a, "/support"); await a.locator("tr", { hasText: `Wrong lake ${run}` }).getByRole("link").click(); await a.getByText("Fixed now").waitFor();
  assert.equal(await a.getByText("Secret note").count(), 0);
});

test("a State admin sets the State's colours, and a club follows until it picks its own", async () => {
  await makeUser(mail("hue"), "nsw", "state_admin"); await makeUser(mail("hueclub"), "smmc", "club_admin");
  const was = sql(`select brand_colour || ' ' || accent_colour from public.org_look where org_id = '${nsw}'`).split(" "), brand = (p) => p.locator("body").evaluate((b) => b.style.getPropertyValue("--brand")), worn = (p, c) => p.waitForFunction((x) => document.body.style.getPropertyValue("--brand") === x, c);
  const colour = (p, name, v) => p.locator(`[name=${name}]`).evaluate((el, x) => { el.value = x; el.dispatchEvent(new Event("input", { bubbles: true })); }, v);
  const s = await open(mail("hue")); await twoStep(s); await go(s, `/org/${nsw}/website`); assert.equal(await brand(s), was[0], "the State's screens have its colours"); assert.equal(await s.locator("body").getAttribute("data-font"), "kedebideri", "and the Portal's lettering");
  const page = s.frameLocator(".frame iframe"), line = s.locator("#main [role=status]").first(); await page.locator("body.statesite h1:text-is('New South Wales')").waitFor(); assert.ok(await s.getByRole("button", { name: "Publish changes" }).isDisabled());
  await colour(s, "brand_colour", "#73182c"); await line.getByText("not saved yet").waitFor(); await page.locator("body[style*='--brand:#73182c']").waitFor(); await s.getByLabel("Page").selectOption({ label: "Clubs" }); await page.locator("h1:text-is('Clubs in New South Wales')").waitFor();
  await press(s, "Save draft"); await toast(s, "Draft saved"); await line.getByText("not published yet").waitFor(); assert.equal(await brand(s), was[0], "a draft changes nothing");
  await press(s, "Publish changes"); await toast(s, "Published"); await worn(s, "#73182c");
  const c = await open(mail("hueclub")); await go(c, `/org/${club}/website`); await worn(c, "#73182c"); await press(c, "Look and style guide");
  const tick = c.getByRole("checkbox", { name: "Use our State's colours" }), picker = c.locator("[name=brand_colour]"); assert.ok(await tick.isChecked()); await picker.waitFor({ state: "hidden" });
  await tick.uncheck(); await picker.waitFor(); await colour(c, "brand_colour", "#006400"); await press(c, "Publish changes"); await toast(c, "Published"); await worn(c, "#006400");
  await tick.check(); await press(c, "Publish changes"); await toast(c, "Published"); await worn(c, "#73182c");
  await makeUser(mail("huearya"), "arya", "arya_admin"); const a = await open(mail("huearya")); await twoStep(a); await go(a, `/org/${id("arya")}/website`); assert.equal(await brand(a), "#00843d", "ARYA's screens are green");
  await a.frameLocator(".frame iframe").locator("body.statesite[style*='--brand:#00843d'] h1").first().waitFor(); assert.equal(await a.getByText("Clubs that have not picked").count(), 0); assert.ok(await a.getByRole("button", { name: "Publish changes" }).isDisabled());
  await colour(s, "brand_colour", was[0]); await press(s, "Publish changes"); await toast(s, "Published"); sql(`update public.club_site set brand_colour = default, published = published || '{"brand_colour":"#0f3550"}' where club_id = '${club}'`);
});
test("a new person signs up by email, and an invitation waits for them", async () => {
  sql(`insert into public.role_invites (email, org_id, role) values ('${mail("invited")}', '${club}', 'viewer')`);
  const p = await (await browser.newContext()).newPage(); p.setDefaultTimeout(8000); await p.goto(PORTAL); await press(p, "Create an account");
  await p.fill("[name=email]", mail("invited")); await p.fill("[name=password]", "a-long-password-9"); await press(p, "Create account"); await p.getByRole("heading", { name: "Check your email" }).waitFor();
  const box = stack().INBUCKET_URL ?? stack().MAILPIT_URL, found = await (await fetch(`${box}/api/v1/search?query=${encodeURIComponent("to:" + mail("invited"))}`)).json();
  const text = (await (await fetch(`${box}/api/v1/message/${found.messages[0].ID}`)).json()).Text; await p.goto(text.match(/http:\/\/\S+verify\S+/)[0].replace(/[)\]]+$/, ""));
  await p.locator("h1", { hasText: "Home" }).waitFor(); await p.getByText("Viewer").waitFor();
});

test("a visitor asks for help with no sign-in, and a system admin runs email", async () => {
  await makeUser(mail("root"), "arya", "system_admin"); await makeUser(mail("web"), "smmc", "club_admin");
  const SITE = PORTAL.replace("portal/", ""), v = await (await browser.newContext({ viewport: { width: 390, height: 844 } })).newPage(); v.setDefaultTimeout(8000);
  v.on("pageerror", (e) => faults.push(`visitor: ${e.message}`)); v.on("console", (m) => m.type() === "error" && /Content Security/.test(m.text()) && faults.push(m.text()));
  await v.goto(SITE + "help/"); await v.getByText("Something else").waitFor(); assert.equal(await v.locator("[data-ask]").isVisible(), false, "the form is hidden while email is off");
  const s = await open(mail("root")); await twoStep(s); await go(s, `/org/${id("arya")}/system`); const box = s.locator("section", { hasText: "Email sending" });
  await box.locator("[name=p_from]").fill("notify@mail.example"); await box.locator("[name=p_on]").check(); await press(box, "Save"); await toast(s, "Saved"); await s.getByText("Emails are sent from notify@mail.example").waitFor();
  try {
    await go(s, `/org/${club}/access`); await s.getByText("Email is switched off, so nobody is told").waitFor(); await go(s, `/org/${id("arya")}/system`);
    await v.goto(SITE + "help/"); await v.getByText("Something else").waitFor(); assert.equal(await v.locator("[data-ask]").isVisible(), false, "and while every State is off");
    const line1 = s.locator("tr", { hasText: "New South Wales" }).filter({ hasText: "Switch on" }); await press(line1, "Switch on"); await press(s.locator("dialog").last(), "Switch on"); await toast(s, "Saved");
    assert.equal(sql("select string_agg(o.slug, ' ') from public.feature_flags f join public.orgs o on o.id = f.scope_org_id where f.key = 'email' and f.enabled"), "nsw");
    if (process.env.SHOTS) await s.screenshot({ path: `${process.env.SHOTS}/system.png` });
    assert.equal(sql("select value #>> '{}' from public.app_settings where key = 'site_url'"), SITE);
    await press(s, "Send me a test"); await toast(s, "Test on its way");
    const sw = s.locator("section", { hasText: "Send event reminders" }); assert.equal(await sw.locator("[name=on]").isChecked(), false, "event reminders start switched off");
    await sw.locator("[name=on]").check(); await press(sw, "Save"); await s.getByText("Hosts, States and ARYA get emails").waitFor(); assert.equal(sql("select value from public.app_settings where key = 'event_reminders'"), "true");
    await sw.locator("[name=on]").uncheck(); await press(sw, "Save"); await s.getByText("No reminders are sent").waitFor(); assert.equal(sql("select value from public.app_settings where key = 'event_reminders'"), "false");
    sql("delete from public.rate_limits where bucket like 'help-%'");
    await v.goto(`${SITE}help/?for=${club}`); await v.getByLabel("Your email address").fill(mail("visitor")); await v.getByLabel("Subject").fill(`Boats <b>${run}</b>`); await v.getByLabel("Your question").fill("Can I borrow one?");
    assert.equal(await v.getByLabel("Your club or State").inputValue(), club); assert.ok(await v.evaluate(() => document.documentElement.scrollWidth <= innerWidth), "fits a phone");
    await press(v, "Send question"); await v.getByRole("heading", { name: "Check your email" }).waitFor();
    const q = sql(`select id from public.ticket_requests where email = '${mail("visitor")}'`), token = `${q}.${createHmac("sha256", "test-link-secret-only-for-tests-0123456789").update(`ticket:${q}`).digest("hex")}`;
    await v.goto(`${SITE}help/ticket/#${token}`); await v.getByRole("heading", { name: `Boats <b>${run}</b>` }).waitFor(); await press(v, "Send my question"); await v.getByText("We email you when there is a reply").waitFor();
    const c = await open(mail("web")); await go(c, "/support"); await c.getByRole("link", { name: /^NSW-/ }).first().waitFor(); await go(c, `/support/${q}`); await c.getByText("who has no sign-in").waitFor();
    await c.locator("[name=p_body]").fill("Yes, on Saturdays"); await press(c, "Send reply"); await c.getByText("Yes, on Saturdays").waitFor();
    await v.reload(); await v.getByText("Yes, on Saturdays").waitFor(); assert.equal(await v.getByText(mail("web")).count(), 0, "staff addresses stay private");
    await v.getByLabel("Add a reply").fill("Great"); await press(v, "Send reply"); await v.getByText("Great", { exact: true }).waitFor(); await press(v, "Close my question"); await v.getByText("This question is closed").waitFor();
    await v.goto(`${SITE}help/ticket/#wrong`); await v.reload(); await v.getByText("does not work any more").waitFor();
    sql(`update public.email_outbox set status = 'failed', last_error = 'Test failure' where recipient = '${mail("root")}'`);
    await go(s, `/org/${id("arya")}/emails`); const line = s.locator("tr", { hasText: "Test failure" }); await press(line, "Send again"); await toast(s, "It goes out"); assert.match(sql(`select status || generation from public.email_outbox where recipient = '${mail("root")}'`), /1$/);
  } finally { sql(`update public.app_settings set value = '"log"' where key = 'email_mode'; update public.feature_flags set enabled = false where key = 'email'; update public.email_outbox set status = 'logged' where status = 'pending'`); }
});

test("a script error on a page reaches the System screen", async () => {
  sql("delete from public.rate_limits where bucket like 'error-%'");
  const p = await (await browser.newContext()).newPage(); await p.goto(PORTAL.replace("portal/", "")); await p.waitForLoadState("networkidle");
  const got = p.waitForResponse((r) => r.url().endsWith("/public/v1/errors") && r.request().method() === "POST");
  await p.evaluate((m) => { const e = new Error(m); e.stack = `Error: ${m}\n    at ${location.origin}/assets/site.js:1:1`; Promise.reject(e); }, `Broken ${run}`);
  assert.equal((await got).status(), 202); assert.equal(sql(`select count(*) from public.client_errors where message = 'Broken ${run}'`), "1");
});

test("no screen threw an error, and none is wider than a phone", async () => {
  await makeUser(mail("sys"), "arya", "system_admin"); const p = await open(mail("sys")); await twoStep(p); await p.setViewportSize({ width: 390, height: 844 });
  for (const o of [id("arya"), nsw, club]) {
    await go(p, `/org/${o}/calendar`);
    for (const href of await p.locator("#side li a").evaluateAll((a) => a.map((x) => x.getAttribute("href")))) {
      await go(p, href.slice(1)); assert.equal(await p.locator("#main .error").count(), 0, href);
      assert.deepEqual(await p.evaluate(() => (document.documentElement.scrollWidth <= innerWidth ? [] : [...document.querySelectorAll("#main *")].filter((e) => e.getBoundingClientRect().right > innerWidth + 1).map((e) => e.outerHTML.slice(0, 90)))), [], `${href} is too wide`);
    }
  }
  assert.deepEqual(faults, []);
});
