// <script src=".../embed/calendar.js" data-club="smmc" data-scope="club"></script>
// Lists the club's next events where the script sits. data-scope="state" lists State and National events for its classes.
(() => {
  const me = document.currentScript, root = new URL("..", me.src), box = document.createElement("div");
  me.after(box);
  const shadow = box.attachShadow({ mode: "open" });
  const el = (tag, text, props) => Object.assign(document.createElement(tag), text == null ? {} : { textContent: text }, props);
  const say = (text) => shadow.append(el("p", text));
  const css = el("style", "ul{list-style:none;padding:0;margin:0}li{padding:.6em 0;border-bottom:1px solid #8884}a{color:inherit;font-weight:600}span{display:block;opacity:.8;font-size:.9em}");
  shadow.append(css);
  const day = new Intl.DateTimeFormat("en-AU", { weekday: "short", day: "numeric", month: "short", year: "numeric", timeZone: "UTC" });
  const date = (d) => day.format(new Date(d + "T00:00:00Z"));
  const note = { provisional: "Provisional", reschedule_pending: "Date under review", postponed: "Postponed", withdrawn: "Cancelled" };
  const get = (p) => fetch(new URL(p, root)).then((r) => { if (!r.ok) throw new Error(String(r.status)); return r.json(); });
  (async () => {
    const path = (await get("embed/clubs.json"))[me.dataset.club];
    if (!path) return say("Calendar not found. Check the club code in the embed code.");
    const today = new Date().toLocaleDateString("sv-SE", { timeZone: "Australia/Sydney" });
    const list = (await get("." + path + "events.json"))[me.dataset.scope === "state" ? "state" : "club"].filter((e) => e.end >= today).slice(0, Number(me.dataset.limit) || 8);
    if (!list.length) return say("No events are listed yet.");
    const ul = el("ul");
    for (const e of list) {
      const li = el("li"), a = el("a", e.name, { href: e.url });
      li.append(a, el("span", [e.start === e.end ? date(e.start) : `${date(e.start)} to ${date(e.end)}`, e.venue, e.classes.join(", "), note[e.status]].filter(Boolean).join(", ")));
      ul.append(li);
    }
    shadow.append(ul);
  })().catch(() => say("The calendar could not load. Try again later."));
})();
