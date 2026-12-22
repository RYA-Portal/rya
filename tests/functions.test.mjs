// The three Edge Functions over HTTP, against the local stack and a stand-in for mySailingResults.
import { test, before, after } from "node:test";
import assert from "node:assert/strict";
import { createServer } from "node:http";
import { createHash, randomBytes } from "node:crypto";
import { sql, stack } from "./stack.mjs";

const url = () => stack().FUNCTIONS_URL;
const sha = (s) => createHash("sha256").update(s).digest("hex");
const tag = randomBytes(3).toString("hex");
const key = `rya_test_${randomBytes(16).toString("hex")}`, token = `ryain_${randomBytes(16).toString("hex")}`;
let club, msr, calls = [], answer = () => [201, { event_id: 70001, status: "published" }];

before(async () => {
  club = sql(`insert into orgs (type, name, slug, state_id, status) select 'club', 'Fn Club ${tag}', 'fn-${tag}', id, 'active' from orgs where type = 'state' and slug = 'nsw' returning id;`);
  sql(`insert into club_data_config (club_id, area, source) values ('${club}', 'events', 'feed'), ('${club}', 'club', 'feed');
       insert into sync_keys (club_id, label, prefix, key_hash) values ('${club}', 'Test', 'test', '${sha(key)}');
       insert into inbound_tokens (scope, label, token_hash) values ('msr_club_added', 'Test', '${sha(token)}');`);
  msr = createServer((req, res) => {
    let b = ""; req.on("data", (d) => (b += d)).on("end", () => {
      calls.push({ method: req.method, url: req.url, auth: req.headers.authorization, body: JSON.parse(b) });
      const [status, body] = answer(req); res.writeHead(status, { "content-type": "application/json" }).end(JSON.stringify(body));
    });
  });
  await new Promise((r) => msr.listen(9797, "0.0.0.0", r));
});
after(() => {
  msr.close();
  sql(`delete from audit_log where org_id in (select id from orgs where slug like '%${tag}'); delete from sync_log where club_id = '${club}';
       delete from events where org_id = '${club}'; delete from inbound_tokens where token_hash = '${sha(token)}';
       delete from email_outbox where entity_id in (select id from orgs where slug like '%${tag}');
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
  assert.equal((await feed("boats", { method: "POST", body: "[]" })).status, 404);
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
});
