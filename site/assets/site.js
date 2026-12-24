// Small helpers for the public pages. Everything on the page still reads without this file.
import "./report.js";
const $ = (s, el = document) => el.querySelector(s), $$ = (s, el = document) => [...el.querySelectorAll(s)];
const today = new Date().toLocaleDateString("sv-SE", { timeZone: "Australia/Sydney" });

// The pages are made every hour, so drop anything that has finished since.
for (const el of $$(".ev[data-end], .boat[data-end]")) if (el.dataset.end < today) el.remove();
for (const m of $$(".month")) if (!$(".ev", m)) m.remove();
for (const ul of $$("[data-next]")) $$(".ev", ul).slice(+ul.dataset.next).forEach((li) => li.remove());
// A forecast that is old, or for hours that have passed, is worse than none.
for (const w of $$(".weather")) { $$("[data-until]", w).filter((li) => Date.parse(li.dataset.until) < Date.now()).forEach((li) => li.remove()); if (!$("[data-until]", w) || Date.now() - Date.parse(w.dataset.updated) > 12 * 36e5) w.remove(); }

const caption = $("[data-caption]"), resting = caption?.textContent;
for (const b of $$(".boat")) {
  b.addEventListener("pointerenter", () => { caption.textContent = b.dataset.label; });
  b.addEventListener("pointerleave", () => { caption.textContent = resting; });
}

for (const btn of $$("[data-copy]")) btn.addEventListener("click", async () => {
  const input = $("input", btn.parentElement);
  try { await navigator.clipboard.writeText(input.value); btn.textContent = "Copied"; } catch { input.select(); btn.textContent = "Press Ctrl+C to copy"; }
  setTimeout(() => { btn.textContent = "Copy address"; }, 2500);
});

for (const btn of $$("[data-print]")) { btn.hidden = false; btn.addEventListener("click", () => print()); }

function open() { const d = location.hash && document.getElementById(location.hash.slice(1)); if (d?.tagName === "DETAILS") d.open = true; }
addEventListener("hashchange", open); open();

/** Keeps a form in step with the page address, so a filtered view can be shared or bookmarked. */
function remember(form, apply) {
  const q = new URLSearchParams(location.search);
  for (const el of form.elements) if (el.name) {
    if (el.type === "checkbox") el.checked = q.getAll(el.name).includes(el.value);
    else if (q.has(el.name)) { el.value = q.get(el.name); if (el.tagName === "SELECT" && el.selectedIndex < 0) el.value = ""; }
  }
  const run = () => {
    const now = new URLSearchParams([...new FormData(form)].filter(([, v]) => v));
    history.replaceState(null, "", location.pathname + (now.size ? "?" + now : "") + location.hash);
    apply(new FormData(form));
  };
  form.addEventListener("input", run); form.addEventListener("submit", (e) => e.preventDefault()); run();
}
const say = (n, one, many) => { $("[data-count]").textContent = n === 1 ? `1 ${one}` : `${n} ${many}`; $("[data-none]").hidden = n > 0; };

const events = $("[data-filters]");
if (events) remember(events, (f) => {
  const classes = f.getAll("class"), tier = f.get("tier"), state = f.get("state"), club = f.get("club"), hasClub = !!events.elements.club, shown = [];
  for (const li of $$(".month .ev")) {
    const d = li.dataset, mine = d.classes.split(" ");
    const ok = (!classes.length || classes.some((c) => mine.includes(c))) && (!state || d.state === state || d.tier === "national")
      && (hasClub && d.tier === "club" ? (club === "all" || club === d.host) : !tier || d.tier === tier);
    li.hidden = !ok; if (ok) shown.push(li);
  }
  for (const m of $$(".month")) m.hidden = !$(".ev:not([hidden])", m);
  say(shown.length, "event", "events");
  const grid = f.get("view") === "grid", box = $("[data-grid]");
  $("[data-list]").hidden = grid; box.hidden = !grid; box.replaceChildren(...(grid ? months(shown) : []));
});

function months(rows) {
  const at = (d) => new Date(d + "T00:00:00Z"), iso = (d) => d.toISOString().slice(0, 10), el = (t, text, p) => Object.assign(document.createElement(t), text == null ? {} : { textContent: text }, p);
  const days = new Map();
  for (const li of rows) for (let d = at(li.dataset.start); iso(d) <= li.dataset.end; d = new Date(+d + 864e5)) days.set(iso(d), [...(days.get(iso(d)) ?? []), li]);
  return [...new Set([...days.keys()].map((d) => d.slice(0, 7)))].sort().map((ym) => {
    const first = at(ym + "-01"), t = el("table", null, { className: "monthgrid" });
    t.append(el("caption", first.toLocaleDateString("en-AU", { month: "long", year: "numeric", timeZone: "UTC" })));
    const h = t.createTHead().insertRow(); for (const n of ["Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"]) h.append(el("th", n, { scope: "col" }));
    const body = t.createTBody();
    for (let d = new Date(+first - ((first.getUTCDay() + 6) % 7) * 864e5); iso(d).slice(0, 7) <= ym;) {
      const tr = body.insertRow();
      for (let i = 0; i < 7; i++, d = new Date(+d + 864e5)) {
        const td = tr.insertCell(); if (iso(d).slice(0, 7) !== ym) { td.className = "out"; continue; }
        td.append(String(d.getUTCDate()));
        for (const li of days.get(iso(d)) ?? []) td.append(el("a", $("strong", li).textContent, { href: $("a", li).href, className: li.classList.contains("off") ? "off" : "" }));
      }
    }
    return t;
  });
}

const clubs = $("[data-clubs]");
if (clubs) remember(clubs, (f) => {
  const words = (f.get("q") ?? "").toLowerCase().split(/\s+/).filter(Boolean), cls = f.get("class"), state = f.get("state"); let n = 0;
  for (const li of $$(".clubs > li")) {
    const ok = words.every((w) => li.dataset.name.includes(w)) && (!cls || li.dataset.classes.split(" ").includes(cls)) && (!state || li.dataset.state === state);
    li.hidden = !ok; if (ok) n++;
  }
  say(n, "club", "clubs");
});
