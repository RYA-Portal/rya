// Builds the public site and the Portal into dist/.
//   SUPABASE_URL, SUPABASE_ANON_KEY  read live data; without them the saved preview copy is used
//   BASE_PATH                        where the site sits, such as /rya
//   SITE_ORIGIN                      such as https://example.org
import { cp, mkdir, readFile, rm, writeFile } from "node:fs/promises";
import { dirname } from "node:path";
import { load } from "./lib/load.mjs";
import { pages } from "./lib/pages.mjs";
import { ics, addDays } from "./lib/ics.mjs";
import { weather } from "./lib/weather.mjs";

const env = process.env, root = new URL("..", import.meta.url);
const api = env.SUPABASE_URL || null, key = env.SUPABASE_ANON_KEY || null;
if (!!api !== !!key) throw new Error("Set both SUPABASE_URL and SUPABASE_ANON_KEY, or neither.");
if (key && (key.startsWith("sb_secret_") || (key.split(".")[1] && JSON.parse(Buffer.from(key.split(".")[1], "base64url")).role === "service_role"))) throw new Error("SUPABASE_ANON_KEY holds a secret key. Use the public (anon or publishable) key.");
const data = await load({ api, key });
const now = new Date().toLocaleString("sv-SE", { timeZone: "Australia/Sydney" }).replace(" ", "T");
const cfg = {
  base: (env.BASE_PATH ?? "").replace(/\/$/, ""), origin: (env.SITE_ORIGIN ?? "http://127.0.0.1:3000").replace(/\/$/, ""),
  api, preview: data.source === "preview", copied: data.asOf.slice(0, 10), today: env.TODAY || now.slice(0, 10), builtAt: now, version: Date.now().toString(36),
};
const dist = new URL("dist/", root);
await rm(dist, { recursive: true, force: true });
const write = async (path, body) => { const f = new URL("." + path, dist); await mkdir(dirname(f.pathname), { recursive: true }); await writeFile(f, body); };

data.weather = cfg.preview ? {} : await weather(data);
const { out, clubPath } = pages(data, cfg);
const url = (e) => `${cfg.origin}${cfg.base}/events/${e.id}/`;
const from = addDays(cfg.today, -90), recent = data.events.filter((e) => e.end_date >= from), big = recent.filter((e) => e.tier !== "club");
const cal = (path, name, list) => { out[path] = ics(list, { name, url }); };
cal("/events.ics", "Radio Sailing Australia", big);
for (const c of data.classes) cal(`/classes/${c.slug}.ics`, `Radio sailing: ${c.name}`, big.filter((e) => e.classes.includes(c.code)));
for (const s of data.states) {
  const list = big.filter((e) => e.tier === "national" || e.state_slug === s.slug);
  cal(`/${s.slug}/events.ics`, `Radio Sailing ${s.short_name}`, list);
  for (const c of data.classes) cal(`/${s.slug}/classes/${c.slug}.ics`, `${s.short_name}: ${c.name}`, list.filter((e) => e.classes.includes(c.code)));
}
const slim = (e) => ({ name: e.name, start: e.start_date, end: e.end_date, time: e.start_time?.slice(0, 5) ?? null, venue: e.venue_label, classes: e.classes, status: e.status, url: url(e) });
for (const c of data.clubs) {
  const own = recent.filter((e) => e.host_id === c.id);
  cal(`${clubPath(c)}events.ics`, c.name, own);
  const near = big.filter((e) => (e.tier === "national" || e.state_slug === c.state_slug) && (!c.classes.length || e.classes.some((k) => c.classes.includes(k))));
  if (data.weather[c.id]) out[`${clubPath(c)}weather.json`] = JSON.stringify(data.weather[c.id]);
  out[`${clubPath(c)}events.json`] = JSON.stringify({ club: own.map(slim), state: near.map(slim) });
}
for (const e of data.events) cal(`/events/${e.id}/event.ics`, e.name, [e]);
// The host's answers and the calendar's facts. With the standard template they make the Notice of Race.
for (const n of data.nors ?? []) if (out[`/events/${n.event_id}/nor/index.html`]) out[`/events/${n.event_id}/nor/nor.json`] = JSON.stringify({ event: url({ id: n.event_id }), version: n.version, published_at: n.published_at, changed: n.changed, facts: n.facts, answers: n.details }, null, 1);

await cp(new URL("site/", root), dist, { recursive: true });
await cp(new URL("docs/openapi.yaml", root), new URL("help/openapi.yaml", dist));
await cp(new URL("node_modules/@supabase/supabase-js/dist/umd/supabase.js", root), new URL("portal/vendor/supabase.js", dist));
// The Portal previews a club's pages with the same templates that make them here.
for (const f of ["pages", "html", "ics"]) await write(`/portal/page/${f}.js`, (await readFile(new URL(`scripts/lib/${f}.mjs`, root), "utf8")).replaceAll("../../site/assets/", "../../assets/").replaceAll('.mjs"', '.js"'));
for (const page of ["/portal/index.html", "/portal/raceday/index.html"]) await write(page, (await readFile(new URL("." + page, dist), "utf8")).replace(" %API%", api ? ` ${new URL(api).origin}` : ""));
await write("/portal/config.js", `window.RYA = ${JSON.stringify({ url: api, key, base: cfg.base })};\n`);
await write("/embed/clubs.json", JSON.stringify(Object.fromEntries(data.clubs.map((c) => [c.slug, clubPath(c)]))));
// When this copy of the site read the database. The Portal uses it to say if a club's changes are on the live site.
await write("/built.json", JSON.stringify({ at: data.asOf }));
await write("/.nojekyll", "");
await write("/robots.txt", cfg.preview ? "User-agent: *\nDisallow: /\n" : "User-agent: *\nDisallow: /portal/\n");
const all = Object.entries(out);
for (let i = 0; i < all.length; i += 200) await Promise.all(all.slice(i, i + 200).map(([p, b]) => write(p, b)));
console.log(`Built ${all.length} files from ${cfg.preview ? "the preview copy" : "live data"}.`);
