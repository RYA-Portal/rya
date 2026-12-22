// Signed links for people with no sign-in: read a ticket, or stop notices. The database never holds the token.
const SECRET = Deno.env.get("LINK_SECRET") ?? "";
export const ready = SECRET.length >= 32;
export type Purpose = "ticket" | "unsubscribe";

async function mac(purpose: Purpose, id: string): Promise<string> {
  const key = await crypto.subtle.importKey("raw", new TextEncoder().encode(SECRET), { name: "HMAC", hash: "SHA-256" }, false, ["sign"]);
  const buf = await crypto.subtle.sign("HMAC", key, new TextEncoder().encode(`${purpose}:${id}`));
  return [...new Uint8Array(buf)].map((b) => b.toString(16).padStart(2, "0")).join("");
}
export function same(a: string, b: string): boolean {
  let diff = a.length ^ b.length;
  for (let i = 0; i < a.length; i++) diff |= a.charCodeAt(i) ^ b.charCodeAt(i % (b.length || 1));
  return diff === 0;
}
export async function sign(purpose: Purpose, id: string): Promise<string> {
  if (!ready) throw new Error("LINK_SECRET is not set");
  return `${id}.${await mac(purpose, id)}`;
}
/** The id inside a token, or null when the token is not one of ours. */
export async function open(purpose: Purpose, token: unknown): Promise<string | null> {
  const m = typeof token === "string" && token.match(/^([0-9a-f-]{36})\.([0-9a-f]{64})$/);
  return ready && m && same(m[2], await mac(purpose, m[1])) ? m[1] : null;
}
