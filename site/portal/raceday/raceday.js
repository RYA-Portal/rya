// Race day: record races at the water's edge. Built for a phone in the sun, with a signal that comes and goes.
// Every race goes on a list on this phone first, then to the database, which has the final say and works out the scores.
import { db, h, run, toast, modal, form, action, problem, confirmBox, dates, badge, AppError, base } from "../lib.js";
import { cardForm, cardTable } from "../views/cards.js";
import { clock, overlay, specOf, starts } from "../../assets/race-day.js";

const main = document.getElementById("main"), sync = document.getElementById("sync");
const CODES = [["DNF", "Did not finish"], ["DNS", "Did not start"], ["RET", "Retired"], ["DSQ", "Disqualified"], ["DUTY", "Race officer"]], KEEPS_PLACE = ["SCP", "ZFP", "DPI"];
const store = { get: (k) => { try { return JSON.parse(localStorage.getItem(`raceday:${k}`)); } catch { return null; } }, set: (k, v) => { try { v == null ? localStorage.removeItem(`raceday:${k}`) : localStorage.setItem(`raceday:${k}`, JSON.stringify(v)); } catch { toast("This phone is out of space. Keep the page open."); } } };
/** A call that gives up, so a weak signal does not hold the page. */
const call = (name, args) => run(db.rpc(name, args).abortSignal(AbortSignal.timeout(15000)));
/** The database never saw it, or was not able to look: try again later. A refusal has a code of its own. */
const lost = (e) => !/^(22|23|42|P0)/.test(e.cause?.code ?? "") && !(e instanceof TypeError);

let id = null, day = null, queue = [], cardQueue = [], tab = "race", fleet = "", work = null, code = null, helms = null, formats = [], format = "", picked = null, sending = false, practice = false;
const races = () => overlay(day, queue), boat = (x) => day.entries.find((e) => e.id === x), boats = () => day.entries.filter((e) => e.fleet === fleet);
const nextNo = () => Math.max(0, ...races().filter((r) => r.fleet === fleet).map((r) => r.no)) + 1;
const btn = (label, onclick, props = {}) => h("button", { type: "button", class: "btn", onclick, ...props }, label);
const pts = (n) => (n == null ? "" : String(Number(n)));

// ------------------------------------------------------------ the race on the screen
const workKey = (no) => `work:${id}:${fleet}:${no}`;
function open(no, insert = false) {
  const r = !insert && races().find((x) => x.fleet === fleet && x.no === no), saved = !practice && !insert && store.get(workKey(no)), version = r?.version ?? 0;
  code = null;
  if (saved && saved.version === version) { work = saved; return; }
  const placed = (r?.results ?? []).filter((x) => x.place && (!x.code || KEEPS_PLACE.includes(x.code) || x.code === "RDG")).sort((a, b) => a.place - b.place), rest = (r?.results ?? []).filter((x) => !placed.includes(x));
  work = { no, version, insert, type: r?.type ?? specOf(day.set?.format, no).type, started: !!r, order: placed.map((x) => x.entry), codes: Object.fromEntries(rest.map((x) => [x.entry, x.code])),
    extra: Object.fromEntries((r?.results ?? []).filter((x) => x.given != null || (x.place && x.code)).map((x) => [x.entry, { code: x.code, points: x.given, pct: x.pct }])), adjust: Object.fromEntries((r?.results ?? []).filter((x) => x.adjust).map((x) => [x.entry, x.adjust])) };
}
const keepWork = () => { if (!practice) store.set(workKey(work.no), work); draw(); };
const left = () => boats().filter((e) => !work.order.includes(e.id) && !work.codes[e.id]);
function place(e) { if (code) { work.codes[e.id] = code; code = null; } else work.order.push(e.id); navigator.vibrate?.(15); keepWork(); }
const undo = (x) => { work.order = work.order.filter((y) => y !== x); delete work.codes[x]; delete work.extra[x]; keepWork(); };
const up = (i) => { [work.order[i - 1], work.order[i]] = [work.order[i], work.order[i - 1]]; keepWork(); };
function save(more = {}) {
  const extra = (x) => ({ ...(work.extra[x]?.code && { code: work.extra[x].code }), ...(work.extra[x]?.points != null && { points: work.extra[x].points }), ...(work.extra[x]?.pct != null && { pct: work.extra[x].pct }), ...(work.adjust[x] && { adjust: work.adjust[x] }) });
  const results = more.status === "abandoned" ? [] : [...work.order.map((x, i) => ({ entry: x, place: i + 1, ...extra(x) })), ...Object.entries(work.codes).map(([x, c]) => ({ entry: x, ...extra(x), code: c }))];
  const body = { fleet, type: work.type, ...(work.insert && { insert: true }), results, ...more }, item = { no: work.no, fleet, version: work.version, body };
  store.set(workKey(work.no), null);
  if (practice) { const r = overlay(day, [item]); day.races = r.map(({ waiting, ...x }) => ({ ...x, version: 1 })); }
  else {
    // A race that has not gone yet is sent once, as it is now.
    const at = queue.findIndex((q) => q.no === item.no && q.fleet === fleet && !item.body.insert);
    if (at >= 0) queue[at] = { ...item, version: queue[at].version, body: { ...body, ...(queue[at].body.insert && { insert: true }) } }; else queue.push(item);
    store.set(`queue:${id}`, queue);
  }
  toast(`Race ${work.no} ${more.status === "abandoned" ? "is abandoned" : practice ? "recorded" : "saved"}`); open(nextNo()); draw(); scrollTo(0, 0); send();
}
/** Boats that nobody has placed: they did not finish, or they were not there. */
function finish() {
  const rest = left(); if (!work.order.length && !Object.keys(work.codes).length) return toast("Tap the boats as they finish");
  if (!rest.length) return save();
  const box = modal(`${rest.length === 1 ? "1 boat has" : `${rest.length} boats have`} no place`, h("div", null, h("p", null, rest.map((e) => `${e.sail_no} ${e.helm}`).join(", ")), h("p", { class: "actions" },
    btn("They did not finish", () => { for (const e of rest) work.codes[e.id] = "DNF"; box.close(); save(); }, { class: "btn primary" }), btn("They did not start", () => { for (const e of rest) work.codes[e.id] = "DNS"; box.close(); save(); }), btn("They were not there", () => { box.close(); save(); })), h("p", null, h("small", null, "A boat that was not there scores as absent."))));
}
function options() {
  const r = races().find((x) => x.fleet === fleet && x.no === work.no), box = modal(`Race ${work.no}`, h("div", null,
    h("p", { class: "actions" }, ["scratch", "handicap"].map((t) => btn(t === "scratch" ? "Scratch" : "Handicap", () => { work.type = t; box.close(); keepWork(); }, { "aria-pressed": String(work.type === t) }))),
    h("p", { class: "actions" }, btn("Abandon this race", async () => { if (await confirmBox(`Abandon race ${work.no}? It keeps its number and has no scores.`, "Abandon")) { box.close(); save({ status: "abandoned" }); } }),
      r && day.officer && !practice && !queue.length && btn(`Add a race before race ${work.no}`, () => { box.close(); open(work.no, true); draw(); }),
      r && day.officer && !practice && !queue.length && action("Delete this race", async () => { const x = await call("race_day_delete", { p_event_id: id, p_no: work.no, p_version: r.version, p_fleet: fleet }); box.close(); if (x.stale) toast("Someone has just changed this race. Look at it again"); store.set(workKey(work.no), null); take(x); open(Math.min(work.no, nextNo())); draw(); }, { confirm: `Delete race ${work.no}? The races after it move down a number.` })),
    queue.length > 0 && day.officer && h("p", null, h("small", null, "Races can be added in between or deleted once everything is sent."))));
}

// ------------------------------------------------------------ cards
/** On this phone first, like a race. The id is made here, so a card that is sent twice is there once. */
function giveCard(card) {
  const box = modal(card.id ? "Change the card" : "Give a card", cardForm(day.entries, card, (v, b) => {
    cardQueue.push({ ...v, ...(card.id ? { id: card.id } : { id: crypto.randomUUID(), new: true, given_at: new Date().toISOString() }), sail_no: b.sail_no }); store.set(`cards:${id}`, cardQueue);
    box.close(); toast("Card saved"); draw(); send();
  }));
}
function cards() {
  const waiting = cardQueue.map((c) => ({ ...c, waiting: true, status: "issued" })), list = [...(day.cards ?? []).filter((c) => !cardQueue.some((q) => q.id === c.id)), ...waiting];
  if (!day.set) return h("p", { class: "empty" }, "The boats are not chosen yet, or the results are posted. Then cards are in the Portal, under Results.");
  return [h("p", { class: "actions" }, btn("Give a card", () => giveCard({ race: work?.no ?? nextNo() }), { class: "btn primary" })), cardTable(list, (c) => ["issued", "contested"].includes(c.status) && btn("Change", () => giveCard(c))), h("p", null, h("small", null, "The scores follow the cards. To contest a card or take it back, open the event in the Portal, under Results."))];
}

// ------------------------------------------------------------ sending
const toSend = () => queue.length + cardQueue.length;
function take(x) { const { stale, ...d } = x; day = d; store.set(`day:${id}`, { at: Date.now(), day }); }
async function send() {
  if (practice || sending) return; sending = true; const from = id;
  try {
    while (queue.length && id === from) {
      const q = queue[0]; status("Sending");
      let x;
      try { x = await call("race_day_save", { p_event_id: id, p_no: q.no, p_version: q.version, p: q.body }); }
      catch (e) { if (lost(e)) break; done(q); modal(`Race ${q.no} was not saved`, h("div", null, problem(e), h("p", null, "Open the race and record it again."))); continue; }
      if (id !== from) return;
      if (queue[0] !== q) { if (!x.stale && queue[0]?.no === q.no) queue[0].version = x.races.find((r) => r.no === q.no && r.fleet === q.fleet)?.version ?? 0; take(x); continue; }   // changed again while it was on its way
      done(q); take(x); if (x.stale) clash(q);
      if (work && !store.get(workKey(work.no))) open(work.no, work.insert);
    }
    let sent = false;
    while (!queue.length && cardQueue.length && id === from) {
      const c = cardQueue[0]; status("Sending");
      try { await call("save_card", { p_event_id: id, p: c }); sent = true; }
      catch (e) { if (lost(e)) break; modal(`The card for ${c.helm} was not saved`, problem(e)); }
      if (id !== from) return;
      cardQueue = cardQueue.filter((x) => x !== c); store.set(`cards:${id}`, cardQueue.length ? cardQueue : null);
    }
    if (sent && !queue.length) try { const x = await call("race_day", { p_event_id: id }); if (id === from && !queue.length) take(x); } catch (e) { if (!lost(e)) throw e; }   // the new scores
  } finally { sending = false; }
  draw();
}
const done = (q) => { queue = queue.filter((x) => x !== q); store.set(`queue:${id}`, queue.length ? queue : null); };
/** Two people recorded the same race. */
function clash(q) {
  const now = day.races.find((r) => r.no === q.no && r.fleet === q.fleet), show = (list) => h("ol", null, list.filter((x) => x.place).sort((a, b) => a.place - b.place).map((x) => h("li", null, `${boat(x.entry)?.sail_no ?? ""} ${boat(x.entry)?.helm ?? ""}`)), list.filter((x) => !x.place).map((x) => h("li", { class: "code" }, `${boat(x.entry)?.sail_no ?? ""}: ${x.code}`)));
  const box = modal(`Race ${q.no} has been saved by someone else`, h("div", null, h("div", { class: "two" }, h("div", null, h("h3", null, "Theirs"), now ? show(now.results) : h("p", null, "The race is no longer there.")), h("div", null, h("h3", null, "Yours"), show(q.body.results))),
    h("p", { class: "actions" }, btn("Keep theirs", () => { box.close(); }, { class: "btn primary" }), btn("Use mine", () => { box.close(); const { insert, ...body } = q.body; queue.push({ ...q, no: now ? q.no : nextNo(), version: now?.version ?? 0, body }); store.set(`queue:${id}`, queue); send(); }))));
}
async function pull() {
  if (!id || practice || document.hidden || sending) return;
  if (toSend()) return send();
  const from = id;
  try { const x = await call("race_day", { p_event_id: id, p_race: tab === "race" && work ? work.no : null }); if (id !== from || sending || queue.length) return; const same = JSON.stringify(x) === JSON.stringify(day); offline = false; take(x); if (!same) { if (work && !store.get(workKey(work.no)) && !work.order.length && !Object.keys(work.codes).length) { const max = nextNo(); open(work.no > max || (work.version === 0 && races().some((r) => r.fleet === fleet && r.no === work.no)) ? max : work.no, work.insert); } draw(); } else status(); }
  catch (e) { if (!lost(e)) { id = null; return main.replaceChildren(h("h1", null, "This race day is closed"), problem(e), h("p", null, h("a", { class: "btn", href: "#/" }, "All race days"))); } offline = true; status(); }
}
let offline = false;
function status(text) { sync.textContent = practice ? "Nothing is saved" : toSend() ? (text ?? `${[[queue.length, "race"], [cardQueue.length, "card"]].filter(([n]) => n).map(([n, t]) => `${n} ${t}${n === 1 ? "" : "s"}`).join(" and ")} to send. No signal`) : !id ? "" : offline ? "No signal. Go on, it is kept here" : "All sent"; sync.className = toSend() || offline ? "wait" : ""; }

// ------------------------------------------------------------ the screen
function draw() {
  if (!day || document.querySelector("dialog input:focus, #main .form :focus")) return status();
  const focus = document.activeElement?.dataset?.k, at = main.querySelector(".tiles")?.scrollTop, fleets = [...new Set(day.entries.map((e) => e.fleet))].sort();
  if (!fleets.includes(fleet)) fleet = fleets[0] ?? "";
  if (!day.set && day.officer && !practice) tab = "entries";
  const records = day.officer || day.sails !== false; if (!records && !["cards", "results"].includes(tab)) tab = "cards";
  const tabs = [day.officer && !practice && ["entries", "Entries"], day.set && records && ["race", "Race"], day.set && day.give && ["cards", "Cards"], day.set && ["results", "Results"]].filter(Boolean);
  main.replaceChildren(...[h("div", { class: "dayhead" }, h("h1", null, day.event.name), h("a", { href: "#/" }, "All race days")), tabs.length > 1 && h("nav", { class: "tabs", "aria-label": "Race day" }, tabs.map(([k, t]) => h("button", { type: "button", "data-k": k, "aria-current": tab === k && "page", onclick: () => { tab = k; code = null; picked = null; draw(); } }, t))),
    tab !== "entries" && fleets.length > 1 && h("p", { class: "actions" }, fleets.map((f) => btn(f || "Main fleet", () => { fleet = f; open(nextNo()); draw(); }, { "aria-pressed": String(f === fleet) }))),
    !day.set && !day.officer ? h("p", { class: "empty" }, "The race officer has not chosen the boats yet, or these results are posted.") : { entries, race, cards, results }[tab]()].flat(9).filter(Boolean));
  if (focus) main.querySelector(`[data-k="${focus}"]`)?.focus({ preventScroll: true });
  if (at) { const t = main.querySelector(".tiles"); if (t) t.scrollTop = at; }
  status();
}
function race() {
  if (!work) open(nextNo());
  const list = races().filter((r) => r.fleet === fleet), saved = list.find((r) => r.no === work.no && !work.insert), others = day.others ?? [];
  if (boats().length < 1) return h("p", { class: "empty" }, "Choose the boats under Entries first.");
  const strip = h("nav", { class: "strip", "aria-label": "Races" }, list.map((r) => h("button", { type: "button", "data-k": `r${r.no}`, "aria-current": !work.insert && r.no === work.no && "true", onclick: () => { open(r.no); draw(); } }, `R${r.no}`, h("span", { class: "sr" }, r.status === "abandoned" ? " abandoned" : " recorded"), r.waiting && h("small", null, " to send"))), h("button", { type: "button", "data-k": "new", "aria-current": !saved && !work.insert && "true", onclick: () => { open(nextNo()); draw(); } }, `R${nextNo()}`, h("small", null, " next")));
  const head = [strip, others.length > 0 && h("p", { class: "others" }, others.map((o) => `${o.name} is recording race ${o.race}. `)), h("div", { class: "racehead" }, h("h2", null, work.insert ? `New race ${work.no}` : `Race ${work.no}`, " ", badge(work.type === "handicap" ? "Handicap" : "Scratch")), btn("More", options, { "data-k": "more" })), boats().length < (day.set?.format?.min_boats ?? 4) && h("p", { class: "notice" }, `A race needs ${day.set?.format?.min_boats ?? 4} boats to count.`)];
  if (saved?.status === "abandoned" && !work.order.length) return [head, h("p", { class: "notice" }, "Abandoned. Record places to bring it back.") , capture()];
  return [head, work.type === "handicap" && !work.started ? sheet() : capture()];
}
/** Who starts when. */
function sheet() {
  const rows = starts(day, races(), fleet, work.no, work.adjust);
  return [h("p", null, "The boat at the top starts first. The others wait."), h("table", { class: "starts" }, h("thead", null, h("tr", null, ["Boat", "Waits", "Last change", day.officer && "Extra seconds"].filter(Boolean).map((t) => h("th", { scope: "col" }, t)))), h("tbody", null, rows.map((x) => h("tr", null, h("th", { scope: "row" }, h("strong", null, x.entry.sail_no), ` ${x.entry.helm}`), h("td", { class: "big" }, x.seconds ? clock(x.seconds) : "First"), h("td", null, x.step > 0 ? `+${x.step}` : String(x.step || "0")),
    day.officer && h("td", null, h("input", { type: "number", step: "1", min: "-600", max: "600", value: work.adjust[x.entry.id] ? String(work.adjust[x.entry.id]) : "", "aria-label": `Extra seconds for ${x.entry.sail_no}, this race only`, onchange: (e) => { const v = Number(e.target.value); if (v) work.adjust[x.entry.id] = v; else delete work.adjust[x.entry.id]; keepWork(); } })))))),
    h("p", { class: "actions" }, btn("Start race", () => { work.started = true; keepWork(); }, { class: "btn primary", "data-k": "start" }))];
}
function capture() {
  const rest = left().sort((a, b) => (a.rank ?? 999) - (b.rank ?? 999) || a.sail_no.localeCompare(b.sail_no, "en", { numeric: true })), all = rest.length === 0;
  const tile = (e) => {
    let timer, held = false; const stop = () => clearTimeout(timer);
    return h("button", { type: "button", class: "tile", "data-k": `t${e.id}`, oncontextmenu: (ev) => ev.preventDefault(), onpointerdown: () => { held = false; timer = setTimeout(() => { held = true; navigator.vibrate?.(40); menu(e); }, 550); }, onpointerup: stop, onpointerleave: stop, onpointercancel: stop, onclick: () => { if (!held) place(e); } }, h("strong", null, e.sail_no), h("span", null, e.helm), e.class && day.event.classes.length !== 1 && h("small", null, e.class));
  };
  const menu = (e) => { const box = modal(`${e.sail_no} ${e.helm}`, h("p", { class: "actions" }, CODES.map(([c, t]) => btn(t, () => { if (c === "DUTY") clearDuty(); work.codes[e.id] = c; code = null; box.close(); keepWork(); })), day.give && btn("Yellow card", () => { box.close(); giveCard({ fleet: e.fleet, helm: e.helm, race: work.no }); }))); };
  return [work.type === "handicap" && h("p", null, btn("See the start times", () => { work.started = false; keepWork(); }, { class: "linkish" })), h("div", { class: "capture" },
    h("section", { "aria-label": "Finished" }, h("h3", null, "Finished"), h("ol", { class: "slots" }, work.order.map((x, i) => h("li", null, h("button", { type: "button", class: "slot", "data-k": `s${x}`, "aria-label": `${i + 1}: ${boat(x)?.sail_no} ${boat(x)?.helm}. Tap to undo`, onclick: () => undo(x) }, h("b", null, String(i + 1)), h("strong", null, boat(x)?.sail_no), h("span", null, boat(x)?.helm)), i > 0 && h("button", { type: "button", class: "up", "data-k": `u${x}`, "aria-label": `Move ${boat(x)?.sail_no} up to ${i}`, onclick: () => up(i) }, "↑")))),
      Object.keys(work.codes).length > 0 && h("ul", { class: "slots" }, Object.entries(work.codes).map(([x, c]) => h("li", null, h("button", { type: "button", class: "slot", "data-k": `s${x}`, "aria-label": `${boat(x)?.sail_no} ${boat(x)?.helm}: ${c}. Tap to undo`, onclick: () => undo(x) }, h("b", null, c === "DUTY" ? "RO" : c), h("strong", null, boat(x)?.sail_no), h("span", null, boat(x)?.helm))))), !work.order.length && !Object.keys(work.codes).length && h("p", { class: "empty" }, "Tap each boat as it crosses the line.")),
    h("section", { "aria-label": "Still racing" }, h("h3", null, all ? "All boats are in" : code ? `Tap the boat: ${CODES.find(([c]) => c === code)[1].toLowerCase()}` : "Still racing"), h("div", { class: "tiles" }, rest.map(tile)))),
    h("div", { class: "bar" }, !all && h("div", { class: "codes", role: "group", "aria-label": "Give the next boat a code" }, CODES.map(([c, t]) => h("button", { type: "button", "data-k": c, "aria-pressed": String(code === c), title: t, onclick: () => { code = code === c ? null : c; if (c === "DUTY") clearDuty(); draw(); } }, c === "DUTY" ? "RO" : c, h("span", { class: "sr" }, `, ${t}`)))), btn(all ? `Save race ${work.no}` : "Finish race", finish, { class: "btn primary", "data-k": "save" }))];
}
const clearDuty = () => { for (const [x, c] of Object.entries(work.codes)) if (c === "DUTY") delete work.codes[x]; };

function results() {
  const list = races().filter((r) => r.fleet === fleet && r.status !== "abandoned"), rows = [...boats()].sort((a, b) => (a.rank ?? 999) - (b.rank ?? 999));
  if (practice) return h("p", { class: "empty" }, "Practice has no scores. On a real race day they show here after each race.");
  if (!list.length) return h("p", { class: "empty" }, "No races yet.");
  const cell = (r, e) => { const x = r.results.find((y) => y.entry === e.id), m = !r.waiting && day.marks?.find((y) => y.entry === e.id && y.race === r.no), k = m?.code ?? x?.code, p = x?.points ?? m?.points, t = !x && !m?.code ? (r.waiting ? "" : "DNC") : [r.waiting || p == null ? x?.place : pts(p), k].filter(Boolean).join(" "); return [x?.dropped ? h("s", null, t) : t, m?.cards > 0 && h("abbr", { title: "Has a card in this race" }, " Y")]; };
  return [queue.length > 0 && h("p", { class: "notice" }, "Some races are not sent yet. The scores are right once they are."), h("div", { class: "sheet", tabindex: "0", role: "region", "aria-label": "Scores today" }, h("table", null, h("thead", null, h("tr", null, ["Place", "Boat", ...list.map((r) => `R${r.no}`), "Nett"].map((t) => h("th", { scope: "col" }, t)))), h("tbody", null, rows.map((e) => h("tr", null, h("td", null, e.rank ? String(e.rank) : ""), h("th", { scope: "row" }, h("strong", null, e.sail_no), ` ${e.helm}`), list.map((r) => h("td", null, cell(r, e))), h("td", null, h("strong", null, pts(e.nett))))))),
    ), list.some((r) => !r.waiting && !r.counted) && h("p", { class: "notice" }, `Races with fewer than ${day.set.format.min_boats} boats do not count.`), h("p", null, h("small", null, `${day.set.format.name}. A score that is crossed out is dropped.`)),
    day.officer && !day.final && h("section", { class: "panel" }, h("h2", null, "Racing over?"), form([{ name: "report", label: "Race report", type: "textarea", rows: 4, max: 4000, wide: true, hint: "Public. You can leave it out." }], { report: day.set.report }, { label: "Show as provisional", submit: async (v) => { if (toSend()) throw new AppError("Wait until everything is sent."); document.activeElement?.blur(); take(await call("race_day_post", { p_event_id: id, p_report: v.report })); picked = null; posted(); } })),
    day.officer && day.final && h("p", { class: "notice" }, "This event has final results already. ", h("a", { href: `../#/org/${day.event.org_id}/results/${id}` }, "Finish this correction in the Portal"), ".")];
}
function posted() {
  main.replaceChildren(h("div", { class: "dayhead" }, h("h1", null, day.event.name), h("a", { href: "#/" }, "All race days")), h("p", { class: "notice" }, day.live.status === "provisional" ? "The results are on the event's page, marked provisional." : "The results are with the State, or final."),
    h("p", { class: "actions" }, day.officer && h("a", { class: "btn primary", href: `../#/org/${day.event.org_id}/results/${id}` }, "Finish them in the Portal"), h("a", { class: "btn", href: `${base}/events/${id}/results/` }, "See the public page"), day.officer && day.live.status === "provisional" && action("Record more races", async () => { take(await call("race_day_reopen", { p_event_id: id })); tab = "race"; open(nextNo()); draw(); })), h("p", null, h("small", null, "The public page changes within an hour or so. Finish the results when protests are over.")));
  status();
}

function entries() {
  if (!helms) { Promise.all([call("results_helms", { p_event_id: id }), run(db.from("racing_formats").select("id,name").or(`org_id.is.null,org_id.eq.${day.event.org_id}`).order("name"))]).then(([x, f]) => { helms = x; formats = f; draw(); }, (e) => { helms = lost(e) ? null : []; main.append(problem(new AppError("Choosing the boats needs a signal. Try again when you have one."))); }); if (!helms) return h("p", null, "Loading the boats."); }
  const key = (x) => `${x.helm.toLowerCase().replace(/\s+/g, " ").trim()}|${x.class ?? ""}`;
  picked ??= new Map(day.entries.map((e) => [key(e), { ...e, on: true, raced: day.races.some((r) => r.results.some((x) => x.entry === e.id)) }]));
  for (const x of helms) if (![...picked.values()].some((p) => p.helm.toLowerCase() === x.helm.toLowerCase() && (!x.class || !p.class || p.class === x.class))) picked.set(key(x), { ...x, fleet: "", on: false });
  const rows = [...picked.values()].sort((a, b) => a.helm.localeCompare(b.helm)), count = h("strong"), tally = () => { const n = rows.filter((x) => x.on).length; count.textContent = `${n} ${n === 1 ? "boat" : "boats"}${n && n < 4 ? ". A race needs 4 to count" : ""}`; }; tally();
  const many = day.event.classes.length !== 1, line = (x) => h("li", null, h("label", null, h("input", { type: "checkbox", checked: x.on, disabled: x.raced, onchange: (e) => { x.on = e.target.checked; tally(); } }), h("span", null, x.helm, (x.club || (many && x.class)) && h("small", null, ` ${[many && x.class, x.club].filter(Boolean).join(", ")}`))), h("input", { value: x.sail_no ?? "", inputmode: "numeric", "aria-label": `Sail number, ${x.helm}`, maxlength: "20", onchange: (e) => { x.sail_no = e.target.value.trim(); } }));
  const list = h("ul", { class: "boats" }, rows.map(line)), late = day.races.some((r) => r.no >= 4);
  const guest = () => { const box = modal("Add a boat", form([{ name: "helm", label: "Helm", required: true, max: 160 }, { name: "sail_no", label: "Sail number", required: true, max: 20 }, many && day.event.classes.length > 0 && { name: "class", label: "Class", type: "select", required: true, options: day.event.classes.map((c) => [c, c]) }, { name: "club", label: "Their club", max: 120, hint: "For a visitor." }], null, { label: "Add", submit: (v) => { if (picked.has(key(v))) throw new AppError("This helm is in the list already."); picked.set(key(v), { ...v, fleet: "", on: true }); box.close(); draw(); } })); };
  return [late && h("p", { class: "notice" }, "Entries closed when race 4 started. You can still change a sail number."), h("p", null, "Tick everyone who is sailing today. Change the sail number if they have another boat."), list, h("p", { class: "format" }, h("label", null, "Scoring ", h("select", { onchange: (e) => { format = e.target.value; } }, h("option", { value: "" }, day.set?.format.name ?? "As the series says"), formats.filter((f) => f.name !== day.set?.format.name).map((f) => h("option", { value: f.id, selected: f.id === format }, f.name))))), h("div", { class: "bar" }, h("p", null, count), h("div", { class: "actions" }, !late && btn("Add a boat", guest), action("Save entries", async () => {
    const bad = rows.find((x) => x.on && !x.sail_no); if (bad) throw new AppError(`Add a sail number for ${bad.helm}.`);
    take(await call("race_day_entries", { p_event_id: id, ...(format && { p_format_id: format }), p_entries: rows.filter((x) => x.on).map(({ id: e, helm, sail_no, class: c, club, fleet: f }) => ({ id: e, helm, sail_no, class: c, club, fleet: f })) })); picked = null; format = ""; tab = "race"; open(nextNo()); draw(); toast("Entries saved"); }, { kind: "primary" })))];
}

// ------------------------------------------------------------ the list of days
const SAMPLE = [["12", "Ash Boom"], ["28", "Kit Keel"], ["34", "Sal Mast"], ["45", "Jo Rudder"], ["67", "Max Jib"], ["88", "Lee Bow"]];
async function days() {
  document.title = "Race day"; day = null; status(); main.replaceChildren(h("h1", null, "Race days"), h("p", null, "Loading."));
  const kept = Object.keys(localStorage).filter((k) => k.startsWith("raceday:day:")).map((k) => [k.slice(12), store.get(k.slice(8))]).filter(([k, v]) => { if (v && Date.now() - v.at < 7 * 864e5) return true; if (!store.get(`queue:${k}`) && !store.get(`cards:${k}`)) store.set(`day:${k}`, null); return false; });
  const card = (e, note) => h("li", null, h("a", { href: `#/${e.id}` }, h("strong", null, e.name), h("span", null, [dates(e.start_date, e.end_date), e.start_time?.slice(0, 5), e.venue].filter(Boolean).join(", ")), h("small", null, note)));
  const end = h("p", { class: "actions" }, h("a", { class: "btn", href: "#/practice" }, "Practice"));
  try {
    const list = await call("race_days", {}), note = (e) => (e.status === "draft" ? (e.races ? `${e.races} ${e.races === 1 ? "race" : "races"} recorded` : `${e.entries} boats entered`) : e.status ? "Results posted" : "Not started");
    main.replaceChildren(h("h1", null, "Race days"), list.length ? h("ul", { class: "days" }, list.map((e) => card(e, note(e)))) : h("p", { class: "empty" }, "No race days this week that you can record. Race officers and results officers see their club's days here, once the State has opened results."), end);
  } catch (e) {
    const signedIn = lost(e) || (await db.auth.getSession()).data.session;
    main.replaceChildren(h("h1", null, "Race days"), signedIn ? (lost(e) ? h("p", { class: "notice" }, "No signal. These are the days kept on this phone.") : problem(e)) : h("p", null, h("a", { class: "btn primary", href: "../" }, "Sign in to the Portal"), " Then open Race day again."), kept.length > 0 && h("ul", { class: "days" }, kept.map(([, v]) => card(v.day.event, store.get(`queue:${v.day.event.id}`) || store.get(`cards:${v.day.event.id}`) ? "Has something to send" : "On this phone"))), end);
  }
}
function sample() {
  const config = { method: "start_offset", positions: ["1", "2", "3", "4", "n", "L-3", "L-2", "L-1", "L"], brackets: { "<4": [0, 0, 0, 0, 0, 0, 0, 0, 0], "<7": [10, 5, 0, 0, 0, 0, 0, -5, -10], "13+": [20, 15, 10, 5, 0, -5, -10, -15, -20] } };
  return { event: { id: "practice", name: "Practice day", classes: ["DF65"] }, officer: true, recalc: "per_race", set: { format: { name: "Hybrid", min_boats: 4, specs: [{ type: "scratch", count: 2, weight: 1 }, { type: "handicap", count: 5, weight: 1, config }] } }, entries: SAMPLE.map(([sail_no, helm]) => ({ id: `p${sail_no}`, sail_no, helm, fleet: "", offset: 0 })), races: [], others: [] };
}
async function route() {
  for (const d of document.querySelectorAll("dialog")) d.close();
  const to = location.hash.replace(/^#\/?/, ""); practice = to === "practice"; id = /^[0-9a-f-]{36}$/.test(to) ? to : null; work = helms = picked = code = null; format = ""; fleet = ""; tab = "race"; queue = []; cardQueue = []; offline = false;
  if (practice) { day = sample(); open(1); return draw(); }
  if (!id) return days();
  queue = store.get(`queue:${id}`) ?? []; cardQueue = store.get(`cards:${id}`) ?? []; day = store.get(`day:${id}`)?.day ?? null;
  if (day?.set) { open(nextNo()); draw(); } else main.replaceChildren(h("p", null, "Loading."));
  const from = id;
  try { const x = await call("race_day", { p_event_id: id }); if (id !== from) return; take(x); if (!day.set && day.live) return posted(); open(nextNo()); draw(); send(); }
  catch (e) { if (id !== from) return; if (lost(e) && day?.set) { offline = true; return status(); } id = null; main.replaceChildren(h("h1", null, "This race day did not open"), problem(e), h("p", { class: "actions" }, h("a", { class: "btn", href: "#/" }, "All race days"), h("a", { class: "btn", href: "../" }, "Sign in to the Portal"))); }
}
addEventListener("hashchange", route); addEventListener("online", pull); document.addEventListener("visibilitychange", pull); setInterval(pull, 8000);
navigator.serviceWorker?.register("sw.js").catch(() => {});
if (db) route(); else main.replaceChildren(h("p", null, "Race day is not connected on this copy of the site."));
