// Reads the public views, either live or from the saved preview copy. The build never uses a private key.
import { readFile } from "node:fs/promises";
const VIEWS = { states: "states_public", classes: "classes_public", clubs: "clubs_public", venues: "venues_public", officials: "officials_public", events: "calendar_public", keyDates: "key_dates_public", sites: "club_sites_public", stateSites: "state_sites_public", help: "help_public", privacy: "privacy_public", join: "join_public", nors: "nor_public", seasonNors: "season_nor_public", results: "results_public", resultLines: "result_lines_public", series: "series_public", seriesLines: "series_lines_public", rankings: "rankings_public", rankingLines: "ranking_lines_public" };
const ORDER = { events: "start_date,start_time.nullsfirst,name,id", clubs: "name,id", officials: "sort,person_name", help: "sort,slug", keyDates: "start_date,label", venues: "name,id", states: "name", classes: "code", sites: "club_id", stateSites: "state_id", privacy: "org_slug", join: "club_id,start_date,sort,name", nors: "event_id", seasonNors: "club_id", results: "event_id,id", resultLines: "set_id,fleet,rank,id", series: "id", seriesLines: "series_id,rank,nett,sail_no,name", rankings: "org_id,class,season.nullsfirst", rankingLines: "ranking_id,rank,name" };

export async function fetchAll(base, key) {
  const out = { source: "live", asOf: new Date().toISOString() };
  for (const [name, view] of Object.entries(VIEWS)) {
    out[name] = [];
    for (let from = 0; ; from += 1000) {
      const res = await fetch(`${base}/rest/v1/${view}?select=*&order=${ORDER[name]}`, { headers: { apikey: key, range: `${from}-${from + 999}` } });
      if (!res.ok) throw new Error(`${view}: HTTP ${res.status}`);
      const rows = await res.json();
      out[name].push(...rows);
      if (rows.length < 1000) break;
    }
  }
  return out;
}
export async function load({ api, key }) {
  if (api && key) return fetchAll(api, key);
  return JSON.parse(await readFile(new URL("../../data/preview.json", import.meta.url), "utf8"));
}
