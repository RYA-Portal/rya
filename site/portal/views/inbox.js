// The emails the Portal wrote to the person who is signed in. The rules are in 20270109000100_inbox.sql.
import { h, rpc, panel, none, action, when, refresh, toast } from "../lib.js";

/** Text with its web addresses as links. Everything goes in as text. */
const linked = (text) => text.split(/(https?:\/\/[^\s<>"]+[^\s<>".,;:!?)])/).map((bit, i) => (i % 2 ? h("a", { href: bit, rel: "noopener" }, bit) : bit));

export async function inbox(which) {
  const old = which === "archived", box = h("div"), seen = [];
  const row = (m) => {
    const fresh = !m.read, mark = h("strong", null, m.subject);
    const el = h("details", { class: `message ${fresh ? "unread" : ""}` }, h("summary", null, fresh ? mark : m.subject, fresh && h("span", { class: "sr" }, " (new)"), h("small", null, [m.org, when(m.at)].filter(Boolean).join(", "))),
      h("div", { class: "prose" }, m.body.split(/\n{2,}/).map((p) => h("p", null, p.split("\n").flatMap((l, i) => [i > 0 && h("br"), ...linked(l)])))),
      h("p", { class: "actions" }, m.path !== "/" && m.path !== "/inbox" && h("a", { class: "btn", href: `#${m.path}` }, "Open it"),
        old ? action("Move back to the inbox", async () => { await rpc("mark_inbox", { p_ids: [m.id], p_action: "restore" }); refresh(); })
          : [action("Archive", async () => { await rpc("mark_inbox", { p_ids: [m.id], p_action: "archive" }); toast("Archived"); refresh(); }), action("Mark as new", async () => { await rpc("mark_inbox", { p_ids: [m.id], p_action: "unread" }); refresh(); })]));
    el.addEventListener("toggle", async () => {
      if (!el.open || !el.classList.contains("unread")) return;
      el.classList.remove("unread"); el.querySelector(".sr")?.remove();
      try { await rpc("mark_inbox", { p_ids: [m.id], p_action: "read" }); dispatchEvent(new Event("rya:inbox")); } catch { el.classList.add("unread"); }
    });
    return el;
  };
  const more = h("p");
  const load = async () => {
    const rows = await rpc("my_inbox", { p_archived: old, p_before: seen.at(-1)?.at ?? null });
    seen.push(...rows); box.append(...rows.map(row));
    more.replaceChildren(...(rows.length === 50 ? [action("Show older messages", load)] : []));
  };
  await load();
  return [h("h1", null, old ? "Archived messages" : "Inbox"), h("p", null, "Everything the Portal writes to the email address you sign in with."),
    seen.length ? panel(null, box, more) : none(old ? "Nothing is archived." : "No messages."),
    h("p", { class: "actions" }, h("a", { href: old ? "#/inbox" : "#/inbox/archived" }, old ? "Back to the inbox" : "Archived messages"),
      !old && seen.some((m) => !m.read) && action("Mark all as read", async () => { await rpc("mark_inbox", { p_ids: null, p_action: "read" }); refresh(); }))];
}
