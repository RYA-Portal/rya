// Feed API: a club's own system pushes its data here. Spec: docs/openapi.yaml
import { json, logFault, readJson, rpc, sha256 } from "../_shared/api.ts";

const MAX_ROWS = 500, MAX_RESULTS = 50;   // a results row is a whole event
const MAX_BYTES = 1_000_000;
const HTTP: Record<string, number> = { KEY_INVALID: 401, CLUB_NOT_ACTIVE: 403, KEY_SCOPE: 403, AREA_IS_PORTAL: 403, MEMBERS_CLOSED: 403, RESULTS_CLOSED: 403, RATE_LIMITED: 429 };
const REASON: Record<string, string> = {
  KEY_INVALID: "The key is missing, wrong, expired or revoked",
  CLUB_NOT_ACTIVE: "The club is not active",
  KEY_SCOPE: "This key is not allowed to use this area",
  AREA_IS_PORTAL: "This area is kept in the Portal. Ask your State admin to switch it to Feed",
  MEMBERS_CLOSED: "Member records are not open in your State yet",
  RESULTS_CLOSED: "Results are not open in your State yet",
  RATE_LIMITED: "Too many requests. The limit is 60 a minute",
};
const fail = (status: number, code: string, reason: string, headers = {}) =>
  json(status, { error: code, reason, help: `/help/api/#${code.toLowerCase().replaceAll("_", "-")}` }, headers);

Deno.serve(async (req) => {
  const area = new URL(req.url).pathname.match(/\/v1\/(club|officials|events|memberships|boats|results|status)\/?$/)?.[1];
  if (!area) return fail(404, "NOT_FOUND", "Use /feed/v1/club, /officials, /events, /memberships, /boats, /results or /status");
  if (req.method !== (area === "status" ? "GET" : "POST")) return fail(405, "METHOD_NOT_ALLOWED", `Use ${area === "status" ? "GET" : "POST"}`);
  try {
    const key = req.headers.get("x-club-key");
    if (!key) return fail(401, "KEY_INVALID", REASON.KEY_INVALID);
    const who = await rpc<{ club_id?: string; scopes?: string[]; error?: string }>("svc_check_key", { p_hash: await sha256(key), p_scope: area });
    if (who.error) return fail(HTTP[who.error] ?? 403, who.error, REASON[who.error] ?? "Refused", who.error === "RATE_LIMITED" ? { "retry-after": "60" } : {});

    if (area === "status") {
      const since = new Date(new URL(req.url).searchParams.get("since") ?? 0);
      if (isNaN(since.getTime())) return fail(422, "INVALID_FORMAT", "since must be a date and time, such as 2027-01-31T00:00:00Z");
      return json(200, await rpc("svc_feed_status", { p_club: who.club_id, p_since: since.toISOString(), p_members: who.scopes?.includes("memberships") ?? false, p_boats: who.scopes?.includes("boats") ?? false, p_results: who.scopes?.includes("results") ?? false }));
    }

    const body = await readJson(req, MAX_BYTES);
    if (body === null) return fail(413, "TOO_LARGE", "Send 1 MB or less at a time");
    if (body === undefined) return fail(400, "INVALID_JSON", "The body is not valid JSON");
    if (area === "club") {
      const row = Array.isArray(body) ? body[0] : body;
      if (typeof row !== "object" || row === null) return fail(422, "INVALID_BODY", "Send one club object");
      return json(200, await rpc("svc_feed_club", { p_club: who.club_id, p_row: row }));
    }
    const rows = Array.isArray(body) ? body : (body as { rows?: unknown })?.rows;
    if (!Array.isArray(rows) || rows.some((r) => typeof r !== "object" || r === null || Array.isArray(r))) return fail(422, "INVALID_BODY", "Send an array of rows");
    const most = area === "results" ? MAX_RESULTS : MAX_ROWS;
    if (rows.length > most) return fail(413, "TOO_LARGE", `Send ${most} rows or fewer at a time`);
    const out = await rpc<{ error?: string }>(`svc_feed_${area}`, { p_club: who.club_id, p_rows: rows });
    return out.error ? fail(HTTP[out.error] ?? 403, out.error, REASON[out.error] ?? "Refused") : json(200, out);
  } catch (err) {
    await logFault("feed", "FEED_ERROR", err);
    return fail(500, "SERVER_ERROR", "Something went wrong on our side. It is safe to send the same rows again");
  }
});
