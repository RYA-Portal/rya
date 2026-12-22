// Works the mySailingResults queue. Called every 5 minutes by a schedule, with x-cron-secret.
// The database decides what to send (svc_msr_claim) and what an answer means (svc_msr_result).
import { json, logFault, rpc } from "../_shared/api.ts";

type Job = { job: number; key_ref: string; hash: string; method: "POST" | "PATCH"; msr_event_id: number | null; payload: unknown; want: string };
const API = Deno.env.get("MSR_API_URL") ?? "https://mysailingresults.com/api/v1";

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
      if (http === 401 || http === 403) stopped.add(j.key_ref);
      const outcome = await rpc<string>("svc_msr_result", { p_job: j.job, p_http: http, p_hash: j.hash, p_want: j.want, p_body: body });
      tally[outcome] = (tally[outcome] ?? 0) + 1;
    }
    return json(200, tally);
  } catch (err) {
    await logFault("integration", "MSR_PUSH", err);
    return json(500, { error: "server", ...tally });
  }
});
