// Helpers for tests that need the local stack (npx supabase start).
import { execFileSync } from "node:child_process";
import { readFileSync } from "node:fs";

const project = readFileSync(new URL("../supabase/config.jsonc", import.meta.url), "utf8").match(/"project_id": "([^"]+)"/)[1];

export function sql(query) {
  const out = execFileSync("docker", ["exec", "-i", `supabase_db_${project}`, "psql", "-U", "postgres", "-XqAt", "-v", "ON_ERROR_STOP=1"], { input: query, encoding: "utf8" });
  return out.trim();
}

let env;
export function stack() {
  if (!env) {
    const raw = execFileSync("npx", ["supabase", "status", "-o", "env"], { encoding: "utf8", stdio: ["ignore", "pipe", "ignore"], cwd: new URL("..", import.meta.url) });
    env = Object.fromEntries([...raw.matchAll(/^([A-Z_0-9]+)="?(.*?)"?$/gm)].map((m) => [m[1], m[2]]));
  }
  return env;
}

export const PASSWORD = "local-portal-1";
/** Adds a sign-in to the local stack, with a role in the organisation that has this web name. */
export async function makeUser(email, slug, role) {
  const s = stack();
  if (!/^http:\/\/(127\.0\.0\.1|localhost):/.test(s.API_URL)) throw new Error("This only runs against the local stack.");
  const res = await fetch(`${s.API_URL}/auth/v1/admin/users`, { method: "POST", headers: { apikey: s.SERVICE_ROLE_KEY, authorization: `Bearer ${s.SERVICE_ROLE_KEY}`, "content-type": "application/json" }, body: JSON.stringify({ email, password: PASSWORD, email_confirm: true }) });
  if (!res.ok && res.status !== 422) throw new Error(`${email}: ${await res.text()}`);
  if (role) sql(`insert into public.user_roles (auth_user_id, org_id, role) select u.id, o.id, '${role}' from auth.users u, public.orgs o where u.email = '${email}' and o.slug = '${slug}' on conflict do nothing`);
}
