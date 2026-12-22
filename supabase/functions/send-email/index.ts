// Sends the email log through Resend, or through Gmail when the Send from address is a Gmail one. Called every minute by a schedule while something waits, with x-cron-secret.
// The database decides what to send (svc_email_claim) and what an answer means (svc_email_result).
import { json, logFault, rpc } from "../_shared/api.ts";
import { Gmail, isGmail } from "../_shared/gmail.ts";
import { sign } from "../_shared/links.ts";

type Mail = { id: string; key: string; from: string; site: string; org: string | null; reply_to: string | null; to: string; subject: string; body: string; kind: string; public_ticket: string | null; path: string };
const API = Deno.env.get("RESEND_API_URL") ?? "https://api.resend.com";
const line = (s: string) => s.replace(/\s+/g, " ").trim();
const esc = (s: string) => s.replace(/[&<>"']/g, (c) => `&#${c.charCodeAt(0)};`);

async function build(m: Mail) {
  const org = m.org ? line(m.org) : null, name = (org ? `${org} via RYA Portal` : "RYA Portal").replace(/["\\<>]/g, "");
  const [url, label] = m.public_ticket ? [`${m.site}help/ticket/#${await sign("ticket", m.public_ticket)}`, "Open your question"] : [`${m.site}portal/#${m.path}`, "Open the Portal"];
  const token = m.kind === "notice" ? await sign("unsubscribe", m.id) : null, stop = token && `${m.site}unsubscribe/#${token}`;
  const foot = `Sent ${org ? `for ${org} ` : ""}by the RYA Portal.`, privacy = `${m.site}privacy/`;
  return {
    from: `"${name}" <${m.from}>`, to: [m.to], subject: line(m.subject), ...(m.reply_to && { reply_to: m.reply_to }),
    text: [m.body, `${label}: ${url}`, `${foot}\nPrivacy: ${privacy}${stop ? `\nStop these notices: ${stop}` : ""}`].join("\n\n"),
    html: `<!doctype html><html lang="en-AU"><body style="margin:0;padding:24px;background:#f2f5f7;font:16px/1.5 Arial,sans-serif;color:#10222f"><div style="max-width:560px;margin:auto;background:#fff;padding:28px;border-radius:8px">`
      + m.body.split(/\n{2,}/).map((p) => `<p style="margin:0 0 16px">${esc(p).replaceAll("\n", "<br>")}</p>`).join("")
      + `<p style="margin:24px 0"><a href="${esc(url)}" style="background:#0b4a6f;color:#fff;padding:12px 20px;border-radius:6px;text-decoration:none;font-weight:bold">${label}</a></p>`
      + `<p style="margin:0;font-size:13px;color:#51636f">${esc(foot)} <a href="${esc(privacy)}" style="color:#51636f">Privacy</a>${stop ? ` <a href="${esc(stop)}" style="color:#51636f">Stop these notices</a>` : ""}</p></div></body></html>`,
    // The webhook gets the tag back, which is how a bounce finds its row in the log.
    tags: [{ name: "outbox_id", value: m.id }],
    ...(token && { headers: { "List-Unsubscribe": `<${Deno.env.get("SUPABASE_URL")}/functions/v1/public/v1/unsubscribe/${token}>`, "List-Unsubscribe-Post": "List-Unsubscribe=One-Click" } }),
  };
}

Deno.serve(async (req) => {
  const secret = Deno.env.get("CRON_SECRET");
  if (!secret || req.headers.get("x-cron-secret") !== secret) return json(401, { error: "unauthorised" });
  const tally: Record<string, number> = {}, key = Deno.env.get("RESEND_API_KEY"), gmail = new Gmail();
  try {
    let stop = false, misses = 0;
    for (const m of await rpc<Mail[]>("svc_email_claim", { p_limit: 20 })) {
      let http = -1, body: { id?: string; name?: string; message?: string } = {};
      if (!stop) {
        if (isGmail(m.from)) {
          const a = await gmail.send(await build(m), `${m.key}@${new URL(m.site).hostname}`);
          http = a.http; body = a;
        }
        else if (!key) { http = 401; body = { message: "RESEND_API_KEY is not set" }; }
        else {
          const mail = await build(m);
          try {
            const res = await fetch(`${API}/emails`, {
              method: "POST", headers: { "content-type": "application/json", authorization: `Bearer ${key}`, "idempotency-key": m.key },
              body: JSON.stringify(mail), signal: AbortSignal.timeout(8_000),
            });
            http = res.status;
            body = await res.json().catch(() => ({}));
          } catch { http = 0; body = { message: "No answer from Resend" }; }
        }
        misses = http === 0 || http >= 500 ? misses + 1 : 0;
        // The rest would fail the same way, so leave them for a later run.
        stop = [401, 403, 429].includes(http) || misses >= 2;
      }
      const outcome = await rpc<string>("svc_email_result", { p_id: m.id, p_http: http, p_error: body.name ?? null, p_message: body.message ?? null, p_provider_id: body.id ?? null });
      tally[outcome] = (tally[outcome] ?? 0) + 1;
    }
    return json(200, tally);
  } catch (err) {
    await logFault("integration", "EMAIL_SEND", err);
    return json(500, { error: "server", ...tally });
  } finally { gmail.close(); }
});
