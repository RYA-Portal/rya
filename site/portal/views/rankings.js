// Class rankings of a State or club: who is where, who is left out and why, and how many results count. The database makes every sum: see 20270106000100_rankings.sql and 20270117000100_ranked_classes.sql.
import { db, state, h, run, rpc, form, panel, table, action, toast, date, when, base, refresh, AppError, subhead, sys, right, small, sail, openable } from "../lib.js";

const num = (n) => (n == null ? "" : String(Number(n)));
const code = (id) => state.classes.find((c) => c.id === id)?.code ?? "";

/** The numbers for every class, and for one class where it differs. General is not in the list: it has no ranking. */
function rules(o, level, rows, { every, hint, blank, classes, saved }) {
  const at = (id) => rows.find((r) => (r.class_id ?? "") === id)?.best, field = (name, label, more) => ({ name, label, type: "number", min: "0", maxValue: "200", ...more });
  return form([field("all", every, { hint }), h("h4", { class: "wide" }, "A different number for one class", h("small", { class: "aft" }, "Leave a class empty to use the number above.")), ...classes.map((c) => field(c.id, c.name))], { all: at("") ?? blank, ...Object.fromEntries(classes.map((c) => [c.id, at(c.id)])) }, { done: "Saved", submit: async ({ all, ...one }) => {
    const more = Object.entries(one).filter(([, best]) => best != null).map(([class_id, best]) => ({ class_id, best }));
    await rpc("save_ranking_rules", { p_org_id: o.id, p_level: level, p_rules: [...(all == null ? [] : [{ best: all }]), ...more] }); saved(); } });
}
export async function rankingSettings(o) {
  const x = await rpc("ranking_list", { p_org_id: o.id }), sails = x.sails ?? [], mine = (l) => x.mine.filter((r) => r.level === l), states = x.state.find((r) => !r.class_id)?.best;
  const ranked = state.classes.filter((c) => c.active && c.ranked !== false), classes = sails.length ? ranked.filter((c) => sails.includes(c.id)) : ranked;
  return [subhead("Settings for class rankings"), panel("How many results count", o.type === "state" ? rules(o, "state", mine("state"), { every: "Best events besides the State championship", blank: 4, hint: "0: no ranking.", classes: ranked, saved: refresh })
    : rules(o, "club", mine("club"), { every: "Best races of the season", hint: `0: no ranking. Empty: ${states ? `as the State says, ${states}` : "no ranking, because the State has no rule for clubs"}.`, classes, saved: refresh })),
    o.type === "state" && panel("Clubs with no rule of their own", rules(o, "club", mine("club"), { every: "Best races of the season", hint: "Empty: those clubs have no ranking. A change reaches them overnight.", classes: ranked, saved: refresh })),
    x.open && h("p", { class: "actions" }, action("Work them out now", async () => { const n = await rpc("rank_now", { p_org_id: o.id }); toast(n ? `${n} ${n === 1 ? "ranking has" : "rankings have"} changed` : "Nothing has changed"); refresh(); }), h("small", null, "They follow new results every hour."))];
}
/** The list on the Results page. */
export async function rankingList(o) {
  if (!["state", "club"].includes(o.type)) return null;
  const x = await rpc("ranking_list", { p_org_id: o.id }), club = o.type === "club";
  return panel(["Class rankings", small(h("a", { class: "btn", href: `#/org/${o.id}/ranking/settings` }, "Settings for class rankings"))], !x.open && h("p", null, "They start when the State opens results."),
    openable(table([["Class", (r) => h("span", { class: "iw" }, sail(r.code), h("a", { href: `#/org/${o.id}/ranking/${r.class_id}` }, r.code))], ["First", (r) => r.lines?.[0]?.helm ?? (r.people ? "" : "Nobody yet")], ["People", (r) => sys(num(r.people))]], x.rankings, !club ? "No rankings yet. They start with the first results that count." : x.mine.length || x.state.length ? "No rankings yet. Choose the classes the club sails under Details." : "No rankings yet. Open the settings above and say how many races count.")));
}
export async function ranking(o, id) {
  const [x, [st]] = await Promise.all([rpc("ranking_sheet", { p_org_id: o.id, p_class_id: id }), run(db.from("states_public").select("slug").eq("id", o.state_id ?? o.id))]);
  if (!code(id)) throw new AppError("This class was not found.");
  const club = o.type === "club", used = x.events.filter((e) => !e.note), path = `${base}/${st?.slug}/${club ? `c/${o.slug}/` : ""}rankings/${code(id).toLowerCase().replace(/[^a-z0-9]+/g, "-")}/`, link = (e, text) => h("a", { href: `#/org/${o.id}/results/${e.id ?? e.event}`, title: e.name }, text);
  const out = Object.values(x.out.reduce((m, r) => { (m[`${r.helm}|${r.why}`] ??= { ...r, at: [] }).at.push(r); return m; }, {}));
  return [subhead(`${code(id)} ranking`, x.lines.length > 0 && st && right(h("a", { class: "btn", href: path }, "See the public page"))),
    x.best === 0 ? h("p", { class: "notice" }, "This class has no ranking. Say how many results count in the settings of Class rankings, under Results.") : h("p", null, club ? (x.best === 1 ? "The best race counts." : `The best ${x.best} races count.`) : `The State championship and the best ${x.best === 1 ? "other event" : `${x.best} other events`} count.`, ` A missing score is ${x.lines.length + 1}.`),
    panel("Ranking", h("div", { class: "sheet", tabindex: "0", role: "region", "aria-label": "Ranking" }, table([["Place", (l) => sys(num(l.rank))], ["Helm", (l) => h("strong", null, l.helm)], ["Sail", (l) => l.sail_no], ...(club ? [["Races sailed", (l) => num(l.scores.raced)]] : used.map((e) => [e.kind === "champ" ? "State" : date(e.date).replace(/^\w+, | \d{4}$/g, ""), (l) => { const s = l.scores.find((y) => y.event === e.id); return s?.place == null ? "" : s.counted ? num(s.place) : h("s", null, num(s.place)); }])), ["Total", (l) => sys(num(l.total))]], x.lines, "Nobody yet."))),
    out.length > 0 && panel("Left out", h("p", null, "These helms sailed, and are not in the ranking. Open the results to match a name or sail number, or correct the member or boat record."), table([["Helm", (r) => `${r.helm}, ${r.sail_no}`], ["Why", (r) => r.why], ["At", (r) => r.at.slice(0, 5).map((e, i) => [i > 0 && ", ", link(e, e.name)])]], out)),
    panel("Events", table([["Date", (e) => date(e.date)], ["Event", (e) => link(e, e.name)], ["Boats", (e) => num(e.entries)], ["Races", (e) => num(e.races)], ["Counts", (e) => e.note ?? "Yes"]], [...x.events].reverse()))];
}
