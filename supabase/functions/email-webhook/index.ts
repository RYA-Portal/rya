// Resend tells us what became of each email. Signed the Svix way: base64 HMAC-SHA256 of "id.timestamp.body".
import { json, logFault, rpc } from "../_shared/api.ts";
import { same } from "../_shared/links.ts";

type Event = { type?: string; data?: { to?: string[]; tags?: Record<string, string>; bounce?: { type?: string; message?: string }; failed?: { reason?: string }; suppressed?: { message?: string } } };
const UUID = /^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$/;

async function genuine(req: Request, body: string): Promise<boolean> {
  const secret = Deno.env.get("RESEND_WEBHOOK_SECRET"), id = req.headers.get("svix-id"), at = req.headers.get("svix-timestamp"), given = req.headers.get("svix-signature");
  if (!secret || !id || !at || !given || !(Math.abs(Date.now() / 1000 - Number(at)) <= 300)) return false;
  const raw = Uint8Array.from(atob(secret.replace(/^whsec_/, "")), (c) => c.charCodeAt(0));
  const key = await crypto.subtle.importKey("raw", raw, { name: "HMAC", hash: "SHA-256" }, false, ["sign"]);
  const mac = btoa(String.fromCharCode(...new Uint8Array(await crypto.subtle.sign("HMAC", key, new TextEncoder().encode(`${id}.${at}.${body}`)))));
  // During a change of secret Resend sends more than one signature.
  return given.split(" ").some((s) => s.startsWith("v1,") && same(s.slice(3), mac));
}

Deno.serve(async (req) => {
  if (req.method !== "POST") return json(405, { error: "method" });
  const text = await req.text();
  if (text.length > 100_000 || !(await genuine(req, text))) return json(401, { error: "unauthorised" });
  try {
    const { type, data } = JSON.parse(text) as Event, tag = data?.tags?.outbox_id;
    const outcome = await rpc<string>("svc_email_event", {
      p_outbox: tag && UUID.test(tag) ? tag : null, p_type: type ?? "", p_to: data?.to ?? [], p_bounce: data?.bounce?.type ?? null,
      p_message: data?.bounce?.message ?? data?.failed?.reason ?? data?.suppressed?.message ?? null,
    });
    return json(200, { outcome });
  } catch (err) {
    await logFault("integration", "EMAIL_WEBHOOK", err);
    return json(500, { error: "server" });   // Resend tries again later
  }
});
