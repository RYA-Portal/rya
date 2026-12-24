// Yellow cards and umpire penalties: the form and the list, for the results screen and the race day page. The rules and the scores are in the database.
import { h, form, table, badge } from "../lib.js";

export const KIND = { rule42: "Yellow flag, rule 42", umpire: "Umpire penalty" };
const STATUS = { issued: ["Stands", "plain"], contested: ["Contested", "b-provisional"], upheld: ["Upheld", "plain"], overturned: ["Overturned", "b-withdrawn"] };
const nth = (n) => `${n}${["st", "nd", "rd"][n - 1] ?? "th"}`;
export const cardBadge = (c) => badge(...STATUS[c.status]);
const effect = (c) => (c.status === "overturned" ? "None" : c.taken == null ? "Not known yet" : c.code ? `${c.code}${c.all ? " in every race" : ""}` : "No change");
const said = { true: "Took it", false: "Did not take it" };

/** buttons(card): what this person can do with it. */
export const cardTable = (cards, buttons) => table([["Race", (c) => `R${c.race}`], ["Boat", (c) => [h("strong", null, c.sail_no), ` ${c.helm}`]], ["Card", (c) => [KIND[c.kind], c.kind === "rule42" && c.nth && `, ${nth(c.nth)}`, c.judge && h("small", { class: "aft" }, c.judge), c.note && h("small", { class: "aft" }, c.note)]],
  ["Penalty", (c) => [c.penalty, h("small", { class: "aft" }, said[c.taken] ?? "Not known yet")]], ["Score", effect], ["Status", (c) => [cardBadge(c), c.reason && h("small", { class: "aft" }, c.reason)]], ["", (c) => c.waiting ? h("small", null, "To send") : h("span", { class: "actions" }, buttons(c))]], cards, "No cards.");

/** boats: [{fleet, sail_no, helm}]. submit gets what save_card takes. */
export function cardForm(boats, card, submit) {
  const key = (b) => `${b.fleet ?? ""}|${b.helm}`, list = [...boats].sort((a, b) => a.sail_no.localeCompare(b.sail_no, "en", { numeric: true }));
  return form([{ name: "boat", label: "Boat", type: "select", required: true, blank: "Choose a boat", options: list.map((b) => [key(b), [b.sail_no, b.helm, b.fleet].filter(Boolean).join(" ")]) }, { name: "race", label: "Race", type: "number", required: true, min: "1", maxValue: "99" },
    { name: "kind", label: "Card", type: "select", required: true, options: Object.entries(KIND) }, { name: "taken", label: "Did the boat take its penalty?", type: "select", required: false, blank: "Not known yet", options: [["true", "Yes"], ["false", "No"]], hint: "1st yellow flag: its turns. 2nd and later: it retired." },
    { name: "judge", label: "Judge or umpire", max: 160 }, { name: "note", label: "Note", max: 500, hint: "For the race officers and the State. Not public." }],
  { ...card, boat: card?.helm && key(card), kind: card?.kind ?? "rule42", taken: card?.taken == null ? "" : String(card.taken) },
  { label: card?.id ? "Save card" : "Give card", submit: ({ boat, taken, ...v }) => { const b = list.find((x) => key(x) === boat); return submit({ ...v, fleet: b.fleet ?? "", helm: b.helm, taken: taken == null ? null : taken === "true" }, b); } });
}
