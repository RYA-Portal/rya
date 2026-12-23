// Makes the Notice of Race: the standard template, filled from the calendar and the host's answers.
// The public page and the Portal's preview both use it, so they read the same. It returns plain text only. Whoever shows it escapes it.
import { TEMPLATES } from "./nor-template.js";

const DAY = new Intl.DateTimeFormat("en-AU", { day: "numeric", month: "long", year: "numeric", timeZone: "UTC" });
const at = (d) => new Date(d + "T00:00:00Z"), day = (d) => DAY.format(at(d));
const lines = (t) => String(t ?? "").split("\n").map((x) => x.trim()), hour = (t) => (t ? t.replace(":", "") : "");
const list = (xs) => xs.filter(Boolean).join(", ");
export const norTemplate = (f) => TEMPLATES[f?.template] ?? TEMPLATES["1.4"];
export const norDates = (f) => (f.start_date === f.end_date ? day(f.start_date) : `${day(f.start_date)} to ${day(f.end_date)}`);
/** The racing days of an event, up to the 14 the Portal keeps times for. */
export function norDays(f) { const out = []; for (let d = at(f.start_date); d <= at(f.end_date) && out.length < 14; d = new Date(+d + 864e5)) out.push(d.toISOString().slice(0, 10)); return out; }

/** f: what the calendar says. d: the host's answers. A gap in a draft stays an empty space.
 * Returns { title, top: [lines], sections: [{ n, title, clauses: [[number, ...paragraphs]] }], notes: [lines], name, dated }. */
export function norDoc(f, d) {
  const t = norTemplate(f), a = t.answers, when = (x) => (d[x] ? `${hour(d[`${x}_time`])} hours on ${day(d[x])}` : "");
  const own = f.state_host ? null : f.host;                                   // a State or ARYA that runs its own event is named once
  const state = f.state ?? (f.state_host && f.tier !== "national" ? f.host : null);
  const fill = {
    authorities: list([`${t.authority} (ARYA)`, state, own]), organisers: list([t.authority, state, own]), associations: [t.authority, state].filter(Boolean).join(" and the "),
    classes: (f.class_names ?? []).join(", "), dates: norDates(f), entry_closes: when("entry_closes"), entry_final: when("entry_final"),
    fee: d.fee ? `$${d.fee}` : "", late_fee: d.late_entry === "none" ? "Not applicable" : d.late_fee ? `$${d.late_fee}` : "",
    entry_method: a.entry_method[d.entry_method], late_entry: a.late_entry[d.late_entry], other_fees: a.other_fees[d.other_fees], scoring: a.scoring[d.scoring], launching: a.launching[d.launching],
    arbitration: a.arbitration[d.arbitration] ?? "", catering: a.catering[d.catering], regatta: a.regatta[d.ranking] ?? "regatta",
    entry_site: d.entry_method === "form" ? "" : d.entry_site, ...Object.fromEntries(["payment", "presentation", "prizes", "venue_detail", "contact_name", "contact_email", "contact_phone"].map((k) => [k, d[k]])) };
  const put = (text) => text.replace(/\{\{(\w+)\}\}/g, (_, k) => fill[k] ?? "");
  const days = norDays(f).flatMap((date, i) => {
    const x = d.days?.[i] ?? {}, one = (label, v) => v && [label, `${v} hours`], span = (p, q) => p && q && `${hour(p)} to ${hour(q)}`;
    return [`Day ${i + 1}: ${day(date)}`, i === 0 && one("Registration:", span(x.reg_from, x.reg_to)), i === 0 && one("Measurement and inspection:", span(x.measure_from, x.measure_to)), one("Briefing commences:", hour(x.briefing)), one("Warning signal for first race:", hour(x.first)),
      x.last && ["Racing concludes:", `No heat will commence after ${hour(x.last)} hours`]].filter(Boolean);
  });
  // A labelled line with nothing to say is left out, and so is a paragraph that was only a gap.
  const say = (p) => (p === "{{days}}" ? days : Array.isArray(p) ? (put(p[1]) ? [[p[0], put(p[1])]] : []) : /^\W*$/.test(put(p)) ? [] : [put(p)]);
  return { title: f.name, top: [norDates(f), t.authority.toUpperCase(), list([f.venue, f.address]), d.ranking === "yes" && "This is an ARYA Ranking Event"].filter(Boolean),
    sections: t.sections.map(([title, clauses], i) => ({ n: String(i + 1), title, clauses: clauses.map(([n, ...ps]) => [n, ...ps.flatMap(say)]) })),
    notes: d.notes ? lines(d.notes).filter(Boolean) : [], name: t.name, dated: t.dated };
}
/** The document as elements. el(tag, attributes, ...children) makes one, so the build and the Portal can each use their own. */
export const norPaper = (f, d, el, logo) => sheet(norDoc(f, d), TEMPLATES[f.template] ? f.template : "1.4", el, logo);
export const seasonPaper = (f, d, el) => sheet(seasonDoc(f, d), "season", el);
function sheet(x, template, el, logo) {
  const p = (t) => (Array.isArray(t) ? el("p", { class: "row" }, el("span", null, t[0]), el("span", null, t[1])) : el("p", null, t));
  return el("article", { class: "paper", "data-template": template }, el("div", { class: "title" }, logo ? el("img", { src: logo, alt: "Australian Radio Yachting Association", width: "146", height: "161" }) : "", el("h2", null, x.title), ...x.top.map((t) => el("p", null, t)), el("p", { class: "name" }, x.heading ?? "Notice of Race")),
    ...x.sections.map((s) => el("section", null, el("h3", null, el("b", null, s.n), s.title), ...s.clauses.map(([n, ...ps]) => el("div", { class: "clause" }, el("b", null, n), el("div", null, ...ps.map(p)))))),
    x.notes.length ? el("section", null, el("h3", null, el("b", null, ""), "Notes"), el("div", { class: "clause" }, el("b", null, ""), el("div", null, ...x.notes.map(p)))) : "",
    el("p", { class: "foot" }, x.dated ? `${x.name}, ${x.dated}. Produced by the RYA Portal.` : "Produced by the RYA Portal."));
}

const DAYS = ["Sunday", "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday"], MONTHS = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"], NTH = ["1st", "2nd", "3rd", "4th", "5th"];
const SHORT = new Intl.DateTimeFormat("en-AU", { weekday: "short", day: "numeric", month: "short", year: "numeric", timeZone: "UTC" });
const both = (xs) => (xs.length < 2 ? xs.join("") : `${xs.slice(0, -1).join(", ")} and ${xs.at(-1)}`);
const weeks = (w) => (w.length === 5 ? "every" : `the ${both(w.map((n) => NTH[n - 1]))}`);
// Season months run from July, so Jul to May reads in that order.
const inSeason = (ms, first) => [...ms].sort((a, b) => ((a - first + 12) % 12) - ((b - first + 12) % 12)).map((m) => MONTHS[m - 1]);
/** A club's season: its regular racing on one notice. f: the pattern, series and race days. d: what the club filled in. */
export function seasonDoc(f, d) {
  const first = Number(f.start_date.slice(5, 7)), byDay = new Map();
  for (const x of f.days) byDay.set(x.date, [...(byDay.get(x.date) ?? []), [x.time?.replace(/^0/, ""), x.name].filter(Boolean).join(" ")]);
  const patterns = f.patterns.map((p) => { const t = `${weeks(p.weeks)} ${DAYS[p.weekday]} in ${both(inSeason(p.months, first))}, ${both(p.slots.map((s) => `${s.start} to ${s.end}`))}.`; return t[0].toUpperCase() + t.slice(1); });
  const series = f.patterns.flatMap((p) => p.series.map((s) => [s.name, `${s.class}, ${s.scoring}. ${weeks(s.weeks)} ${DAYS[p.weekday]}${s.months ? ` in ${both(inSeason(s.months, first))}` : ""} at ${s.start}.`.replace(/\. ([a-z])/, (_, c) => `. ${c.toUpperCase()}`)]));
  const parts = [
    ["Organising authority", [`Racing is organised by ${f.club}, a club of the ${f.state}.`]],
    ["Rules", ["Racing is governed by the rules as defined in The Racing Rules of Sailing, including Appendix E (Radio Sailing Racing Rules), and by the class rules of each boat's class."]],
    ["Sailing instructions", lines(d.instructions).filter(Boolean)],
    ["Who can race", lines(d.eligibility).filter(Boolean)],
    ["Racing", patterns.length ? patterns : [`${f.days.length} race sessions from ${norDates(f)}. The dates are at the end.`]],
    ["Series", series],
    ["Venue", f.venues],
    ["Risk", ["Under rule 3 of The Racing Rules of Sailing, the decision to race or to continue racing is each competitor's own responsibility."]],
    ["Contact", [d.contact_name && ["name:", d.contact_name], d.contact_email && ["email:", d.contact_email], d.contact_phone && ["phone:", d.contact_phone]].filter(Boolean)],
    [`Race days (${byDay.size})`, [...byDay].map(([date, what]) => [SHORT.format(at(date)).replace(",", ""), what.join("\n")])],
  ].filter(([, ps]) => ps.length);
  return { title: f.club, heading: `Season Notice of Race ${f.season}`, top: [norDates(f), f.state], sections: parts.map(([title, ps], i) => ({ n: String(i + 1), title, clauses: [["", ...ps]] })), notes: lines(d.notes).filter(Boolean) };
}
