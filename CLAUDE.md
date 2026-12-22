# RYA: notes for whoever changes this next

- Read `README.md` for the commands. Run the tests that cover what you changed before you push.
- **Access is decided in the database.** Row level security and the `app.*` functions have the final say. The checks in `site/portal/lib.js` only hide what would fail. A new table needs RLS, grants in the same migration, and cases in `supabase/tests/database/01_access_rules.test.sql`.
- Anonymous visitors read only the views in `0800_public_views.sql`. A column is public only if it is listed there.
- Never edit a migration that has run on the hosted project. Add a new one.
- Page templates use `` html`...` ``, and Portal screens use `h()`. Both escape text. Do not build HTML from strings.
- Codes, roles and rules follow the design docs. If the code has to differ, update the design doc in the same piece of work.
- Words on screen: plain verbs, sentence case, "Portal", "State", "two-step login".
- The repository is public. No keys, member data or real email addresses, in code, tests, commits or issues.
