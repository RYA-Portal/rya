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
