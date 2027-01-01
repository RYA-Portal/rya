// The Edge Functions over HTTP, against the local stack and stand-ins for mySailingResults and Resend.
import { test, before, after } from "node:test";
import assert from "node:assert/strict";
import { createServer } from "node:http";
import { createServer as createTcp } from "node:net";
import { createHash, createHmac, randomBytes } from "node:crypto";
import { sql, stack } from "./stack.mjs";

const url = () => stack().FUNCTIONS_URL;
const sha = (s) => createHash("sha256").update(s).digest("hex");
const tag = randomBytes(3).toString("hex");
const key = `rya_test_${randomBytes(16).toString("hex")}`, token = `ryain_${randomBytes(16).toString("hex")}`;
let club, msr, resend, sent = [], mailAnswer = () => [200, { id: "re_1" }], calls = [], answer = () => [201, { event_id: 70001, status: "published" }];

before(async () => {
  club = sql(`insert into orgs (type, name, slug, state_id, status) select 'club', 'Fn Club ${tag}', 'fn-${tag}', id, 'active' from orgs where type = 'state' and slug = 'nsw' returning id;`);
  sql(`insert into club_data_config (club_id, area, source) values ('${club}', 'events', 'feed'), ('${club}', 'club', 'feed');
       insert into sync_keys (club_id, label, prefix, key_hash) values ('${club}', 'Test', 'test', '${sha(key)}');
       insert into inbound_tokens (scope, label, token_hash) values ('msr_club_added', 'Test', '${sha(token)}');`);
  msr = createServer((req, res) => {
    let b = ""; req.on("data", (d) => (b += d)).on("end", () => {
      calls.push({ method: req.method, url: req.url, auth: req.headers.authorization, body: b && JSON.parse(b) });
      const [status, body] = answer(req); res.writeHead(status, { "content-type": "application/json" }).end(JSON.stringify(body));
    });
  });
  await new Promise((r) => msr.listen(9797, "0.0.0.0", r));
  resend = createServer((req, res) => {
    let b = ""; req.on("data", (d) => (b += d)).on("end", () => {
      const mail = JSON.parse(b), [status, body] = mailAnswer(mail); sent.push({ ...mail, path: req.url, auth: req.headers.authorization, key: req.headers["idempotency-key"] });
      res.writeHead(status, { "content-type": "application/json" }).end(JSON.stringify(body));
    });
  });
  await new Promise((r) => resend.listen(9798, "0.0.0.0", r));
  // Old emails are parked, so these tests only send their own.
  sql(`update email_outbox set status = 'logged' where status in ('pending','sending'); update app_settings set value = '"send"' where key = 'email_mode'; update feature_flags set enabled = true where key = 'email';
       update app_settings set value = '"notify@mail.example"' where key = 'email_from'; update app_settings set value = '"https://site.example/rya/"' where key = 'site_url'; delete from rate_limits where bucket like 'help-%' or bucket like 'error-%';`);
});
after(() => {
  msr.close(); resend.close();
  sql(`update app_settings set value = '"log"' where key = 'email_mode'; update app_settings set value = '""' where key in ('email_from','site_url'); update feature_flags set enabled = false where key = 'email';
       delete from tickets where raised_by_email like '%-${tag}@mail.example'; delete from ticket_requests where email like '%-${tag}@mail.example'; delete from client_errors where message like '%${tag}%';
       delete from email_suppressions where email like '%-${tag}@mail.example'; delete from email_outbox where recipient like '%-${tag}@mail.example';delete from audit_log where org_id in (select id from orgs where slug like '%${tag}'); delete from sync_log where club_id = '${club}';
       delete from events where org_id = '${club}'; delete from inbound_tokens where token_hash = '${sha(token)}';
       delete from email_outbox where entity_id in (select id from orgs where slug like '%${tag}');
       delete from club_boats where club_id = '${club}'; delete from boats where hrn like '%${tag.toUpperCase()}1'; delete from fees where club_id = '${club}' or membership_id in (select id from memberships where club_id = '${club}'); delete from memberships where club_id = '${club}'; delete from state_members where parent_club_id = '${club}'; delete from people where family_name = 'Person${tag}'; delete from club_data_config where club_id = '${club}';
       delete from orgs where slug like '%${tag}';`);
});

const feed = (path, opts = {}) => fetch(`${url()}/feed/v1/${path}`, { ...opts, headers: { "x-club-key": key, "content-type": "application/json", ...opts.headers } });

test("feed: refuses a missing or wrong key", async () => {
  assert.equal((await feed("events", { method: "POST", body: "[]", headers: { "x-club-key": "nope" } })).status, 401);
  const r = await fetch(`${url()}/feed/v1/events`, { method: "POST", body: "[]" });
  assert.equal(r.status, 401); assert.equal((await r.json()).error, "KEY_INVALID");
});
test("feed: refuses an area the club keeps in the Portal", async () => {
  const r = await feed("officials", { method: "POST", body: "[]" });
  assert.equal(r.status, 403); assert.equal((await r.json()).error, "AREA_IS_PORTAL");
});
test("feed: refuses bad requests with a clear code", async () => {
  assert.equal((await feed("events", { method: "POST", body: "{nope" })).status, 400);
  assert.equal((await feed("events", { method: "POST", body: '{"a":1}' })).status, 422);
  assert.equal((await feed("events", { method: "POST", body: JSON.stringify(Array(501).fill({})) })).status, 413);
  assert.equal((await feed("events")).status, 405);
  assert.equal((await feed("entries", { method: "POST", body: "[]" })).status, 404);
  assert.equal((await feed("status?since=yesterday")).status, 422);
});
test("feed: events go in, come back in status, and reach the public calendar", async () => {
  const rows = [{ ext_id: "a", name: `Fn race ${tag}`, start_date: "2027-03-13", classes: ["DF65"] }, { ext_id: "b", name: "Bad", start_date: "x" }];
  const r = await (await feed("events", { method: "POST", body: JSON.stringify({ rows }) })).json();
  assert.deepEqual(r.summary, { created: 1, updated: 0, unchanged: 0, rejected: 1 });
  const s = await (await feed("status?since=2020-01-01")).json();
  assert.equal(s.events[0].ext_id, "a"); assert.equal(s.rejected.length, 1);
  const pub = await fetch(`${stack().REST_URL}/calendar_public?host_slug=eq.fn-${tag}&select=name,classes`, { headers: { apikey: stack().ANON_KEY } });
  assert.deepEqual(await pub.json(), [{ name: `Fn race ${tag}`, classes: ["DF65"] }]);
});
test("feed: club profile", async () => {
  const r = await (await feed("club", { method: "POST", body: JSON.stringify({ website_url: "https://fn.example" }) })).json();
  assert.equal(r.summary.updated, 1);
});

test("feed: members go in once the State is open, and only with a key that may send them", async () => {
  const post = (rows) => feed("memberships", { method: "POST", body: JSON.stringify(rows) }), rows = [{ ext_id: "7", given_name: "Fn", family_name: `Person${tag}`, email: `fn-${tag}@mail.example`, paid: true }, { ext_id: "8", given_name: "Fn" }];
  assert.equal((await (await post(rows)).json()).error, "KEY_SCOPE");
  sql(`update sync_keys set scopes = array['club','officials','events','status','memberships'] where club_id = '${club}'; insert into club_data_config (club_id, area, source) values ('${club}', 'memberships', 'feed')`);
  const shut = await post(rows); assert.equal(shut.status, 403); assert.equal((await shut.json()).error, "MEMBERS_CLOSED");
  const open = (on) => sql(`update feature_flags set enabled = ${on} where key = 'members' and scope_org_id = (select state_id from orgs where id = '${club}')`);
  open(true);
  try {
    const r = await (await post(rows)).json(); assert.deepEqual(r.summary, { created: 1, updated: 0, unchanged: 0, rejected: 1 }); assert.equal(r.results[0].membership_status, "active");
    assert.deepEqual((await (await post(rows)).json()).summary, { created: 0, updated: 0, unchanged: 1, rejected: 1 });
    const s = await (await feed("status?since=2020-01-01")).json(); assert.deepEqual(s.memberships.map((m) => [m.ext_id, m.membership_status]), [["7", "active"]]);
    assert.ok(!JSON.stringify(s).includes(tag + "@"), "status gives back no contact details"); assert.equal(s.boats, undefined);
    sql(`update sync_keys set scopes = scopes || array['boats'] where club_id = '${club}'; insert into club_data_config (club_id, area, source) values ('${club}', 'boats', 'feed')`);
    const boats = await (await feed("boats", { method: "POST", body: JSON.stringify([{ ext_id: "1", class: "DF65", hrn: `T${tag}1`, sail_no: "7", owner_ext_id: "7" }, { ext_id: "2" }]) })).json();
    assert.deepEqual(boats.summary, { created: 1, updated: 0, unchanged: 0, rejected: 1 }); assert.equal(boats.results[0].registration, "registered"); assert.equal(boats.results[0].owner_status, "ours");
    assert.deepEqual((await (await feed("status?since=2020-01-01")).json()).boats.map((b) => [b.ext_id, b.sail_no]), [["1", "7"]]);
  } finally { open(false); }
});

const added = (body, t = token) => fetch(`${url()}/msr-club-added`, { method: "POST", headers: { authorization: `Bearer ${t}`, "content-type": "application/json" }, body: JSON.stringify(body) });
test("msr-club-added: needs its token", async () => assert.equal((await added({}, "wrong")).status, 401));
test("msr-club-added: single, repeat and batch", async () => {
  const n = 100000 + parseInt(tag, 16) % 800000, c = { msr_club_id: n, name: `Msr ${tag}`, short_name: `M${tag}`, state: "WA", country_code: "AUS", classes: ["IOM"] };
  const one = await added(c); assert.equal(one.status, 201); assert.equal((await one.json()).status, "created");
  assert.equal((await added(c)).status, 200);
  const many = await added({ clubs: [c, { msr_club_id: n + 1 }] });
  assert.equal(many.status, 207); assert.deepEqual((await many.json()).results.map((r) => r.http), [200, 422]);
  assert.equal((await added({ clubs: [] })).status, 422);
});

const push = (secret = "test-secret") => fetch(`${url()}/msr-push`, { method: "POST", headers: { "x-cron-secret": secret } });
test("msr-push: needs its secret", async () => assert.equal((await push("wrong")).status, 401));
test("msr-push: creates once, retries safely, then patches", async () => {
  sql(`insert into club_msr_config (club_id, enabled, msr_club_id, api_key_ref) values ('${club}', true, 999999, 'MSR_API_KEY_TEST');
       insert into events (org_id, name, start_date, end_date, tier, class_ids) select '${club}', 'Push ${tag}', current_date + 40, current_date + 40, 'club', array[id] from classes where code = 'DF65';`);
  // A Feed club's own system sends to mySailingResults, so the Portal queues nothing until the club keeps its events here.
  assert.equal(sql(`select count(*) from msr_sync_queue where club_id = '${club}'`), "0");
  sql(`update club_data_config set source = 'portal' where club_id = '${club}' and area = 'events'; delete from events where name = 'Push ${tag}';
       insert into events (org_id, name, start_date, end_date, tier, class_ids) select '${club}', 'Push ${tag}', current_date + 40, current_date + 40, 'club', array[id] from classes where code = 'DF65';`);
  answer = () => [500, {}];
  assert.deepEqual(await (await push()).json(), { pending: 1 });
  sql(`update msr_sync_queue set next_attempt_at = now() where club_id = '${club}'`);
  answer = () => [201, { event_id: 70001, status: "published" }];
  assert.deepEqual(await (await push()).json(), { done: 1 });
  assert.equal(calls.length, 2); assert.deepEqual(calls[0].body, calls[1].body);
  assert.equal(calls[1].auth, "Bearer test-msr-key"); assert.equal(calls[1].body.class_id, 8);
  sql(`update events set status = 'withdrawn' where name = 'Push ${tag}'`);
  answer = () => [200, { event_id: 70001, status: "cancelled_hidden" }];
  await push();
  assert.equal(calls[2].method, "PATCH"); assert.equal(calls[2].url, "/api/v1/events/70001"); assert.deepEqual(calls[2].body, { status: "cancelled_hidden" });
  assert.deepEqual(await (await push()).json(), {});
  sql(`update club_data_config set source = 'feed' where club_id = '${club}' and area = 'events'`);
});

test("msr-push: sends a club day's results once, and looks before it tries again", async () => {
  sql(`update club_data_config set source = 'portal' where club_id = '${club}' and area = 'events'; update feature_flags set enabled = true where key = 'results' and scope_org_id = (select id from orgs where slug = 'nsw' and type = 'state');
    do $$ declare e uuid; s uuid; begin insert into events (org_id, name, start_date, end_date, tier, status, class_ids) select '${club}', 'Upload ${tag}', current_date - 1, current_date - 1, 'club', 'completed', array[id] from classes where code = 'DF65' returning id into e;
      insert into msr_event_links (event_id, class_id, external_event_id, msr_event_id, msr_status, state) select e, id, 'up-${tag}', 70009, 'published', 'synced' from classes where code = 'DF65';
      s := app.save_results(e, '{"entries":[{"sail_no":"07","helm":"Ann Able"},{"sail_no":"2","helm":"Bob Baker"},{"sail_no":"3","helm":"Cat Cole"},{"sail_no":"4","helm":"Dan Dee"}],"races":[{"no":1,"results":[{"e":0,"place":1},{"e":1,"place":2},{"e":2,"place":3},{"e":3,"code":"DNF"}]}]}', 'typed'); perform app.publish_results(s); end $$`);
  const state = () => sql(`select concat_ws(' ', results_state, results_url) from msr_event_links where external_event_id = 'up-${tag}'`), again = () => sql(`update msr_event_links set results_next_at = now() where external_event_id = 'up-${tag}'`);
  calls.length = 0; answer = () => [503, {}]; assert.deepEqual(await (await push()).json(), { "results waiting": 1 });
  assert.equal(calls[0].url, "/api/scoring/results-upload.php"); assert.equal(calls[0].auth, "Bearer test-msr-key"); assert.equal(calls[0].body.event_id, 70009); assert.deepEqual(calls[0].body.competitors[0].races, { r1: 1 }); assert.deepEqual(calls[0].body.competitors[3].race_codes, { r1: "DNF" });
  // They did get through: what mySailingResults shows is the same, so nothing is sent twice.
  const shown = (nett) => ({ ok: true, event: { eventid: 70009 }, results: [["07", 1], ["2", 2], ["3", 3], ["4", nett]].map(([compsailno, n]) => ({ compsailno, compname: "X", results: { r1: n }, racecodes: {}, nettScore: n })) });
  const posts = () => calls.filter((c) => c.method === "POST").length; again(); answer = () => [200, shown(5)]; assert.deepEqual(await (await push()).json(), { "results sent": 1 }); assert.equal(posts(), 1); assert.equal(state(), "sent"); assert.deepEqual(await (await push()).json(), {});
  // Older results there do not count as ours.
  sql(`update msr_event_links set results_state = 'waiting', results_unsure = true, results_next_at = now() where external_event_id = 'up-${tag}'`); answer = (req) => (req.method === "GET" ? [200, shown(4)] : [200, { event_id: 70009, results_url: "/results/70009" }]);
  assert.deepEqual(await (await push()).json(), { "results sent": 1 }); assert.equal(posts(), 2); assert.equal(state(), "sent https://mysailingresults.com/results/70009");
  sql(`update club_data_config set source = 'feed' where club_id = '${club}' and area = 'events'; update feature_flags set enabled = false where key = 'results'; delete from events where name = 'Upload ${tag}'`);
});

test("msr-read: reads every page, keeps no contact details, and stops on a bad answer", async () => {
  const read = (secret = "test-secret") => fetch(`${url()}/msr-read`, { method: "POST", headers: { "x-cron-secret": secret } });
  assert.equal((await read("wrong")).status, 401);
  sql(`update msr_calendars set mode = 'off'; update club_data_config set source = 'msr' where club_id = '${club}' and area = 'events'; update club_msr_config set msr_club_id = 999999, enabled = false where club_id = '${club}';`);
  const at = (days) => new Date(Date.now() + days * 864e5).toISOString().slice(0, 10) + " 00:00:00";
  const event = (id, title, days, more = {}) => ({ id, title, clubId: 999999, startDate: at(days), endDate: at(days), startTime: "14:00:00", endTime: "16:00:00", classId: 11, typeId: 1, cancelled: false, postponed: false, venueName: "Somewhere", contactName: "Pat Private", contactPhone: "0400", ...more });
  const lists = { "upcoming 0": [[event(1, `First ${tag}`, 20)], true], "upcoming 200": [[event(2, `Second ${tag}`, 27), event(3, `Other club ${tag}`, 27, { clubId: 1 })]], "results 0": [[event(4, `Done ${tag}`, -20), event(5, `Old ${tag}`, -800)]] };
  const old = answer, seen = calls.length;
  answer = (req) => { const q = new URL(req.url, "http://x").searchParams, [events, hasMore = false] = lists[`${q.get("period")} ${q.get("offset")}`] ?? [[]]; return [200, { ok: true, events, hasMore }]; };
  const r = await read(); assert.equal(r.status, 200);
  assert.deepEqual((await r.json()).clubs.find((c) => c.msr_club_id === 999999), { msr_club_id: 999999, created: 3, updated: 0, unchanged: 0, rejected: 0 });
  assert.equal(sql(`select string_agg(name || ' ' || coalesce(results_url, '-'), ', ' order by start_date) from events where org_id = '${club}' and ext_id like 'msr:%'`), `Done ${tag} https://mysailingresults.com/results/4, First ${tag} -, Second ${tag} -`);
  assert.equal(sql(`select count(*) from events e where org_id = '${club}' and e::text like '%Private%'`), "0");
  assert.ok(calls.slice(seen).every((c) => c.method === "GET" && !c.auth));
  answer = (req) => (req.url.includes("offset=200") ? [500, {}] : [200, { ok: true, events: [event(1, `First ${tag}`, 20)], hasMore: true }]);
  assert.equal((await read()).status, 502);
  assert.equal(sql(`select count(*) from events where org_id = '${club}' and ext_id like 'msr:%' and status = 'withdrawn'`), "0");
  // Results of the finished one. Bank and contact details in the answer are left behind.
  sql(`insert into club_data_config (club_id, area, source) values ('${club}', 'results', 'msr'); update feature_flags set enabled = true where key = 'results' and scope_org_id = (select id from orgs where slug = 'nsw')`);
  const boat = (n, name, r1, r2, code) => ({ comppos: String(n), compname: name, compsailno: String(n), compclubname: "", fleet: "", nettScore: String(r1 + r2), results: { r1: `${r1}.0`, r2: `${r2}.0` }, racecodes: code ? { r2: code } : [] });
  answer = (req) => { const u = new URL(req.url, "http://x"); return [200, u.pathname === "/api/results/get_results.php" ? { ok: true, event: { eventid: Number(u.searchParams.get("eventid")), clubBank: `Bank ${tag}`, email: `x-${tag}@mail.example` }, results: [boat(1, "Ann Able", 1, 2), boat(2, "Bob Baker", 2, 1), boat(3, "Cat Cole", 3, 3), boat(4, "Dan Dee", 4, 5, "DNF")] } : { ok: true, events: [], hasMore: false }]; };
  const x = await read(); assert.equal(x.status, 200); assert.equal((await x.json()).results, 1);
  assert.equal(sql(`select string_agg(l.rank || ' ' || l.name || ' ' || l.nett::float, ', ' order by l.rank) from result_lines_public l join results_public r on r.id = l.set_id join events e on e.id = r.event_id where e.org_id = '${club}'`), "1 B. Baker 3, 2 A. Able 3, 3 C. Cole 6, 4 D. Dee 9");
  assert.equal(sql(`select count(*) from result_sets s join events e on e.id = s.event_id where e.org_id = '${club}' and (s::text like '%Bank ${tag}%' or s::text like '%mail.example%')`), "0");
  answer = (req) => (req.url.includes("get_results") ? [200, { ok: false }] : [200, { ok: true, events: [], hasMore: false }]); sql(`delete from msr_result_reads`); assert.equal((await read()).status, 502); assert.equal((await (await read()).json()).results, 0, "a bad one is not tried again at once");
  answer = old; sql(`update club_data_config set source = 'feed' where club_id = '${club}' and area in ('events','results')`);
});
test("msr-read: a State's events are read once a day, and matched to its calendar", async () => {
  const read = async () => { const r = await fetch(`${url()}/msr-read`, { method: "POST", headers: { "x-cron-secret": "test-secret" } }); return [r.status, await r.json()]; };
  const at = (days) => new Date(Date.now() + days * 864e5).toISOString().slice(0, 10), old = answer, seen = calls.length, nsw = sql("select id from orgs where slug = 'nsw'");
  sql(`update msr_calendars set mode = 'off'; update msr_calendars set mode = 'match', last_read_at = null where org_id = '${nsw}';
    insert into events (org_id, state_id, name, start_date, end_date, tier, status) values ('${nsw}', '${nsw}', 'State Day ${tag}', '${at(40)}', '${at(40)}', 'state', 'sanctioned')`);
  const event = (id, title, days, typeId, more = {}) => ({ id: 8e6 + id, title, clubId: "54", clubName: "SMMC", startDate: at(days) + " 00:00:00", endDate: at(days) + " 00:00:00", classId: 11, typeId, cancelled: false, postponed: false, venueName: "Lake", contactName: "Pat Private", clubBank: "Bank", competitors: 0, ...more });
  const lists = { upcoming: [event(1, `State  Day ${tag}`, 40, 13), event(2, `Regional ${tag}`, 50, 2), event(3, `Club ${tag}`, 50, 1)], results: [event(4, `Past ${tag}`, -30, 2, { competitors: 9, racesCompleted: 6 }), event(5, `Old ${tag}`, -500, 2)] };
  answer = (req) => { const q = new URL(req.url, "http://x").searchParams; assert.equal(q.get("region"), "NSW"); return [200, { ok: true, events: lists[q.get("period")] ?? [], hasMore: q.get("period") === "results" }]; };
  try {
    const [status, body] = await read(); assert.equal(status, 200); assert.deepEqual(body.regions, [{ region: "NSW", found: 3, matched: 1, added: 0, changed: 0, rejected: 0 }]);
    assert.equal(calls.slice(seen).filter((c) => c.url.includes("period=results")).length, 1, "it stops at results from more than a year ago");
    assert.equal(sql("select string_agg(title || ' ' || (event_id is not null) || ' ' || coalesce(entries::text, '-'), ', ' order by msr_event_id) from msr_found where msr_event_id > 8000000"), `State Day ${tag} true -, Regional ${tag} false -, Past ${tag} false 9`);
    assert.equal(sql("select count(*) from msr_found f where f::text ~ 'Private|Bank'"), "0");
    assert.deepEqual((await read())[1].regions, [], "not again the same day");
    sql(`update msr_calendars set last_read_at = null where org_id = '${nsw}'`); answer = () => [500, {}]; assert.equal((await read())[0], 502);
    assert.equal(sql(`select last_read_at is null from msr_calendars where org_id = '${nsw}'`), "t", "a failed read is tried again");
    // ARYA's calendar takes all eight regions, and marking them read answers with nothing.
    sql(`update msr_calendars set mode = 'off'; update msr_calendars set mode = 'match', last_read_at = null where org_id = (select id from orgs where type = 'national')`);
    answer = () => [200, { ok: true, events: [], hasMore: false }];
    const all = await read(); assert.equal(all[0], 200); assert.equal(all[1].regions.length, 8);
    assert.deepEqual((await read())[1].regions, [], "ARYA's not again the same day");
  } finally { answer = old; sql(`delete from msr_found where msr_event_id > 8000000; delete from events where name = 'State Day ${tag}'; update msr_calendars set mode = 'off'`); }
});
test("feed: results go in for a key that may send them, and status says what became of them", async () => {
  assert.equal((await feed("results", { method: "POST", body: "[]" })).status, 403);
  sql(`update sync_keys set scopes = scopes || '{results}' where club_id = '${club}'; insert into events (org_id, state_id, ext_id, name, start_date, end_date, tier, status) select id, state_id, 'res-1', 'Fn results ${tag}', current_date - 2, current_date - 2, 'club', 'sanctioned' from orgs where id = '${club}'`);
  const row = { ext_id: "res-1", final: true, entries: ["Ann", "Bob", "Cat", "Dan"].map((n, i) => ({ sail_no: String(i + 1), helm: `${n} Test`, class: "DF65" })), races: [{ no: 1, order: ["2", "1", "3"], results: [{ ref: "4", code: "RET" }] }] };
  const r = await (await feed("results", { method: "POST", body: JSON.stringify([row, { ext_id: "none" }]) })).json();
  assert.equal(r.results[0].results_status, "published"); assert.equal(r.results[0].not_matched, 4); assert.equal(r.results[1].code, "UNKNOWN_EVENT"); assert.deepEqual(r.summary, { created: 1, updated: 0, unchanged: 0, rejected: 1 });
  assert.equal((await feed("results", { method: "POST", body: JSON.stringify(Array(51).fill({})) })).status, 413);
  assert.equal((await (await feed("status?since=2020-01-01")).json()).results.find((x) => x.ext_id === "res-1").results_status, "published");
  sql(`update feature_flags set enabled = false where key = 'results'`); const no = await feed("results", { method: "POST", body: "[]" }); assert.equal(no.status, 403); assert.equal((await no.json()).error, "RESULTS_CLOSED");
});

const mail = (n) => `${n}-${tag}@mail.example`, pub = (path, body) => fetch(`${url()}/public/v1/${path}`, body && { method: "POST", headers: { "content-type": "application/json" }, body: JSON.stringify(body) });
const send = async (secret = "test-secret") => { sent = []; const r = await fetch(`${url()}/send-email`, { method: "POST", headers: { "x-cron-secret": secret } }); return r.status === 200 ? r.json() : r.status; };
const status = (to) => sql(`select status from email_outbox where recipient = '${to}' order by dedupe_key desc limit 1`);
const queue = (code, to, org = "nsw") => sql(`select app.queue_email('${code}', (select id from orgs where slug = '${org}'), '${to}', '{"event":"Cup <b>& co</b>"}', 'test', null, clock_timestamp()::text)`);
const hook = (event, { secret = "dGVzdC13ZWJob29rLXNlY3JldC1vbmx5LWZvci10ZXN0cw==", at = Math.floor(Date.now() / 1000) } = {}) => {
  const body = JSON.stringify(event), mac = createHmac("sha256", Buffer.from(secret, "base64")).update(`msg_1.${at}.${body}`).digest("base64");
  return fetch(`${url()}/email-webhook`, { method: "POST", headers: { "svix-id": "msg_1", "svix-timestamp": String(at), "svix-signature": `v1,bm9wZQ== v1,${mac}` }, body });
};

test("send-email: needs its secret", async () => assert.equal(await send("wrong"), 401));
test("send-email: sends safe HTML and plain text, once", async () => {
  queue("EVENT_CHANGED", mail("reader"));
  assert.deepEqual(await send(), { sent: 1 });
  const m = sent[0];
  assert.equal(m.path, "/emails"); assert.equal(m.auth, "Bearer test-resend-key"); assert.equal(m.from, '"New South Wales via RYA Portal" <notify@mail.example>'); assert.deepEqual(m.to, [mail("reader")]);
  assert.match(m.html, /Cup &#60;b&#62;&#38; co/); assert.ok(!m.html.includes("<b>")); assert.match(m.text, /https:\/\/site\.example\/rya\/portal\/#\//);
  assert.equal(m.headers["List-Unsubscribe-Post"], "List-Unsubscribe=One-Click"); assert.match(m.key, /^[0-9a-f-]{36}-0$/);
  assert.deepEqual(await send(), {});
});
test("send-email: one failure of the service holds the rest back", async () => {
  for (const n of ["h1", "h2", "h3"]) queue("TEST_EMAIL", mail(n));
  mailAnswer = () => [429, { name: "daily_quota_exceeded", message: "limit" }];
  assert.deepEqual(await send(), { pending: 3 }); assert.equal(sent.length, 1);
  sql(`update email_outbox set next_attempt_at = now() where recipient like 'h%-${tag}@mail.example'`);
  mailAnswer = () => [200, { id: "re_2" }];
  assert.deepEqual(await send(), { sent: 3 }); assert.equal(sent[0].headers, undefined, "a personal email has no unsubscribe");
});
test("send-email: a Gmail address sends through Gmail", async () => {
  let got = [], talks = 0, refuse = () => null;
  const gmail = createTcp((c) => {
    let buf = "", data = false; talks++; c.on("error", () => {}); c.write("220 ready\r\n");
    c.on("data", (d) => {
      buf += d;
      for (let at; (at = buf.indexOf(data ? "\r\n.\r\n" : "\r\n")) >= 0;) {
        const line = buf.slice(0, at); buf = buf.slice(at + (data ? 5 : 2)); got.push(line);
        const no = refuse(line); if (no) { c.write(`${no}\r\n`); continue; }
        if (data) { data = false; c.write("250 2.0.0 OK\r\n"); } else if (line === "DATA") { data = true; c.write("354 Go\r\n"); }
        else c.write(line.startsWith("AUTH") ? "235 2.7.0 Accepted\r\n" : line.startsWith("EHLO") ? "250-hello\r\n250 AUTH PLAIN\r\n" : "250 2.1.0 OK\r\n");
      }
    });
  });
  await new Promise((r) => gmail.listen(9799, "0.0.0.0", r));
  const from = (a) => sql(`update app_settings set value = '"${a}"' where key = 'email_from'`), again = (n) => sql(`update email_outbox set next_attempt_at = now() where recipient = '${mail(n)}'`);
  try {
    from("portal@gmail.example");
    sql(`select app.queue_email('EVENT_CHANGED', (select id from orgs where slug = 'nsw'), '${mail("g1")}', '{"event":"Régate d’été à Sydney"}', 'test', null, 'g')`); queue("TEST_EMAIL", mail("g2"));
    assert.deepEqual(await send(), { sent: 2 }); assert.equal(sent.length, 0, "nothing goes to Resend"); assert.equal(talks, 1, "one connection for the batch");
    assert.equal(Buffer.from(got.find((l) => l.startsWith("AUTH")).slice(11), "base64").toString(), "\0portal@gmail.example\0testtesttesttest");
    const m = got.find((l) => l.includes(`To: ${mail("g1")}`)), parts = [...m.matchAll(/base64\r\n\r\n([\s\S]*?)\r\n--/g)].map((p) => Buffer.from(p[1], "base64").toString());
    assert.ok(got.includes("MAIL FROM:<portal@gmail.example>") && got.includes(`RCPT TO:<${mail("g1")}>`)); assert.match(m, /^From: "New South Wales via RYA Portal" <portal@gmail\.example>\r\n/);
    assert.match(m, /List-Unsubscribe-Post: List-Unsubscribe=One-Click\r\n/); assert.match(parts[0], /Régate d’été à Sydney/); assert.match(parts[1], /^<!doctype html>/); assert.ok(m.split("\r\n").every((l) => l.length <= 998 && /^[\x20-\x7e]*$/.test(l)));
    // What each refusal means for the queue.
    queue("TEST_EMAIL", mail("g3")); refuse = (l) => l.startsWith("AUTH") && "535-5.7.8 Username and Password not accepted\r\n535 5.7.8 See help";
    assert.deepEqual(await send(), { pending: 1 }); again("g3"); refuse = (l) => l.startsWith("MAIL") && "550 5.4.5 Daily user sending limit exceeded";
    assert.deepEqual(await send(), { pending: 1 }); again("g3"); refuse = (l) => l.startsWith("RCPT") && "553 5.1.3 Not a valid address";
    assert.deepEqual(await send(), { failed: 1 });
    from("someone-else@gmail.com"); queue("TEST_EMAIL", mail("g4")); assert.deepEqual(await send(), { pending: 1 }); assert.equal(sent.length, 0);
  } finally { from("notify@mail.example"); gmail.close(); sql(`update email_outbox set status = 'logged' where status = 'pending' and recipient like 'g%-${tag}@mail.example'`); }
});
test("email-webhook: refuses a wrong or old signature", async () => {
  assert.equal((await hook({ type: "email.delivered" }, { secret: "bm9wZQ==" })).status, 401);
  assert.equal((await hook({ type: "email.delivered" }, { at: 1700000000 })).status, 401);
  assert.equal((await fetch(`${url()}/email-webhook`, { method: "POST", body: "{}" })).status, 401);
});
test("email-webhook: a bounce marks the log and blocks the address", async () => {
  const id = sql(`select id from email_outbox where recipient = '${mail("h1")}'`);
  assert.equal((await hook({ type: "email.bounced", data: { to: [mail("h1")], tags: { outbox_id: id }, bounce: { type: "Permanent", message: "No such user" } } })).status, 200);
  assert.equal(status(mail("h1")), "bounced"); queue("TEST_EMAIL", mail("h1")); assert.deepEqual(await send(), {}); assert.equal(status(mail("h1")), "suppressed");
  assert.equal((await hook({ type: "email.delivered", data: { to: ["new-person@mail.example"] } })).status, 200, "sign-in emails have no row of ours");
});
test("public: unsubscribe from the email and from the page", async () => {
  queue("EVENT_CHANGED", mail("quits")); await send(); const m = sent[0], token = m.text.match(/unsubscribe\/#(\S+)/)[1];
  const one = await fetch(`${url()}/public/v1/unsubscribe/${token}`, { method: "POST", headers: { "content-type": "application/x-www-form-urlencoded" }, body: "List-Unsubscribe=One-Click" });
  assert.equal(one.status, 200); assert.ok(m.headers["List-Unsubscribe"].endsWith(`/public/v1/unsubscribe/${token}>`));
  queue("EVENT_CHANGED", mail("quits")); assert.deepEqual(await send(), {});
  assert.deepEqual(await (await pub("unsubscribe", { token })).json(), { org: "New South Wales", choice: "org" });
  assert.equal((await (await pub("unsubscribe", { token, choice: "none" })).json()).choice, "none");
  assert.equal((await pub("unsubscribe", { token: token.replace(/.$/, (c) => (c === "0" ? "1" : "0")) })).status, 404, "a changed token is refused");
});
test("public: a question goes from the form to the State and back", async () => {
  assert.deepEqual(await (await pub("help")).json(), { open: true, off: [] });
  const q = { org: club, email: mail("asks"), category: "other", subject: `When ${tag}`, body: "Which days?" };
  assert.equal((await pub("help", { ...q, website: "http://spam" })).status, 202); assert.equal((await pub("help", { ...q, org: "x" })).status, 422);
  assert.equal(sql(`select count(*) from ticket_requests where email = '${mail("asks")}'`), "0", "robots and bad forms leave nothing");
  const state = (await sql(`select state_id from orgs where id = '${club}'`)).trim(), email = (on) => sql(`update feature_flags set enabled = ${on} where key = 'email' and scope_org_id = '${state}'`);
  email(false); assert.deepEqual((await (await pub("help")).json()).off, [state]); assert.deepEqual(await (await pub("help", q)).json(), { error: "EMAIL_OFF" }, "a State without email takes no questions"); email(true);
  assert.equal((await pub("help", q)).status, 202); await send();
  const token = sent.find((m) => m.to[0] === mail("asks")).text.match(/help\/ticket\/#(\S+)/)[1], ticket = async (more) => (await pub("ticket", { token, ...more })).json();
  assert.equal((await ticket({ action: "view" })).state, "unconfirmed"); assert.equal((await ticket({ action: "confirm" })).state, "open");
  assert.equal((await ticket({ action: "reply", body: "Hello?" })).messages.length, 2); assert.equal((await ticket({ action: "close" })).state, "closed");
  assert.equal((await pub("ticket", { token: token.replace(/^./, (c) => (c === "0" ? "1" : "0")), action: "view" })).status, 404);
  assert.equal((await pub("unsubscribe", { token })).status, 404, "a ticket link is no use elsewhere");
});
test("public: page errors are kept without personal details", async () => {
  assert.equal((await pub("errors", { page: "/rya/help/?email=a@b.example", message: `Broke ${tag} a@b.example` })).status, 202);
  assert.equal(sql(`select page || message from client_errors where message like '%${tag}%'`), `/rya/help/Broke ${tag} [email]`);
  const pre = await fetch(`${url()}/public/v1/errors`, { method: "OPTIONS" }); assert.equal(pre.status, 204); assert.equal(pre.headers.get("access-control-allow-origin"), "*");
});
