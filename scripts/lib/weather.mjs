// The forecast for each club, made with every site build. Visitors' browsers never ask the weather service for anything.
// Forecasts come from Open-Meteo.com (CC BY 4.0): each place that shows one also names and links the source.
const API = "https://api.open-meteo.com/v1/forecast", HOURLY = ["wind_speed_10m", "wind_gusts_10m", "wind_direction_10m", "temperature_2m", "precipitation_probability", "weather_code"];
const DAYS = 7, MOST = 4, QUIET = 3, AT_ONCE = 50, POINTS = ["N", "NE", "E", "SE", "S", "SW", "W", "NW"];
const pad = (n) => String(n).padStart(2, "0"), clock = (h) => `${h % 12 || 12} ${h % 24 < 12 ? "am" : "pm"}`;
const dayName = (d) => new Date(`${d}T00:00:00Z`).toLocaleDateString("en-AU", { weekday: "short", day: "numeric", month: "short", timeZone: "UTC" }).replace(",", "");
const sky = (c) => (c == null ? null : c >= 95 ? "Thunderstorms" : c >= 85 ? "Snow" : c >= 80 ? "Showers" : c >= 71 ? "Snow" : c >= 61 ? "Rain" : c >= 51 ? "Drizzle" : c >= 45 ? "Fog" : ["Clear", "Mostly clear", "Partly cloudy", "Cloudy"][c] ?? null);
/** About a kilometre, which is finer than the forecast. Clubs on the same lake then share one. */
const spot = (lat, lng) => (lat == null || lng == null ? null : `${Number(lat).toFixed(2)},${Number(lng).toFixed(2)}`);

/** The hours from one time to another on one day, in a few numbers. Null when the forecast does not reach them. */
export function summary(hourly, date, from, to) {
  const at = hourly.time.flatMap((t, i) => (t >= `${date}T${pad(from)}:00` && t <= `${date}T${pad(to)}:00` && hourly.wind_speed_10m[i] != null ? [i] : []));
  if (!at.length) return null;
  const of = (key) => at.map((i) => hourly[key]?.[i]).filter((x) => x != null), top = (key) => (of(key).length ? Math.round(Math.max(...of(key))) : null);
  const speeds = of("wind_speed_10m"), low = Math.round(Math.min(...speeds)), high = Math.round(Math.max(...speeds));
  // 350 and 10 degrees average to north, so directions are added as arrows. A stronger wind counts for more.
  let x = 0, y = 0; for (const i of at) { const a = ((hourly.wind_direction_10m?.[i] ?? 0) * Math.PI) / 180, s = hourly.wind_speed_10m[i]; x += s * Math.sin(a); y += s * Math.cos(a); }
  const deg = (Math.round((Math.atan2(x, y) * 180) / Math.PI) + 360) % 360, known = high > 0 && of("wind_direction_10m").length > 0;
  return { wind: high < 1 ? "Calm" : low === high ? `${high} kn` : `${low} to ${high} kn`, from: known ? POINTS[Math.round(deg / 45) % 8] : null, deg: known ? deg : null, gust: top("wind_gusts_10m"), rain: top("precipitation_probability"), temp: top("temperature_2m"), sky: sky(top("weather_code")) };
}

/** Race days in the next week, each day of an event on its own. Two events at the same time and place share a line. */
function raceSlots(events, today, last) {
  const slots = new Map();
  for (const e of events) {
    const point = spot(e.venue_lat, e.venue_lng); if (!point || ["postponed", "withdrawn"].includes(e.status)) continue;
    const from = e.start_time ? +e.start_time.slice(0, 2) : 10, end = e.end_time && e.end_time > (e.start_time ?? "") ? +e.end_time.slice(0, 2) + (e.end_time.slice(3, 5) > "00" ? 1 : 0) : e.start_time ? from + 3 : 16, to = Math.min(23, end);
    for (let d = e.start_date > today ? e.start_date : today; d <= e.end_date && d <= last; d = new Date(Date.parse(d) + 864e5).toISOString().slice(0, 10)) {
      const key = [d, pad(from), pad(to), point].join(); if (!slots.has(key)) slots.set(key, { date: d, from, to, point, place: e.venue_label, events: [] });
      slots.get(key).events.push({ id: e.id, name: e.name });
    }
  }
  return [...slots.entries()].sort(([a], [b]) => (a < b ? -1 : 1)).map(([, s]) => s);
}

/** What one club shows, or null. at: the forecast of each spot. now: a time in milliseconds. */
export function clubForecast({ home, events }, at, now) {
  const local = (offset, ms = now) => new Date(ms + offset * 1000).toISOString().slice(0, 16);
  const make = (list, most) => { const days = []; for (const s of list) {
    const f = at[s.point], offset = f?.utc_offset_seconds ?? 0, until = Date.parse(`${s.date}T${pad(s.to)}:00Z`) - offset * 1000;
    const sum = f?.hourly?.time && until > now && days.length < most ? summary(f.hourly, s.date, s.from, s.to) : null;
    if (sum) days.push({ day: dayName(s.date), hours: `${clock(s.from)} to ${clock(s.to)}`, until: new Date(until).toISOString(), place: s.place, events: s.events, ...sum });
  } return days; };
  const first = home && at[home.point] ? home.point : events.map((e) => spot(e.venue_lat, e.venue_lng)).find((p) => at[p]); if (!first) return null;
  const offset = at[first].utc_offset_seconds ?? 0, day = (n) => local(offset, now + n * 864e5).slice(0, 10);
  let days = make(raceSlots(events, day(0), day(DAYS - 1)), MOST); const racing = days.length > 0;
  if (!racing && home) days = make(Array.from({ length: DAYS }, (_, n) => ({ date: day(n), from: 10, to: 16, point: home.point, place: home.name, events: [] })), QUIET);
  if (!days.length) return null;
  const t = local(offset); return { updated: new Date(now).toISOString(), updated_text: `${dayName(t.slice(0, 10))}, ${+t.slice(11, 13) % 12 || 12}:${t.slice(14, 16)} ${t.slice(11, 13) < "12" ? "am" : "pm"}`, racing, days };
}

/** Every club's forecast, by club id. A club needs a venue with a latitude and longitude. If the service fails, the site is built without weather. */
export async function weather(data, { get = fetch, now = Date.now(), log = console.warn } = {}) {
  const soon = new Date(now + (DAYS + 1) * 864e5).toISOString().slice(0, 10), past = new Date(now - 864e5).toISOString().slice(0, 10), clubs = {};
  for (const c of data.clubs) {
    const v = data.venues.find((x) => x.org_id === c.id && spot(x.lat, x.lng));
    clubs[c.id] = { home: v ? { name: v.name, point: spot(v.lat, v.lng) } : null, events: data.events.filter((e) => e.host_id === c.id && e.end_date >= past && e.start_date <= soon) };
  }
  const points = [...new Set(Object.values(clubs).flatMap((c) => [c.home?.point, ...c.events.map((e) => spot(e.venue_lat, e.venue_lng))]).filter(Boolean))], at = {};
  for (let i = 0; i < points.length; i += AT_ONCE) {
    const some = points.slice(i, i + AT_ONCE), side = (n) => some.map((p) => p.split(",")[n]).join(",");
    const url = `${API}?latitude=${side(0)}&longitude=${side(1)}&hourly=${HOURLY.join(",")}&wind_speed_unit=kn&timezone=auto&forecast_days=${DAYS}`;
    for (let turn = 1; turn <= 2; turn++) try {
      const res = await get(url, { signal: AbortSignal.timeout(15000) }); if (!res.ok) throw new Error(`HTTP ${res.status}`);
      const body = await res.json(), list = Array.isArray(body) ? body : [body]; if (list.length !== some.length) throw new Error("the answer does not match the places asked for");
      some.forEach((p, n) => { at[p] = list[n]; }); break;
    } catch (e) { if (turn === 2) log(`No weather for ${some.length} places: ${e.message}`); }
  }
  return Object.fromEntries(Object.entries(clubs).map(([id, c]) => [id, clubForecast(c, at, now)]).filter(([, f]) => f));
}
