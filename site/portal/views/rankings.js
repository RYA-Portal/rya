// Class rankings of a State or club: who is where, who is left out and why, and how many results count. The database makes every sum: see 20270106000100_rankings.sql and 20270117000100_ranked_classes.sql.
import { db, state, h, run, rpc, form, panel, table, action, toast, date, when, base, refresh, AppError, head, sys, right, modal, small, sail, none } from "../lib.js";

const num = (n) => (n == null ? "" : String(Number(n)));
const code = (id) => state.classes.find((c) => c.id === id)?.code ?? "";

/** The numbers for every class, and for one class where it differs. General is not in the list: it has no ranking. */
function rules(o, level, rows, { every, hint, blank, classes, saved }) {
  const at = (id) => rows.find((r) => (r.class_id ?? "") === id)?.best, field = (name, label, more) => ({ name, label, type: "number", min: "0", maxValue: "200", ...more });
  return form([field("all", every, { hint }), h("h4", { class: "wide" }, "A different number for one class", h("small", { class: "aft" }, "Leave a class empty to use the number above.")), ...classes.map((c) => field(c.id, c.name))], { all: at("") ?? blank, ...Object.fromEntries(classes.map((c) => [c.id, at(c.id)])) }, { done: "Saved", submit: async ({ all, ...one }) => {
    const more = Object.entries(one).filter(([, best]) => best != null).map(([class_id, best]) => ({ class_id, best }));
    await rpc("save_ranking_rules", { p_org_id: o.id, p_level: level, p_rules: [...(all == null ? [] : [{ best: all }]), ...more] }); saved(); } });
}
function settings(o, x) {
  const mine = (l) => x.mine.filter((r) => r.level === l), states = x.state.find((r) => !r.class_id)?.best, saved = () => { box.close(); refresh(); };
  const ranked = state.classes.filter((c) => c.active && c.ranked), sailed = ranked.filter((c) => x.sails.includes(c.id)), classes = x.sails.length ? sailed : ranked;
  const box = modal("Settings for class rankings", h("div", null, h("h3", null, "How many results count"), o.type === "state" ? rules(o, "state", mine("state"), { every: "Best events besides the State championship", blank: 4, hint: "0: no ranking.", classes: ranked, saved })
    : rules(o, "club", mine("club"), { every: "Best races of the season", hint: `0: no ranking. Empty: ${states ? `as the State says, ${states}` : "no ranking, because the State has no rule for clubs"}.`, classes, saved }),
    o.type === "state" && h("h3", null, "Clubs with no rule of their own"), o.type === "state" && rules(o, "club", mine("club"), { every: "Best races of the season", hint: "Empty: those clubs have no ranking. A change reaches them overnight.", classes: ranked, saved })));
}
/** The first ten of a class. The name of the class opens all of it. */
const top = (o, r) => h("section", null, h("h3", null, sail(r.code), h("a", { href: `#/org/${o.id}/ranking/${r.class_id}` }, r.code), h("small", null, o.type === "state" ? `Best ${r.best} and the State championship` : r.best === 1 ? "Best race counts" : `Best ${r.best} races count`)),
  table([["Place", (l) => sys(num(l.rank))], ["Helm", (l) => h("strong", null, l.helm)], ["Sail", (l) => l.sail_no], ["Total", (l) => sys(num(l.total))]], r.lines, "Nobody yet."),
  r.people > 0 && h("p", null, h("small", null, r.people > r.lines.length ? `The first ${r.lines.length} of ${r.people}. ` : "", `Last change ${when(r.at)}.`)));
export async function rankingPanel(o) {
  if (!["state", "club"].includes(o.type)) return [];
  const x = await rpc("ranking_list", { p_org_id: o.id }), club = o.type === "club", cog = small(h("button", { type: "button", class: "btn", onclick: () => settings(o, x) }, "Settings for class rankings"));
  return panel(["Class rankings", cog], h("p", null, club ? "Members' best places in the club's scratch races this season." : "Places at the State championship and the best other State and Regional events in the last 12 months. Members only."),
    !x.open && h("p", { class: "notice" }, "Results are not open in this State yet. Rankings start when they are."),
    x.rankings.length ? h("div", { class: "ranks" }, x.rankings.map((r) => top(o, r))) : none(!club ? "No rankings yet. They start with the first results that count." : x.mine.length || x.state.length ? "No rankings yet. Choose the classes the club sails under Details." : "No rankings yet. Open the settings above and say how many races count."),
    x.open && x.rankings.length > 0 && h("p", { class: "actions" }, action("Work them out now", async () => { const n = await rpc("rank_now", { p_org_id: o.id }); toast(n ? `${n} ${n === 1 ? "ranking has" : "rankings have"} changed` : "Nothing has changed"); refresh(); }), h("small", null, "They follow new results every hour.")));
}
export async function ranking(o, id) {
  const [x, [st]] = await Promise.all([rpc("ranking_sheet", { p_org_id: o.id, p_class_id: id }), run(db.from("states_public").select("slug").eq("id", o.state_id ?? o.id))]);
  if (!code(id)) throw new AppError("This class was not found.");
  const club = o.type === "club", used = x.events.filter((e) => !e.note), path = `${base}/${st?.slug}/${club ? `c/${o.slug}/` : ""}rankings/${code(id).toLowerCase().replace(/[^a-z0-9]+/g, "-")}/`, link = (e, text) => h("a", { href: `#/org/${o.id}/results/${e.id ?? e.event}`, title: e.name }, text);
  const out = Object.values(x.out.reduce((m, r) => { (m[`${r.helm}|${r.why}`] ??= { ...r, at: [] }).at.push(r); return m; }, {}));
  return [head(`${code(id)} ranking`, right(h("a", { class: "btn", href: `#/org/${o.id}/results` }, "All results"), x.lines.length > 0 && st && h("a", { class: "btn", href: path }, "See the public page"))),
    x.best === 0 ? h("p", { class: "notice" }, "This class has no ranking. Say how many results count in the settings of Class rankings, under Results.") : h("p", null, club ? (x.best === 1 ? "The best race counts." : `The best ${x.best} races count.`) : `The State championship and the best ${x.best === 1 ? "other event" : `${x.best} other events`} count.`, ` A missing score is ${x.lines.length + 1}.`),
    panel("Ranking", h("div", { class: "sheet", tabindex: "0", role: "region", "aria-label": "Ranking" }, table([["Place", (l) => sys(num(l.rank))], ["Helm", (l) => h("strong", null, l.helm)], ["Sail", (l) => l.sail_no], ...(club ? [["Races sailed", (l) => num(l.scores.raced)]] : used.map((e) => [e.kind === "champ" ? "State" : date(e.date).replace(/^\w+, | \d{4}$/g, ""), (l) => { const s = l.scores.find((y) => y.event === e.id); return s?.place == null ? "" : s.counted ? num(s.place) : h("s", null, num(s.place)); }])), ["Total", (l) => sys(num(l.total))]], x.lines, "Nobody yet."))),
    out.length > 0 && panel("Left out", h("p", null, "These helms sailed, and are not in the ranking. Open the results to match a name or sail number, or correct the member or boat record."), table([["Helm", (r) => `${r.helm}, ${r.sail_no}`], ["Why", (r) => r.why], ["At", (r) => r.at.slice(0, 5).map((e, i) => [i > 0 && ", ", link(e, e.name)])]], out)),
    panel("Events", table([["Date", (e) => date(e.date)], ["Event", (e) => link(e, e.name)], ["Boats", (e) => num(e.entries)], ["Races", (e) => num(e.races)], ["Counts", (e) => e.note ?? "Yes"]], [...x.events].reverse()))];
}
