// Sends mail from a Gmail address, for use before there is a domain to verify in Resend.
// SMTP with TLS from the first byte, because Edge Functions cannot reach ports 25 and 587.
export type Mail = { from: string; to: string[]; subject: string; text: string; html: string; reply_to?: string; headers?: Record<string, string> };
export type Answer = { http: number; id?: string; name?: string; message?: string };

const USER = (Deno.env.get("GMAIL_ADDRESS") ?? "").trim().toLowerCase();
const PASSWORD = (Deno.env.get("GMAIL_APP_PASSWORD") ?? "").replace(/\s/g, "");   // Google shows it in groups of four
const SERVER = new URL(Deno.env.get("GMAIL_SMTP_URL") ?? "smtps://smtp.gmail.com:465");
export const isGmail = (from: string) => from === USER || from.endsWith("@gmail.com");

const b64 = (s: string) => btoa(Array.from(new TextEncoder().encode(s), (b) => String.fromCharCode(b)).join(""));
/** A header value. Anything but plain ASCII goes in encoded words of at most 75 characters. */
const word = (s: string) => /^[\x20-\x7e]*$/.test(s) ? s : (s.match(/.{1,10}/gsu) ?? []).map((p) => `=?UTF-8?B?${b64(p)}?=`).join("\r\n ");

export function mime(m: Mail, id: string): string {
  const [, name, address] = m.from.match(/^"(.*)" <(.*)>$/)!, edge = `rya-${crypto.randomUUID()}`, plain = word(name) === name;
  const part = (type: string, body: string) => `--${edge}\r\nContent-Type: ${type}; charset=utf-8\r\nContent-Transfer-Encoding: base64\r\n\r\n${b64(body).replace(/.{76}/g, "$&\r\n")}\r\n`;
  const head = { From: `${plain ? `"${name}"` : word(name)} <${address}>`, To: m.to.join(", "), ...(m.reply_to && { "Reply-To": m.reply_to }), Subject: word(m.subject),
    Date: new Date().toUTCString().replace("GMT", "+0000"), "Message-ID": `<${id}>`, ...m.headers, "MIME-Version": "1.0", "Content-Type": `multipart/alternative; boundary="${edge}"` };
  return `${Object.entries(head).map(([k, v]) => `${k}: ${v}`).join("\r\n")}\r\n\r\n${part("text/plain", m.text)}${part("text/html", m.html)}--${edge}--\r\n`;
}

class Refused extends Error { constructor(public code: number, public step: string, text: string) { super(text); } }

/** One connection for a batch. Answers use HTTP numbers, so the database reads them the same way as Resend's. */
export class Gmail {
  #conn: Deno.Conn | null = null;

  async #say(line: string | null, step: string, want: number): Promise<void> {
    if (line !== null) for (let b = new TextEncoder().encode(line + "\r\n"); b.length;) b = b.subarray(await this.#conn!.write(b));
    const buf = new Uint8Array(4096), dec = new TextDecoder();
    let text = "";
    while (!/^\d{3} .*\r\n$/m.test(text)) {
      const n = await this.#conn!.read(buf);
      if (n === null) throw new Error("Gmail closed the connection");
      text += dec.decode(buf.subarray(0, n), { stream: true });
    }
    if (Number(text.slice(0, 3)) !== want) throw new Refused(Number(text.slice(0, 3)), step, text.replace(/\s+/g, " ").trim().slice(0, 300));
  }

  async send(m: Mail, id: string): Promise<Answer> {
    const from = m.from.match(/<(.*)>$/)![1];
    if (!PASSWORD || from !== USER) return { http: 401, message: "GMAIL_ADDRESS and GMAIL_APP_PASSWORD must be set, and match the Send from address" };
    // Closing the connection makes a stuck read or write fail.
    const timer = setTimeout(() => this.close(), 10_000);
    try {
      if (!this.#conn) {
        const at = { hostname: SERVER.hostname, port: Number(SERVER.port) };
        this.#conn = await (SERVER.protocol === "smtps:" ? Deno.connectTls(at) : Deno.connect(at));
        await this.#say(null, "hello", 220);
        await this.#say("EHLO rya-portal", "hello", 250);
        await this.#say(`AUTH PLAIN ${b64(`\0${USER}\0${PASSWORD}`)}`, "sign-in", 235);
      }
      await this.#say(`MAIL FROM:<${from}>`, "from", 250);
      for (const to of m.to) await this.#say(`RCPT TO:<${to}>`, "to", 250);
      await this.#say("DATA", "data", 354);
      await this.#say(`${mime(m, id).replace(/^\./gm, "..")}.`, "data", 250);
      return { http: 200, id };
    } catch (err) {
      this.close();
      const message = err instanceof Error ? err.message : "No answer from Gmail";
      if (!(err instanceof Refused)) return { http: 0, message };
      if (/\b[45]\.4\.5\b|sending limit/i.test(message)) return { http: 429, name: "daily_quota_exceeded", message };
      if (err.code < 500) return { http: 503, message };
      return { http: err.step === "sign-in" ? 401 : 422, message };
    } finally { clearTimeout(timer); }
  }

  close(): void {
    try { this.#conn?.close(); } catch { /* already closed */ }
    this.#conn = null;
  }
}
