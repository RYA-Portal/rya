// The race day page's own sums: which races there are with the ones still on this phone, and how long each boat waits at a handicap start.
// The database works out every score. The start times are worked out here too, because the next race may start before the signal is back.

/** How much later a boat starts next time. The same as app.offset_step in the database. */
export function offsetStep(config, place, boats) {
  if (!config) return 0;
  const size = (k) => Number(k.replace(/\D/g, "")), keys = Object.keys(config.brackets), key = keys.filter((k) => k.startsWith("<") && boats < size(k)).sort((a, b) => size(a) - size(b))[0] ?? keys.find((k) => k.endsWith("+"));
  if (!key) return 0;
  const steps = config.brackets[key], at = (p) => p === String(place) || (p === "L" && place === boats) || (/^L-\d+$/.test(p) && place === boats - Number(p.slice(2)));
  const hits = config.positions.map((p, i) => (at(p) ? Number(steps[i]) : null)).filter((v) => v != null);
  return hits.find((v) => v !== 0) ?? hits[0] ?? Number(steps[config.positions.indexOf("n")] ?? 0);
}
/** The part of the format that race number no is in. */
export function specOf(format, no) { let n = no; for (const s of format?.specs ?? []) { if (n <= s.count) return s; n -= s.count; } return format?.specs?.at(-1) ?? { type: "scratch", weight: 1 }; }

/** The day with the changes that are waiting to be sent on top. queue: [{no, fleet, version, body, remove}] in the order they were made. */
export function overlay(day, queue) {
  let races = day.races.map((r) => ({ ...r }));
  for (const q of queue) {
    const at = races.findIndex((r) => r.no === q.no && r.fleet === q.fleet), race = { no: q.no, fleet: q.fleet, type: q.body.type ?? specOf(day.set?.format, q.no).type, status: q.body.status ?? "sailed", version: q.version, waiting: true, results: q.body.results };
    if (q.body.insert) races = [...races.map((r) => (r.fleet === q.fleet && r.no >= q.no ? { ...r, no: r.no + 1 } : r)), race]; else if (at >= 0) races[at] = race; else races.push(race);
  }
  return races.sort((a, b) => a.fleet.localeCompare(b.fleet) || a.no - b.no);
}

/** Seconds each boat of a fleet waits in race no, by entry id. The lowest is 0. adjust: the race officer's changes to this start only. */
export function starts(day, races, fleet, no, adjust = {}) {
  const boats = day.entries.filter((e) => e.fleet === fleet), now = new Map(boats.map((e) => [e.id, Number(e.offset ?? 0)])), last = new Map();
  for (const r of races.filter((x) => x.fleet === fleet && x.no < no && x.type === "handicap" && x.status === "sailed")) {
    const raced = r.results.filter((x) => x.code !== "DUTY").length, over = r.results.filter((x) => x.place && !["DNS", "DNF", "RET", "DSQ", "DUTY"].includes(x.code)).sort((a, b) => a.place - b.place), config = specOf(day.set?.format, r.no).config;
    for (const x of r.results) {
      const step = !r.waiting && x.after != null ? x.after - x.before : day.recalc !== "per_race" || raced < (day.set?.format?.min_boats ?? 4) || !over.includes(x) ? 0 : offsetStep(config, over.indexOf(x) + 1, over.length);
      now.set(x.entry, (now.get(x.entry) ?? 0) + step); last.set(x.entry, step);
    }
  }
  const all = boats.map((e) => ({ entry: e, offset: now.get(e.id), step: last.get(e.id) ?? 0, seconds: now.get(e.id) + (adjust[e.id] ?? 0) })), low = Math.min(...all.map((x) => x.seconds));
  return all.map((x) => ({ ...x, seconds: x.seconds - low })).sort((a, b) => a.seconds - b.seconds || a.entry.sail_no.localeCompare(b.entry.sail_no, "en", { numeric: true }));
}
export const clock = (s) => { const n = Math.round(s); return n < 60 ? `${n} s` : `${Math.floor(n / 60)} min${n % 60 ? ` ${n % 60} s` : ""}`; };
