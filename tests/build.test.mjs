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
