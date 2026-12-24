// <script src=".../embed/weather.js" data-club="smmc"></script>
// Shows the forecast for the club's next race days where the script sits, or for the coming days when there is no race this week.
(() => {
  const me = document.currentScript, root = new URL("..", me.src), box = document.createElement("div");
  me.after(box);
  const shadow = box.attachShadow({ mode: "open" });
  const el = (tag, text, props) => Object.assign(document.createElement(tag), text == null ? {} : { textContent: text }, props);
  const say = (text) => shadow.append(el("p", text));
  shadow.append(el("style", "ul{list-style:none;padding:0;margin:0}li{padding:.6em 0;border-bottom:1px solid #8884}a{color:inherit}strong{display:block;font-size:1.25em}span,small{display:block;opacity:.8;font-size:.9em}small{margin-top:.6em}"));
  const get = (p) => fetch(new URL(p, root)).then((r) => { if (!r.ok) throw new Error(String(r.status)); return r.json(); });
  (async () => {
    const path = (await get("embed/clubs.json"))[me.dataset.club];
    if (!path) return say("Weather not found. Check the club code in the embed code.");
    const f = await get("." + path + "weather.json"), days = f.days.filter((d) => Date.parse(d.until) > Date.now());
    // An old forecast is worse than none.
    if (!days.length || Date.now() - Date.parse(f.updated) > 12 * 36e5) throw new Error("old");
    const ul = el("ul");
    for (const d of days) {
      const li = el("li"), names = el("span");
      li.append(`${d.day}, ${d.hours}`, el("strong", [d.wind, d.from].filter(Boolean).join(" ")));
      li.append(el("span", [d.sky, d.gust != null && `${d.sky ? "gusts" : "Gusts"} to ${d.gust} kn`, d.rain != null && `${d.rain}% chance of rain`, d.temp != null && `${d.temp}\u00b0C`].filter(Boolean).join(", ")));
      d.events.forEach((e, i) => names.append(i ? ", " : "", el("a", e.name, { href: new URL(`events/${e.id}/`, root).href })));
      names.append(d.events.length ? ", " : "", d.place); li.append(names); ul.append(li);
    }
    const from = el("small", "Forecast from "); from.append(el("a", "Open-Meteo.com", { href: "https://open-meteo.com/" }), `, updated ${f.updated_text}.`);
    shadow.append(ul, from);
  })().catch(() => say("There is no forecast right now."));
})();
