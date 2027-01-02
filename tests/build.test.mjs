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
  assert.match(out["/privacy/index.html"], /The New South Wales Radio Yachting Association Inc owns the RYA Portal and the data entered in it/);
  assert.match(out["/index.html"], /<footer>[\s\S]*owned by the New South Wales Radio Yachting Association Inc\./);
  assert.equal(out["/wa/privacy/index.html"], undefined);
});
test("a finished event links to its results, from its own page and the club's page", async () => {
  const { pages } = await import("../scripts/lib/pages.mjs"), data = JSON.parse(await readFile(root + "data/preview.json", "utf8"));
  const c = data.clubs.find((x) => x.slug === "smmc"), e = data.events.find((x) => x.host_id === c.id) ?? { ...data.events[0], host_id: c.id, host_name: c.name, host_slug: c.slug, host_type: "club", state_slug: c.state_slug, tier: "club" };
  const done = { ...e, id: "done", name: "Soling Scratch", status: "completed", start_date: "2026-12-05", end_date: "2026-12-05", results_url: "https://mysailingresults.com/results/1" };
  data.events = [done, { ...done, id: "bad", results_url: "javascript:alert(1)" }];
  const { out } = pages(data, { base: "/rya", site: "https://x.example/rya", today: "2026-12-22", builtAt: "2026-12-22T09:00:00" });
  for (const p of ["/events/done/index.html", `/${c.state_slug}/c/${c.slug}/index.html`, `/${c.state_slug}/c/${c.slug}/events/index.html`]) assert.match(out[p], /href="https:\/\/mysailingresults\.com\/results\/1" target="_blank" rel="noopener"/, p);
  assert.ok(!Object.values(out).some((h) => typeof h === "string" && h.includes("javascript:alert")));
});
test("a club chooses its theme, its sections and their order, and its pages", async () => {
  const { pages } = await import("../scripts/lib/pages.mjs"), data = JSON.parse(await readFile(root + "data/preview.json", "utf8"));
  const c = data.clubs.find((x) => x.slug === "smmc"), site = data.sites.find((x) => x.club_id === c.id), path = `/${c.state_slug}/c/${c.slug}/`;
  const make = (more) => { Object.assign(site.published, more); return pages(data, { base: "/rya", site: "https://x.example/rya", today: "2026-12-22", builtAt: "2026-12-22T09:00:00" }).out; };
  const heads = (h) => [...h.matchAll(/<h2>([^<]+)/g)].map(([, t]) => t);
  let out = make({ mode: "full" });
  assert.match(out[`${path}index.html`], /<body class="clubsite" data-theme="harbour" data-appearance="dark" data-font="kedebideri"/, "a club that has not chosen keeps the standard look");
  assert.deepEqual(heads(out[`${path}index.html`]), ["Next on the water", "Membership"]);
  out = make({ theme: "clubhouse", appearance: "light", font: "serif", home_sections: ["venue", "events"], pages: ["about"] });
  assert.match(out[`${path}index.html`], /data-theme="clubhouse" data-appearance="light" data-font="serif"/);
  assert.deepEqual(heads(out[`${path}index.html`]), ["Where we sail", "Next on the water"]);
  assert.ok(out[`${path}about/index.html`]); assert.ok(!out[`${path}events/index.html`] && !out[`${path}join/index.html`]);
  // A page that is off has no links to it. The privacy link stays on every page.
  for (const [p, h] of Object.entries(out)) if (p.startsWith(path)) { assert.ok(!h.includes(`href="/rya${path}events/"`) && !h.includes(`href="/rya${path}join/"`), p); assert.match(h, /href="\/rya\/privacy\/"/); }
  assert.ok(!out["/index.html"].includes(`data-theme="clubhouse"`), "national pages keep their own look");
});
test("a State's colours are on its pages and events, and at clubs that have not picked their own", async () => {
  const { pages } = await import("../scripts/lib/pages.mjs"), data = JSON.parse(await readFile(root + "data/preview.json", "utf8")), nsw = data.states.find((x) => x.slug === "nsw"), c = data.clubs.find((x) => x.slug === "smmc"), site = data.sites.find((x) => x.club_id === c.id).published;
  const make = () => pages(data, { base: "/rya", site: "https://x.example/rya", today: "2026-12-22", builtAt: "2026-12-22T09:00:00" }).out, tag = (h) => h.match(/<body[^>]*>/)[0], smmc = `/nsw/c/smmc/index.html`;
  data.looks = []; let out = make(); assert.equal(tag(out["/nsw/index.html"]), "<body>", "with no colours a State keeps the standard look"); assert.match(tag(out[smmc]), /--brand:#0f3550/);
  data.looks = [{ org_id: nsw.id, type: "state", published: { appearance: "light", font: "saira", brand_colour: "#73182c", accent_colour: "#f5b82e" } }]; site.mode = "full"; out = make();
  const other = data.clubs.find((x) => x.state_slug === "nsw" && x.id !== c.id), e = data.events.find((x) => x.tier === "state" && x.state_slug === "nsw"), big = data.events.find((x) => x.tier === "national" && !x.state_slug);
  for (const p of ["/nsw/index.html", "/nsw/clubs/index.html", "/nsw/events/index.html", `/nsw/c/${other.slug}/index.html`, `/events/${e.id}/index.html`]) assert.match(tag(out[p]), /class="clubsite statesite" data-theme="harbour" data-appearance="light" data-font="saira" style="[^"]*--brand:#73182c/, p);
  assert.match(tag(out[smmc]), /class="clubsite" [^>]*data-appearance="dark" data-font="kedebideri" style="[^"]*--brand:#73182c/, "a club takes the two colours, and keeps the rest of its look");
  Object.assign(site, { state_colours: false, brand_colour: "#006400" }); assert.match(tag(make()[smmc]), /--brand:#006400/, "a club that has picked its own keeps them");
  for (const p of ["/index.html", "/wa/index.html", "/clubs/index.html", ...(big ? [`/events/${big.id}/index.html`] : [])]) assert.equal(tag(out[p]), "<body>", p);
  data.looks.push({ org_id: "arya", type: "national", published: { appearance: "dark", font: "saira", brand_colour: "#00843d", accent_colour: "#ffcd00" } }); out = make();
  for (const p of ["/index.html", "/events/index.html", "/clubs/index.html", "/help/index.html", "/404.html", ...(big ? [`/events/${big.id}/index.html`] : [])]) assert.match(tag(out[p]), /class="clubsite statesite" [^>]*--brand:#00843d/, `${p} is ARYA's`);
  assert.match(tag(out["/nsw/index.html"]), /--brand:#73182c/); assert.equal(tag(out["/wa/index.html"]), "<body>", "a State with no colours does not take ARYA's");
});
test("a club that ticks wind and weather shows its forecast, once there is one", async () => {
  const { pages } = await import("../scripts/lib/pages.mjs"), data = JSON.parse(await readFile(root + "data/preview.json", "utf8")), c = data.clubs.find((x) => x.slug === "smmc"), site = data.sites.find((x) => x.club_id === c.id);
  const home = () => pages(data, { base: "/rya", site: "https://x.example/rya", today: "2026-12-22", builtAt: "2026-12-22T09:00:00" }).out[`/${c.state_slug}/c/${c.slug}/index.html`];
  const row = { day: "Sat 26 Dec", hours: "2 pm to 4 pm", until: "2026-12-26T05:00:00.000Z", place: "Norwest Lake", events: [{ id: "e1", name: "Pat <b>Cup</b>" }], wind: "8 to 12 kn", from: "SE", deg: 135, gust: 18, rain: 0, temp: 24, sky: "Cloudy" };
  Object.assign(site.published, { mode: "full", home_sections: ["weather", "events"] }); assert.ok(!home().includes("Wind and weather"), "nothing shows without a forecast");
  data.weather = { [c.id]: { updated: "2026-12-24T01:00:00.000Z", updated_text: "Thu 24 Dec, 12:00 pm", racing: true, days: [row, { ...row, events: [], wind: "Calm", from: null, deg: null, gust: null, rain: null, temp: null, sky: null }] } };
  const out = home(); assert.match(out, /8 to 12 kn<\/strong> <span>From the SE, gusts to 18 kn/); assert.match(out, /rotate\(315deg\)/); assert.match(out, /Cloudy, 0% chance of rain, 24°C/); assert.match(out, /href="\/rya\/events\/e1\/">Pat &lt;b&gt;Cup/); assert.match(out, /href="https:\/\/open-meteo\.com\/"/);
  assert.ok(!/undefined|null|NaN/.test(out.match(/<section class="weather"[\s\S]*?<\/section>/)[0]));
  site.published.home_sections = ["weather", "officials"]; data.weather = {}; data.officials = []; assert.ok(!home().includes("Visitors do not see"), "the live site leaves out a section with nothing in it");
  const seen = pages(data, { base: "/rya", site: "https://x.example/rya", today: "2026-12-22", builtAt: "2026-12-22T09:00:00", empty: { weather: "Why <b>", officials: "Add them." } }).out[`/${c.state_slug}/c/${c.slug}/index.html`]; assert.match(seen, /<section data-section="weather"><h2>Wind and weather<\/h2><p class="empty">Visitors do not see this section yet\. Why &lt;b&gt;/);
  site.published.home_sections = ["events"]; assert.ok(!home().includes("Wind and weather"), "a club that did not tick it has none");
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

test("an inactive club has no page, and its results stay without a link to it", async () => {
  const { pages } = await import("../scripts/lib/pages.mjs"), data = JSON.parse(await readFile(root + "data/preview.json", "utf8")), c = data.clubs.find((x) => x.slug === "smmc");
  const e = { ...data.events[0], id: "gone", host_id: c.id, host_name: c.name, host_slug: c.slug, host_type: "club", state_slug: c.state_slug, tier: "club", start_date: "2026-12-06", end_date: "2026-12-06" };
  data.clubs = data.clubs.filter((x) => x !== c); data.events = [...data.events.filter((x) => x.host_id !== c.id), e]; data.results = [{ id: "s1", event_id: "gone", version: 1, status: "published", published_at: "2026-12-07T22:00:00Z", format: "Scratch", system: "low", races: [] }];
  const { out } = pages(data, { base: "/rya", site: "https://x.example/rya", today: "2026-12-22", builtAt: "2026-12-22T09:00:00" });
  assert.ok(out["/events/gone/results/index.html"]); assert.match(out["/events/gone/index.html"], new RegExp(`<dt>Host</dt><dd>${c.name}</dd>`)); assert.ok(!Object.values(out).some((p) => String(p).includes("/nsw/c/smmc/")));
});

test("results and series have their own pages, with names as the database gives them", async () => {
  const { pages } = await import("../scripts/lib/pages.mjs"), data = JSON.parse(await readFile(root + "data/preview.json", "utf8")), c = data.clubs.find((x) => x.slug === "smmc"), e = data.events.find((x) => x.host_id === c.id) ?? Object.assign(data.events.find((x) => x.tier !== "club"), { host_id: c.id, host_type: "club", host_slug: "smmc" });
  const line = (id, rank, name, scores, more) => ({ id, set_id: "s1", fleet: "", rank, sail_no: String(rank * 11), name, class: "IOM", club: null, gross: 7.5, nett: 4, scores, ...more });
  const result = { id: "s1", event_id: e.id, version: 1, status: "provisional", posted_at: "2026-12-20T22:00:00Z", protest_until: "2026-12-23T00:00:00Z", format: "Scratch", system: "low", races: [{ no: 1, fleet: "", counted: true }, { no: 2, fleet: "", counted: true }, { no: 3, fleet: "", counted: false }], report: "Windy <b>day</b>\nGood" };
  data.results = [result]; data.resultLines = [line("a", 1, "Pat <i>E</i>", { 1: { points: 1 }, 2: { points: 3.5, dropped: true } }), line("b", 2, "Name withheld", { 1: { points: 4, code: "DNF" } })];
  const make = () => pages(data, { base: "/rya", site: "https://x.example/rya", today: "2026-12-22", builtAt: "2026-12-22T09:00:00" }).out, at = `/events/${e.id}/results/index.html`;
  let out = make(); assert.match(out[`/events/${e.id}/index.html`], new RegExp(`href="/rya/events/${e.id}/results/"`)); assert.match(out[at], /Provisional\.<\/strong> These results can still change\. Protests can be lodged until/);
  assert.match(out[at], /Pat &lt;i&gt;E/); assert.match(out[at], /<td>1<\/td><td><s>3\.5<\/s><\/td>/); assert.match(out[at], /<td>4 DNF<\/td><td>DNC<\/td>/); assert.match(out[at], /Race 3 does not count/); assert.match(out[at], /Windy &lt;b&gt;/);
  Object.assign(result, { status: "published", published_at: "2026-12-21T22:00:00Z", reason: "Race 1 rescored", under_appeal: true }); out = make(); assert.ok(!out[at].includes("Provisional")); assert.match(out[at], /Changed Tue 22 December 2026:<\/strong> Race 1 rescored/); assert.match(out[at], /Under appeal/); assert.ok(!out[at].includes("yellow card"));
  data.resultLines[1].scores[1] = { points: 4, code: "DSQ", card: 1 }; out = make(); assert.match(out[at], /<td>4 DSQ Y<\/td>/); assert.match(out[at], /Y is a race where the boat had a yellow card/);
  data.series = [{ id: "r1", org_id: c.id, name: "Club Series", slug: "club-series", season: "2026-27", format: "Scratch", system: "low", min_races: 4, status: "active" }]; data.seriesLines = [{ series_id: "r1", rank: 1, sail_no: "11", name: "Pat E", class: "IOM", gross: 4, nett: 4, sailed: 2, days: [{ event: e.id, nett: 4 }] }];
  out = make(); const s = out["/nsw/c/smmc/results/2026-27/club-series/index.html"]; assert.match(s, /After 1 race day/); assert.match(s, new RegExp(`href="/rya/events/${e.id}/results/"`)); assert.ok(Object.entries(out).some(([k, h]) => k.startsWith("/nsw/c/smmc/") && !k.includes("/results/") && h.includes("/results/2026-27/club-series/")));
  const nsw = data.states.find((x) => x.slug === "nsw"), big = data.events.find((x) => x.tier !== "club" && x.id !== e.id), looked = [{ id: big.id, name: big.name, date: big.end_date, kind: "champ", entries: 9, races: 6, note: null }, { id: e.id, name: e.name, date: e.end_date, kind: "other", entries: 9, races: 6, note: null }, { id: "x", name: "Small <b>", date: e.end_date, kind: "other", entries: 3, races: 6, note: "Fewer than 6 boats" }];
  data.rankings = [{ id: "k1", org_id: nsw.id, level: "state", class: "10R", season: null, best_n: 4, events: looked, computed_at: "2026-12-20T22:00:00Z" }, ...["2025-26", "2026-27"].map((season, i) => ({ id: `k${i + 2}`, org_id: c.id, level: "club", class: "IOM", season, best_n: 8, weighted: i === 1, dnf_last: false, events: [{ id: e.id, name: e.name, date: e.end_date, kind: "club", entries: 20, races: 6, note: null }], computed_at: "2026-12-20T22:00:00Z" }))];
  data.rankingLines = [{ ranking_id: "k1", rank: 1, was: 3, name: "Pat <i>E</i>", club: "Lake", sail_no: "7", total: 5, scores: [{ event: big.id, place: 2, counted: true }, { event: e.id, place: 3, counted: true }] }, { ranking_id: "k1", rank: 2, was: null, name: "Sam F", club: "Lake", sail_no: "8", total: 7, scores: [{ event: big.id, place: null, counted: true }, { event: e.id, place: 9, counted: false }] }, { ranking_id: "k3", rank: 1, was: 1, name: "Pat E", club: "Lake", sail_no: "7", total: 95, scores: [{ event: e.id, place: 2, field: 20, points: 95, counted: true }] }];
  out = make(); const k = out["/nsw/rankings/10r/index.html"]; assert.match(k, /Pat &lt;i&gt;E/); assert.match(k, /Up 2/); assert.match(k, /<td>2<\/td><td>3<\/td><\/tr>/); assert.match(k, /<td>–<\/td><td><s>9<\/s><\/td>/); assert.match(k, /1 event does not count/); assert.match(k, /Small &lt;b&gt;<\/a> <span>Fewer than 6 boats/); assert.match(out["/nsw/index.html"], /href="\/rya\/nsw\/rankings\/10r\/"/);
  const own = "/nsw/c/smmc/rankings/iom/"; assert.match(out[`${own}index.html`], /2026-27[\s\S]*Pat E[\s\S]*<strong>95<\/strong>[\s\S]*<td>95<\/td>/); assert.match(out[`${own}index.html`], /best 8 rounds[^<]*largest round[^<]*highest total is first/); assert.match(out[`${own}index.html`], new RegExp(`href="/rya${own}2025-26/"`)); assert.ok(out[`${own}2025-26/index.html`]); assert.match(out["/nsw/c/smmc/index.html"], new RegExp(`href="/rya${own}"`)); assert.match(out[`${own}index.html`], /href="\/rya\/help\/#rankings"/); assert.match(out["/help/index.html"], /<details id=/);
  Object.assign(result, { status: "withdrawn", reason: "Sailed on the wrong day" }); data.resultLines = []; out = make(); assert.match(out[at], /taken down\. Sailed on the wrong day/); assert.ok(!out[at].includes("<table"));
});
