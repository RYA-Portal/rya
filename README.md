# RYA

The public site and Portal for radio sailing in Australia: clubs, officials, calendar and club pages, at national, State and club level.

The New South Wales Radio Yachting Association Inc (NSWRYA) owns the system and all data entered in it. Each State still sees only its own members, and members keep their right to see, correct and remove their details.

Built so far: Phase 0 and Phase 1 for NSW, and the members, boats, My sailing record, online joining, renewal, lists and email wording parts of Phase 2: records, the Feed, fees, applications, CSV files in and out, and the Portal screens for clubs, the State, class registrars and members. Registers for clubs and States: the roles that each club, State and ARYA defines for itself, with or without a person in them, a club's committee and roles with its Primary Contact, which are also the State's contacts of the club, the classes each person looks after, and the State's combined lists. Club set-up: the State's contacts file, first club admin invitations, a set-up list, a short menu for new clubs, and Manage for a club's status and parts. From Phase 3: the Notice of Race, results, scoring, series, rankings and cards. From Phase 4: the Inbox, notices, reports, statements, class branches, State events from mySailingResults, and five more States that stay off the public site until each agrees. Member records and results are closed in every State, so it holds no member data yet.

## Try it on your computer

You need [Node 22](https://nodejs.org) and [Docker Desktop](https://www.docker.com/products/docker-desktop/).

```sh
npm install
cp tests/functions-env.txt supabase/functions/.env
npx supabase start     # the database, sign-in and functions
npm run dev:users      # test sign-ins, one for each kind of user
npm start              # http://127.0.0.1:3000 and http://127.0.0.1:3000/portal/
```

Emails sent by sign-in show at http://127.0.0.1:54324. To start again with clean data, run `npx supabase db reset`.

To see only the public site, with no Docker: `npm run build && node scripts/serve.mjs`. It uses the saved copy in `data/preview.json`.

## Put it online

Follow [docs/setup.md](docs/setup.md).

## What is where

| Folder | What it holds |
|---|---|
| `supabase/migrations` | The database: tables, access rules, and the functions the Portal calls |
| `supabase/functions` | Feed API, mySailingResults links, sending email, and what visitors can do without a sign-in |
| `supabase/seed.sql` | NSW clubs and events copied from radiosailing.org.au on 22 December 2026, and an example SMMC season |
| `scripts` | Builds the public pages, calendar files and club forecasts (`lib/weather.mjs`, from Open-Meteo.com). `member-template.py` makes the spreadsheets that clubs and States fill in to upload members |
| `site` | Styles, club themes, and the colours of ARYA and the States (`assets/theme.js`), class icons (`assets/classes.svg`; a new class also needs its place in `CLASS_HUES` in `theme.js` and a colour in `site.css`), the Portal look (`portal/portal.css`) and its icons (`portal/icons.js` picks one from the words on a button, field or box; `iconNames` in `portal/lib.js` shows the words on hover), the standard Notice of Race (`assets/nor-template.js`), reading results files (`assets/results-file.js`), the race day page (`portal/raceday`), the calendar and weather embeds (`embed`) and the Portal |
| `docs` | Setup guide and the Feed API specification |

## Tests

| Command | Checks |
|---|---|
| `npm test` | Calendar files, page text, and every link on every page |
| `npm run test:db` | Who can see and change what, calendar rules, services |
| `npm run test:functions` | Feed API, mySailingResults, email, and the public help form |
| `npm run test:portal` | The Portal in a real browser. Needs `npm start` running, and `npx playwright install chromium` once |

Run these one at a time. The function and Portal tests switch email on in the local database, which the database tests expect to be off.

Never put a key, a password or anyone's personal details in this repository. It is public.
