// Keeps the race day page on the phone, so it opens with no signal. The network comes first, so a new version is used as soon as there is one.
// Only our own files are kept. Results go through the page's own list of things to send.
const KEEP = "race-day-3", FILES = ["./", "raceday.js", "raceday.css", "../portal.css", "../lib.js", "../icons.js", "../icons.svg", "../views/cards.js", "../config.js", "../vendor/supabase.js", "../../assets/site.css", "../../assets/race-day.js", "../../assets/md.js", "../../assets/report.js", "../../assets/icon.svg", "../../assets/theme.js", ...[400, 500, 600, 700].map((w) => `../../assets/fonts/kedebideri-${w}.woff2`), "../../assets/fonts/special-elite.woff2"];
self.addEventListener("install", (e) => e.waitUntil(caches.open(KEEP).then((c) => c.addAll(FILES)).then(() => self.skipWaiting())));
self.addEventListener("activate", (e) => e.waitUntil(caches.keys().then((all) => Promise.all(all.filter((k) => k.startsWith("race-day-") && k !== KEEP).map((k) => caches.delete(k)))).then(() => self.clients.claim())));
self.addEventListener("fetch", (e) => {
  const url = new URL(e.request.url);
  if (e.request.method !== "GET" || url.origin !== location.origin) return;
  e.respondWith((async () => {
    const cache = await caches.open(KEEP), old = await cache.match(e.request, { ignoreSearch: true });
    const fresh = fetch(e.request).then((r) => { if (r.ok) cache.put(e.request, r.clone()); return r; });
    if (!old) return fresh;
    // One bar of signal at the lake is slower than none.
    return Promise.race([fresh, new Promise((done) => setTimeout(() => done(old), 3000))]).catch(() => old);
  })());
});
