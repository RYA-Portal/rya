// A club's season Notice of Race: one notice for its regular racing, sent to ARYA. Feed clubs write it here too.
import { db, h, run, rpc, form, panel, table, action, modal, toast, when, go, base, isSystem, has, today, none } from "../lib.js";
import { seasonPaper } from "../../assets/nor.js";
import { norBadge, printed } from "./nor.js";

/** Mirrors app.can_write_season. */
export const writesSeason = (o) => isSystem() || has(o.id, "club_admin", "race_officer") || has(o.state_id, "state_admin", "regatta_officer");
const FIELDS = (second) => [{ name: "eligibility", label: "Who can race", type: "textarea", rows: 3, max: 2000, wide: true, needed: true, hint: "Such as members, and visitors who belong to another affiliated club." }, { name: "instructions", label: "Where to find the sailing instructions", type: "textarea", rows: 2, max: 2000, wide: true, needed: true },
  { name: "contact_name", label: "Contact", needed: true, max: 120, hint: "Ask first: the name is on the public page." }, { name: "contact_email", label: "Email", type: "email", needed: true, max: 254 }, { name: "contact_phone", label: "Phone", type: "tel", max: 40 },
  { name: "contact_public", label: "They agree to show this email address and phone number to the public", type: "checkbox", hint: "Without this, only the State and ARYA see them." }, { name: "notes", label: "Notes", type: "textarea", rows: 3, max: 4000, wide: true },
  second && { name: "changed", label: "What has changed", type: "textarea", rows: 2, max: 1000, wide: true, needed: true, hint: "Shown on the public page." }];
const pack = (v) => { const { changed = null, ...d } = v; return { details: { ...d, contact_public: d.contact_public ? "yes" : null }, changed }; };

export async function seasonNor(o, id) {
  const seasons = await run(db.from("seasons").select("*").eq("org_id", o.state_id).order("start_date")), title = h("h1", null, "Season notice", h("small", null, o.name));
  const s = seasons.find((x) => x.id === id) ?? seasons.find((x) => x.end_date >= today()) ?? seasons.at(-1);
  if (!s) return [title, none("Your State has not added a season yet.")];
  const here = `/org/${o.id}/season-nor/${s.id}`, [f, rows] = await Promise.all([rpc("season_facts", { p_club_id: o.id, p_season_id: s.id }), run(db.from("season_nors").select("*").eq("club_id", o.id).eq("season_id", s.id).order("version", { ascending: false }))]);
  const draft = rows.find((n) => n.status === "draft"), out = rows.find((n) => n.status === "published"), starting = new URLSearchParams(location.hash.split("?")[1]).has("new");
  const pick = h("select", { "aria-label": "Season", onchange: (e) => go(`/org/${o.id}/season-nor/${e.target.value}`) }, seasons.map((x) => h("option", { value: x.id }, x.label))); pick.value = s.id;
  const printer = (node) => h("button", { type: "button", class: "btn", onclick: () => printed(node()) }, "Print or save as PDF");
  const top = [title, h("p", null, "One Notice of Race for your club's regular racing. It goes to ARYA, for insurance."), seasons.length > 1 && h("p", { class: "actions" }, pick), h("p", null, `${s.label} has ${f.days.length} race sessions in your calendar.`),
    out && h("p", null, `Version ${out.version} is published. `, out.to_arya_at ? `Sent to ARYA ${when(out.to_arya_at)}. ` : "It goes to ARYA once ARYA has an address in the Portal. ", h("a", { href: `${base}/${f.state_slug}/c/${o.slug}/season/${s.label}/` }, "See the public page"), h("small", null, " A new version shows there within an hour or so."))];
  if (!draft && out && !starting) return [...top, panel(`Version ${out.version}`, h("p", { class: "actions" }, h("a", { class: "btn", href: `#${here}?new` }, "Write a new version"), printer(() => seasonPaper(out.facts, out.details, h))), seasonPaper(out.facts, out.details, h)),
    rows.length > 1 && h("details", null, h("summary", null, "Versions"), table([["Version", (n) => String(n.version)], ["Status", (n) => norBadge(n.status)], ["Published", (n) => when(n.published_at)], ["What changed", (n) => n.changed ?? ""]], rows))];
  if (!f.days.length) return [...top, none("Put this season's race days in your calendar first.")];
  const from = (draft ?? out)?.details, store = () => { const p = pack(el.read()); return rpc("save_season_nor", { p_club_id: o.id, p_season_id: s.id, p_details: p.details, p_changed: p.changed }); }, paper = () => seasonPaper(f, pack(el.read()).details, h);
  const el = form(FIELDS(!!out), { ...from, contact_public: from?.contact_public === "yes", changed: draft?.changed }, { label: "Save draft", submit: async () => { await store(); toast("Draft saved"); go(here); },
    extra: [action("Publish and send to ARYA", async () => { if (!el.reportValidity()) return; await rpc("publish_season_nor", { p_id: await store() }); toast("Published"); go(here); }, { confirm: `Publish the season Notice of Race for ${s.label}? It has the ${f.days.length} race sessions in your calendar now.` }),
      h("button", { type: "button", class: "btn", onclick: () => { modal("Preview", h("div", null, h("p", { class: "actions" }, printer(paper)), paper())); } }, "Preview"),
      draft && action("Delete draft", async () => { await rpc("delete_season_nor", { p_id: draft.id }); toast("Draft deleted"); go(here); }, { confirm: "Delete this draft? What is published stays as it is." })] });
  return [...top, h("p", null, "The race days, series and venue come from your calendar."), el];
}
