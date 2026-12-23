// Reads club events, and their results, from what mySailingResults shows everyone, for clubs that keep them there.
// Called every hour by a schedule, with x-cron-secret. It needs no key. Contact names, phones, emails and bank details in the answers are not kept.
import { json, logFault, rpc } from "../_shared/api.ts";
import { fromMsr } from "../../../site/assets/results-file.js";

type Row = Record<string, unknown>;
const LIST = new URL("/api/events.php", Deno.env.get("MSR_API_URL") ?? "https://mysailingresults.com");
const RESULTS = new URL("/api/results/get_results.php", LIST);
const PERIODS = ["upcoming", "live", "results"], PAGE = 200, MAX_PAGES = 10;

/** Every page of one period. A failed page throws, so a half-read list never looks like removed events. */
async function read(club: number, period: string): Promise<Row[]> {
  const out: Row[] = [];
  for (let page = 0; page < MAX_PAGES; page++) {
    const url = new URL(LIST);
    url.search = new URLSearchParams({ club_id: String(club), period, limit: String(PAGE), offset: String(page * PAGE) }).toString();
    const res = await fetch(url, { headers: { accept: "application/json" }, signal: AbortSignal.timeout(20_000) });
    if (!res.ok) throw new Error(`mySailingResults list: HTTP ${res.status}`);
    const body = await res.json();
    if (!body?.ok || !Array.isArray(body.events)) throw new Error("mySailingResults list: not in the expected form");
    out.push(...body.events);
    if (!body.hasMore) return out;
  }
  throw new Error("mySailingResults list: too many pages");
}

/** One event's results: entries, races and their nett scores. Null when none are there yet. */
async function readResults(id: number) {
  const url = new URL(RESULTS);
  url.searchParams.set("eventid", String(id));
  const res = await fetch(url, { headers: { accept: "application/json" }, signal: AbortSignal.timeout(20_000) });
  if (!res.ok) throw new Error(`mySailingResults results: HTTP ${res.status}`);
  const body = await res.json();
  if (!body?.ok || Number(body.event?.eventid) !== id) throw new Error("mySailingResults results: not in the expected form");
  return fromMsr(body);
}

const day = (v: unknown) => String(v ?? "").slice(0, 10);
const keep = (e: Row, results: boolean) => ({
  id: e.id, title: e.title, start_date: day(e.startDate), end_date: day(e.endDate), start_time: e.startTime || null, end_time: e.endTime || null,
  class_id: e.classId, type_id: e.typeId, cancelled: e.cancelled === true, postponed: e.postponed === true, venue: e.venueName ?? "", results,
});

Deno.serve(async (req) => {
  const secret = Deno.env.get("CRON_SECRET");
  if (!secret || req.headers.get("x-cron-secret") !== secret) return json(401, { error: "unauthorised" });
  const out: Row[] = [];
  let failed = false;
  try {
    const since = day(new Date(Date.now() - 365 * 86_400_000).toISOString());   // older results stay on mySailingResults only
    for (const c of await rpc<{ club: string; msr_club_id: number }[]>("svc_msr_read_clubs", {})) {
      try {
        const rows = new Map<unknown, Row>();
        for (const period of PERIODS) {
          for (const e of await read(c.msr_club_id, period)) {
            const row = keep(e, period === "results");
            if (Number(e.clubId) === c.msr_club_id && row.start_date >= since) rows.set(e.id, row);
          }
        }
        out.push({ msr_club_id: c.msr_club_id, ...await rpc<Row>("svc_msr_read", { p_club: c.club, p_rows: [...rows.values()], p_complete: true }) });
      } catch (err) {
        failed = true;
        await logFault("integration", "MSR_READ", err);
      }
    }
    let results = 0;
    for (const d of await rpc<{ event: string; msr_event_id: number }[]>("svc_msr_results_due", { p_limit: 25 })) {
      try {
        const p = await readResults(d.msr_event_id);
        if ((await rpc<Row>("svc_msr_results", { p_event: d.event, p })).status !== "unchanged") results++;
      } catch (err) {
        failed = true;
        await rpc("svc_msr_results", { p_event: d.event, p: null });   // so one bad event does not hold up the others
        await logFault("integration", "MSR_RESULTS", err);
      }
    }
    return json(failed ? 502 : 200, { clubs: out, results });
  } catch (err) {
    await logFault("integration", "MSR_READ", err);
    return json(500, { error: "server" });
  }
});
