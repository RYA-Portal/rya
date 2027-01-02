// Which icon goes with which words. The drawings are in icons.svg: Lucide, ISC licence, lucide.dev.
// An icon means the same thing on every screen and at every club, so add new ones here and not in a screen.

/** Screens and boxes, by their title. */
const TITLES = {
  Calendar: "calendar-days", Season: "repeat", "Season notice": "file-text", Schedules: "calendar-range", mySailingResults: "refresh-cw", Results: "trophy", "Key dates": "calendar-clock", Series: "list-ordered", Formats: "sliders-horizontal", "Class rankings": "medal", Ranking: "medal", Cards: "square",
  Members: "users", Applications: "id-card", Boats: "sailboat", Contacts: "phone", "Contacts of the clubs": "phone", "Committee and roles": "award", Committee: "award", "Committees of the clubs": "award", Roles: "users", "Other roles": "users", Access: "key-round", Clubs: "flag", States: "map", "Class associations": "ribbon", "State branches": "network",
  "Fees and joining": "wallet", Reports: "chart-column", Notices: "megaphone", "Email wording": "pen-line", "Email log": "mail-check",
  Approvals: "stamp", Website: "globe", Details: "settings-2", "Data and keys": "link", "Help and privacy": "book-open", "Change log": "history", System: "cpu",
  "Details to complete": "list-checks", Racing: "trophy", "Events of the season": "calendar-days", "Take applications online": "ticket", "Stop taking applications": "ticket", "The State": "map", "Write a notice": "pen-line", "Handicap start times": "clock", "How the list is used": "list-checks", "Different there": "circle-alert", "Not on this calendar": "calendar-x", "Clashes in the next year": "triangle-alert", "Find your record": "search", "Your own record": "user-round", "Race report": "pen-line", "Left out": "user-x", "Send it back": "undo-2",
  "Add an event": "calendar-days",
  Home: "house", Welcome: "house", Inbox: "inbox", "Archived messages": "archive", Support: "life-buoy", "My account": "circle-user-round", "My sailing record": "sailboat", "Join or renew": "ticket", "Sign out": "log-out",
  "Needs you": "bell", "Your clubs and groups": "map", "Next on the water": "flag", "Notice of Race": "file-text", "Notices of Race": "file-text", "Change this event": "pencil", History: "history", "Race days": "calendar-days", "Race results": "trophy", "Series setup": "settings", "Settings for class rankings": "settings", Events: "calendar-days", Venues: "map-pin", "Classes you sail": "sailboat",
  "Two-step login": "shield-check", "My access": "key-round", "Ask for club access": "key-round", "Register a new club": "flag", Password: "lock", "Raise a ticket": "life-buoy", "Sent notices": "send", "New clubs": "flag", "New event dates": "calendar-clock", "Access to clubs": "key-round",
  "Feed keys": "key-round", "Where each area is kept": "database", "Recent uploads": "upload", "Uploads in the last 7 days": "upload", Downloads: "download", Problems: "triangle-alert", Faults: "triangle-alert", "Browser errors": "triangle-alert", "Email sending": "mail", "Event reminders": "bell", "Member records": "users", "Email texts": "pen-line", Switches: "toggle-right", "Privacy policy": "shield-check",
  "Bank account for EFT": "landmark", "Bank account for State fees": "landmark", "Money this season": "banknote", "State fees by club": "banknote", "Who approves": "stamp", "Member protection policy": "shield-user", "Waiting for payment": "banknote", "To answer": "id-card", "Waiting for approval": "stamp", "Possible duplicates": "users", "People asking to see their record": "user-round", "Changes members ask for": "pencil", Settings: "settings", "Show the calendar on your own website": "link", "Papers on the web": "file-text",
};
/** Boxes whose title holds a season, a version or a name. */
const STARTS = [[/^Memberships? /, "id-card"], [/^State fees /, "wallet"], [/^Dates for /, "calendar-clock"], [/^Statements? /, "file-text"], [/^Version /, "file-text"], [/^Clubs in /, "flag"], [/^Coming events with no /, "triangle-alert"], [/ ranking$/, "medal"]];
export const forTitle = (t) => TITLES[t] ?? STARTS.find(([r]) => r.test(t))?.[1];

/** Buttons, by their first word. */
const VERBS = {
  Save: "check", Approve: "check", Accept: "check", Agree: "check", Mark: "check", Finish: "check", Done: "check", Make: "check", Add: "plus", Fill: "plus", Create: "plus", Change: "pencil", Write: "pen-line", Enter: "pencil", Correct: "pencil", Delete: "trash-2", Remove: "trash-2", Download: "download", Upload: "upload", Publish: "upload", Send: "send", Preview: "eye", See: "eye",
  Reject: "x", Refuse: "x", Close: "x", Block: "x", Revoke: "x", End: "x", Withdraw: "x", Stop: "x", Decline: "x", Copy: "copy", Print: "printer", Merge: "users", Postpone: "calendar-clock", Cancel: "calendar-x", Renew: "repeat", Replace: "refresh-cw", Try: "refresh-cw", Give: "key-round", Grant: "key-round", Back: "arrow-left", Archive: "archive", Undo: "undo-2", Choose: "list-checks", Sign: "log-out", Set: "shield-check", Settings: "settings", Turn: "shield-check",
};
/** The words the button starts with. "Sign in" and "Cancel" on their own mean something else. */
export const forButton = (t) => (t === "Sign in" || t === "Cancel" || t === "Make inactive" ? null : t.startsWith("Ask for a new date") ? "calendar-clock" : t === "Give a card" ? "square" : t === "Make primary" ? "star" : /^(Send|Put|Take|Give)\b.* back\b/.test(t) ? "undo-2" : VERBS[t.split(" ")[0]]);

/** Fields, by name and then by type. */
const FIELDS = { dob: "cake", arya_no: "hash", venue_id: "map-pin", venue_text: "map-pin", class_ids: "sailboat", class_id: "sailboat", class: "sailboat", guardian_name: "shield-user", guardian_phone: "phone", guardian_email: "mail", address: "map-pin", owner: "user-round", ids: "sailboat" };
const TYPES = { date: "calendar-days", time: "clock", email: "mail", tel: "phone", url: "link", password: "lock" };
export const forField = (f) => FIELDS[f.name] ?? TYPES[f.type];

/** What a status looks like: its icon and its tone. The word always comes with it, so colour never says it alone. */
const TONES = { good: "circle-check", "b-provisional": "clock", "b-postponed": "circle-alert", "b-reschedule_pending": "calendar-clock", "b-withdrawn": "circle-x" };
const DONE = /^(Approved|Active|On|Done|Final|Published|Confirmed|Completed|Sent|Registered|Checked|Paid|Taking applications|Member|You have approved)\b/;
export function forBadge(text, tone) {
  if (tone === "plain" && DONE.test(text)) tone = "good";
  return [text.startsWith("Sent back") ? "undo-2" : TONES[tone], tone];
}
export const MEMBERSHIP = { senior: "user-round", junior: "baby", family: "users", life: "star", social: "coffee", affiliate: "link" };
