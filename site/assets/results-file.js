// Reads a results file into what save_results takes. No page and no database, so the Portal, the Feed service and the tests share it.
// Two kinds: the race day file that clubs with their own system make (JSON), and a table with one line for each boat and one column for each race, as Sailwave, TopYacht and spreadsheets save it (CSV).

const CODES = new Set(["DNC", "DNS", "OCS", "UFD", "BFD", "NSC", "DNF", "RET", "DSQ", "DNE", "DGM", "ZFP", "SCP", "DPI", "RDG", "DUTY"]);
const SAME = { RAF: "RET", DNQ: "DSQ", RO: "DUTY", OOD: "DUTY", AVG: "DUTY", RDGA: "RDG", RDGB: "RDG", RDGC: "RDG", STP: "SCP", TLE: "DNF", BYE: "RDG", DUT: "DUTY" };
export const code = (t) => { const c = t.toUpperCase(); return SAME[c] ?? (CODES.has(c) ? c : null); };
const fail = (text) => { throw new Error(text); };

/** One cell: "3", "(3.0)", "12.0 DNF", "DNF", "RDG 4.5", "-". Gives {points, code}, or null when it is empty. */
export function readCell(text) {
  const t = String(text ?? "").replace(/[()[\]*]/g, " ").trim(); if (!t || t === "-") return null;
  const n = t.match(/\d+(\.\d+)?/), w = t.match(/[A-Za-z]{2,4}/); if (!n && !w) return undefined;
  const c = w && code(w[0]); if (w && !c) return undefined;
  if (t.replace(/\d+(\.\d+)?/, "").replace(/[A-Za-z]{2,4}/, "").trim()) return undefined;
  return { ...(n && { points: Number(n[0]) }), ...(c && { code: c }) };
}

const HEAD = { rank: ["rank", "place", "pos", "posn", "position", "overall"], fleet: ["fleet", "division", "group"], class: ["class", "design", "boat class"], sail_no: ["sail no", "sailno", "sail number", "sail", "sail num", "boat no", "no"], helm: ["helm", "helmname", "helm name", "skipper", "name", "sailor", "competitor"], crew: ["crew", "crewname", "crew name"],
  club: ["club", "from", "club name"], arya_no: ["arya number", "arya no", "arya"], total: ["total", "gross", "sers score", "gross score"], nett: ["nett", "net", "net score", "nett score", "points", "score"] };
const plain = (t) => t.toLowerCase().replace(/[^a-z0-9]+/g, " ").trim();
const raceNo = (t) => { const m = t.trim().match(/^(?:r|race|q|f)?\s*\.?\s*(\d{1,2})(?:\s*\(.*\))?$/i); return m && Number(m[1]); };

/** rows: the CSV as lists of cells. The headings can come after a title or two. */
export function fromTable(rows) {
  const at = rows.findIndex((r) => { const k = r.map(plain); return k.some((c) => HEAD.sail_no.includes(c)) && k.some((c) => HEAD.helm.includes(c)); });
  if (at < 0) fail("The file needs a line of headings with Sail no and Helm (or Skipper).");
  const head = rows[at].map(plain), col = {}; for (const [k, names] of Object.entries(HEAD)) { const i = head.findIndex((c) => names.includes(c)); if (i >= 0) col[k] = i; }
  const used = new Set(Object.values(col)), races = rows[at].map((t, i) => [i, used.has(i) ? null : raceNo(t)]).filter(([, n]) => n);
  if (!races.length) fail("The file needs a column for each race, such as R1, R2, R3.");
  if (new Set(races.map(([, n]) => n)).size < races.length) fail("Two columns are for the same race.");
  const lines = rows.slice(at + 1).filter((r) => (r[col.helm] ?? "").trim() && (r[col.sail_no] ?? "").trim()); if (!lines.length) fail("There are no boats under the headings.");
  const cell = (r, k) => (col[k] == null ? "" : (r[col[k]] ?? "").trim());
  const entries = lines.map((r) => Object.fromEntries(["fleet", "sail_no", "helm", "crew", "club", "class", "arya_no"].map((k) => [k, cell(r, k)]).filter(([, v]) => v))), out = [];
  for (const [i, no] of races) for (const fleet of new Set(entries.map((e) => e.fleet ?? ""))) {
    const cells = lines.map((r, e) => { if ((entries[e].fleet ?? "") !== fleet) return null; const c = readCell(r[i]); if (c === undefined) fail(`${entries[e].helm}, race ${no}: "${r[i]}" is not a place or a code.`); return c && { e, ...c }; }).filter(Boolean);
    if (!cells.some((c) => c.points && !c.code)) { if (cells.length) out.push({ no, fleet, results: cells.filter((c) => c.code).map(({ e, code: k }) => ({ e, code: k })) }); continue; }
    out.push({ no, fleet, results: places(cells) });
  }
  return { entries, races: out.sort((a, b) => a.no - b.no || a.fleet.localeCompare(b.fleet)), check: col.nett == null ? null : lines.map((r) => Number(cell(r, "nett")) || null) };
}
/** Points back to places. Boats that share points crossed together. A boat with a penalty or redress finished in a place nobody else has. */
function places(cells) {
  const clean = cells.filter((c) => c.points != null && !c.code), taken = new Set();
  const groups = Map.groupBy ? Map.groupBy(clean, (c) => c.points) : clean.reduce((m, c) => m.set(c.points, [...(m.get(c.points) ?? []), c]), new Map());
  // Two boats on 2.5 were 2nd and 3rd.
  for (const [p, g] of groups) { const first = p - (g.length - 1) / 2; for (let k = 0; k < g.length; k++) taken.add(first + k); for (const c of g) c.place = Number.isInteger(first) ? first : Math.floor(p); }
  const most = Math.max(...taken), free = Array.from({ length: most }, (_, i) => i + 1).filter((n) => !taken.has(n));
  const moved = cells.filter((c) => ["ZFP", "SCP", "DPI", "RDG"].includes(c.code)).sort((a, b) => (a.points ?? 999) - (b.points ?? 999));
  return cells.map((c) => { const i = moved.indexOf(c), place = c.place ?? (i >= 0 ? free[i] ?? (c.code === "RDG" ? undefined : most + 1 + i) : undefined); return { e: c.e, ...(place && { place }), ...(c.code && { code: c.code }), ...(i >= 0 && c.points != null && { points: c.points }) }; });
}

/** The race day file of a club's own system (race-result-capture.md). positions, dns and the rest hold boat ids. */
export function fromRaceDay(f) {
  if (!Array.isArray(f?.entries) || !Array.isArray(f?.races)) fail("This is not a race day file. It needs entries and races.");
  const ids = f.entries.map((e) => String(e.boatId)); if (new Set(ids).size < ids.length) fail("Two boats in the file have the same id.");
  const entries = f.entries.map((e) => Object.fromEntries(Object.entries({ sail_no: e.sailNo, helm: e.member, class: e.className, club: e.club, arya_no: e.aryaNo, ext_ref: e.boatId }).filter(([, v]) => v != null && v !== "").map(([k, v]) => [k, String(v)])));
  const races = f.races.map((r) => {
    const find = (id) => { const e = ids.indexOf(String(id)); if (e < 0) fail(`Race ${r.raceNumber}: boat ${id} is not in the entries.`); return e; };
    const marks = Object.entries({ DNF: r.dnf, DNS: r.dns, RET: r.ret, DSQ: r.dsq, DUTY: r.raceRO ? [r.raceRO] : [] }).flatMap(([c, list]) => (list ?? []).map((id) => ({ e: find(id), code: c }))), out = new Set(marks.map((m) => m.e));
    return { no: Number(r.raceNumber), ...(r.raceType && { type: String(r.raceType).toLowerCase() }), ...(r.abandoned && { status: "abandoned" }), results: [...(r.positions ?? []).map(find).filter((e) => !out.has(e)).map((e, i) => ({ e, place: i + 1 })), ...marks] };
  });
  const d = String(f.regattaDate ?? "").match(/^(\d{1,2})\/(\d{1,2})\/(\d{4})$/);
  return { entries, races, report: f.raceReport || null, external_ref: f.eventID ? String(f.eventID) : null, about: { name: f.regattaName ?? null, date: d ? `${d[3]}-${d[2].padStart(2, "0")}-${d[1].padStart(2, "0")}` : f.regattaDate ?? null, format: f.formatId ?? null } };
}

/** An event's results as mySailingResults gives them. Contact details and everything else in their answer are left behind. */
export function fromMsr(answer) {
  const list = Array.isArray(answer?.results) ? answer.results : [], nos = [...new Set(list.flatMap((c) => Object.keys(c.results ?? {})))].filter((k) => /^r\d{1,2}$/i.test(k)).sort((a, b) => a.slice(1) - b.slice(1));
  if (!list.length || !nos.length) return null;
  const { entries, races, check } = fromTable([["Fleet", "Sail no", "Helm", "Club", ...nos, "Nett"], ...list.map((c) => [c.fleet, c.compsailno || "?", c.compname, c.compclubname, ...nos.map((k) => [c.results?.[k], c.racecodes?.[k]].filter(Boolean).join(" ")), c.nettScore].map((v) => String(v ?? "")))]);
  return { entries, races, check };
}

/** The same answer as a table to look at, with the places, totals and dropped races as mySailingResults has them. */
export function fromMsrTable(answer) {
  const list = Array.isArray(answer?.results) ? answer.results : [], races = [...new Set(list.flatMap((c) => Object.keys(c.results ?? {})))].filter((k) => /^r\d{1,2}$/i.test(k)).map((k) => k.slice(1)).sort((a, b) => a - b), num = (v) => { const t = String(v ?? "").trim(); return t && !Number.isNaN(Number(t)) ? String(Number(t)) : t; };
  if (!list.length || !races.length) return null;
  const score = (c, no) => { const t = String(c.results?.[`r${no}`] ?? "").trim(), n = t.replace(/[()]/g, "").trim(); return { text: [num(n), c.racecodes?.[`r${no}`]].filter(Boolean).join(" "), dropped: t.startsWith("(") }; };
  return { races, lines: list.map((c) => ({ fleet: String(c.fleet ?? ""), place: String(c.comppos ?? ""), sail_no: String(c.compsailno ?? ""), helm: String(c.compname ?? ""), club: String(c.compclubname ?? ""), scores: races.map((no) => score(c, no)), total: num(c.grossScore), nett: num(c.nettScore) })) };
}

/** text: the whole file. csv: splits text into rows. */
export function readResults(text, csv) {
  if (/^\s*\{/.test(text)) { let f; try { f = JSON.parse(text); } catch { fail("The file is damaged. Make it again and try once more."); } return fromRaceDay(f); }
  if (/^\s*</.test(text)) fail("This is a web page. Save the results as CSV and choose that file.");
  return fromTable(csv(text));
}

/** A jury sheet: a line for each card, with Sail no and Race, and if they are there Kind, Taken, Judge and Note. boats: [{sail_no, helm, fleet}] of the event. */
export function fromJurySheet(rows, boats) {
  const names = { sail_no: HEAD.sail_no, race: ["race", "race no", "race number"], helm: HEAD.helm, kind: ["kind", "card", "type", "rule"], taken: ["taken", "penalty taken", "took penalty", "done"], judge: ["judge", "umpire", "observer"], note: ["note", "notes", "comment", "description"] };
  const at = rows.findIndex((r) => { const k = r.map(plain); return k.some((c) => names.sail_no.includes(c)) && k.some((c) => names.race.includes(c)); }); if (at < 0) fail("The file needs a line of headings with Sail no and Race.");
  const head = rows[at].map(plain), cell = (r, k) => (r[head.findIndex((c) => names[k].includes(c))] ?? "").trim(), lines = rows.slice(at + 1).filter((r) => cell(r, "sail_no")); if (!lines.length) fail("There are no cards under the headings.");
  return lines.map((r) => {
    const sail = cell(r, "sail_no"), race = raceNo(cell(r, "race")), helm = plain(cell(r, "helm")), fit = boats.filter((b) => plain(b.sail_no) === plain(sail) && (!helm || plain(b.helm) === helm)), t = plain(cell(r, "taken"));
    if (fit.length !== 1) fail(`Sail number ${sail}: ${fit.length ? "two boats have it. Add a Helm column" : "no boat in the results has it"}.`); if (!race) fail(`Sail number ${sail}: "${cell(r, "race")}" is not a race.`);
    if (t && !/^(y|yes|true|1|n|no|false|0)$/.test(t)) fail(`Sail number ${sail}, race ${race}: write Yes or No for Taken.`);
    return { fleet: fit[0].fleet ?? "", helm: fit[0].helm, race, kind: /umpire/i.test(cell(r, "kind")) ? "umpire" : "rule42", taken: t ? /^(y|yes|true|1)$/.test(t) : null, judge: cell(r, "judge") || null, note: cell(r, "note") || null };
  });
}
