// Builds the site against the local stack.
import { stack } from "../tests/stack.mjs";
const s = stack();
Object.assign(process.env, { SUPABASE_URL: s.API_URL, SUPABASE_ANON_KEY: s.ANON_KEY });
await import("./build-site.mjs");
