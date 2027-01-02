// Page templates for the public site. Every value goes through html`...`, which escapes it.
import { html, raw, el } from "./html.mjs";
import { md } from "../../site/assets/md.js";
import { CLASS_HUES, classIcon, inState, look, SECTIONS } from "../../site/assets/theme.js";
import { norPaper, seasonPaper } from "../../site/assets/nor.js";
import { addDays } from "./ics.mjs";

// Who owns the RYA Portal and the data entered in it (John, 31 Dec 2026).
const OWNER = "New South Wales Radio Yachting Association Inc";
const MONTHS = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"];
const LONG = ["January", "February", "March", "April", "May", "June", "July", "August", "September", "October", "November", "December"];
const DAYS = ["Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"];
const TIERS = { national: "National", state: "State", regional: "Regional", club: "Club" };
const STATUS = { provisional: "Provisional", reschedule_pending: "Date under review", postponed: "Postponed", withdrawn: "Cancelled" };

const parts = (d) => ({ y: +d.slice(0, 4), m: +d.slice(5, 7) - 1, d: +d.slice(8), w: new Date(d + "T00:00:00Z").getUTCDay() });
export const longDate = (d) => { const p = parts(d); return `${DAYS[p.w]} ${p.d} ${LONG[p.m]} ${p.y}`; };
export function dateRange(a, b) {
  if (a === b) return longDate(a);
  const p = parts(a), q = parts(b);
  if (p.y !== q.y) return `${longDate(a)} to ${longDate(b)}`;
  return p.m === q.m ? `${DAYS[p.w]} ${p.d} to ${DAYS[q.w]} ${q.d} ${LONG[p.m]} ${p.y}` : `${DAYS[p.w]} ${p.d} ${LONG[p.m]} to ${DAYS[q.w]} ${q.d} ${LONG[q.m]} ${p.y}`;
}
export const clock = (t) => { const [h, m] = t.split(":").map(Number); return `${h % 12 || 12}${m ? ":" + String(m).padStart(2, "0") : ""} ${h < 12 ? "am" : "pm"}`; };
export const https = (u) => (/^https:\/\//i.test(u ?? "") ? u : null);
const webUrl = (u) => (/^https?:\/\//i.test(u ?? "") ? u : null);

export function pages(data, cfg) {
  const u = (p) => cfg.base + p;
  const asset = (p) => (p?.startsWith("/assets/") ? u(p) : https(p));
  const abs = (p) => cfg.origin + u(p);
  const classBy = Object.fromEntries(data.classes.map((c) => [c.code, c]));
  const stateBy = Object.fromEntries(data.states.map((s) => [s.slug, s]));
  const stateLook = Object.fromEntries((data.looks ?? []).map((s) => [data.states.find((x) => x.id === s.org_id)?.slug, s.published])), nationalLook = data.looks?.find((s) => s.type === "national")?.published;
  const clubState = Object.fromEntries(data.clubs.map((c) => [c.id, c.state_slug]));
  const siteBy = Object.fromEntries(data.sites.map((s) => [s.club_id, inState(s.published, stateLook[clubState[s.club_id]])]));
  const by = (list, key) => list.reduce((m, x) => ((m[x[key]] ??= []).push(x), m), {});
  const officialsBy = by(data.officials, "org_id"), venuesBy = by(data.venues, "org_id");
  const norBy = Object.fromEntries((data.nors ?? []).map((n) => [n.event_id, n]));
  const resultBy = Object.fromEntries((data.results ?? []).map((r) => [r.event_id, r])), linesBy = by(data.resultLines ?? [], "set_id"), standingsBy = by(data.seriesLines ?? [], "series_id");
  const clubPath = (c) => `/${c.state_slug}/c/${c.slug}/`;
  const hostPath = (e) => (e.host_type === "club" && e.state_slug ? `/${e.state_slug}/c/${e.host_slug}/` : e.host_type === "state" ? `/${e.host_slug}/` : e.state_slug ? `/${e.state_slug}/` : "/");
  const live = (e) => e.end_date >= cfg.today;

  const sail = () => html`<svg class="sail" viewBox="0 0 24 36" aria-hidden="true"><path d="M4 34V2c9 8 15 19 16 32z"/></svg>`;
  const classTag = (code) => html`<span class="cls">${classIcon(code) ? html`<svg class="emblem" viewBox="0 0 50 30" aria-hidden="true"><use href="${u("/assets/classes.svg")}?v=${cfg.version}#${classIcon(code)}"/></svg>` : sail()}${code}</span>`;
// Results kept here, and links to those that a club keeps on mySailingResults.
  const latestResults = (rows, n, series) => {
    const at = (e) => (resultBy[e.id] && resultBy[e.id].status !== "withdrawn" ? u(`/events/${e.id}/results/`) : https(e.results_url)), done = rows.filter(at).sort((a, b) => b.end_date.localeCompare(a.end_date)).slice(0, n), away = done.filter((e) => !at(e).startsWith("/")).length;
    return (done.length > 0 || series) && html`<section><h2>Latest results</h2>${done.length > 0 && html`<ul class="results">${done.map((e) => html`<li><a href="${at(e)}"${!at(e).startsWith("/") && raw(' target="_blank" rel="noopener"')}>${e.name}</a> <span>${dateRange(e.start_date, e.end_date)}</span></li>`)}</ul>`}${series}${away > 0 && html`<p><small>${away === done.length ? "Results open in a new tab." : "Some results open in a new tab."}</small></p>`}</section>`;
  };
  const points = (n) => (n == null ? "" : String(Number(n)));
  const day = (t) => longDate(new Date(t).toLocaleDateString("sv-SE", { timeZone: "Australia/Sydney" }));
  /** A results table. heads: the race columns. cells(line): one [text, dropped] for each of them. */
  const scoreTable = (label, lines, heads, cells) => {
    const many = new Set(lines.map((l) => l.class)).size > 1, clubs = lines.some((l) => l.club);
    return html`<div class="scores" tabindex="0" role="region" aria-label="${label}"><table><thead><tr><th scope="col">Place</th><th scope="col">Sail</th><th scope="col">Helm</th>${many && html`<th scope="col">Class</th>`}${clubs && html`<th scope="col">Club</th>`}${heads.map((t) => html`<th scope="col">${t}</th>`)}<th scope="col">Total</th><th scope="col">Nett</th></tr></thead>
<tbody>${lines.map((l) => html`<tr><td>${l.rank}</td><td>${l.sail_no}</td><th scope="row">${l.name}</th>${many && html`<td>${l.class}</td>`}${clubs && html`<td>${l.club}</td>`}${cells(l).map(([t, dropped]) => html`<td>${dropped ? html`<s>${t}</s>` : t}</td>`)}<td>${points(l.gross)}</td><td><strong>${points(l.nett)}</strong></td></tr>`)}</tbody></table></div>`;
  };
  // ---------- rankings of a State or a club
  const rankingsBy = by(data.rankings ?? [], "org_id"), rankedBy = by(data.rankingLines ?? [], "ranking_id"), rankSlug = (r) => r.class.toLowerCase().replace(/[^a-z0-9]+/g, "-");
  /** A club has one for each season: the newest is at the class's own address. */
  const latestRankings = (org) => (rankingsBy[org] ?? []).filter((r) => !rankingsBy[org].some((x) => x.class === r.class && (x.season ?? "") > (r.season ?? "")));
  const rankingList = (org, path) => latestRankings(org).length > 0 && html`<ul class="results">${latestRankings(org).map((r) => html`<li><a href="${u(`${path}rankings/${rankSlug(r)}/`)}">${classBy[r.class]?.name ?? r.class}</a> <span>${r.season ?? "Last 12 months"}</span></li>`)}</ul>`;
  const rankingPages = (org, name, path, more) => {
    const now = latestRankings(org); if (!now.length) return;
    for (const r of rankingsBy[org]) {
      const lines = rankedBy[r.id] ?? [], club = r.level === "club", used = r.events.filter((e) => !e.note).sort((a, b) => (a.kind === "champ" ? 0 : 1) - (b.kind === "champ" ? 0 : 1) || a.date.localeCompare(b.date)), others = r.events.filter((e) => e.note), title = `${classBy[r.class]?.name ?? r.class} ranking`, base = `${path}rankings/${rankSlug(r)}/`;
      const count = used.filter((e) => e.kind !== "champ").length, champ = used.some((e) => e.kind === "champ"), old = rankingsBy[org].filter((x) => x.class === r.class && x.id !== r.id && x.season);
      const moved = (l) => (l.was == null ? html`<span>New</span>` : l.was === l.rank ? html`<span aria-label="No change">=</span>` : l.was > l.rank ? html`<span class="up">Up ${l.was - l.rank}</span>` : html`<span>Down ${l.rank - l.was}</span>`);
      add(now.includes(r) ? base : `${base}${r.season}/`, { title: `${title}, ${name}`, ...more, body: html`${head(title, `${name}, ${r.season ?? "last 12 months"}`)}<div class="wrap event"><div class="scores" tabindex="0" role="region" aria-label="${title}"><table><thead><tr>${["Place", "Moved", "Helm", "Total", !club && "Club", "Sail", ...used.map((e) => html`<a href="${u(`/events/${e.id}/results/`)}" title="${e.name}">${e.kind === "champ" ? "State" : `${parts(e.date).d} ${MONTHS[parts(e.date).m]}`}</a>`)].filter(Boolean).map((t) => html`<th scope="col">${t}</th>`)}</tr></thead>
<tbody>${lines.map((l) => html`<tr><td>${l.rank}</td><td>${moved(l)}</td><th scope="row">${l.name}</th><td><strong>${points(l.total)}</strong></td>${!club && html`<td>${l.club}</td>`}<td>${l.sail_no}</td>${used.map((e) => { const x = l.scores.find((y) => y.event === e.id), score = club ? x?.points : x?.place; return html`<td>${x?.counted ? points(score) || "–" : score != null && html`<s>${points(score)}</s>`}</td>`; })}</tr>`)}</tbody></table></div>
<p>${club ? `Your best ${r.best_n === 1 ? "round" : `${r.best_n} rounds`} this season ${r.best_n === 1 ? "counts" : "count"}. A round is a day of scratch races, and gives 100 × (boats − place + 1) ÷ boats${r.weighted ? ", times √(boats ÷ boats in the largest round)" : ""}. A missed round is 0${r.dnf_last ? ", and finishing no race has the points for last place" : ""}. The highest total is first. A round that is crossed out does not count.` : `${champ ? `The State championship counts${count > 0 ? ", and " : "."}` : ""}${count > 0 ? `${champ ? "your" : "Your"} best ${Math.min(r.best_n, count)} of ${count} other ${count === 1 ? "event" : "events"}${champ ? "" : " count"}.` : ""}`}${club ? "" : ` The lowest total is first. A missing score is ${lines.length + 1}. A place that is crossed out does not count.`}</p>
${others.length > 0 && html`<details class="more"><summary>${others.length === 1 ? "1 event does" : `${others.length} events do`} not count</summary><ul class="results">${others.map((e) => html`<li><a href="${u(`/events/${e.id}/results/`)}">${e.name}</a> <span>${e.note}</span></li>`)}</ul></details>`}${old.length > 0 && now.includes(r) && html`<p>Earlier seasons: ${old.sort((a, b) => b.season.localeCompare(a.season)).map((x) => html`<a href="${u(`${base}${x.season}/`)}">${x.season}</a> `)}</p>`}
<p class="actions"><a class="btn" href="${u(`${path}rankings/`)}">Other classes</a> <a class="btn" href="${u("/help/#rankings")}">How rankings work</a></p><p class="version"><small>Changed ${day(r.computed_at)}. People choose in the Portal how their name shows here.</small></p></div>` });
    }
    add(`${path}rankings/`, { title: `Class rankings, ${name}`, ...more, body: html`${head("Class rankings", name)}<div class="wrap">${rankingList(org, path)}</div>` });
  };
  const badge = (e) => STATUS[e.status] && html`<span class="badge b-${e.status}">${STATUS[e.status]}</span>`;

  function layout({ title, path, nav, body, club, desc, noindex, script }) {
    const c = club && siteBy[club.id];
    const own = !c && (nav?.state ? stateLook[nav.state] : nationalLook), t = c ? look(c) : own && look(own);   // a State's pages take its look, and so do its events and its clubs with no look. The rest are ARYA's.
    const link = (href, text, on) => html`<a href="${u(href)}"${on && raw(' aria-current="page"')}>${text}</a>`;
    const st = nav?.state && stateBy[nav.state];
    const menu = club && c?.mode === "full"
      ? [["", "Home"], ["events/", "Calendar"], ["join/", "Join"], ["about/", "About"]].filter(([p]) => !p || t.pages.includes(p.slice(0, -1))).map(([p, t]) => link(clubPath(club) + p, t, path === clubPath(club) + p))
      : st ? [link(`/${st.slug}/clubs/`, "Clubs", nav.on === "clubs"), link(`/${st.slug}/events/`, "Calendar", nav.on === "events"), link("/help/", "Help")]
      : [link("/clubs/", "Clubs", nav?.on === "clubs"), link("/events/", "Calendar", nav?.on === "events"), link("/help/", "Help", nav?.on === "help")];
    const logo = asset(c?.logo_url);
    return "<!doctype html>\n" + html`<html lang="en-AU"><head>
<meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
<title>${title}</title>${desc && html`<meta name="description" content="${desc}">`}
${(noindex || cfg.preview) && html`<meta name="robots" content="noindex">`}
<meta http-equiv="Content-Security-Policy" content="default-src 'self'; img-src 'self' https: data:; style-src 'self' 'unsafe-inline'; connect-src 'self'${cfg.api && " " + new URL(cfg.api).origin}; base-uri 'self'; form-action 'self'">
${cfg.api && html`<meta name="rya-api" content="${cfg.api}">`}<meta name="referrer" content="same-origin"><meta name="theme-color" content="${t ? t.vars.deep : "#071b2c"}">
<link rel="icon" href="${u("/assets/icon.svg")}" type="image/svg+xml">
<link rel="preload" href="${u(`/assets/fonts/${{ kedebideri: "kedebideri-400", atkinson: "atkinson", serif: "source-serif" }[t?.font] ?? "saira"}.woff2`)}" as="font" type="font/woff2" crossorigin>
<link rel="stylesheet" href="${u("/assets/site.css")}?v=${cfg.version}"><script type="module" src="${u("/assets/site.js")}?v=${cfg.version}"></script>${script && html`<script type="module" src="${u(script)}?v=${cfg.version}"></script>`}
</head><body${t && html` class="clubsite${own && " statesite"}" data-theme="${t.theme}" data-appearance="${t.appearance}" data-font="${t.font}" style="${t.style}"`}>
<a class="skip" href="#main">Skip to content</a>
${cfg.preview && html`<p class="preview">Preview site. The club list and events were copied from radiosailing.org.au on ${longDate(cfg.copied).slice(4)}. Check dates with the host club.</p>`}
<header class="top"><div class="wrap">
${club && c?.mode === "full"
      ? html`<a class="brand" href="${u(clubPath(club))}">${logo && html`<img src="${logo}" alt="" width="40" height="40">`}<span>${club.short_name ?? club.name}</span></a>`
      : html`<a class="brand" href="${u(st ? `/${st.slug}/` : "/")}">${sail()}<span>${st ? `Radio Sailing ${st.short_name}` : "Radio Sailing Australia"}</span></a>`}
<nav aria-label="Main">${menu}</nav></div></header>
<main id="main">${body}</main>
<footer><div class="wrap"><p>${club && c?.mode === "full" ? html`${club.name}. Part of ${link(`/${club.state_slug}/`, stateBy[club.state_slug].name)}.` : html`${link("/", "All of Australia")} ${data.states.map((s) => link(`/${s.slug}/`, s.name))}`}</p>
<p>${link("/portal/", "Portal sign in")} ${link("/help/", "Help")} ${link("/privacy/", "Privacy")} ${link("/status/", "Site status")}</p>
<p>The RYA Portal is owned by the ${OWNER}.</p></div></footer>
</body></html>`;
  }

  // ------------------------------------------------------------ events
  function row(e, { month, ownPage } = {}) {
    const p = parts(e.start_date), q = parts(e.end_date), multi = e.start_date !== e.end_date;
    const off = e.status === "postponed" || e.status === "withdrawn";
    return html`<li class="ev${off && " off"}" data-start="${e.start_date}" data-end="${e.end_date}" data-tier="${e.tier}" data-classes="${e.classes.join(" ")}" data-host="${e.host_slug}" data-state="${e.state_slug ?? "national"}">
<a href="${u(`/events/${e.id}/`)}"><span class="when"><b>${p.d}${multi && html`<i>–${q.d}</i>`}</b><span>${month ? `${DAYS[p.w]}, ${MONTHS[p.m]}` : multi ? `${DAYS[p.w]}–${DAYS[q.w]}` : DAYS[p.w]}</span></span>
<span class="what"><strong>${e.name}</strong><span class="where">${e.venue_label}${e.start_time && html`<span>${clock(e.start_time)}</span>`}${!ownPage && html`<span>${["club", "class"].includes(e.host_type) ? e.host_name : TIERS[e.tier] + " event"}</span>`}</span>
${e.moved_from_start && html`<span class="moved">Moved from <s>${dateRange(e.moved_from_start, e.moved_from_end)}</s></span>`}</span>
<span class="tags">${badge(e)}${e.classes.map(classTag)}</span></a></li>`;
  }
  function byMonth(list, opts) {
    const months = new Map();
    for (const e of list) { const k = e.start_date.slice(0, 7); months.set(k, [...(months.get(k) ?? []), e]); }
    return [...months].map(([k, evs]) => html`<section class="month"><h2>${LONG[+k.slice(5) - 1]} ${k.slice(0, 4)}</h2><ul class="evs">${evs.map((e) => row(e, opts))}</ul></section>`);
  }
  function filters(list, { states, clubs, clubEvents }) {
    const codes = data.classes.map((c) => c.code).filter((c) => list.some((e) => e.classes.includes(c)));
    const tiers = Object.keys(TIERS).filter((t) => t !== "club" && list.some((e) => e.tier === t));
    return html`<form class="filters" data-filters>
<fieldset><legend>Class</legend>${codes.map((c) => html`<label class="chip"><input type="checkbox" name="class" value="${c}">${classTag(c)}</label>`)}</fieldset>
<div class="row"><label>Level <select name="tier"><option value="">All levels</option>${tiers.map((t) => html`<option value="${t}">${TIERS[t]}</option>`)}</select></label>
${states && html`<label>State <select name="state"><option value="">All states</option>${data.states.map((s) => html`<option value="${s.slug}">${s.name}</option>`)}</select></label>`}
${clubEvents && html`<label>Club events <select name="club"><option value="">Hide</option><option value="all">Show all clubs</option>${clubs.map((c) => html`<option value="${c.slug}">${c.name}</option>`)}</select></label>`}
<label class="view">View <select name="view"><option value="">List</option><option value="grid">Month</option></select></label></div></form>`;
  }
  const subscribe = (path, what) => {
    const url = abs(path);
    return html`<details class="subscribe"><summary>Subscribe to this calendar</summary><div>
<p>Add this address to your calendar app as a subscribed calendar. It then keeps ${what} up to date.</p>
<p class="copy"><input readonly value="${url}" aria-label="Calendar address"><button type="button" class="btn" data-copy>Copy address</button></p>
<p><a href="${url.replace(/^https?:/, "webcal:")}">Open in my calendar app</a></p></div></details>`;
  };
  const empty = (text) => html`<p class="empty">${text}</p>`;
  const calendar = (list, opts) => html`${filters(list, opts)}<p class="count" role="status" data-count></p><div data-list>${byMonth(list)}</div><div data-grid hidden></div><p class="empty" data-none hidden>No events match. Clear a filter to see more.</p>`;

  function horizon(list) {
    const first = parts(cfg.today), start = Date.UTC(first.y, first.m, 1), end = Date.UTC(first.y, first.m + 12, 1);
    const x = (d) => ((Date.parse(d + "T00:00:00Z") - start) / (end - start)) * 100;
    const seen = {};
    const boats = list.filter((e) => Date.parse(e.start_date) < end && !["withdrawn", "postponed"].includes(e.status)).map((e) => {
      const wk = Math.floor(x(e.start_date) / 3.2), lane = (seen[wk] = (seen[wk] ?? -1) + 1);
      return html`<a tabindex="-1" class="boat ${e.tier === "national" ? "near" : "far"} c${CLASS_HUES.indexOf(e.classes[0])}" style="--x:${x(e.start_date).toFixed(2)};--lane:${lane % 3}" href="${u(`/events/${e.id}/`)}" data-end="${e.end_date}" data-label="${e.name}, ${dateRange(e.start_date, e.end_date)}">
<svg viewBox="0 0 40 64"><path class="jib" d="M17 48 3 48 17 14z"/><path class="main" d="M19 50V2c9 12 15 30 17 48z"/><path class="hull" d="M3 53h34l-6 6H8z"/></svg><b>${e.classes[0]}</b></a>`;
    });
    const months = Array.from({ length: 12 }, (_, i) => { const m = (first.m + i) % 12; return html`<span>${MONTHS[m]}</span>`; });
    const next = list.find((e) => live(e) && e.tier === "national") ?? list[0];
    return html`<div class="horizon" aria-hidden="true"><div class="scroll"><div class="sea">${boats}</div><div class="months">${months}</div></div>
<p class="wrap caption" data-caption>${next && html`Next national event: ${next.name}, ${dateRange(next.start_date, next.end_date)}`}</p></div>`;
  }

  // ------------------------------------------------------------ clubs
  const clubRow = (c, state) => html`<li data-name="${`${c.name} ${c.short_name ?? ""} ${c.location ?? ""}`.toLowerCase()}" data-classes="${c.classes.join(" ")}" data-state="${c.state_slug}"><a href="${u(clubPath(c))}"><strong>${c.name}</strong><span>${c.location}${state && html`, ${c.state_code}`}</span><span class="tags">${c.status === "lapsed" && html`<span class="badge">Lapsed</span>`}${c.classes.map(classTag)}</span></a></li>`;
  function register(list, { state } = {}) {
    const codes = data.classes.map((c) => c.code).filter((c) => list.some((k) => k.classes.includes(c)));
    return html`<form class="filters" data-clubs><div class="row"><label class="grow">Find a club <input type="search" name="q" placeholder="Name, suburb or lake"></label>
${codes.length > 0 && html`<label>Class <select name="class"><option value="">Any class</option>${codes.map((c) => html`<option>${c}</option>`)}</select></label>`}
${!state && html`<label>State <select name="state"><option value="">All states</option>${data.states.map((s) => html`<option value="${s.slug}">${s.name}</option>`)}</select></label>`}</div></form>
<p class="count" role="status" data-count></p><ul class="clubs" data-list>${list.map((c) => clubRow(c, !state))}</ul><p class="empty" data-none hidden>No clubs match. Try a suburb, or clear the class.</p>`;
  }
  const head = (title, lead, extra) => html`<div class="head"><div class="wrap"><h1>${title}</h1>${lead && html`<p>${lead}</p>`}${extra}</div></div>`;
  const people = (list) => list?.length && html`<section><h2>Officials</h2><dl class="people">${list.map((o) => html`<div><dt>${o.title}</dt><dd>${o.person_name}</dd></div>`)}</dl></section>`;
  const mapLink = (v) => `https://www.openstreetmap.org/${v.lat != null ? `?mlat=${v.lat}&mlon=${v.lng}#map=17/${v.lat}/${v.lng}` : `search?query=${encodeURIComponent([v.name, v.address].filter(Boolean).join(", "))}`}`;
  const venueList = (list) => list?.length && html`<section><h2>Where we sail</h2>${list.map((v) => html`<p><strong>${v.name}</strong><br>${v.address}<br><a href="${mapLink(v)}" rel="noopener">Find it on the map</a></p>`)}</section>`;
  /** The arrow points the way the wind blows. */
  const forecast = (f) => f && html`<section class="weather" data-updated="${f.updated}"><h2>Wind and weather</h2><ul>${f.days.map((d) => html`<li data-until="${d.until}"><p class="slot"><strong>${d.day}</strong> <span>${d.hours}</span></p>
<p class="wind">${d.deg != null && html`<svg viewBox="0 0 24 24" aria-hidden="true" style="transform:rotate(${(d.deg + 180) % 360}deg)"><path d="M12 2 19 21l-7-4-7 4z"/></svg>`}<strong>${d.wind}</strong> <span>${d.from && `From the ${d.from}`}${d.from && d.gust != null && ", "}${d.gust != null && `${d.from ? "gusts" : "Gusts"} to ${d.gust} kn`}</span></p>
<p class="sky">${[d.sky, d.rain != null && `${d.rain}% chance of rain`, d.temp != null && `${d.temp}°C`].filter(Boolean).join(", ")}</p>
<p class="for">${d.events.map((e, i) => html`${i > 0 && ", "}<a href="${u(`/events/${e.id}/`)}">${e.name}</a>`)}${d.events.length > 0 && ", "}${d.place}</p></li>`)}</ul>
<p><small>Forecast from <a href="https://open-meteo.com/" rel="noopener">Open-Meteo.com</a>, updated ${f.updated_text}.</small></p></section>`;
  const nextUp = (list, n = 3, ownPage) => html`<ul class="evs" data-next="${n}">${list.slice(0, n + 8).map((e) => row(e, { month: true, ownPage }))}</ul>`;

  const out = {};
  const add = (path, page) => { out[path + "index.html"] = layout({ path, ...page }); };
  const upcoming = data.events.filter(live);
  const major = upcoming.filter((e) => e.tier !== "club");
  const soon = addDays(cfg.today, 56);
  const clubSoon = (e) => e.tier === "club" && e.show_on_state && e.start_date <= soon;

  add("/", { title: "Radio Sailing Australia", desc: "Radio sailing clubs and events across Australia.", nav: {}, body: html`
<section class="hero"><div class="wrap"><h1>Every regatta on the horizon</h1><p>Find a radio sailing club near you, and see what is racing this year.</p>
<p class="actions"><a class="btn primary" href="${u("/clubs/")}">Find a club</a> <a class="btn" href="${u("/events/")}">See the calendar</a></p></div>${horizon(major)}</section>
<div class="wrap cols"><section class="wide"><h2>Next events</h2>${major.length ? nextUp(major, 6) : empty("No events are listed yet.")}<p><a href="${u("/events/")}">See the full calendar</a></p></section>
<section><h2>States</h2><ul class="states">${data.states.map((s) => { const n = data.clubs.filter((c) => c.state_slug === s.slug).length; return html`<li><a href="${u(`/${s.slug}/`)}"><strong>${s.name}</strong><span>${n ? `${n} clubs` : "Clubs not listed yet"}</span></a></li>`; })}</ul></section></div>` });

  add("/events/", { title: "Racing calendar", desc: "National, State and Regional radio sailing events.", nav: { on: "events" }, body: html`${head("Racing calendar", "National, State and Regional events.", subscribe("/events.ics", "every event"))}<div class="wrap">${major.length ? calendar(major, { states: true }) : empty("No events are listed yet.")}</div>` });
  add("/clubs/", { title: "Find a club", desc: "Radio sailing clubs in Australia.", nav: { on: "clubs" }, body: html`${head("Find a club", `${data.clubs.length} clubs are listed so far.`)}<div class="wrap">${register(data.clubs)}</div>` });

  for (const s of data.states) {
    const clubs = data.clubs.filter((c) => c.state_slug === s.slug), nav = { state: s.slug };
    const mine = major.filter((e) => e.tier === "national" || e.state_slug === s.slug), own = mine.filter((e) => e.state_slug === s.slug);
    const keys = data.keyDates.filter((k) => k.state_slug === s.slug && k.end_date >= cfg.today);
    add(`/${s.slug}/`, { title: `Radio Sailing ${s.short_name}`, desc: `Radio sailing clubs and events in ${s.name}.`, nav, body: html`<section class="hero"><div class="wrap"><h1>${s.name}</h1><p>${clubs.length ? `${clubs.length} radio sailing clubs, and the season's State and National events.` : "Clubs and events appear here as they join."}</p>
<p class="actions"><a class="btn primary" href="${u(`/${s.slug}/clubs/`)}">Find a club</a> <a class="btn" href="${u(`/${s.slug}/events/`)}">See the calendar</a></p></div>${mine.length > 0 && horizon(mine)}</section>
<div class="wrap cols"><section class="wide"><h2>Next events in ${s.short_name}</h2>${own.length ? nextUp(own, 6) : empty(`No ${s.short_name} events are listed yet. National events are in the calendar.`)}<p><a href="${u(`/${s.slug}/events/`)}">See the full calendar</a></p>${latestRankings(s.id).length > 0 && html`<h2>Class rankings</h2>${rankingList(s.id, `/${s.slug}/`)}`}</section>
<div>${keys.length > 0 && html`<section><h2>Key dates</h2><ul class="keys">${keys.map((k) => html`<li><strong>${k.label}</strong><span>${dateRange(k.start_date, k.end_date)}</span></li>`)}</ul></section>`}${people(officialsBy[s.id])}
<section><h2>Run a club?</h2><p>Keep your details, officials and calendar up to date in the Portal.</p><p><a href="${u("/portal/")}">Sign in to the Portal</a></p></section></div></div>` });
    rankingPages(s.id, s.name, `/${s.slug}/`, { nav });
    add(`/${s.slug}/clubs/`, { title: `Clubs in ${s.name}`, nav: { ...nav, on: "clubs" }, body: html`${head(`Clubs in ${s.name}`)}<div class="wrap">${clubs.length ? register(clubs, { state: s }) : empty("No clubs are listed yet.")}</div>` });
    const list = upcoming.filter((e) => mine.includes(e) || (e.state_slug === s.slug && clubSoon(e)));
    add(`/${s.slug}/events/`, { title: `${s.short_name} racing calendar`, nav: { ...nav, on: "events" }, body: html`${head(`${s.short_name} racing calendar`, "State and National events. Club events for the next 8 weeks are in the filter.", subscribe(`/${s.slug}/events.ics`, `State and National events`))}<div class="wrap">${list.length ? calendar(list, { clubEvents: true, clubs: clubs.filter((c) => list.some((e) => e.host_slug === c.slug)) }) : empty("No events are listed yet.")}</div>` });
  }

  for (const c of data.clubs) {
    const site = siteBy[c.id], full = site?.mode === "full", t = site && look(site), path = clubPath(c), nav = { state: c.state_slug };
    const evs = upcoming.filter((e) => e.host_type === "club" && e.host_slug === c.slug && e.state_slug === c.state_slug), series = (data.series ?? []).filter((s) => s.org_id === c.id).sort((a, b) => b.season.localeCompare(a.season) || a.name.localeCompare(b.name)), seriesAt = (s) => `${path}results/${s.season}/${s.slug}/`;
    rankingPages(c.id, c.name, path, { nav, club: full ? c : undefined, noindex: true });
    const ranked = latestRankings(c.id).length > 0 && html`<h3>Class rankings</h3>${rankingList(c.id, path)}`;
    const results = latestResults(data.events.filter((e) => e.host_id === c.id), 6, (series.length > 0 || ranked) && html`${series.length > 0 && html`<h3>Series</h3><ul class="results">${series.filter((s) => s.season === series[0].season).map((s) => html`<li><a href="${u(seriesAt(s))}">${s.name}</a> <span>${s.season}${s.status === "completed" && ", final"}</span></li>`)}</ul>${series.some((s) => s.season !== series[0].season) && html`<p><a href="${u(`${path}results/`)}">Earlier seasons</a></p>`}`}${ranked}`);
    if (series.length) add(`${path}results/`, { title: `Series, ${c.name}`, club: full ? c : undefined, nav, body: html`${head("Series", c.name)}<div class="wrap">${[...new Set(series.map((s) => s.season))].map((y) => html`<section><h2>${y}</h2><ul class="results">${series.filter((s) => s.season === y).map((s) => html`<li><a href="${u(seriesAt(s))}">${s.name}</a> <span>${s.status === "completed" ? "Final" : "Under way"}</span></li>`)}</ul></section>`)}</div>` });
    for (const s of series) {
      const lines = standingsBy[s.id] ?? [], days = (lines[0]?.days ?? []).map((d) => ({ ...d, e: data.events.find((e) => e.id === d.event) })), early = days.some((d) => resultBy[d.event]?.status !== "published");
      add(seriesAt(s), { title: `${s.name} ${s.season}, ${c.name}`, club: full ? c : undefined, nav, body: html`${head(s.name, `${c.name}, ${s.season}`)}<div class="wrap event"><p><span class="badge${s.status === "completed" ? " plain" : " b-provisional"}">${s.status === "completed" ? "Final" : early ? "Provisional" : "Under way"}</span> ${days.length === 1 ? "After 1 race day" : `After ${days.length} race days`}. ${s.format}, ${s.system === "low" ? "lowest" : "highest"} nett wins.</p>
${scoreTable(s.name, lines, days.map((d) => (d.e ? html`<a href="${u(`/events/${d.event}/results/`)}" title="${d.e.name}">${parts(d.e.start_date).d} ${MONTHS[parts(d.e.start_date).m]}</a>` : "")), (l) => days.map((d) => { const x = l.days.find((y) => y.event === d.event); return [points(x?.nett), x?.dropped]; }))}
<p><small>Each column is the nett score of one race day. A score that is crossed out is dropped.${s.min_races > 0 && ` ${s.min_races} races are needed for a place at the end.`}</small></p><p class="actions"><a class="btn" href="${u(path)}">Back to ${c.short_name ?? "the club"}</a></p></div>` });
    }
    // A club that takes applications in the Portal shows its prices from there, so they are kept in one place.
    const offers = (data.join ?? []).filter((j) => j.club_id === c.id), portalJoin = offers.length > 0 && `${u("/portal/")}#/join/${c.id}`;
    const joinUrl = portalJoin || webUrl(site?.join_url), web = webUrl(c.website_url);
    const lapsed = c.status === "lapsed" && html`<p class="notice">This club's affiliation has lapsed. Check with the club before you travel.</p>`;
    const notices = (data.seasonNors ?? []).filter((n) => n.club_id === c.id).sort((a, b) => b.facts.start_date.localeCompare(a.facts.start_date)), notice = (n) => `${path}season/${n.facts.season}/`;
    const seasonLinks = notices.length > 0 && html`<p>${notices.map((n) => html`<a href="${u(notice(n))}">Season Notice of Race ${n.facts.season}</a> `)}</p>`;
    for (const n of notices) add(notice(n), { title: `Season Notice of Race ${n.facts.season}, ${c.name}`, club: full ? c : undefined, nav, body: html`${head("Season Notice of Race", `${c.name}, ${n.facts.season}`)}<div class="wrap event">
<p class="actions"><button type="button" class="btn primary" data-print hidden>Print or save as PDF</button> <a class="btn" href="${u(full && t.pages.includes("events") ? path + "events/" : path)}">See the calendar</a></p>
${n.facts.end_date >= cfg.today && html`<p>Race days can change. The calendar has the latest dates.</p>`}${seasonPaper(n.facts, n.details, el)}
<p class="version"><small>Version ${n.version}, published ${longDate(new Date(n.published_at).toLocaleDateString("sv-SE", { timeZone: "Australia/Sydney" }))}.${n.changed && ` What changed: ${n.changed}`}</small></p></div>` });
    if (!full) {
      add(path, { title: c.name, nav, desc: `${c.name}, ${c.location ?? c.state_code}`, body: html`${head(c.name, c.location, html`<p class="tags">${c.classes.map(classTag)}</p>`)}<div class="wrap cols"><div class="wide">${lapsed}
${web && html`<p><a class="btn primary" href="${web}" rel="noopener">Visit the club's website</a></p>`}${portalJoin && html`<p><a class="btn${web ? "" : " primary"}" href="${portalJoin}">Join ${c.short_name ?? "the club"}</a></p>`}<section><h2>Coming up</h2>${evs.length ? nextUp(evs, 6, true) : empty("The club has not listed any events yet.")}${seasonLinks}</section>${results}</div>
<div>${venueList(venuesBy[c.id])}${people(officialsBy[c.id])}<section><h2>Is this your club?</h2><p>Sign in to the Portal to add classes, officials and events.</p><p><a href="${u("/portal/")}">Ask for access</a></p></section></div></div>` });
      continue;
    }
    const seasons = new Set(offers.map((j) => j.season)), tiers = offers.length ? offers.map((j) => ({ name: seasons.size > 1 ? `${j.name}, ${j.season}` : j.name, description: j.description, from: j.type === "family", fees: [["Joining fee", j.joining_fee], ["Club fee", j.club_fee], [j.type === "family" ? "State fee for each person" : "State fee", j.state_fee]].filter(([, n]) => Number(n) > 0).map(([label, amount]) => ({ label, amount })) })) : site.tiers ?? [], money = (n) => `$${Number(n).toFixed(2).replace(/\.00$/, "")}`;
    const tierList = tiers.length > 0 && html`<ul class="tiers">${tiers.map((t) => { const total = (t.fees ?? []).reduce((a, l) => a + Number(l.amount), 0); return html`<li><h3>${t.name}</h3>${(t.fees ?? []).length > 0 && html`<p class="price">${t.from && "From "}${money(total)}</p>`}<p>${t.description}</p>${(t.includes ?? []).length > 0 && html`<ul>${t.includes.map((i) => html`<li>${i}</li>`)}</ul>`}${(t.fees ?? []).length > 1 && html`<dl>${t.fees.map((l) => html`<div><dt>${l.label}</dt><dd>${money(l.amount)}</dd></div>`)}</dl>`}</li>`; })}</ul>`;
    const joinBtn = joinUrl ? html`<a class="btn primary" href="${joinUrl}" rel="noopener">Join ${c.short_name ?? "the club"}</a>` : t.pages.includes("join") && html`<a class="btn primary" href="${u(path + "join/")}">How to join</a>`;
    const constitution = webUrl(site.constitution_url) && html`<p><a href="${webUrl(site.constitution_url)}" rel="noopener">Read the club constitution</a></p>`;
    const hero = asset(site.hero_url), logo = asset(site.logo_url);
    const about = site.about_md?.trim(), classes = c.classes.length > 0 && html`<p class="tags">${c.classes.map((k) => html`${classTag(k)} <span class="cname">${classBy[k]?.name}</span>`)}</p>`;
    const section = {
      events: html`<section id="next"><h2>Next on the water</h2>${evs.length ? nextUp(evs, 3, true) : empty("No events are listed yet.")}${t.pages.includes("events") && html`<p><a href="${u(path + "events/")}">See the full calendar</a></p>`}</section>`,
      results, membership: html`<section><h2>Membership</h2>${site.membership_intro && html`<p>${site.membership_intro}</p>`}${tierList}${joinBtn && html`<p>${joinBtn}</p>`}${constitution}</section>`,
      weather: forecast(data.weather?.[c.id]), about: about && html`<section class="prose"><h2>About the club</h2>${raw(md(about, 3))}</section>`, classes: classes && html`<section><h2>Classes we sail</h2>${classes}</section>`, venue: venueList(venuesBy[c.id]), officials: people(officialsBy[c.id]),
    };
    // The club chooses the sections and their order. In layout c the short ones go in the narrow column.
    // In the Portal's preview a chosen section with nothing in it says why. Visitors do not see it at all.
    if (cfg.empty) for (const k of t.home_sections) section[k] = raw(String(section[k] || html`<section><h2>${SECTIONS.find(([s]) => s === k)[1]}</h2><p class="empty">Visitors do not see this section yet. ${cfg.empty[k]}</p></section>`).replace("<section", `<section data-section="${k}"`));
    const narrow = ["membership", "weather", "classes", "venue", "officials"], put = (keys) => keys.map((k) => section[k]).filter(Boolean);
    const main = put(t.home_sections.filter((k) => !narrow.includes(k))), side = put(t.home_sections.filter((k) => narrow.includes(k)));
    const split = t.home_layout === "c" && main.length > 0 && side.length > 0;
    const next = t.home_sections.includes("events") ? "#next" : t.pages.includes("events") && u(path + "events/");
    add(path, { title: c.name, club: c, nav, desc: site.intro, body: html`<section class="clubhero layout-${t.home_layout}">${hero && html`<img class="photo" src="${hero}" alt="">`}<div class="wrap">${logo && html`<img class="mark" src="${logo}" alt="${c.name} logo">`}<div>
<h1>${site.headline || c.name}</h1>${site.eyebrow && html`<p class="since">${site.eyebrow}</p>`}${site.intro && html`<p>${site.intro}</p>`}<p class="actions">${joinBtn} ${next && html`<a class="btn" href="${next}">What's on next</a>`}</p></div></div></section>
${lapsed && html`<div class="wrap">${lapsed}</div>`}${split ? html`<div class="wrap cols"><div>${main}</div><div>${side}</div></div>` : html`<div class="wrap${t.home_layout === "b" && " cols two"}">${put(t.home_sections)}</div>`}` });
    if (t.pages.includes("events")) add(path + "events/", { title: `${c.name} calendar`, club: c, nav, body: html`${head("Calendar", null, subscribe(path + "events.ics", "club events"))}<div class="wrap">${evs.length ? html`<form class="filters" data-filters><div class="row"><label class="view">View <select name="view"><option value="">List</option><option value="grid">Month</option></select></label></div></form><p class="count" role="status" data-count></p><div data-list>${byMonth(evs, { ownPage: true })}</div><div data-grid hidden></div><p class="empty" data-none hidden>No events match.</p>` : empty("No events are listed yet.")}${seasonLinks}${results}</div>` });
    if (t.pages.includes("join")) add(path + "join/", { title: `Join ${c.name}`, club: c, nav, body: html`${head(`Join ${c.name}`, site.membership_intro)}<div class="wrap">${tierList}${joinUrl ? html`<p>${joinBtn}</p>` : html`<p>Come along to a race day and talk to one of the officials. Online joining is not open yet.</p>${t.pages.includes("events") && html`<p><a href="${u(path + "events/")}">See when we sail next</a></p>`}`}${constitution}</div>` });
    if (t.pages.includes("about")) add(path + "about/", { title: `About ${c.name}`, club: c, nav, body: html`${head(`About ${c.short_name ?? c.name}`)}<div class="wrap cols"><div class="wide prose">${raw(md(site.about_md ?? ""))}${classes && html`<h2>Classes we sail</h2>${classes}`}</div><div>${venueList(venuesBy[c.id])}${people(officialsBy[c.id])}</div></div>` });
  }

  for (const e of data.events) {
    const place = [e.venue_label, e.venue_address].filter(Boolean).join(", ");
    const entry = webUrl(e.entry_url), source = webUrl(e.source_url), off = ["postponed", "withdrawn"].includes(e.status);
    const club = e.host_type === "club" ? data.clubs.find((c) => c.id === e.host_id) : null;
    // An inactive club has no page of its own. Only its events with final results are still here.
    const host = e.host_type === "club" && !club ? e.host_name : html`<a href="${u(hostPath(e))}">${e.host_type === "national" ? "Australian Radio Yachting Association" : e.host_name}</a>`;
    add(`/events/${e.id}/`, { title: `${e.name}, ${dateRange(e.start_date, e.end_date)}`, club, nav: { state: e.state_slug, on: "events" }, noindex: e.tier === "club", body: html`${head(e.name, null, html`<p class="tags">${badge(e)}<span class="badge plain">${e.host_type === "class" && e.tier === "club" ? "Class" : TIERS[e.tier]}</span>${e.classes.map(classTag)}</p>`)}<div class="wrap event">
${e.status === "withdrawn" && html`<p class="notice">This event is cancelled.</p>`}${e.status === "postponed" && html`<p class="notice">This event is postponed. A new date is not set yet.</p>`}
${e.proposed_start && html`<p class="notice">The host has asked to move this event to ${dateRange(e.proposed_start, e.proposed_end)}. The date below stands until that is decided.</p>`}
<dl class="facts"><div><dt>Date</dt><dd>${off ? html`<s>${dateRange(e.start_date, e.end_date)}</s>` : dateRange(e.start_date, e.end_date)}${e.moved_from_start && html`<br><small>Moved from <s>${dateRange(e.moved_from_start, e.moved_from_end)}</s></small>`}</dd></div>
${e.start_time && html`<div><dt>Time</dt><dd>${clock(e.start_time)}${e.end_time && ` to ${clock(e.end_time)}`}</dd></div>`}
${place && html`<div><dt>Venue</dt><dd>${place}<br><a href="${mapLink({ lat: e.venue_lat, lng: e.venue_lng, name: e.venue_label, address: e.venue_address })}" rel="noopener">Find it on the map</a></dd></div>`}
<div><dt>Host</dt><dd>${host}</dd></div>${e.classes.length > 0 && html`<div><dt>Class</dt><dd>${e.classes.map((k) => classBy[k]?.name).join(", ")}</dd></div>`}</dl>
${e.nor_late && !off && html`<p class="notice">The Notice of Race is not published yet.</p>`}${e.description && html`<p>${e.description}</p>`}<p class="actions">${entry && !off && live(e) && html`<a class="btn primary" href="${entry}" rel="noopener">Enter this event</a>`}${resultBy[e.id] ? html`<a class="btn primary" href="${u(`/events/${e.id}/results/`)}">Open results</a>` : https(e.results_url) && html`<a class="btn primary" href="${https(e.results_url)}" target="_blank" rel="noopener">Open results</a>`}${norBy[e.id] ? html`<a class="btn" href="${u(`/events/${e.id}/nor/`)}">Notice of Race</a>` : webUrl(e.nor_url) && html`<a class="btn" href="${webUrl(e.nor_url)}" rel="noopener">Notice of Race</a>`} ${webUrl(e.si_url) && html`<a class="btn" href="${webUrl(e.si_url)}" rel="noopener">Sailing instructions</a>`} <a class="btn" href="${u(`/events/${e.id}/event.ics`)}">Add to my calendar</a></p>
${source && html`<p><a href="${source}" rel="noopener">See this event on ${new URL(source).hostname.replace(/^www\./, "")}</a></p>`}</div>` });
    const r = resultBy[e.id];
    if (r) {
      const lines = linesBy[r.id] ?? [], races = r.races ?? [], gone = r.status === "withdrawn", final = r.status === "published";
      const tables = [...new Set(lines.map((l) => l.fleet))].map((fleet) => { const cols = races.filter((c) => c.fleet === fleet && c.counted); return html`${fleet && html`<h2>${fleet}</h2>`}${scoreTable(fleet || e.name, lines.filter((l) => l.fleet === fleet).sort((a, b) => (a.rank ?? 999) - (b.rank ?? 999)), cols.map((c) => `R${c.no}`), (l) => cols.map((c) => { const x = l.scores?.[c.no]; return x ? [[points(x.points), x.code, x.card && "Y"].filter(Boolean).join(" "), x.dropped] : ["DNC", false]; }))}`; });
      const off2 = races.filter((c) => !c.counted).map((c) => c.no);
      add(`/events/${e.id}/results/`, { title: `Results, ${e.name}`, club, nav: { state: e.state_slug, on: "events" }, noindex: e.tier === "club", body: html`${head("Results", `${e.name}, ${dateRange(e.start_date, e.end_date)}`)}<div class="wrap event">
${gone ? html`<p class="notice">These results were taken down. ${r.reason}</p>` : html`${!final && html`<p class="notice"><strong>Provisional.</strong> ${r.status === "submitted" ? "The host has finished these results, and they are being checked." : `These results can still change.${r.protest_until && new Date(r.protest_until) > new Date(cfg.builtAt ?? Date.now()) ? ` Protests can be lodged until ${new Date(r.protest_until).toLocaleString("en-AU", { timeZone: e.time_zone, dateStyle: "medium", timeStyle: "short" })}.` : ""}`}</p>`}${r.under_appeal && html`<p class="notice">Under appeal. The results stand until the appeal is decided.</p>`}${final && r.reason && html`<p class="notice"><strong>Changed ${day(r.published_at)}:</strong> ${r.reason}</p>`}
${tables}<p><small>${r.format}, ${r.system === "low" ? "lowest" : "highest"} nett wins. A score that is crossed out is dropped.${lines.some((l) => Object.values(l.scores ?? {}).some((x) => x.card)) && " Y is a race where the boat had a yellow card or an umpire penalty."}${off2.length > 0 && ` ${off2.length === 1 ? `Race ${off2[0]} does` : `Races ${off2.join(", ")} do`} not count.`}</small></p>${r.report && html`<section class="prose"><h2>Race report</h2>${r.report.split("\n").filter(Boolean).map((t) => html`<p>${t}</p>`)}</section>`}`}
<p class="actions"><a class="btn" href="${u(`/events/${e.id}/`)}">Back to the event</a></p><p class="version"><small>Version ${r.version}, ${day(r.published_at ?? r.posted_at)}. People choose in the Portal how their name shows here.</small></p></div>` });
    }
    const n = norBy[e.id];
    if (n) add(`/events/${e.id}/nor/`, { title: `Notice of Race, ${e.name}`, club, nav: { state: e.state_slug, on: "events" }, noindex: e.tier === "club", body: html`${head("Notice of Race", e.name)}<div class="wrap event">
${e.status === "withdrawn" && html`<p class="notice">This event is cancelled.</p>`}${e.status === "postponed" && html`<p class="notice">This event is postponed. A new date is not set yet.</p>`}
${n.outdated && !off && html`<p class="notice">The calendar has changed since this version was published. <a href="${u(`/events/${e.id}/`)}">See the event</a> for its date, venue and classes now.</p>`}
<p class="actions"><button type="button" class="btn primary" data-print hidden>Print or save as PDF</button> <a class="btn" href="${u(`/events/${e.id}/nor/nor.json`)}">Answers as JSON</a> <a class="btn" href="${u(`/events/${e.id}/`)}">Back to the event</a></p>
${norPaper(n.facts, n.details, el, u("/assets/arya-logo.png"))}
<p class="version"><small>Version ${n.version}, published ${longDate(new Date(n.published_at).toLocaleDateString("sv-SE", { timeZone: e.time_zone }))}.${n.changed && ` What changed: ${n.changed}`}</small></p></div>` });
  }

  // ------------------------------------------------------------ help, privacy, status
  const helpList = data.help.filter((h) => h.category !== "Feed API");
  const cats = [...new Set(helpList.map((h) => h.category))];
  // Hidden until help.js hears that the form is open, so nobody fills in a form that cannot be sent.
  const askForm = html`<form class="ask" data-ask hidden><h3>Ask without a sign-in</h3><p>We email you a link to confirm the address is yours. Replies come to the same address.</p>
<label for="ask-org">Your club or State</label><select id="ask-org" name="org" required><option value="">Choose one</option>${data.states.map((s) => html`<optgroup label="${s.name}"><option value="${s.id}">${s.name}, not about one club</option>${data.clubs.filter((c) => c.state_slug === s.slug).map((c) => html`<option value="${c.id}">${c.name}</option>`)}</optgroup>`)}</select>
<label for="ask-category">What it is about</label><select id="ask-category" name="category" required><option value="other">A general question</option><option value="content">Something on this site is unclear</option><option value="data_correction">Something on this site is wrong</option><option value="bug">Something does not work</option><option value="privacy">Privacy</option></select>
<label for="ask-email">Your email address</label><input id="ask-email" name="email" type="email" autocomplete="email" maxlength="254" required>
<label for="ask-subject">Subject</label><input id="ask-subject" name="subject" minlength="3" maxlength="160" required>
<label for="ask-body">Your question</label><textarea id="ask-body" name="body" rows="6" maxlength="5000" aria-describedby="ask-hint" required></textarea><small id="ask-hint">Leave out health details and anything private about other people.</small>
<div class="trap" aria-hidden="true"><label for="ask-website">Leave this empty</label><input id="ask-website" name="website" tabindex="-1" autocomplete="off"></div>
<p class="actions"><button class="btn primary">Send question</button></p><div data-error></div><p><a href="${u("/privacy/")}">How we handle your details</a></p></form>`;
  add("/help/", { title: "Help", nav: { on: "help" }, script: "/assets/help.js", body: html`${head("Help")}<div class="wrap prose">${cats.map((cat) => html`<h2>${cat}</h2>${helpList.filter((h) => h.category === cat).map((h) => html`<details id="${h.slug}"><summary>${h.title}</summary><div>${raw(md(h.body_md, 3))}</div></details>`)}`)}
<h2 id="ask">Something else</h2><p>Have a sign-in? <a href="${u("/portal/#/support")}">Raise a ticket in the Portal</a>. Your club or State answers first.</p>${cfg.api && askForm}<p>Connecting a club system? <a href="${u("/help/api/")}">Read the Feed API guide</a>.</p></div>` });
  const linked = (attr, note) => html`<div class="wrap prose"><div ${raw(attr)}><p>${cfg.api ? "Loading." : "This page works once the Portal is connected."}</p></div><noscript><p>${note}</p></noscript></div>`;
  add("/help/ticket/", { title: "Your question", nav: { on: "help" }, noindex: true, script: cfg.api && "/assets/help.js", body: html`${head("Your question")}${linked("data-ticket", "This page needs JavaScript to show your question.")}` });
  add("/unsubscribe/", { title: "Email notices", nav: {}, noindex: true, script: cfg.api && "/assets/help.js", body: html`${head("Email notices")}${linked("data-unsubscribe", "This page needs JavaScript to change your notices.")}` });
  const feed = data.help.filter((h) => h.category === "Feed API");
  const anchors = (s) => s.replace(/<h4>([^<]+)<\/h4>/g, (_, t) => `<h3 id="${t.toLowerCase().replace(/[^a-z0-9]+/g, "-")}">${t}</h3>`);
  add("/help/api/", { title: "Feed API guide", nav: { on: "help" }, body: html`${head("Feed API guide", "For clubs that keep their officials and events in their own system.")}<div class="wrap prose">
<h2>Send your records</h2><p>Create a key in <strong>Portal &gt; Club settings &gt; Feed keys</strong>. Send it in the <code>X-Club-Key</code> header. The key already says which club you are.</p>
<pre tabindex="0"><code>${`curl -X POST ${cfg.api ?? "https://YOUR-PROJECT.supabase.co"}/functions/v1/feed/v1/events \\
  -H "X-Club-Key: YOUR_KEY" \\
  -H "Content-Type: application/json" \\
  -d '{"rows":[{"ext_id":"2027-001","name":"Autumn Cup","start_date":"2027-04-10","classes":["IOM"]}]}'`}</code></pre>
<p>Each row comes back as created, updated, unchanged or rejected, with a reason you can act on. Sending the same row twice changes nothing.</p><p><a href="${u("/help/openapi.yaml")}">Download the full specification</a></p>${feed.map((h) => html`<h2>${h.title}</h2>${raw(anchors(md(h.body_md)))}`)}</div>` });
  // Each State has its own policy. The newest one that has started is shown.
  const policyOf = (slug) => data.privacy.filter((p) => p.org_slug === slug && (!p.effective_from || p.effective_from <= cfg.today)).sort((a, b) => (a.effective_from ?? "").localeCompare(b.effective_from ?? "") || a.version.localeCompare(b.version, "en", { numeric: true })).at(-1);
  const policies = data.states.map((s) => [s, policyOf(s.slug)]).filter(([, p]) => p);
  for (const [s, p] of policies) add(`/${s.slug}/privacy/`, { title: `Privacy in ${s.name}`, nav: { state: s.slug }, body: html`${head("Privacy", s.name)}<div class="wrap prose">${raw(md(p.body_md))}</div>` });
  add("/privacy/", { title: "Privacy", nav: {}, body: html`${head("Privacy")}<div class="wrap prose">${policies.length > 0 ? html`<p>The ${OWNER} owns the RYA Portal and the data entered in it. You can always ask to see, correct or remove what is held about you.</p><p>Each State has its own policy. It says what is held about the State's clubs, officials and Portal users, and who to ask.</p><ul>${policies.map(([s]) => html`<li><a href="${u(`/${s.slug}/privacy/`)}">${s.name}</a></li>`)}</ul>` : html`<p>The full privacy policy is being prepared and will be published here before the Portal opens to clubs.</p>`}<p>This site shows club names, venues, events and listed officials. It sets no cookies and has no tracking. Calendar filters are kept in the page address, not on your device.</p></div>` });
  add("/status/", { title: "Site status", nav: {}, body: html`${head("Site status")}<div class="wrap prose"><p>These pages were last updated on <strong>${longDate(cfg.builtAt.slice(0, 10))} at ${clock(cfg.builtAt.slice(11, 16))}</strong>, Sydney time.</p><p>${cfg.preview ? "They were made from the preview copy. The Portal is not connected yet." : "They are made again every hour, so a change in the Portal can take up to an hour to show here."}</p></div>` });
  out["/404.html"] = layout({ path: "/404", title: "Page not found", nav: {}, noindex: true, body: html`${head("Page not found", "The page may have moved, or the event may have been removed.")}<div class="wrap"><p class="actions"><a class="btn primary" href="${u("/events/")}">See the calendar</a> <a class="btn" href="${u("/clubs/")}">Find a club</a></p></div>` });
  return { out, major, clubPath };
}
