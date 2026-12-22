// Serves dist/ on http://127.0.0.1:3000 for local work.
import { createServer } from "node:http";
import { readFile, stat } from "node:fs/promises";
import { extname, join, normalize } from "node:path";
const dist = new URL("../dist", import.meta.url).pathname, port = Number(process.env.PORT ?? 3000), base = (process.env.BASE_PATH ?? "").replace(/\/$/, "");
const TYPES = { ".html": "text/html; charset=utf-8", ".js": "text/javascript", ".mjs": "text/javascript", ".css": "text/css", ".json": "application/json", ".svg": "image/svg+xml", ".png": "image/png", ".woff2": "font/woff2", ".ics": "text/calendar; charset=utf-8", ".yaml": "text/yaml; charset=utf-8", ".txt": "text/plain" };
createServer(async (req, res) => {
  let path = decodeURIComponent(new URL(req.url, "http://x").pathname);
  if (base && !path.startsWith(base + "/")) return res.writeHead(302, { location: base + "/" }).end();
  path = normalize(path.slice(base.length));
  let file = join(dist, path);
  try {
    if ((await stat(file)).isDirectory()) { if (!path.endsWith("/")) return res.writeHead(301, { location: base + path + "/" }).end(); file = join(file, "index.html"); }
    res.writeHead(200, { "content-type": TYPES[extname(file)] ?? "application/octet-stream", "access-control-allow-origin": "*", "cache-control": "no-store" }).end(await readFile(file));
  } catch { res.writeHead(404, { "content-type": TYPES[".html"] }).end(await readFile(join(dist, "404.html")).catch(() => "Not built yet. Run npm run build")); }
}).listen(port, "127.0.0.1", () => console.log(`http://127.0.0.1:${port}${base}/`));
