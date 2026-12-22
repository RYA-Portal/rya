// mySailingResults tells us about new and changed clubs, one at a time or up to 200 in clubs[].
// Contract: design/mysailingresults-integration.md, "Inbound: Club Added API".
import { json, logFault, readJson, rpc, sha256 } from "../_shared/api.ts";

type Result = { http: number; body: Record<string, unknown> };

Deno.serve(async (req) => {
  if (req.method !== "POST") return json(405, { ok: false, error: "method_not_allowed" });
  try {
    const token = req.headers.get("authorization")?.match(/^Bearer\s+(\S+)$/i)?.[1];
    if (!token || !(await rpc<boolean>("svc_check_inbound", { p_hash: await sha256(token), p_scope: "msr_club_added" }))) {
      return json(401, { ok: false, error: "unauthorised" });
    }
    const body = await readJson(req, 1_000_000);
    if (body === null) return json(413, { ok: false, error: "too_large" });
    if (typeof body !== "object" || body === undefined || Array.isArray(body)) return json(400, { ok: false, error: "invalid_json" });

    const batch = (body as { clubs?: unknown }).clubs;
    if (batch === undefined) {
      const r = await rpc<Result>("svc_msr_club_added", { p: body });
      return json(r.http, r.body);
    }
    if (!Array.isArray(batch) || batch.length === 0 || batch.length > 200) return json(422, { ok: false, error: "invalid", fields: ["clubs"] });
    // One transaction per club, so one bad club does not stop the rest.
    const results = [];
    for (const club of batch) {
      try {
        const r = await rpc<Result>("svc_msr_club_added", { p: typeof club === "object" && club !== null ? club : {} });
        results.push({ http: r.http, ...r.body });
      } catch (err) {
        await logFault("integration", "MSR_CLUB_ADDED", err);
        results.push({ http: 500, ok: false, error: "server" });
      }
    }
    return json(207, { results });
  } catch (err) {
    await logFault("integration", "MSR_CLUB_ADDED", err);
    return json(500, { ok: false, error: "server" });
  }
});
