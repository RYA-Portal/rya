// Builds the site from the saved preview copy and checks every page.
import { test, before } from "node:test";
import assert from "node:assert/strict";
import { execFileSync } from "node:child_process";
import { readFile, readdir } from "node:fs/promises";
import { existsSync } from "node:fs";
const root = new URL("..", import.meta.url).pathname, dist = root + "dist";
let html;
const run = (env = {}) => execFileSync("node", ["scripts/build-site.mjs"], { cwd: root, stdio: "pipe", encoding: "utf8", env: { ...process.env, SUPABASE_URL: "", SUPABASE_ANON_KEY: "", BASE_PATH: "/rya", TODAY: "2026-12-22", ...env } });
before(async () => {
  run();
  const files = (await readdir(dist, { recursive: true })).filter((f) => f.endsWith(".html"));
  html = await Promise.all(files.map(async (f) => [f, await readFile(`${dist}/${f}`, "utf8")]));
});
test("every link and file on every page exists", () => {
  const broken = new Set();
  for (const [file, text] of html) for (const [, url] of text.matchAll(/(?:href|src)="(\/[^"]*)"/g)) {
    const path = url.replace(/[?#].*$/, "");
    if (!path.startsWith("/rya/") || !existsSync(dist + path.slice(4) + (path.endsWith("/") ? "index.html" : ""))) broken.add(`${file}: ${url}`);
  }
  assert.deepEqual([...broken].slice(0, 5), []);
});
test("no page shows a missing value", () => {
  assert.deepEqual(html.filter(([, t]) => />[^<]*(undefined|\[object|NaN|null)[^<]*</.test(t)).map(([f]) => f), []);
});
test("the preview says so, and stays out of search engines", () => {
  for (const [f, t] of html.filter(([f]) => !f.startsWith("portal"))) { assert.match(t, /Preview site\./, f); assert.match(t, /noindex/, f); }
});
test("a secret key stops the build", () => {
  assert.throws(() => run({ SUPABASE_URL: "https://x.supabase.co", SUPABASE_ANON_KEY: "sb_secret_x" }), /secret key/);
});
test("each State's published privacy policy has its own page", async () => {
  const { pages } = await import("../scripts/lib/pages.mjs"), data = JSON.parse(await readFile(root + "data/preview.json", "utf8"));
  const p = (version, effective_from, body_md) => ({ org_slug: "nsw", org_type: "state", version, effective_from, body_md });
  data.privacy = [p("1", null, "First text"), p("2", "2026-12-01", "Second text"), p("3", "2027-06-01", "Later text")];
  const { out } = pages(data, { base: "/rya", site: "https://x.example/rya", today: "2026-12-22", builtAt: "2026-12-22T09:00:00" });
  assert.match(out["/nsw/privacy/index.html"], /Second text/);
  assert.match(out["/privacy/index.html"], /href="\/rya\/nsw\/privacy\/"/);
  assert.equal(out["/wa/privacy/index.html"], undefined);
});
test("a finished event links to its results, from its own page and the club's page", async () => {
  const { pages } = await import("../scripts/lib/pages.mjs"), data = JSON.parse(await readFile(root + "data/preview.json", "utf8"));
  const c = data.clubs.find((x) => x.slug === "smmc"), e = data.events.find((x) => x.host_id === c.id) ?? { ...data.events[0], host_id: c.id, host_name: c.name, host_slug: c.slug, host_type: "club", state_slug: c.state_slug, tier: "club" };
  const done = { ...e, id: "done", name: "Soling Scratch", status: "completed", start_date: "2026-12-05", end_date: "2026-12-05", results_url: "https://mysailingresults.com/results/1" };
  data.events = [done, { ...done, id: "bad", results_url: "javascript:alert(1)" }];
  const { out } = pages(data, { base: "/rya", site: "https://x.example/rya", today: "2026-12-22", builtAt: "2026-12-22T09:00:00" });
  for (const p of ["/events/done/index.html", `/${c.state_slug}/c/${c.slug}/index.html`, `/${c.state_slug}/c/${c.slug}/events/index.html`]) assert.match(out[p], /href="https:\/\/mysailingresults\.com\/results\/1"/, p);
  assert.ok(!Object.values(out).some((h) => typeof h === "string" && h.includes("javascript:alert")));
});
test("a club chooses its theme, its sections and their order, and its pages", async () => {
  const { pages } = await import("../scripts/lib/pages.mjs"), data = JSON.parse(await readFile(root + "data/preview.json", "utf8"));
  const c = data.clubs.find((x) => x.slug === "smmc"), site = data.sites.find((x) => x.club_id === c.id), path = `/${c.state_slug}/c/${c.slug}/`;
  const make = (more) => { Object.assign(site.published, more); return pages(data, { base: "/rya", site: "https://x.example/rya", today: "2026-12-22", builtAt: "2026-12-22T09:00:00" }).out; };
  const heads = (h) => [...h.matchAll(/<h2>([^<]+)/g)].map(([, t]) => t);
  let out = make({ mode: "full" });
  assert.match(out[`${path}index.html`], /<body class="clubsite" data-theme="harbour" data-appearance="dark" data-font="saira"/, "a club that has not chosen keeps the standard look");
  assert.deepEqual(heads(out[`${path}index.html`]), ["Next on the water", "Membership"]);
  out = make({ theme: "clubhouse", appearance: "light", font: "serif", home_sections: ["venue", "events"], pages: ["about"] });
  assert.match(out[`${path}index.html`], /data-theme="clubhouse" data-appearance="light" data-font="serif"/);
  assert.deepEqual(heads(out[`${path}index.html`]), ["Where we sail", "Next on the water"]);
  assert.ok(out[`${path}about/index.html`]); assert.ok(!out[`${path}events/index.html`] && !out[`${path}join/index.html`]);
  // A page that is off has no links to it. The privacy link stays on every page.
  for (const [p, h] of Object.entries(out)) if (p.startsWith(path)) { assert.ok(!h.includes(`href="/rya${path}events/"`) && !h.includes(`href="/rya${path}join/"`), p); assert.match(h, /href="\/rya\/privacy\/"/); }
  assert.ok(!out["/index.html"].includes("clubsite"), "national pages keep their own look");
});
test("a published Notice of Race has its own page, in the standard form", async () => {
  const { pages } = await import("../scripts/lib/pages.mjs"), data = JSON.parse(await readFile(root + "data/preview.json", "utf8")), e = data.events.find((x) => x.tier !== "club"), path = `/events/${e.id}/nor/index.html`;
  const make = (more) => { data.nors = [{ event_id: e.id, version: 2, published_at: "2026-12-20T22:00:00Z", changed: "New <b>fee</b>", outdated: false, facts: { template: "1.4", name: e.name, host: "Lake Club", state: "State Association", start_date: e.start_date, end_date: e.end_date, venue: "Lake", class_names: ["Ten Rater"] }, details: { fee: "25", contact_name: "Pat <script>" }, ...more }]; return pages(data, { base: "/rya", site: "https://x.example/rya", today: "2026-12-22", builtAt: "2026-12-22T09:00:00" }).out; };
  let out = make({});
  assert.match(out[`/events/${e.id}/index.html`], new RegExp(`href="/rya/events/${e.id}/nor/"`));
  assert.match(out[path], /<b>18<\/b>Disclaimer of liability/); assert.match(out[path], /<span>Fee:<\/span><span>\$25<\/span>/); assert.match(out[path], /Pat &lt;script&gt;/);
  assert.match(out[path], /Version 2, published Mon 21 December 2026\. What changed: New &lt;b&gt;fee/); assert.ok(!out[path].includes("calendar has changed"));
  assert.match(make({ outdated: true })[path], /calendar has changed since/);
});
test("a late Notice of Race, sailing instructions and a club's season notice show where they should", async () => {
  const { pages } = await import("../scripts/lib/pages.mjs"), data = JSON.parse(await readFile(root + "data/preview.json", "utf8")), e = data.events.find((x) => x.tier !== "club"), c = data.clubs.find((x) => x.slug === "smmc"), p = `/nsw/c/smmc/season/2026-27/`;
  const make = () => pages(data, { base: "/rya", site: "https://x.example/rya", today: "2026-12-22", builtAt: "2026-12-22T09:00:00" }).out, page = () => make()[`/events/${e.id}/index.html`];
  assert.ok(!page().includes("Notice of Race")); e.nor_late = true; assert.match(page(), /Notice of Race[^<]* not (yet )?(been )?published/i);
  Object.assign(e, { nor_late: false, si_url: "https://x.example/si.pdf", nor_url: "https://x.example/nor.pdf" }); assert.match(page(), /href="https:\/\/x\.example\/si\.pdf"/); assert.match(page(), /href="https:\/\/x\.example\/nor\.pdf"/);
  data.seasonNors = [{ club_id: c.id, version: 1, published_at: "2026-12-20T22:00:00Z", details: { contact_name: "Pat <script>" }, facts: { club: c.name, state: "State", season: "2026-27", start_date: "2026-07-01", end_date: "2027-06-30", venues: [], patterns: [], days: [] } }];
  const out = make(); assert.match(out[`${p}index.html`], /Pat &lt;script&gt;/); assert.ok(Object.entries(out).some(([k, h]) => k.startsWith("/nsw/c/smmc/") && !k.includes("/season/") && h.includes(`href="/rya${p}"`)));
});
