// The help form, the page that shows a question and its replies, and the unsubscribe page.
const $ = (s) => document.querySelector(s), api = $("meta[name=rya-api]")?.content, token = location.hash.slice(1);
const SAY = {
  EMAIL: "Check the email address.", FIELDS: "Fill in every field. The text can be up to 5,000 characters.", ORG: "Choose your club or State.",
  TOO_MANY: "That is the most we can take for now. Try again later.", CLOSED: "The form is closed right now. You can still sign in to the Portal and raise a ticket.",
  EMAIL_OFF: "This State takes questions in the Portal only. Sign in and raise a ticket.",
  GONE: "This link does not work any more. Links to confirm a question last 7 days.",
};
async function call(path, body) {
  let res;
  try { res = await fetch(`${api}/functions/v1/public/v1/${path}`, body && { method: "POST", headers: { "content-type": "application/json" }, body: JSON.stringify(body) }); }
  catch { throw new Error("The site could not be reached. Check your connection and try again."); }
  const out = await res.json().catch(() => ({}));
  if (!res.ok) throw new Error(SAY[out.error] ?? "Something went wrong. Try again in a few minutes.");
  return out;
}
const el = (tag, props, ...kids) => { const n = Object.assign(document.createElement(tag), props); n.append(...kids.filter(Boolean)); return n; };
const problem = (e) => el("p", { className: "notice error", role: "alert", textContent: e.message });
/** Runs the work behind a button, and shows what went wrong beside it. */
async function during(btn, box, work) {
  btn.disabled = true; box.replaceChildren();
  try { await work(); } catch (e) { box.replaceChildren(problem(e)); } finally { btn.disabled = false; }
}

const ask = $("[data-ask]");
if (ask && api) {
  call("help").then((r) => { for (const g of ask.querySelectorAll("optgroup")) if (r.off?.includes(g.querySelector("option")?.value)) g.remove(); ask.hidden = !r.open; }, () => {});
  const q = new URLSearchParams(location.search); if (q.has("for")) ask.elements.org.value = q.get("for");
  ask.addEventListener("submit", (e) => {
    e.preventDefault();
    during($("[data-ask] button"), $("[data-ask] [data-error]"), async () => {
      await call("help", Object.fromEntries(new FormData(ask)));
      const done = el("div", { className: "notice", tabIndex: -1 }, el("h3", { textContent: "Check your email" }), el("p", { textContent: `We sent a link to ${ask.elements.email.value}. Open it to send your question. If it does not arrive, look in your junk folder.` }));
      ask.replaceWith(done); done.focus();
    });
  });
}

const box = $("[data-ticket]");
if (box) {
  const when = (t) => new Date(t).toLocaleString("en-AU", { dateStyle: "medium", timeStyle: "short", timeZone: "Australia/Sydney" });
  const lines = (s) => s.split("\n").map((l) => el("p", { textContent: l }));
  const show = (t) => {
    const err = el("div");
    if (t.state === "unconfirmed") {
      const send = el("button", { type: "button", className: "btn primary", textContent: "Send my question" });
      send.addEventListener("click", () => during(send, err, async () => show(await call("ticket", { token, action: "confirm" }))));
      return box.replaceChildren(el("h2", { textContent: t.subject }), ...lines(t.body), el("p", { className: "actions" }, send), err);
    }
    const thread = el("ol", { className: "thread" }, ...t.messages.map((m) => el("li", null, el("p", null, el("strong", { textContent: m.mine ? "You" : "Reply" }), ` ${when(m.at)}`), ...lines(m.body))));
    const head = [el("h2", { textContent: t.subject }), el("p", { textContent: t.state === "closed" ? `${t.ref}. This question is closed.` : `${t.ref}. With ${t.with}. We email you when there is a reply.` }), thread];
    if (t.state === "closed") return box.replaceChildren(...head);
    const area = el("textarea", { id: "reply", rows: 5, maxLength: 5000, required: true }), send = el("button", { className: "btn primary", textContent: "Send reply" }), close = el("button", { type: "button", className: "btn", textContent: "Close my question" });
    const form = el("form", { className: "ask" }, el("label", { htmlFor: "reply", textContent: "Add a reply" }), area, el("p", { className: "actions" }, send, " ", close), err);
    form.addEventListener("submit", (e) => { e.preventDefault(); during(send, err, async () => show(await call("ticket", { token, action: "reply", body: area.value }))); });
    close.addEventListener("click", () => during(close, err, async () => show(await call("ticket", { token, action: "close" }))));
    box.replaceChildren(...head, form);
  };
  call("ticket", { token, action: "view" }).then(show, (e) => box.replaceChildren(problem(e)));
}

const stop = $("[data-unsubscribe]");
if (stop) {
  const show = (r) => {
    const err = el("div"), from = r.org ?? "the RYA Portal";
    const btn = (text, choice, kind = "") => { const b = el("button", { type: "button", className: `btn ${kind}`, textContent: text }); b.addEventListener("click", () => during(b, err, async () => show(await call("unsubscribe", { token, choice })))); return b; };
    stop.replaceChildren(
      el("p", { role: "status", textContent: { none: `You get calendar notices from ${from}.`, org: `You no longer get notices from ${from}.`, all: "You no longer get any notices." }[r.choice] }),
      el("p", { className: "actions" }, r.choice === "none" && btn(`Stop notices from ${from}`, "org", "primary"), " ", r.choice !== "all" && btn("Stop all notices", "all"), " ", r.choice !== "none" && btn("Send me notices again", "none")),
      el("p", { textContent: "You still get emails about your own requests and your access." }), err);
  };
  call("unsubscribe", { token }).then(show, (e) => stop.replaceChildren(problem(e)));
}
