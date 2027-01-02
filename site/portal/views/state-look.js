// The Website screen of a State: its two colours, background and lettering. Clubs that have not picked their own colours take these two.
import { db, run, rpc, h, icon, head, right, form, action, toast, refresh, save, when, sys } from "../lib.js";
import { forgetLook, sitePreview, styleGuide } from "./look.js";
import { APPEARANCES, FONTS, STATE_DEFAULTS } from "../../assets/theme.js";

const KEYS = Object.keys(STATE_DEFAULTS), plain = (x) => JSON.stringify(KEYS.map((k) => x?.[k]));
let beside = "site";   // it stays put after a save
export async function stateWebsite(o) {
  const [site] = await run(db.from("state_site").select("*").eq("org_id", o.id));
  const guide = styleGuide("State"), preview = sitePreview(o), status = h("p", { role: "status" });
  let saved = site;
  const el = form([{ name: "brand_colour", label: "State colour", type: "color", hint: "For the banner." }, { name: "accent_colour", label: "Button colour", type: "color" }, h("small", null, "Shades are adjusted where needed, so text is always easy to read."),
    { name: "appearance", label: "Background", type: "choice", options: APPEARANCES }, { name: "font", label: "Lettering on your public pages", type: "choice", options: FONTS },
    h("p", { class: "notice" }, "Clubs that have not picked their own colours get these two. A club that has picked keeps its own.")], { ...STATE_DEFAULTS, ...site },
  { label: "Save draft", submit: async () => { await store(); toast("Draft saved. Publish when you are ready."); }, change: (x) => { guide.show({ ...x, font: null }); preview.show(x); } });
  async function store() { const row = el.read(); saved = await save(saved ? db.from("state_site").update(row).eq("org_id", o.id) : db.from("state_site").insert({ ...row, org_id: o.id })); say(); }
  const publish = action("Publish changes", async () => {
    if (!saved || plain(el.read()) !== plain(saved)) await store();
    await rpc("publish_state_site", { p_org_id: o.id }); forgetLook(); toast(o.on_site ? "Published. The Portal has the new colours now, and the public site has them in a few minutes." : "Published. The Portal has the new colours now."); refresh();
  }, { kind: "primary" });
  function say() {
    const typed = !saved || plain(el.read()) !== plain(saved), wait = plain(saved) !== plain(saved?.published); publish.disabled = !!saved && !typed && !wait;
    status.replaceChildren(...(saved && typed ? ["This screen has changes that are not saved yet."] : !saved ? ["Pick your colours, then publish them, or save a draft first."] : wait ? ["Your draft is saved, and not published yet."] : ["Published ", sys(when(saved.published_at)), "."]));
    if (!o.on_site) status.append(" Your State is not on the public site yet.");
  }
  el.addEventListener("input", say); say();
  const saver = el.querySelector(":scope > .actions .btn"); el.id = "site"; saver.setAttribute("form", "site"); saver.classList.remove("primary"); el.querySelector(":scope > .actions").remove();
  const side = h("div", { class: "chips", role: "group", "aria-label": "Beside the form" }, [["guide", "Style guide", "palette"], ["site", "Your State's pages", "monitor"]].map(([k, t, i]) => h("button", { type: "button", class: "chip", "data-key": k, onclick: () => open(k) }, icon(i), t)));
  const reset = h("button", { type: "button", class: "btn", onclick: () => { for (const k of KEYS) el.elements[k].value = (site?.published ?? STATE_DEFAULTS)[k]; el.dispatchEvent(new Event("input")); } }, "Undo changes");
  function open(k) { beside = k; for (const b of side.children) b.setAttribute("aria-pressed", String(b.dataset.key === k)); guide.el.hidden = k !== "guide"; preview.el.hidden = k !== "site"; }
  open(beside);
  return [head("Website", right(saver, publish)), status, h("div", { class: "lookout" }, h("section", { class: "panel" }, h("header", null, icon("sliders-horizontal"), h("h2", null, "Your State's look"), reset), el), h("div", { class: "beside-form" }, side, guide.el, preview.el))];
}
