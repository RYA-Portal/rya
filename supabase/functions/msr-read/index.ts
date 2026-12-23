// Reads club events from the mySailingResults public list, for clubs whose events come from there.
// Called every hour by a schedule, with x-cron-secret. The list needs no key. Contact names, phones and emails in it are not kept.
import { json, logFault, rpc } from "../_shared/api.ts";

type Row = Record<string, unknown>;
const LIST = new URL("/api/events.php", Deno.env.get("MSR_API_URL") ?? "https://mysailingresults.com");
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
    return json(failed ? 502 : 200, { clubs: out });
  } catch (err) {
    await logFault("integration", "MSR_READ", err);
    return json(500, { error: "server" });
  }
});
