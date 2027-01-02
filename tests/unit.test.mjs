// No database needed.
import { test } from "node:test";
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { ics, fold } from "../scripts/lib/ics.mjs";
import { summary, weather } from "../scripts/lib/weather.mjs";
import { md } from "../site/assets/md.js";
import { norDoc, seasonDoc } from "../site/assets/nor.js";
import { fromJurySheet, fromMsr, fromMsrTable, fromRaceDay, fromTable, readCell } from "../site/assets/results-file.js";
import { clock, offsetStep, overlay, specOf, starts } from "../site/assets/race-day.js";
import { classIcon, CLASS_HUES, contrast, inState, look, settings, DEFAULTS } from "../site/assets/theme.js";

const base = { id: "e1", name: "Champs; day 1, heat", start_date: "2027-02-06", end_date: "2027-02-07", start_time: null, end_time: null, time_zone: "Australia/Sydney", status: "sanctioned", sequence: 3, updated_at: "2026-12-22T00:00:00.123Z", venue_label: "Lake", venue_address: null, venue_lat: null, venue_lng: null, classes: ["IOM"], host_name: "Club", description: "Line 1\nLine 2" };
const make = (e) => ics([{ ...base, ...e }], { name: "Test", url: (x) => `https://x.example/events/${x.id}/` });

test("ics: all-day events end the day after", () => {
  const s = make({});
  assert.match(s, /DTSTART;VALUE=DATE:20270206\r\n/); assert.match(s, /DTEND;VALUE=DATE:20270208\r\n/);
  assert.match(s, /SUMMARY:Champs\\; day 1\\, heat/); assert.match(s, /DTSTAMP:20261222T000000Z/); assert.match(s, /SEQUENCE:3/);
});
test("ics: timed events carry their zone and its rules", () => {
  const s = make({ start_time: "14:00:00", end_time: "16:00:00", end_date: "2027-02-06" });
  assert.match(s, /DTSTART;TZID=Australia\/Sydney:20270206T140000/); assert.match(s, /BEGIN:DAYLIGHT/);
  assert.doesNotMatch(make({ start_time: "14:00:00", time_zone: "Australia/Perth" }), /DAYLIGHT/);
});
test("ics: cancelled and provisional events say so", () => {
  assert.match(make({ status: "withdrawn" }), /STATUS:CANCELLED/); assert.match(make({ status: "provisional" }), /SUMMARY:Provisional: Champs/);
});
test("ics: lines are folded at 75 bytes without splitting a character", () => {
  const folded = fold("SUMMARY:" + "é".repeat(80));
  for (const l of folded.split("\r\n")) assert.ok(Buffer.byteLength(l) <= 75);
  assert.equal(folded.replaceAll("\r\n ", ""), "SUMMARY:" + "é".repeat(80));
});
test("md: renders the basics and nothing unsafe", () => {
  assert.equal(md("# Hi\n\n- **a**\n- b\n\ntext"), "<h2>Hi</h2>\n<ul>\n<li><strong>a</strong></li>\n<li>b</li>\n</ul>\n<p>text</p>");
  assert.doesNotMatch(md('<img src=x onerror=alert(1)> [x](javascript:alert(1)) [y](//evil.example)'), /<img|href/);
  assert.match(md('[ok](https://a.example/?a=1&b="2)'), /href="https:\/\/a\.example\/\?a=1&amp;b=&quot;2"/);
});

test("theme: text can be read with any colours a club picks", () => {
  const steps = ["00", "33", "66", "99", "cc", "ff"], colours = steps.flatMap((r) => steps.flatMap((g) => steps.map((b) => `#${r}${g}${b}`)));
  const pairs = [...["foam", "dim", "glow"].flatMap((t) => ["deep", "mid", "panel"].map((b) => [t, b, 4.5])), ["foam", "line", 4.5], ["foam", "code", 4.5], ["on-brand", "brand", 4.5], ["on-accent", "club-accent", 4.5], ["mark", "deep", 3], ["edge", "deep", 3], ["edge-on-brand", "brand", 3], ["brand-mark", "deep", 3]];
  const poor = [];
  for (const brand_colour of colours) for (const accent_colour of [brand_colour, "#000000", "#ffffff", "#808080", "#ff0000", "#ffd166"]) for (const appearance of ["dark", "light"]) {
    const { vars } = look({ brand_colour, accent_colour, appearance });
    for (const [t, b, least] of pairs) if (!(contrast(vars[t], vars[b]) >= least)) poor.push(`${brand_colour} ${accent_colour} ${appearance}: ${t} on ${b}`);
  }
  assert.deepEqual(poor.slice(0, 5), []);
});
test("theme: a club has its State's two colours until it picks its own", () => {
  const state = { appearance: "light", font: "serif", brand_colour: "#73182c", accent_colour: "#f5b82e" }, own = { theme: "regatta", brand_colour: "#006400", accent_colour: "#ffffff" };
  assert.deepEqual(inState({ ...own, state_colours: true }, state), { ...own, state_colours: true, brand_colour: "#73182c", accent_colour: "#f5b82e" }, "the colours only: the rest stays the club's");
  assert.equal(inState({ ...own, state_colours: false }, state).brand_colour, "#006400"); assert.equal(inState(own, undefined), own, "a State with no colours changes nothing"); assert.equal(inState(undefined, undefined), undefined);
  assert.equal(look(inState(undefined, state)).vars.brand, "#73182c", "a club that has published nothing has them too");
});
test("theme: missing or unknown settings fall back, and nothing else gets into the style", () => {
  assert.deepEqual(settings({}), DEFAULTS); assert.deepEqual(settings(null), DEFAULTS);
  const bad = look({ theme: "x", font: "y", brand_colour: "red;background:url(//x.example)", home_sections: ["venue", "venue", "nope"], pages: [] });
  assert.equal(bad.theme, "harbour"); assert.deepEqual(bad.home_sections, ["venue"]); assert.deepEqual(bad.pages, []); assert.ok(!bad.style.includes("url"));
});

const FACTS = { template: "1.4", name: "Classic Regatta", host: "Lake Club Inc", tier: "state", state: "State Association Inc", state_host: false, start_date: "2027-02-06", end_date: "2027-02-07", venue: "Test Lake", address: "1 Lake Rd", classes: ["IOM"], class_names: ["International One Metre"] };
const ANSWERS = { ranking: "yes", contact_name: "Pat Example", entry_method: "either", entry_site: "https://enter.example", entry_closes: "2027-02-05", entry_closes_time: "17:00", entry_final: "2027-02-06", entry_final_time: "09:00", late_entry: "paid", late_fee: "0", fee: "25", other_fees: "none", payment: "Cash", presentation: "After racing", catering: "drinks",
  venue_detail: "Test Lake\n1 Lake Rd", launching: "both", arbitration: "no", scoring: "shrs", prizes: "First three", notes: "Bring water.\n\nThanks.", days: [{ reg_from: "08:30", reg_to: "09:30", measure_from: "08:30", measure_to: "09:30", briefing: "09:45", first: "10:00", last: "16:00" }, { briefing: "09:00", first: "09:15", last: "15:00" }] };
const clause = (x, n) => x.sections.flatMap((s) => s.clauses).find((c) => c[0] === n);
test("nor: the answers and the calendar fill the standard template", () => {
  const x = norDoc(FACTS, ANSWERS), all = JSON.stringify(x);
  assert.equal(x.sections.length, 19); assert.ok(!/\{\{|undefined|null/.test(all), all);
  assert.deepEqual(x.top, ["6 February 2027 to 7 February 2027", "AUSTRALIAN RADIO YACHTING ASSOCIATION INCORPORATED", "Test Lake, 1 Lake Rd", "This is an ARYA Ranking Event"]);
  assert.match(x.sections[0].clauses[0][1], /Incorporated \(ARYA\), State Association Inc, Lake Club Inc and conducted by/);
  assert.match(clause(x, "3.5")[1], /^Eligible boats may enter either online/); assert.deepEqual(clause(x, "3.5")[4], ["Entries close at:", "1700 hours on 5 February 2027"]);
  assert.deepEqual(clause(x, "4.2").slice(1), [["Other fees:", "None"], ["Late fee:", "$0"]]);
  assert.deepEqual(clause(x, "5.2").slice(3), ["Day 1: 6 February 2027", ["Registration:", "0830 to 0930 hours"], ["Measurement and inspection:", "0830 to 0930 hours"], ["Briefing commences:", "0945 hours"], ["Warning signal for first race:", "1000 hours"], ["Racing concludes:", "No heat will commence after 1600 hours"],
    "Day 2: 7 February 2027", ["Briefing commences:", "0900 hours"], ["Warning signal for first race:", "0915 hours"], ["Racing concludes:", "No heat will commence after 1500 hours"], ["Presentation function:", "After racing"]]);
  assert.match(clause(x, "12.2")[1], /will not be used/); assert.match(clause(x, "13.4").at(-1), /Simple Heat Racing System \(SHRS\)/);
  assert.deepEqual(clause(x, "19.1").slice(2), [["name:", "Pat Example"]], "no address or phone number unless it is given"); assert.deepEqual(x.notes, ["Bring water.", "Thanks."]);
});
test("nor: an empty draft still makes a document", () => {
  const x = norDoc({ ...FACTS, state: null, host: "State Association", state_host: true, venue: null, address: null, class_names: [] }, {});
  assert.equal(x.sections.length, 19); assert.ok(!/\{\{|undefined|null/.test(JSON.stringify(x))); assert.match(x.sections[0].clauses[0][1], /\(ARYA\), State Association and conducted/);
});
test("nor: a club's season says when it races and lists every race day once", () => {
  const f = { club: "Lake Club", state: "State Association", season: "2026-27", start_date: "2026-07-01", end_date: "2027-06-30", venues: ["Test Lake, 1 Lake Rd"],
    patterns: [{ weekday: 6, weeks: [1, 3], months: [2, 8, 9], slots: [{ start: "11:00", end: "13:00" }], venue: "Test Lake", series: [{ name: "Scratch", class: "Ten Rater", scoring: "scratch", weeks: [1], months: null, start: "11:00" }] }],
    days: [{ date: "2026-08-01", time: "11:00", name: "Scratch, Race day 1" }, { date: "2026-08-01", time: "14:00", name: "Club racing" }, { date: "2026-08-15", time: "09:00", name: "Club racing" }] };
  const x = seasonDoc(f, { contact_name: "Pat Example", eligibility: "Members" }), by = Object.fromEntries(x.sections.map((s) => [s.title, s.clauses[0].slice(1)]));
  assert.deepEqual(by.Racing, ["The 1st and 3rd Saturday in Aug, Sep and Feb, 11:00 to 13:00."]); assert.deepEqual(by.Series, [["Scratch", "Ten Rater, scratch. The 1st Saturday at 11:00."]]);
  assert.deepEqual(by["Race days (2)"], [["Sat 1 Aug 2026", "11:00 Scratch, Race day 1\n14:00 Club racing"], ["Sat 15 Aug 2026", "9:00 Club racing"]]);
  assert.deepEqual(by.Contact, [["name:", "Pat Example"]]); assert.ok(!by["Sailing instructions"], "an empty part is left out"); assert.ok(!/undefined|null/.test(JSON.stringify(x)));
  assert.match(seasonDoc({ ...f, patterns: [] }, {}).sections.find((s) => s.title === "Racing").clauses[0][1], /^3 race sessions from 1 July 2026/);
});

const HANDICAP = { positions: ["1", "2", "3", "4", "n", "L-3", "L-2", "L-1", "L"], brackets: { "<4": [0, 0, 0, 0, 0, 0, 0, 0, 0], "<7": [10, 5, 0, 0, 0, 0, 0, -5, -10], "<13": [15, 10, 5, 0, 0, 0, -5, -10, -15], "13+": [20, 15, 10, 5, 0, -5, -10, -15, -20] } };
test("race day: start times, the same as the database works out", () => {
  const steps = (n) => Array.from({ length: n }, (_, i) => offsetStep(HANDICAP, i + 1, n)).join(" ");
  // The same numbers as app.offset_step gives, in supabase/tests/database/18_race_day.test.sql.
  assert.equal(steps(3), "0 0 0"); assert.equal(steps(4), "10 5 -5 -10"); assert.equal(steps(6), "10 5 0 0 -5 -10"); assert.equal(steps(8), "15 10 5 0 0 -5 -10 -15"); assert.equal(steps(14), "20 15 10 5 0 0 0 0 0 0 -5 -10 -15 -20");
  assert.equal(offsetStep(null, 1, 5), 0); assert.equal(clock(45), "45 s"); assert.equal(clock(60), "1 min"); assert.equal(clock(75), "1 min 15 s");
});
test("race day: races that wait for a signal are on top of the saved ones", () => {
  const format = { min_boats: 4, specs: [{ type: "scratch", count: 1 }, { type: "handicap", count: 5, config: HANDICAP }] }, boats = ["a", "b", "c", "d"], places = (order) => order.map((entry, i) => ({ entry, place: i + 1 }));
  const day = { recalc: "per_race", set: { format }, entries: boats.map((id, i) => ({ id, sail_no: String(i + 1), fleet: "", offset: i === 0 ? 5 : 0 })), races: [{ no: 1, fleet: "", type: "scratch", status: "sailed", version: 1, results: places(boats) }] };
  assert.equal(specOf(format, 1).type, "scratch"); assert.equal(specOf(format, 3).type, "handicap"); assert.equal(specOf(format, 40).type, "handicap");
  const wait = (races) => starts(day, races, "", 9).map((x) => `${x.entry.id} ${x.seconds}`).join(", ");
  assert.equal(wait(day.races), "b 0, c 0, d 0, a 5", "a scratch race changes no start");
  const more = overlay(day, [{ no: 2, fleet: "", version: 0, body: { results: places(["b", "a", "c", "d"]) } }]);
  assert.deepEqual(more.map((r) => [r.no, r.type, !!r.waiting]), [[1, "scratch", false], [2, "handicap", true]]); assert.equal(wait(more), "d 0, c 5, a 20, b 20");
  assert.equal(starts(day, more, "", 9, { c: 30 }).at(-1).entry.id, "c", "the race officer's change is on top");
  assert.deepEqual(overlay(day, [{ no: 1, fleet: "", version: 0, body: { insert: true, results: [] } }]).map((r) => [r.no, !!r.waiting]), [[1, true], [2, false]], "a race in between moves the others");
});
test("results file: a race day file from a club's own system", () => {
  const f = { eventID: "61D3198E", regattaDate: "28/11/2026", regattaName: "General Handicap", formatId: "FMT-1", entries: [["2", "428"], ["9", "86"], ["82", "813"], ["7", "429"]].map(([boatId, sailNo]) => ({ boatId, sailNo, member: `Helm ${sailNo}`, className: "DF65" })), raceReport: "Light wind",
    races: [{ raceNumber: 1, raceRO: "", positions: ["9", "2", "82"], dnf: ["7"], dns: [] }, { raceNumber: 2, raceRO: "2", positions: ["7", "9"], dsq: ["9"], dns: ["82"] }, { raceNumber: 3, abandoned: true, positions: [] }] };
  const x = fromRaceDay(f);
  assert.deepEqual(x.entries[0], { sail_no: "428", helm: "Helm 428", class: "DF65", ext_ref: "2" }); assert.deepEqual(x.about, { name: "General Handicap", date: "2026-11-28", format: "FMT-1" });
  assert.deepEqual(x.races[0].results, [{ e: 1, place: 1 }, { e: 0, place: 2 }, { e: 2, place: 3 }, { e: 3, code: "DNF" }]);
  assert.deepEqual(x.races[1].results, [{ e: 3, place: 1 }, { e: 2, code: "DNS" }, { e: 1, code: "DSQ" }, { e: 0, code: "DUTY" }], "a disqualified boat has no place"); assert.equal(x.races[2].status, "abandoned");
  assert.throws(() => fromRaceDay({ ...f, races: [{ raceNumber: 1, positions: ["55"] }] }), /Race 1: boat 55 is not in the entries/); assert.throws(() => fromRaceDay({}), /not a race day file/);
});
test("results file: an answer from mySailingResults", () => {
  const boat = (n, results, racecodes = [], more = {}) => ({ comppos: String(n), compname: `Helm ${n}`, compsailno: String(n * 10), compclubname: "", fleet: "", nettScore: "4.0", results, racecodes, compemail: "x@example.test", ...more });
  const x = fromMsr({ ok: true, event: { clubBank: "123" }, results: [boat(1, { r1: "1.0", r2: "(2.0)", r10: "1.0" }), boat(2, { r1: "2.0", r2: "1.0", r10: "(3.0)" }, { r10: "DNF" })] });
  assert.deepEqual(x.entries, [{ sail_no: "10", helm: "Helm 1" }, { sail_no: "20", helm: "Helm 2" }], "nothing else is kept"); assert.deepEqual(x.check, [4, 4]); assert.deepEqual(x.races.map((r) => r.no), [1, 2, 10]);
  assert.deepEqual(x.races[2].results, [{ e: 0, place: 1 }, { e: 1, code: "DNF" }]); assert.equal(fromMsr({ ok: true, results: [] }), null);
  const look = fromMsrTable({ results: [boat(1, { r1: "1.0", r2: "(2.0)", r10: "1.5" }, [], { grossScore: "4.5" }), boat(2, { r1: "2.0", r10: "(3.0)" }, { r10: "DNF" })] });
  assert.deepEqual(look.races, ["1", "2", "10"]); assert.deepEqual(look.lines[0], { fleet: "", place: "1", sail_no: "10", helm: "Helm 1", club: "", scores: [{ text: "1", dropped: false }, { text: "2", dropped: true }, { text: "1.5", dropped: false }], total: "4.5", nett: "4" });
  assert.deepEqual(look.lines[1].scores.slice(1), [{ text: "", dropped: false }, { text: "3 DNF", dropped: true }]); assert.equal(fromMsrTable({ error: "none" }), null);
});
test("results file: a table from Sailwave, TopYacht or a spreadsheet", () => {
  const rows = [["State Championship"], ["Rank", "Fleet", "SailNo", "HelmName", "Club", "R1", "R2", "R3", "Total", "Nett"], ["1st", "", "12", "Ann Able", "Lake", "1.0", "(2.5)", "1", "4.5", "2"], ["2nd", "", "7", "Bob Baker", "Lake", "3.4 SCP", "2.5", "2", "7.9", "4.5"], ["3rd", "", "9", "Cat Cole", "Bay", "3.0", "1.0", "(6.0 DNF)", "10", "4"], ["4th", "", "10", "Dan Dee", "Bay", "4", "4", "RDG 3.5", "11.5", "7.5"]];
  const x = fromTable(rows); assert.deepEqual(x.entries[0], { sail_no: "12", helm: "Ann Able", club: "Lake" }); assert.deepEqual(x.races.map((r) => r.no), [1, 2, 3]);
  assert.deepEqual(x.races[0].results, [{ e: 0, place: 1 }, { e: 1, place: 2, code: "SCP", points: 3.4 }, { e: 2, place: 3 }, { e: 3, place: 4 }], "a penalty: the place nobody else has");
  assert.deepEqual(x.races[1].results.map((r) => r.place), [2, 2, 1, 4], "2.5 twice is a tie for 2nd"); assert.deepEqual(x.races[2].results.slice(2), [{ e: 2, code: "DNF" }, { e: 3, code: "RDG", points: 3.5 }]);
  assert.throws(() => fromTable([["Sail no", "Skipper", "R1"], ["1", "Ann", "first"]]), /Ann, race 1: "first" is not a place or a code/); assert.throws(() => fromTable([["A", "B"]]), /headings/); assert.throws(() => fromTable([["Sail no", "Skipper"], ["1", "Ann"]]), /column for each race/);
  assert.deepEqual(["", "-", "(3)", "dnf", "12 DNF", "RAF", "[4.5]", "OOD", "3x", "abc"].map(readCell), [null, null, { points: 3 }, { code: "DNF" }, { points: 12, code: "DNF" }, { code: "RET" }, { points: 4.5 }, { code: "DUTY" }, undefined, undefined]);
});

test("a jury sheet finds the boats, and says which line is wrong", () => {
  const boats = [{ sail_no: "12", helm: "Ann Able", fleet: "" }, { sail_no: "28", helm: "Bob Baker", fleet: "" }, { sail_no: "28", helm: "Cat Cole", fleet: "B" }], head = ["Sail no", "Helm", "Race", "Kind", "Taken", "Judge", "Note"], read = (...rows) => fromJurySheet([["Jury"], head, ...rows], boats);
  assert.deepEqual(read(["12", "", "R3", "P 42", "Yes", "J Judge", "Rocking"], ["28", "cat cole", "4", "Umpire", "no", "", ""]), [{ fleet: "", helm: "Ann Able", race: 3, kind: "rule42", taken: true, judge: "J Judge", note: "Rocking" }, { fleet: "B", helm: "Cat Cole", race: 4, kind: "umpire", taken: false, judge: null, note: null }]);
  assert.equal(read(["12", "", "1", "", "", "", ""])[0].taken, null);
  assert.throws(() => read(["28", "", "1"]), /two boats have it/); assert.throws(() => read(["9", "", "1"]), /no boat in the results/); assert.throws(() => read(["12", "", "x"]), /is not a race/); assert.throws(() => read(["12", "", "1", "", "maybe"]), /write Yes or No/); assert.throws(() => fromJurySheet([["a"]], boats), /line of headings/);
});

// ------------------------------------------------------------ weather
const NOON = Date.parse("2026-12-24T01:00:00Z"), hoursOf = (days) => days.flatMap((d) => Array.from({ length: 24 }, (_, h) => `${d}T${String(h).padStart(2, "0")}:00`));
const WEEK = ["24", "25", "26", "27", "28", "29", "30"].map((d) => `2026-12-${d}`);
const sheet = (more) => { const time = hoursOf(WEEK), all = (f) => time.map((t) => f(+t.slice(11, 13), t)); return { utc_offset_seconds: 39600, hourly: { time, wind_speed_10m: all((h) => h), wind_gusts_10m: all((h) => h + 5.4), wind_direction_10m: all(() => 135), temperature_2m: all((h) => 10 + h), precipitation_probability: all((h) => h * 2), weather_code: all((h) => (h === 15 ? 80 : 2)), ...more } }; };
const lake = { id: "v1", org_id: "c1", name: "Lake", lat: -33.734, lng: 150.961 }, day = (more) => ({ id: "e1", name: "IOM Scratch", host_id: "c1", start_date: "2026-12-26", end_date: "2026-12-26", start_time: "14:00:00", end_time: "16:00:00", status: "sanctioned", venue_label: "Lake", venue_lat: -33.734, venue_lng: 150.961, ...more });
const ask = async (data, body = sheet(), more) => { const urls = []; const out = await weather({ clubs: [{ id: "c1" }], venues: [lake], events: [], ...data }, { now: NOON, log: () => {}, get: async (u) => { urls.push(u); return { ok: true, json: async () => body }; }, ...more }); return { out, urls }; };
test("weather: racing hours in a few numbers", () => {
  const h = sheet().hourly;
  assert.deepEqual(summary(h, "2026-12-26", 14, 16), { wind: "14 to 16 kn", from: "SE", deg: 135, gust: 21, rain: 32, temp: 26, sky: "Showers" });
  assert.equal(summary({ ...h, wind_direction_10m: h.time.map((_, i) => (i % 2 ? 350 : 10)) }, "2026-12-26", 14, 15).from, "N", "350 and 10 degrees are both north");
  const calm = summary({ ...h, wind_speed_10m: h.time.map(() => 0.2) }, "2026-12-26", 14, 16); assert.equal(calm.wind, "Calm"); assert.equal(calm.from, null);
  assert.equal(summary(h, "2027-01-20", 14, 16), null, "past the end of the forecast");
});
test("weather: a club's race days this week, at racing time", async () => {
  const { out, urls } = await ask({ events: [day(), day({ id: "e2", name: "DF65 Scratch" }), day({ id: "e3", start_time: "11:00:00", end_time: "12:30:00" }), day({ id: "e4", status: "withdrawn", start_date: "2026-12-25", end_date: "2026-12-25" }), day({ id: "e5", start_date: "2027-01-09", end_date: "2027-01-09" }), day({ id: "e6", venue_lat: null, venue_lng: null }), day({ id: "e7", host_id: "c2" })] }), f = out.c1;
  assert.equal(urls.length, 1); assert.match(urls[0], /latitude=-33\.73&longitude=150\.96&.*wind_speed_unit=kn/);
  assert.equal(f.racing, true); assert.equal(f.updated_text, "Thu 24 Dec, 12:00 pm");
  assert.deepEqual(f.days.map((d) => [d.day, d.hours, d.events.map((e) => e.id).join()]), [["Sat 26 Dec", "11 am to 1 pm", "e3"], ["Sat 26 Dec", "2 pm to 4 pm", "e1,e2"]]);
  assert.equal(f.days[1].until, "2026-12-26T05:00:00.000Z");
});
test("weather: an event of several days shows each one still to come", async () => {
  const { out } = await ask({ events: [day({ start_date: "2026-12-23", end_date: "2026-12-25", start_time: null, end_time: null })] });
  assert.deepEqual(out.c1.days.map((d) => `${d.day}, ${d.hours}`), ["Thu 24 Dec, 10 am to 4 pm", "Fri 25 Dec, 10 am to 4 pm"]);
});
test("weather: with no race this week, the coming days at the club's own venue", async () => {
  const { out } = await ask({}); assert.equal(out.c1.racing, false); assert.deepEqual(out.c1.days.map((d) => d.day), ["Thu 24 Dec", "Fri 25 Dec", "Sat 26 Dec"]); assert.equal(out.c1.days[0].place, "Lake");
  const late = await ask({}, sheet(), { now: Date.parse("2026-12-24T06:00:00Z") }); assert.equal(late.out.c1.days[0].day, "Fri 25 Dec", "today is over after 4 pm");
});
test("weather: no place, no forecast, and a service that fails does not stop the build", async () => {
  const none = await ask({ venues: [{ ...lake, lat: null }] }); assert.deepEqual(none.out, {}); assert.equal(none.urls.length, 0);
  let n = 0; assert.deepEqual((await ask({}, null, { get: async () => { n++; return { ok: false, status: 429 }; } })).out, {}); assert.equal(n, 2, "it asks twice");
  assert.deepEqual((await ask({}, [sheet(), sheet()])).out, {}, "an answer that does not match is not used");
  const two = await ask({ clubs: [{ id: "c1" }, { id: "c2" }], venues: [lake, { ...lake, org_id: "c2", lat: -32 }] }, [sheet(), sheet({ weather_code: null })]); assert.equal(two.out.c1.days[0].sky, "Showers"); assert.equal(two.out.c2.days[0].sky, null);
});

test("each class has one drawing in classes.svg, and a new class gets none", () => {
  const drawn = [...readFileSync(new URL("../site/assets/classes.svg", import.meta.url), "utf8").matchAll(/<symbol id="([^"]+)"/g)].map((m) => m[1]);
  assert.deepEqual(drawn.toSorted(), CLASS_HUES.map(classIcon).toSorted()); assert.equal(new Set(drawn).size, CLASS_HUES.length); assert.equal(classIcon("NEW"), ""); assert.equal(classIcon(), "");
});
