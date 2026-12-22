// Saves the public views of the local stack to data/preview.json, so the site can be built with no database.
import { writeFile } from "node:fs/promises";
import { fetchAll } from "./lib/load.mjs";
import { stack } from "../tests/stack.mjs";
const s = stack();
const data = await fetchAll(s.API_URL, s.ANON_KEY);
data.source = "preview";
await writeFile(new URL("../data/preview.json", import.meta.url), JSON.stringify(data, null, 1) + "\n");
console.log(Object.entries(data).filter(([, v]) => Array.isArray(v)).map(([k, v]) => `${k} ${v.length}`).join(", "));
