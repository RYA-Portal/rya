// Works the mySailingResults queue. Called every 5 minutes by a schedule, with x-cron-secret.
// The database decides what to send (svc_msr_claim) and what an answer means (svc_msr_result). Then the same for results.
import { json, logFault, rpc } from "../_shared/api.ts";
import { fromMsr } from "../../../site/assets/results-file.js";

type Job = { job: number; key_ref: string; hash: string; method: "POST" | "PATCH"; msr_event_id: number | null; payload: unknown; want: string };
type Boat = { sail_number: string; races: Record<string, number>; discarded_races: number[] };
type Upload = { event: string; class: string; set: string; key_ref: string; hash: string; look_first: boolean; body: { event_id: number; race_count: number; competitors: Boat[] } };
const API = Deno.env.get("MSR_API_URL") ?? "https://mysailingresults.com/api/v1";
const UPLOAD = new URL("/api/scoring/results-upload.php", API), SHOWN = new URL("/api/results/get_results.php", API);

/** After no answer: whether the results got through, from what mySailingResults shows everyone. Sending twice makes two import records there. */
async function arrived(u: Upload): Promise<boolean> {
  const url = new URL(SHOWN); url.searchParams.set("eventid", String(u.body.event_id));
  const res = await fetch(url, { headers: { accept: "application/json" }, signal: AbortSignal.timeout(20_000) });
  if (res.status === 404) return false;
  if (!res.ok) throw new Error(`mySailingResults results: HTTP ${res.status}`);
  const now = fromMsr(await res.json());
  if (!now || now.races.length !== u.body.race_count) return false;
  const nett = (b: Boat) => Object.entries(b.races).reduce((n, [k, v]) => n + (b.discarded_races.includes(Number(k.slice(1))) ? 0 : Number(v)), 0);
  const want = u.body.competitors.map((b) => `${b.sail_number} ${nett(b)}`).sort(), have = now.entries.map((e: { sail_no: string }, i: number) => `${e.sail_no} ${Number(now.check?.[i])}`).sort();
  return want.length === have.length && want.every((x, i) => x === have[i]);
}
async function upload(u: Upload, key: string): Promise<[number, unknown]> {
  try {
    if (u.look_first && await arrived(u)) return [200, {}];
    const res = await fetch(UPLOAD, { method: "POST", headers: { "content-type": "application/json", authorization: `Bearer ${key}` }, body: JSON.stringify(u.body), signal: AbortSignal.timeout(30_000) });
    return [res.status, await res.json().catch(() => ({}))];
  } catch { return [0, { error: "No answer from mySailingResults" }]; }
}

Deno.serve(async (req) => {
  const secret = Deno.env.get("CRON_SECRET");
  if (!secret || req.headers.get("x-cron-secret") !== secret) return json(401, { error: "unauthorised" });
  const tally: Record<string, number> = {};
  try {
    const stopped = new Set<string>();
    for (const j of await rpc<Job[]>("svc_msr_claim", { p_limit: 25 })) {
      let http = 0, body: unknown = {};
      const key = Deno.env.get(j.key_ref);
      if (!key || stopped.has(j.key_ref)) {
        http = 401; body = { error: "No key is installed under " + j.key_ref };
      } else {
        try {
          const res = await fetch(`${API}/events${j.method === "PATCH" ? "/" + j.msr_event_id : ""}`, {
            method: j.method,
            headers: { "content-type": "application/json", authorization: `Bearer ${key}` },
            body: JSON.stringify(j.payload),
            signal: AbortSignal.timeout(15_000),
          });
          http = res.status;
          body = await res.json().catch(() => ({}));
        } catch { http = 0; body = { error: "No answer from mySailingResults" }; }
      }
      if (http === 401) stopped.add(j.key_ref);
      const outcome = await rpc<string>("svc_msr_result", { p_job: j.job, p_http: http, p_hash: j.hash, p_want: j.want, p_body: body });
      tally[outcome] = (tally[outcome] ?? 0) + 1;
    }
    for (const u of await rpc<Upload[]>("svc_msr_upload_claim", { p_limit: 10 })) {
      const key = Deno.env.get(u.key_ref);
      const [http, body] = !key || stopped.has(u.key_ref) ? [401, { error: "No key is installed under " + u.key_ref }] : await upload(u, key);
      if (http === 401) stopped.add(u.key_ref);
      const outcome = "results " + await rpc<string>("svc_msr_upload_result", { p_event: u.event, p_class: u.class, p_set: u.set, p_http: http, p_hash: u.hash, p_body: body });
      tally[outcome] = (tally[outcome] ?? 0) + 1;
    }
    return json(200, tally);
  } catch (err) {
    await logFault("integration", "MSR_PUSH", err);
    return json(500, { error: "server", ...tally });
  }
});
