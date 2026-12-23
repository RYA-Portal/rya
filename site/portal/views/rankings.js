// Class rankings of a State or club: how many results count, who is where, and who is left out and why. The database makes every sum: see 20270106000100_rankings.sql.
import { db, state, h, run, rpc, form, panel, table, action, toast, date, when, base, refresh, AppError } from "../lib.js";

const num = (n) => (n == null ? "" : String(Number(n)));
const code = (id) => state.classes.find((c) => c.id === id)?.code ?? "";

/** The numbers for every class, and for one class where it differs. */
function rules(o, level, rows, { every, hint, blank }) {
  const at = (id) => rows.find((r) => (r.class_id ?? "") === id)?.best, classes = state.classes.filter((c) => c.active), field = (name, label, more) => ({ name, label, type: "number", min: "0", maxValue: "200", ...more });
  return form([field("all", every, { hint }), h("details", { class: "wide", open: rows.some((r) => r.class_id) }, h("summary", null, "A different number for one class"), h("div", { class: "grid" }, classes.map((c) => h("label", null, c.name, h("input", { type: "number", name: `c-${c.id}`, min: "0", max: "200", value: at(c.id) ?? "" })))))], { all: at("") ?? blank }, { done: "Saved", submit: async (v, el) => {
    const more = [...new FormData(el)].filter(([k, x]) => k.startsWith("c-") && x !== "").map(([k, x]) => ({ class_id: k.slice(2), best: Number(x) }));
    await rpc("save_ranking_rules", { p_org_id: o.id, p_level: level, p_rules: [...(v.all == null || v.all === "" ? [] : [{ best: Number(v.all) }]), ...more] }); refresh(); } });
}
export async function rankingPanel(o) {
  if (!["state", "club"].includes(o.type)) return [];
  const x = await rpc("ranking_list", { p_org_id: o.id }), mine = (l) => x.mine.filter((r) => r.level === l), states = x.state.filter((r) => !r.class_id)[0]?.best;
  return panel("Class rankings", h("p", null, o.type === "state" ? "Places at the State championship and the best other State and Regional events in the last 12 months. Members only." : "Members' best places in the club's scratch races this season."),
    x.open && table([["Class", (r) => h("a", { href: `#/org/${o.id}/ranking/${r.class_id}` }, r.code)], ["People", (r) => num(r.people)], ["Last change", (r) => when(r.at)]], x.rankings, "No rankings yet. They start with the first results that count."),
    x.open && h("p", { class: "actions" }, action("Work them out now", async () => { const n = await rpc("rank_now", { p_org_id: o.id }); toast(n ? `${n} ${n === 1 ? "ranking has" : "rankings have"} changed` : "Nothing has changed"); refresh(); }), h("small", null, "They follow new results every hour.")),
    h("h3", null, "How many results count"), o.type === "state" ? rules(o, "state", mine("state"), { every: "Best events besides the State championship", blank: 4, hint: "0: no ranking." })
      : rules(o, "club", mine("club"), { every: "Best races of the season", hint: `0: no ranking. Empty: ${states ? `as the State says, ${states}` : "no ranking, because the State has no rule for clubs"}.` }),
    o.type === "state" && h("h3", null, "Clubs with no rule of their own"), o.type === "state" && rules(o, "club", mine("club"), { every: "Best races of the season", hint: "Empty: those clubs have no ranking. A change reaches them overnight." }));
}
export async function ranking(o, id) {
  const [x, [st]] = await Promise.all([rpc("ranking_sheet", { p_org_id: o.id, p_class_id: id }), run(db.from("states_public").select("slug").eq("id", o.state_id ?? o.id))]);
  if (!code(id)) throw new AppError("This class was not found.");
  const club = o.type === "club", used = x.events.filter((e) => !e.note), path = `${base}/${st?.slug}/${club ? `c/${o.slug}/` : ""}rankings/${code(id).toLowerCase().replace(/[^a-z0-9]+/g, "-")}/`, link = (e, text) => h("a", { href: `#/org/${o.id}/results/${e.id ?? e.event}`, title: e.name }, text);
  const out = Object.values(x.out.reduce((m, r) => { (m[`${r.helm}|${r.why}`] ??= { ...r, at: [] }).at.push(r); return m; }, {}));
  return [h("h1", null, `${code(id)} ranking`, h("small", null, o.name)), h("p", { class: "actions" }, h("a", { class: "btn", href: `#/org/${o.id}/results` }, "All results"), x.lines.length > 0 && st && h("a", { class: "btn", href: path }, "See the public page")),
    x.best === 0 ? h("p", { class: "notice" }, "This class has no ranking. Say how many results count under Results.") : h("p", null, club ? (x.best === 1 ? "The best race counts." : `The best ${x.best} races count.`) : `The State championship and the best ${x.best === 1 ? "other event" : `${x.best} other events`} count.`, ` A missing score is ${x.lines.length + 1}.`),
    panel("Ranking", h("div", { class: "sheet", tabindex: "0", role: "region", "aria-label": "Ranking" }, table([["Place", (l) => num(l.rank)], ["Helm", (l) => h("strong", null, l.helm)], ["Sail", (l) => l.sail_no], ...(club ? [["Races sailed", (l) => num(l.scores.raced)]] : used.map((e) => [e.kind === "champ" ? "State" : date(e.date).replace(/^\w+, | \d{4}$/g, ""), (l) => { const s = l.scores.find((y) => y.event === e.id); return s?.place == null ? "" : s.counted ? num(s.place) : h("s", null, num(s.place)); }])), ["Total", (l) => h("strong", null, num(l.total))]], x.lines, "Nobody yet."))),
    out.length > 0 && panel("Left out", h("p", null, "These helms sailed, and are not in the ranking. Open the results to match a name or sail number, or correct the member or boat record."), table([["Helm", (r) => `${r.helm}, ${r.sail_no}`], ["Why", (r) => r.why], ["At", (r) => r.at.slice(0, 5).map((e, i) => [i > 0 && ", ", link(e, e.name)])]], out)),
    panel("Events", table([["Date", (e) => date(e.date)], ["Event", (e) => link(e, e.name)], ["Boats", (e) => num(e.entries)], ["Races", (e) => num(e.races)], ["Counts", (e) => e.note ?? "Yes"]], [...x.events].reverse()))];
}
