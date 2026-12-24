// Sign in, two-step login, and the person's own account.
import { db, state, h, run, rpc, form, panel, table, action, toast, date, refresh, AppError, head, sys, icon, badge } from "../lib.js";

const here = () => location.origin + location.pathname;
const auth = async (p) => { const { data, error } = await p; if (error) throw new AppError(friendly(error)); return data; };
function friendly(e) {
  if (e.code === "invalid_credentials") return "That email and password do not match. Try again, or ask for a sign-in link.";
  if (e.code === "email_not_confirmed") return "Confirm your email address first. Use the link we sent you, or ask for a sign-in link.";
  if (e.code === "over_email_send_rate_limit" || e.status === 429) return "Too many tries. Wait a few minutes and try again.";
  if (e.code === "weak_password") return "Choose a password with at least 10 characters.";
  if (e.code === "same_password") return "Choose a password that is different from the old one.";
  if (e.code === "mfa_verification_failed") return "That code did not match. Check the time on your phone and use the newest code.";
  if (e.name === "AuthRetryableFetchError") return "The Portal could not reach the database. Check your connection and try again.";
  return e.message;
}
const reload = () => dispatchEvent(new Event("rya:reload"));

export function signIn(why) {
  const box = h("div"), email = { name: "email", label: "Email address", type: "email", required: true, autocomplete: "username", wide: true };
  const sent = (text) => box.replaceChildren(h("h1", null, "Check your email"), h("p", null, text), h("p", null, h("button", { type: "button", class: "btn", onclick: () => show("in") }, "Back to sign in")));
  const link = (text, mode) => h("button", { type: "button", class: "linkish", onclick: () => show(mode) }, text);
  function show(mode) {
    const pages = {
      in: ["Sign in", form([email, { name: "password", label: "Password", type: "password", required: true, autocomplete: "current-password", wide: true }], null, { label: "Sign in", submit: (v) => auth(db.auth.signInWithPassword(v)) }),
        h("p", { class: "links" }, link("Email me a sign-in link", "link"), link("Create an account", "up"), link("I forgot my password", "reset"))],
      link: ["Sign in by email", form([email], null, { label: "Send the link", submit: async (v) => { await auth(db.auth.signInWithOtp({ email: v.email, options: { emailRedirectTo: here(), shouldCreateUser: false } })).catch((e) => { if (!/signups not allowed/i.test(e.message)) throw e; }); sent(`If ${v.email} has an account, a sign-in link is on its way. Open it in this browser.`); } }), h("p", { class: "links" }, link("Use a password", "in"))],
      up: ["Create an account", form([email, { name: "password", label: "Password", type: "password", required: true, autocomplete: "new-password", hint: "At least 10 characters.", wide: true }], null, { label: "Create account", submit: async (v) => { await auth(db.auth.signUp({ ...v, options: { emailRedirectTo: here() } })); sent(`Open the link we sent to ${v.email} to confirm your address. If you already have an account, sign in instead.`); } }), h("p", { class: "links" }, link("I have an account", "in"))],
      reset: ["Reset your password", form([email], null, { label: "Send the link", submit: async (v) => { await auth(db.auth.resetPasswordForEmail(v.email, { redirectTo: here() })); sent(`If ${v.email} has an account, a reset link is on its way. Open it in this browser.`); } }), h("p", { class: "links" }, link("Back to sign in", "in"))],
    };
    const [title, ...body] = pages[mode]; box.replaceChildren(h("h1", null, title), why ? h("p", { class: "notice" }, why) : "", ...body); box.querySelector("input")?.focus();
  }
  show(why ? "up" : "in");
  return h("div", { class: "signin" }, box);
}

const codeField = { name: "code", label: "6-digit code", required: true, autocomplete: "one-time-code", max: 6, hint: "From your authenticator app." };
export async function secondStep() {
  const { totp } = await auth(db.auth.mfa.listFactors());
  return h("div", { class: "signin" }, h("h1", null, "Enter your code"),
    h("p", null, "Open the authenticator app you used when you turned on two-step login, and find RYA Portal. The app shows the code. The Portal does not send it by email, text or notification."),
    form([totp.length > 1 && { name: "factorId", label: "Device", type: "select", required: true, options: totp.map((f) => [f.id, f.friendly_name || date(f.created_at)]) }, codeField], null,
      { label: "Continue", submit: (v) => auth(db.auth.mfa.challengeAndVerify({ factorId: v.factorId ?? totp[0].id, code: v.code })) }),
    h("p", null, "Lost your phone, or no longer have the app? Ask another admin of your State or ARYA to contact the system admin, who can reset it after checking who you are."),
    h("p", null, h("button", { type: "button", class: "btn", onclick: () => db.auth.signOut({ scope: "local" }) }, "Sign out and start again")));
}
export const newPassword = (done) => h("div", { class: "signin" }, h("h1", null, "Choose a new password"),
  form([{ name: "password", label: "New password", type: "password", required: true, autocomplete: "new-password", hint: "At least 10 characters.", wide: true }], null, { label: "Save password", done: "Password saved", submit: async (v) => { await auth(db.auth.updateUser(v)); done(); } }));

async function twoStep() {
  const { totp, all: every } = await auth(db.auth.mfa.listFactors());
  const must = state.roles.some((r) => r.mfa_required);
  const enrol = async (btn) => {
    for (const f of every.filter((x) => x.status === "unverified")) await auth(db.auth.mfa.unenroll({ factorId: f.id }));
    const f = await auth(db.auth.mfa.enroll({ factorType: "totp", issuer: "RYA Portal", friendlyName: `Device ${totp.length + 1}, ${new Date().toISOString().slice(0, 16)}` }));
    btn.closest(".panel").replaceChildren(h("header", null, icon("shield-check"), h("h2", null, "Scan this code")), h("p", null, "Scan it with an authenticator app, such as Google Authenticator or Microsoft Authenticator. Keep the app: you need a code from it when you sign in, and this QR code is shown only once."), h("img", { src: f.totp.qr_code, alt: "QR code for your authenticator app", width: "220", height: "220", class: "qr" }),
      h("p", null, "Cannot scan it? Type this key into the app: ", h("code", null, f.totp.secret)),
      form([codeField], null, { label: "Turn on two-step login", done: "Two-step login is on", submit: async (v) => { await auth(db.auth.mfa.challengeAndVerify({ factorId: f.id, code: v.code })); } }));
  };
  return panel("Two-step login",
    h("p", null, totp.length ? "Two-step login is on. Add a second device as a spare, in case you lose your phone." : must ? "Your admin role needs two-step login. The role stays locked until you turn it on." : "Protect your account with a code from your phone. We recommend it for club admins."),
    totp.length > 0 && table([["Added", (f) => sys(date(f.created_at))], ["", (f) => action("Remove", async () => { await auth(db.auth.mfa.unenroll({ factorId: f.id })); await db.auth.refreshSession(); reload(); }, { confirm: "Remove this device? You will need another one to use an admin role." })]], totp),
    h("p", { class: "actions" }, action(totp.length ? "Add a device" : "Set up two-step login", enrol, { kind: totp.length ? "" : "primary" })));
}

export async function account() {
  const [clubs, states, requests] = await Promise.all([run(db.from("clubs_public").select("id,name,state_code").order("name")), run(db.from("states_public").select("id,name").order("name")), run(db.from("access_requests").select("*").eq("auth_user_id", state.user.id).order("created_at", { ascending: false }))]);
  const PATH = { pending: "Waiting for the club's admin", cooling_off: "Waiting out the 72 hours", granted: "Granted", blocked: "Blocked, now with the system admin", fallback: "With the system admin" };
  return [head("My account", h("p", null, `Signed in as ${state.user.email}.`)),
    await twoStep(),
    panel("My roles", table([["Role", (r) => r.label], ["For", (r) => r.org_name], ["Status", (r) => (r.active ? badge("Active") : "Locked until you finish two-step login")]], state.roles, "You have no roles yet. If you were invited, check that you signed in with the same email address.")),
    panel("Ask for club access", h("p", null, "Use this if you help run a club that is already listed."), requests.length > 0 && table([["Club", (r) => clubs.find((c) => c.id === r.club_id)?.name], ["Asked", (r) => sys(date(r.created_at))], ["Status", (r) => PATH[r.status]]], requests),
      form([{ name: "p_club_id", label: "Club", type: "select", required: true, blank: "Choose a club", options: clubs.map((c) => [c.id, `${c.name}, ${c.state_code}`]) }, { name: "p_message", label: "Who are you at the club?", type: "textarea", max: 2000, rows: 2, wide: true }], null,
        { label: "Ask for access", submit: async (v) => { const r = await rpc("request_club_access", v); toast(PATH[r]); refresh(); } })),
    panel("Register a new club", form([{ name: "p_state_id", label: "State", type: "select", required: true, blank: "Choose a state", options: states.map((s) => [s.id, s.name]) }, { name: "p_name", label: "Club name", required: true, max: 120 }, { name: "p_short_name", label: "Short name", max: 20, placeholder: "Such as SMMC" }, { name: "p_location", label: "Where you sail", max: 200 }, { name: "p_message", label: "Anything the State should know", type: "textarea", max: 2000, rows: 2, wide: true }], null,
      { label: "Send application", submit: async (v, el) => { await rpc("apply_new_club", v); toast("Application sent. The State admin decides, and you become the club's first admin."); el.reset(); } })),
    panel("Password", form([{ name: "password", label: "New password", type: "password", required: true, autocomplete: "new-password", hint: "At least 10 characters." }], null, { label: "Change password", done: "Password changed", submit: async (v, el) => { await auth(db.auth.updateUser(v)); el.reset(); } }))];
}
