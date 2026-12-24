// Class rankings of a State or club: who is where, who is left out and why, and how many results count. The database makes every sum: see 20270106000100_rankings.sql, 20270117000100_ranked_classes.sql, 20270120000100_rankings_from_msr.sql and 20270122000100_ranking_points.sql.
import { db, state, h, run, rpc, form, panel, table, action, toast, date, when, base, refresh, AppError, problem, subhead, sys, right, small, sail, openable } from "../lib.js";
import { readAway, notRead, countDays } from "./results.js";

const num = (n) => (n == null ? "" : String(Number(n)));
const code = (id) => state.classes.find((c) => c.id === id)?.code ?? "";

/** The numbers for every class, and for one class where it differs. General is not in the list: it has no ranking. */
function rules(o, level, rows, { every, hint, blank, classes, saved }) {
  const points = level === "club", now = rows[0] ?? {}, at = (id) => rows.find((r) => (r.class_id ?? "") === id)?.best, field = (name, label, more) => ({ name, label, type: "number", min: "0", maxValue: "200", ...more });
  return form([field("all", every, { hint }), h("h4", { class: "wide" }, "A different number for one class", h("small", { class: "aft" }, "Leave a class empty to use the number above.")), ...classes.map((c) => field(c.id, c.name)),
    ...(points ? [h("h4", { class: "wide" }, "Points for a round"), { name: "weighted", label: "Make big rounds worth more", type: "checkbox", wide: true, hint: "A round's points are multiplied by √(its boats ÷ the boats in the largest round). When the largest round has 20 boats, winning a round of 5 is worth 50." }, { name: "dnf", label: "A helm who comes and finishes no race", type: "select", required: true, options: [["0", "0 points"], ["last", "The points for last place"]] }] : [])], { all: at("") ?? blank, weighted: now.weighted ?? false, dnf: now.dnf_last ? "last" : "0", ...Object.fromEntries(classes.map((c) => [c.id, at(c.id)])) }, { done: "Saved", submit: async ({ all, weighted, dnf, ...one }) => {
    const how = points ? { weighted: !!weighted, dnf_last: dnf === "last" } : {};
    const more = Object.entries(one).filter(([, best]) => best != null).map(([class_id, best]) => ({ class_id, best, ...how }));
    await rpc("save_ranking_rules", { p_org_id: o.id, p_level: level, p_rules: [...(all == null ? [] : [{ best: all, ...how }]), ...more] }); saved(); } });
}
export async function rankingSettings(o) {
  const x = await rpc("ranking_list", { p_org_id: o.id }), sails = x.sails ?? [], mine = (l) => x.mine.filter((r) => r.level === l), states = x.state.find((r) => !r.class_id)?.best;
  const ranked = state.classes.filter((c) => c.active && c.ranked !== false), classes = sails.length ? ranked.filter((c) => sails.includes(c.id)) : ranked;
  return [subhead("Settings for class rankings"), panel("How many results count", o.type === "state" ? rules(o, "state", mine("state"), { every: "Best events besides the State championship", blank: 4, hint: "0: no ranking.", classes: ranked, saved: refresh })
    : rules(o, "club", mine("club"), { every: "Best rounds of the season", hint: `A round is a race day. 0: no ranking. Empty: ${states ? `as the State says, ${states}` : "no ranking, because the State has no rule for clubs"}.`, classes, saved: refresh })),
    o.type === "state" && panel("Clubs with no rule of their own", rules(o, "club", mine("club"), { every: "Best rounds of the season", hint: "Empty: those clubs have no ranking. A change reaches them overnight.", classes: ranked, saved: refresh })),
    x.open && h("p", { class: "actions" }, action("Work them out now", async () => { const n = await rpc("rank_now", { p_org_id: o.id }); toast(n ? `${n} ${n === 1 ? "ranking has" : "rankings have"} changed` : "Nothing has changed"); refresh(); }), h("small", null, "They follow new results every hour."))];
}
/** A ranking with the race days that stay on mySailingResults. They are read from there, and the database works it out and keeps no copy. */
const busy = new Map();   // the list and the open class ask for the same one at the same time
function withAway(o, id, x) {
  const key = `${o.id} ${id}`; if (busy.has(key)) return busy.get(key);
  const work = (async () => {
    const { days, lost } = await readAway(x.away), t = days.length ? await rpc("ranking_preview", { p_org_id: o.id, p_class_id: id, p_days: days }) : { ...(await rpc("ranking_sheet", { p_org_id: o.id, p_class_id: id })), failed: [] };
    return { ...t, missing: [...lost, ...t.failed.map((d) => d.event)] };
  })();
  busy.set(key, work); const done = () => busy.delete(key); work.then(done, done); return work;
}
/** The list on the Results page. */
export async function rankingList(o) {
  if (!["state", "club"].includes(o.type)) return null;
  const x = await rpc("ranking_list", { p_org_id: o.id }), club = o.type === "club";
  const list = () => openable(table([["Class", (r) => h("span", { class: "iw" }, sail(r.code), h("a", { href: `#/org/${o.id}/ranking/${r.class_id}` }, r.code))], ["First", (r) => r.note ?? r.lines?.[0]?.helm ?? (r.people ? "" : "Nobody yet")], ["People", (r) => sys(num(r.people))]], x.rankings, !club ? "No rankings yet. They start with the first results that count." : x.mine.length || x.state.length ? "No rankings yet. Choose the classes the club sails under Details." : "No rankings yet. Open the settings above and say how many rounds count."));
  for (const r of x.rankings.filter((y) => y.away?.length)) {
    r.note = "Reading the results";
    withAway(o, r.class_id, r).then((t) => { r.lines = t.lines; r.people = t.lines.length; r.note = !t.lines.length && t.missing.length ? "Results could not be read" : null; }, () => { r.note = "Could not be worked out"; }).then(() => { const next = list(); now.replaceWith(next); now = next; });
  }
  let now = list();
  return panel(["Class rankings", small(h("a", { class: "btn", href: `#/org/${o.id}/ranking/settings` }, "Settings for class rankings"))], !x.open && h("p", null, club ? "Visitors do not see these yet." : "They start when the State opens results."), now);
}
export async function ranking(o, id) {
  const [saved, [st]] = await Promise.all([rpc("ranking_sheet", { p_org_id: o.id, p_class_id: id }), run(db.from("states_public").select("slug").eq("id", o.state_id ?? o.id))]);
  if (!code(id)) throw new AppError("This class was not found.");
  const show = (x, note) => {
    const club = o.type === "club", used = x.events.filter((e) => !e.note), path = `${base}/${st?.slug}/${club ? `c/${o.slug}/` : ""}rankings/${code(id).toLowerCase().replace(/[^a-z0-9]+/g, "-")}/`, link = (e, text) => h("a", { href: `#/org/${o.id}/results/${e.id ?? e.event}`, title: e.name }, text);
    const out = Object.values(x.out.reduce((m, r) => { (m[`${r.helm}|${r.why}`] ??= { ...r, at: [] }).at.push(r); return m; }, {}));
    return [subhead(`${code(id)} ranking`, saved.lines.length > 0 && st && right(h("a", { class: "btn", href: path }, "See the public page"))),
      x.best === 0 ? h("p", { class: "notice" }, "This class has no ranking. Say how many results count in the settings of Class rankings, under Results.") : h("p", null, club ? `${x.best === 1 ? "The best round counts" : `The best ${x.best} rounds count`}. A round gives 100 × (boats − place + 1) ÷ boats${x.weighted ? ", times √(boats ÷ boats in the largest round)" : ""}. A missed round is 0${x.dnf_last ? ", and coming without finishing a race has the points for last place" : ", and so is coming without finishing a race"}.` : `The State championship and the best ${x.best === 1 ? "other event" : `${x.best} other events`} count.`, !club && ` A missing score is ${x.lines.length + 1}.`),
      note, x.members_known === false && x.lines.length > 0 && h("p", { class: "notice" }, `Everyone is in the ranking. It is for members of ${o.short_name ?? o.name} only, and the Portal has no members for this season yet.`),
      panel("Ranking", h("div", { class: "sheet", tabindex: "0", role: "region", "aria-label": "Ranking" }, table([["Place", (l) => sys(num(l.rank))], ["Helm", (l) => h("strong", null, l.helm)], ["Sail", (l) => l.sail_no], ["Total", (l) => h("strong", null, sys(num(l.total)))], ...used.map((e) => [e.kind === "champ" ? "State" : date(e.date).replace(/^\w+, | \d{4}$/g, ""), (l) => {
        const s = l.scores.find((y) => y.event === e.id), score = club ? s?.points : s?.place; if (score == null) return "";
        return h(s.counted ? "span" : "s", { title: club ? (s.place == null ? `Finished no race, ${s.field} boats` : `Place ${num(s.place)} of ${s.field}`) : null }, num(score)); }])], x.lines, "Nobody yet.")), club && x.lines.length > 0 && h("small", null, "A crossed-out round does not count.")),
      out.length > 0 && panel("Left out", h("p", null, "These helms sailed, and are not in the ranking. Open the results to match a name or sail number, or correct the member or boat record."), table([["Helm", (r) => `${r.helm}, ${r.sail_no}`], ["Why", (r) => r.why], ["At", (r) => r.at.slice(0, 5).map((e, i) => [i > 0 && ", ", link(e, e.name)])]], out)),
      panel("Events", table([["Date", (e) => date(e.date)], ["Event", (e) => link(e, e.name)], ["Boats", (e) => num(e.entries)], ["Races", (e) => num(e.races)], ["Counts", (e) => e.note ?? "Yes"]], [...x.events].reverse()))];
  };
  if (!saved.away?.length) return show(saved);
  const box = h("div", { class: "stack" }, show(saved, h("p", { role: "status" }, `Reading ${countDays(saved.away.length)} from mySailingResults.`)));
  withAway(o, id, saved).then((x) => show(x, notRead(saved.away, x.missing)), (e) => show(saved, problem(e))).then((x) => box.replaceChildren(...x.flat(9).filter(Boolean)));
  return box;
}
