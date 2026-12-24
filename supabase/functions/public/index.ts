// The few things a visitor can do without a sign-in: ask for help, stop notices, report a page error.
//   GET  /public/v1/help            is the form open, and which States have email off
//   POST /public/v1/help            ask a question; an email with a link confirms it
//   POST /public/v1/ticket          {token, action: view | confirm | reply | close, body}
//   POST /public/v1/unsubscribe     {token, choice: org | all | none}; with the token in the address, one-click (RFC 8058)
//   POST /public/v1/errors          {page, message, source}
import { json, logFault, readJson, rpc, sha256 } from "../_shared/api.ts";
import { open, ready } from "../_shared/links.ts";

const CORS = { "access-control-allow-origin": "*", "access-control-allow-headers": "content-type", "access-control-allow-methods": "GET, POST", "access-control-max-age": "86400" };
const reply = (status: number, body: unknown) => json(status, body, CORS);
const text = (v: unknown, max: number) => (typeof v === "string" ? v.slice(0, max) : null);
const UUID = /^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$/;
/** Only a salted hash of the address is kept, and only for the rate limits. */
const visitor = async (req: Request) => (await sha256(`${Deno.env.get("LINK_SECRET")}|${req.headers.get("x-forwarded-for")?.split(",")[0].trim() ?? ""}`)).slice(0, 32);
function browser(ua: string): string {
  const m = ua.match(/(Edg|OPR|SamsungBrowser|Firefox|FxiOS|CriOS|Chrome)\/(\d+)/) ?? ua.match(/(Version)\/(\d+).*Safari/);
  return m ? `${({ Edg: "Edge", OPR: "Opera", FxiOS: "Firefox iOS", CriOS: "Chrome iOS", Version: "Safari" } as Record<string, string>)[m[1]] ?? m[1]} ${m[2]}` : "Other";
}

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response(null, { status: 204, headers: CORS });
  const [what, token] = new URL(req.url).pathname.replace(/^.*\/public\/v1\//, "").split("/");
  try {
    if (what === "help" && req.method === "GET") return reply(200, { open: ready && await rpc<boolean>("svc_help_open", {}), off: await rpc<string[]>("svc_help_off", {}) });
    if (req.method !== "POST") return reply(405, { error: "METHOD" });
    if (what === "unsubscribe" && token) {
      const id = await open("unsubscribe", token);
      return id && await rpc("svc_unsubscribe", { p_outbox: id, p_choice: "org" }) ? reply(200, { ok: true }) : reply(404, { error: "GONE" });
    }
    const b = await readJson(req, 20_000) as Record<string, unknown> | null | undefined;
    if (!b || typeof b !== "object") return reply(400, { error: "FIELDS" });

    if (what === "help") {
      if (!ready) return reply(503, { error: "CLOSED" });
      if (b.website) return reply(202, {});   // a field people cannot see; only robots fill it in
      if (typeof b.org !== "string" || !UUID.test(b.org)) return reply(422, { error: "ORG" });
      const r = await rpc<{ http: number; error?: string }>("svc_ticket_request", { p_org: b.org, p_email: text(b.email, 300), p_category: text(b.category, 40), p_subject: text(b.subject, 200), p_body: text(b.body, 6000), p_ip: await visitor(req) });
      return reply(r.http, r.error ? { error: r.error } : {});
    }
    if (what === "ticket") {
      const id = await open("ticket", b.token);
      if (!id) return reply(404, { error: "GONE" });
      if (b.action === "reply" || b.action === "close") {
        const r = await rpc<{ http: number; error?: string }>("svc_ticket_reply", { p_id: id, p_body: text(b.body, 6000), p_close: b.action === "close" });
        if (r.error) return reply(r.http, { error: r.error });
      }
      const t = await rpc<unknown>(b.action === "confirm" ? "svc_ticket_confirm" : "svc_ticket_view", { p_id: id });
      return t ? reply(200, t) : reply(404, { error: "GONE" });
    }
    if (what === "unsubscribe") {
      const id = await open("unsubscribe", b.token), r = id && await rpc<unknown>("svc_unsubscribe", { p_outbox: id, p_choice: text(b.choice, 4) });
      return r ? reply(200, r) : reply(404, { error: "GONE" });
    }
    if (what === "errors") {
      await rpc("svc_client_error", { p_page: text(b.page, 500), p_message: text(b.message, 1000), p_source: text(b.source, 500), p_browser: browser(req.headers.get("user-agent") ?? ""), p_ip: await visitor(req) });
      return reply(202, {});
    }
    return reply(404, { error: "NOT_FOUND" });
  } catch (err) {
    await logFault("portal", "PUBLIC_API", err);
    return reply(500, { error: "SERVER" });
  }
});
