// No database needed.
import { test } from "node:test";
import assert from "node:assert/strict";
import { ics, fold } from "../scripts/lib/ics.mjs";
import { md } from "../site/assets/md.js";

const base = { id: "e1", name: "Champs; day 1, heat", start_date: "2027-02-06", end_date: "2027-02-07", start_time: null, end_time: null, time_zone: "Australia/Sydney", status: "sanctioned", sequence: 3, updated_at: "2026-12-22T00:00:00.123Z", venue_label: "Lake", venue_address: null, venue_lat: null, venue_lng: null, classes: ["IOM"], host_name: "Club", description: "Line 1\nLine 2" };
const make = (e) => ics([{ ...base, ...e }], { name: "Test", url: (x) => `https://x.example/events/${x.id}/` });

test("ics: all-day events end the day after", () => {
  const s = make({});
  assert.match(s, /DTSTART;VALUE=DATE:20270206\r\n/); assert.match(s, /DTEND;VALUE=DATE:20270208\r\n/);
  assert.match(s, /SUMMARY:Champs\\; day 1\\, heat/); assert.match(s, /DTSTAMP:20261222T000000Z/); assert.match(s, /SEQUENCE:3/);
});
test("ics: timed events carry their zone and its rules", () => {
  const s = make({ start_time: "14:00:00", end_time: "16:00:00", end_date: "2027-02-06" });
  assert.match(s, /DTSTART;TZID=Australia\/Sydney:20270206T140000/); assert.match(s, /BEGIN:DAYLIGHT/);
  assert.doesNotMatch(make({ start_time: "14:00:00", time_zone: "Australia/Perth" }), /DAYLIGHT/);
});
test("ics: cancelled and provisional events say so", () => {
  assert.match(make({ status: "withdrawn" }), /STATUS:CANCELLED/); assert.match(make({ status: "provisional" }), /SUMMARY:Provisional: Champs/);
});
test("ics: lines are folded at 75 bytes without splitting a character", () => {
  const folded = fold("SUMMARY:" + "é".repeat(80));
  for (const l of folded.split("\r\n")) assert.ok(Buffer.byteLength(l) <= 75);
  assert.equal(folded.replaceAll("\r\n ", ""), "SUMMARY:" + "é".repeat(80));
});
test("md: renders the basics and nothing unsafe", () => {
  assert.equal(md("# Hi\n\n- **a**\n- b\n\ntext"), "<h2>Hi</h2>\n<ul>\n<li><strong>a</strong></li>\n<li>b</li>\n</ul>\n<p>text</p>");
  assert.doesNotMatch(md('<img src=x onerror=alert(1)> [x](javascript:alert(1)) [y](//evil.example)'), /<img|href/);
  assert.match(md('[ok](https://a.example/?a=1&b="2)'), /href="https:\/\/a\.example\/\?a=1&amp;b=&quot;2"/);
});
