// Tells the Portal's error list about a script error on this page. Sends the page, the message and the browser name, nothing about the person.
const api = document.querySelector("meta[name=rya-api]")?.content || window.RYA?.url;
let left = 3;
export function report(err) {
  const message = String(err?.message ?? err ?? "");
  if (!api || !message || left-- <= 0) return;
  // The address after "#" can hold a private link, so only the Portal's own screen names are kept.
  const screen = window.RYA && /^#\/[\w/-]*$/.test(location.hash) ? location.hash : "", source = err?.stack?.split("\n").find((l) => l.includes("/")) ?? "";
  fetch(`${api}/functions/v1/public/v1/errors`, { method: "POST", keepalive: true, headers: { "content-type": "application/json" }, body: JSON.stringify({ page: location.pathname + screen, message, source: source.trim() }) }).catch(() => {});
}
// Errors from browser extensions and other sites have no file of ours in them.
addEventListener("error", (e) => { if (e.error && e.filename?.startsWith(location.origin)) report(e.error); });
addEventListener("unhandledrejection", (e) => { if (e.reason instanceof Error && e.reason.stack?.includes(location.origin)) report(e.reason); });
