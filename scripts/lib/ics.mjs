// iCalendar files (RFC 5545) from rows of calendar_public.
const RULES = { std: "FREQ=YEARLY;BYMONTH=4;BYDAY=1SU", dst: "FREQ=YEARLY;BYMONTH=10;BYDAY=1SU" };
const ZONES = {
  "Australia/Sydney": ["+1000", "+1100", "AEST", "AEDT"], "Australia/Melbourne": ["+1000", "+1100", "AEST", "AEDT"], "Australia/Hobart": ["+1000", "+1100", "AEST", "AEDT"],
  "Australia/Adelaide": ["+0930", "+1030", "ACST", "ACDT"], "Australia/Brisbane": ["+1000", null, "AEST"], "Australia/Perth": ["+0800", null, "AWST"], "Australia/Darwin": ["+0930", null, "ACST"],
};
const text = (s) => String(s ?? "").replace(/\\/g, "\\\\").replace(/\r?\n/g, "\\n").replace(/([,;])/g, "\\$1");
const day = (d) => d.replaceAll("-", "");
const time = (t) => t.slice(0, 5).replace(":", "") + "00";
export const addDays = (d, n) => new Date(Date.parse(d + "T00:00:00Z") + n * 864e5).toISOString().slice(0, 10);

/** Lines are at most 75 bytes; longer ones continue on a line that starts with a space. */
export function fold(line) {
  const out = []; let cur = "", bytes = 0;
  for (const ch of line) {
    const b = Buffer.byteLength(ch);
    if (bytes + b > 75) { out.push(cur); cur = " "; bytes = 1; }
    cur += ch; bytes += b;
  }
  out.push(cur);
  return out.join("\r\n");
}

function zone(tz) {
  const [std, dst, n1, n2] = ZONES[tz];
  const part = (kind, from, to, name, start, rule) => [`BEGIN:${kind}`, `TZOFFSETFROM:${from}`, `TZOFFSETTO:${to}`, `TZNAME:${name}`, `DTSTART:${start}`, ...(rule ? [`RRULE:${rule}`] : []), `END:${kind}`];
  return ["BEGIN:VTIMEZONE", `TZID:${tz}`,
    ...(dst ? [...part("STANDARD", dst, std, n1, "20080406T030000", RULES.std), ...part("DAYLIGHT", std, dst, n2, "20081005T020000", RULES.dst)] : part("STANDARD", std, std, n1, "19700101T000000")),
    "END:VTIMEZONE"];
}

export function ics(events, { name, url }) {
  const zones = new Set(events.filter((e) => e.start_time).map((e) => e.time_zone));
  for (const z of zones) if (!ZONES[z]) throw new Error(`No iCal rule for time zone ${z}`);
  const lines = ["BEGIN:VCALENDAR", "VERSION:2.0", "PRODID:-//RYA Portal//Calendar//EN", "CALSCALE:GREGORIAN", "METHOD:PUBLISH", `X-WR-CALNAME:${text(name)}`, "REFRESH-INTERVAL;VALUE=DURATION:PT12H", "X-PUBLISHED-TTL:PT12H", ...[...zones].flatMap(zone)];
  for (const e of events) {
    const label = { provisional: "Provisional: ", reschedule_pending: "Date under review: ", postponed: "Postponed: " }[e.status] ?? "";
    lines.push("BEGIN:VEVENT", `UID:${e.id}@rya-portal`, `SEQUENCE:${e.sequence}`, `DTSTAMP:${new Date(e.updated_at).toISOString().replace(/[-:]|\.\d+/g, "")}`);
    if (e.start_time) {
      lines.push(`DTSTART;TZID=${e.time_zone}:${day(e.start_date)}T${time(e.start_time)}`);
      if (e.end_time) lines.push(`DTEND;TZID=${e.time_zone}:${day(e.end_date)}T${time(e.end_time)}`);
    } else lines.push(`DTSTART;VALUE=DATE:${day(e.start_date)}`, `DTEND;VALUE=DATE:${day(addDays(e.end_date, 1))}`);
    lines.push(`SUMMARY:${text(label + e.name)}`, `STATUS:${{ postponed: "CANCELLED", withdrawn: "CANCELLED", provisional: "TENTATIVE", reschedule_pending: "TENTATIVE" }[e.status] ?? "CONFIRMED"}`);
    const place = [e.venue_label, e.venue_address].filter(Boolean).join(", ");
    if (place) lines.push(`LOCATION:${text(place)}`);
    if (e.venue_lat != null && e.venue_lng != null) lines.push(`GEO:${e.venue_lat};${e.venue_lng}`);
    const about = [e.classes.length && `Class: ${e.classes.join(", ")}`, `Host: ${e.host_name}`, e.description].filter(Boolean).join("\n");
    lines.push(`DESCRIPTION:${text(about)}`, `URL:${url(e)}`, "END:VEVENT");
  }
  lines.push("END:VCALENDAR");
  return lines.map(fold).join("\r\n") + "\r\n";
}
