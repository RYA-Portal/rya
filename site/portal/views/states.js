// The States, for ARYA: how far each one is, and whether it is on the public site.
import { h, rpc, table, action, toast, badge } from "../lib.js";

export async function states(o) {
  const rows = await rpc("state_overview"), off = rows.filter((s) => !s.on_site);
  const flip = (s) => action(s.on_site ? "Take off the site" : "Put on the site", async () => { await rpc("show_state", { p_state_id: s.id, p_on: !s.on_site }); toast(s.on_site ? "Off the public site within an hour or so" : "On the public site within an hour or so"); dispatchEvent(new Event("rya:reload")); },
    { kind: s.on_site ? "" : "primary", confirm: s.on_site ? `Take ${s.name} off the public site? Its clubs, calendar and results stop showing. Nothing is deleted, and people keep their access.` : `Has ${s.name} agreed? Its ${s.clubs} clubs and ${s.coming} coming events then show on the public site.${s.admins ? "" : " It has no State admin yet."}` });
  return [h("h1", null, "States", h("small", null, o.name)), h("p", null, "A State is set up here before it is on the public site, so its people can look and correct things first. Put it on the site when it agrees."),
    table([["State", (s) => h("a", { href: `#/org/${s.id}/calendar` }, s.name)], ["Public site", (s) => (s.on_site ? badge("On") : badge("Not yet", "b-provisional"))], ["State admins", (s) => (s.admins ? String(s.admins) : h("a", { href: `#/org/${s.id}/access` }, "None. Give access"))], ["Clubs", (s) => String(s.clubs)], ["Clubs with an admin", (s) => String(s.clubs_run)], ["Coming events", (s) => String(s.coming)], ["Email", (s) => (s.sends ? "On" : "Off")], ["", flip]], rows),
    off.length > 0 && h("p", null, "Clubs came from the list at radiosailing.org.au, and events come from mySailingResults every day. Email is switched on in System, for one State at a time.")];
}
