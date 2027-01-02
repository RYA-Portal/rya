# Put the site and Portal online

Two parts. The public site works alone, with the preview data. The Portal needs the database.

## 1. Public site

1. In the repository, open **Settings > Pages** and set **Source** to **GitHub Actions**.
2. Open **Actions > Publish site > Run workflow**.

It publishes at `https://<owner>.github.io/rya/` with a banner that says it is a preview.

## 2. Database

The hosted project is in **Sydney (ap-southeast-2)** on the Free plan. Move to Pro before any personal data beyond officials and sign-ins goes in. On 22 December 2026 it was given migrations 0100 to 1100, the three Edge Functions, 25 NSW clubs and 27 events. The example SMMC season was left out.

1. For a new project only: create it in Sydney at [supabase.com](https://supabase.com).
2. To send later changes from GitHub, open **Settings > Secrets and variables > Actions** and add:

   | Kind | Name | Where it comes from |
   |---|---|---|
   | Secret | `SUPABASE_ACCESS_TOKEN` | Supabase > Account > Access tokens. Make a scoped token, as below |
   | Secret | `SUPABASE_DB_PASSWORD` | The password you chose for the project. Supabase does not show it again: if it is lost, reset it under Database > Settings. Only this workflow uses it |
   | Variable | `SUPABASE_PROJECT_REF` | Project settings > General |

   Limit the token to this one project. Start from **No access**, then allow **Project settings**, **API keys**, **API key secrets** and **Connection pooling** as read only, and **Edge Functions** as read and write. Migrations use the database password, so the token needs no **Database** permission. A token lasts a year at most: note the date, and replace the secret before then.

3. Then run **Actions > Update database** after each change to `supabase/`. It applies only what is new. Do this before you merge a change to the Portal that needs it, because merging publishes the site.
4. In Supabase, open **Authentication**:
   - **URL configuration**: set the Site URL to `https://<owner>.github.io/rya/portal/`, and add the same address to the redirect list.
   - **Email**: turn on confirmation, and set the shortest password to 10.
   - **Multi-factor**: turn on authenticator app (TOTP).
   - **SMTP**: Supabase's own email only reaches members of your Supabase team. Connect Resend here before inviting anyone else (section 5).
5. Add two repository variables, `SUPABASE_URL` and `SUPABASE_ANON_KEY`, from **Project settings > API keys**. Use the anon or publishable key. The build refuses a secret key.
6. Run **Publish site** again. GitHub skips most timed runs, so section 4 has the database start one every hour. Run it by hand when a change must show at once.

Supabase's security report lists the ten `_public` views and the functions that signed-in people can call. Both are on purpose: the views are the only thing visitors can read, and each function checks the caller's role itself.

## 3. First system admin

Create an account in the Portal, confirm the email, then run this in the Supabase **SQL editor**:

```sql
insert into public.user_roles (auth_user_id, org_id, role)
select u.id, o.id, 'system_admin' from auth.users u, public.orgs o
where u.email = 'YOUR-EMAIL' and o.type = 'national';
```

Then turn on two-step login in **My account**. Every other role is given out in the Portal. Name a second system admin early.

**Someone lost their phone:** check who they are, then delete their factor in Supabase under **Authentication > Users**. They load the Portal again, or sign in with their password, then set up two-step login again in **My account**. Their admin roles stay locked until they do. The Portal never sends the code: it comes only from the authenticator app that scanned the QR code.

## 4. Schedules

Email and mySailingResults are sent by Edge Functions that the database calls. Do this once.

1. Run this in the Supabase **SQL editor**. It makes the secret the database uses to call the functions, saves the address to call, and shows the secret. Put your project's reference in the address first.

   ```sql
   select vault.create_secret('https://<project-ref>.supabase.co/functions/v1', 'functions_url');
   select vault.create_secret(encode(extensions.gen_random_bytes(32), 'hex'), 'cron_secret');
   select decrypted_secret from vault.decrypted_secrets where name = 'cron_secret';
   ```
2. In Supabase, open **Edge Functions > Secrets** and add two secrets. Never put them in the Portal, in chat or in this repository.
   - `CRON_SECRET`: the value step 1 showed.
   - `LINK_SECRET`: another long random value, at least 32 characters. It signs the links in emails to people with no sign-in. If you change it, links already sent stop working.

   To make a value:

   ```sh
   openssl rand -hex 32                                                  # Mac or Linux
   [guid]::NewGuid().ToString('N') + [guid]::NewGuid().ToString('N')     # Windows PowerShell
   ```

To add secrets from a terminal instead, run `npx supabase login` and `npx supabase link --project-ref <project-ref>` once, then `npx supabase secrets set NAME=value`.

The migrations add the schedules. They do nothing until both values are there.

### Hourly site build

The database asks GitHub to run **Publish site** at 12 minutes past each hour, and within about two minutes when a club publishes its website or changes a venue. It needs a token that can do only that. A run that fails changes nothing: the site stays as it was, and the next hour tries again.

1. In GitHub, open **Settings > Developer settings > Personal access tokens > Fine-grained tokens** and generate one. Choose the repository's owner as the resource owner, **Only select repositories** with this repository, and the repository permission **Actions: Read and write**. Note the date it expires.
2. Run this in the Supabase **SQL editor**, with your own values. Never put the token in chat or in this repository.

   ```sql
   select vault.create_secret('https://api.github.com/repos/<owner>/rya/actions/workflows/deploy-site.yml/dispatches', 'site_build_url');
   select vault.create_secret('<token>', 'site_build_token');
   ```

To replace the token before it expires:

```sql
select vault.update_secret((select id from vault.secrets where name = 'site_build_token'), '<new token>');
```

If GitHub refuses the token, the fault `SITE_BUILD_REFUSED` appears in the Portal under **ARYA > System > Faults**.

## 5. Email

The **Send from** address in the Portal decides how email goes out. A Gmail address goes through Gmail. Any other address goes through Resend, which needs a domain you own.

### Gmail, for the pilot

1. Turn on 2-Step Verification for the Google account, then make an [app password](https://myaccount.google.com/apppasswords). It gives access to the mailbox, so put it only in Supabase.
2. In Supabase, open **Edge Functions > Secrets** and add `GMAIL_ADDRESS` and `GMAIL_APP_PASSWORD`.
3. **Sign-in emails:** in Supabase, open **Authentication > Emails > SMTP settings**. Host `smtp.gmail.com`, port `465`, the Gmail address as username and sender, and the same app password.
4. In the Portal, open **ARYA > System > Email sending**, enter the same Gmail address, tick **Send emails** and save. Then choose **Send me a test**.

Gmail allows about 500 emails a day. Everyone sees the address, replies go to it unless the club has its own contact address, and it keeps a copy of each Portal email. Bounces arrive in its inbox: the Portal does not learn about them, so **Sent** in the Email log does not mean delivered. To cut the Portal off, delete the app password in the Google account.

### On or off for each State

Each State has its own switch in **ARYA > System > Email sending**, and it starts off. Both switches have to be on for an email about a State, its clubs or its class branches to go out. New South Wales was switched on on 27 December 2026. While a State's switch is off:

- Emails are still written to the Email log, and people read them in their **Inbox** in the Portal.
- Nothing that was held back is sent when you switch it on.
- The public help form takes no questions for that State.

Sign-in emails do not follow the switches. ARYA and the national class associations follow only **Send emails**.

### Resend, only if there is ever a domain

1. In [Resend](https://resend.com), add a domain or subdomain, such as `mail.example.org`, and add the DNS records it shows. Wait until it says **Verified**.
2. Create an API key with **Sending access** only, then add it in Supabase under **Edge Functions > Secrets** as `RESEND_API_KEY`.
3. In Resend, add a webhook to `https://<project-ref>.supabase.co/functions/v1/email-webhook` for `email.delivered`, `email.bounced`, `email.complained`, `email.failed` and `email.suppressed`. Add its signing secret, which starts with `whsec_`, in the same place as `RESEND_WEBHOOK_SECRET`.
4. Leave open and click tracking off for the domain.
5. **Sign-in emails:** change the SMTP settings to host `smtp.resend.com`, port `465`, username `resend`, password a second Resend API key, and a sender address at the same domain. Check the limit under **Authentication > Rate limits** before a large round of invitations.
6. In the Portal, change **Send from** to an address at the domain, save, and send a test. Then update the privacy policy, which names the email service.

Emails written before you turn it on stay in the log and are not sent. To stop all Portal email, untick **Send emails**. Sign-in emails carry on. The Resend free plan allows 100 emails a day, sign-in emails included. When it is used up, Portal emails wait for the next day.

## 6. mySailingResults

1. Do section 4, then add the Portal's own mySailingResults key in Supabase under **Edge Functions > Secrets** as `MSR_API_KEY_PORTAL`. It is used for every club.
2. In the Portal, open **Data and keys** for the club, enter its mySailingResults club number and turn on sending. The queue is sent every 5 minutes.

**Results:** when a club's events are sent, the final results of its club days follow within 5 minutes, and again after a correction. The key needs the **Upload Club Results** permission. Provisional results, State events, high point results and several fleets in one class are not sent. The event's page in the Portal shows what was sent, or why not, and has **Send the results again**.

**Feed clubs:** a club whose events come by Feed, such as SMMC, sends them to mySailingResults from its own system. The Portal does not send them, and will not let sending be switched on.

**Clubs that already send to mySailingResults themselves**, such as SMMC, can have their events read from there. In **Data and keys**, a State admin chooses **Read from mySailingResults** for Club events, and the club number is entered below. The `msr-read` service reads the public list every hour, 10 minutes before the site is built, and needs no key.

- It adds, moves, cancels and postpones events to match, and links finished events to their results. Results are copied too, once the State has opened results and the club's results are switched to mySailingResults (section 10).
- Regional, State and National events are left out here. The State compares those (below).
- Events the list never had, such as social sailing, stay as they are.
- An event that disappears from the list is cancelled here. An empty or failed list changes nothing.
- Contact names, phones and emails in the list are not kept.

**State, Regional and National events** are read once a day for each State. Under **mySailingResults**, the State or ARYA chooses: do not read, compare and offer what is missing, or add what is missing. Events are matched by name, class and dates, and a person can correct that. If the State also asks for results, they wait in **Approvals** until someone checks them.

**Events already in mySailingResults:** the Portal adds every coming event it has no link for, so turn sending on only after linking the ones they already list. Their public list is `https://mysailingresults.com/api/events.php?club_id=<number>&period=upcoming&limit=200`. For each one, add a row to `msr_event_links` with their event number, `msr_status` `published` and `state` `synced`. The Portal then updates that event instead of adding another.

**General (GEN)** has no mySailingResults class number yet, so its events are not sent. When they give one, add it to `msr_class_map` in a new migration, then choose to send the season again in **Data and keys**.

## 7. Backups

Free has no restorable backups. Until Pro, save a copy each week to a private place:

```sh
npx supabase db dump --data-only -f rya-data.sql
```

Do not save it in this repository or as a GitHub Actions artifact. Both are public.

The hourly site build reads the database, which also stops a Free project from pausing.

## 8. Opening member records

Member records are closed in every State until someone opens them. While a State is closed, nobody can add a member there. Before opening one:

1. Publish a new version of that State's privacy policy that covers member details.
2. Have a second system admin who has accepted, if you can. The Portal warns when there is only one, and still opens.
3. Ask the clubs to tell their members where their details are going.

The Supabase plan does not hold this up (John, 2 Jan). On the Free plan Supabase keeps no backup to restore, so download the lists to a private place after each large upload.

Then a system admin opens **ARYA > System > Member records** in the Portal, presses **Open records** beside the State, and confirms each check. It cannot be opened without a published privacy policy for the State. **Close records** closes it again: that stops new members and leaves the records that are there. The Change log keeps who did it.

A club keeps its members in the Portal unless its own system sends them. To switch a club, once its State is open:

1. A State admin opens the club's **Data and keys** and switches **Members**, and **Boats** if it sends them, to Feed. The Portal stops accepting changes from the club.
2. A club admin creates a key there with **Members** and **Boats** ticked, and **Read status** so the system hears the State's answer.
3. The club's system sends to `POST /memberships`, then `POST /boats`, so that each boat finds its owner (see `docs/openapi.yaml`). Members are active as soon as they arrive, and someone new gets a State number. Boats need no approval: one is registered when it has a hull number and its owner is an active member.

A club that keeps its members in the Portal can bring them in from a spreadsheet, saved as CSV:

1. In **Members**, choose the season, then **Upload a list**. **Get a spreadsheet to fill in** gives an Excel file with the right headings, lists to pick from, a guide and an example. Fill it in and save its Members sheet as CSV. **Get an empty file** gives the headings alone as CSV. Other headings work too: the club says once which column is which.
2. The Portal shows what each row does, and asks about anyone who may already be recorded. Nothing is saved until the club presses **Save**. A file has up to 300 rows.
3. New members wait for the State as usual. Do **Boats** second, so that each boat finds its owner.

An empty cell never clears anything, and members who are not in the file stay as they are. With a full list, tick **End the membership of** those not in the file. It is offered once every row can be saved. For 7 days, **Undo** removes what an upload added, except a member who joined or paid online, or whose record is in use, and gives back the memberships it ended. For a new season, download this season's list and upload it to the next one.

A State can bring in all its clubs' members from one file. In the State's **Members**, choose the season beside **Clubs in**, then **Upload a list**. The spreadsheet there has a **Club** column first. A club that keeps its own list by Feed, or a name the Portal does not know, stops only its own rows. Each club takes up to 300 rows, and its part is undone on that club's Members screen. The members still wait under **Waiting for approval**. Someone in more than one club has a row for each, with the same number in the **Person** column. They become one record, even when the rows have different emails or spellings. Without that number, a row that looks like someone else in the file is not saved, and the Portal says which one.

**Home club** is the parent club, which keeps the person's contact details. Someone new to the State gets a State number, such as NSW-0001, as soon as a club adds them. They keep it in every club and every season, and their clubs see it.

The State does not approve members. When a club adds someone who may already be on the State register, the club sees the register's details and says whether it is the same person. The State rejects a person only when they are not in good standing with the State, another State or ARYA: in **Members**, open the person with **Change**, then **Not in good standing**. That rejects all their memberships in the State, and any new one in any State, until the State chooses **In good standing again**. Clubs in the State see the reason. Clubs in other States see only that the person is not in good standing.

Under **Everyone in** the season, the State has one line for each person. A star * beside the parent club means a full member of more than one club. **Change** opens their details, parent club and memberships, and can add them to another club.

Club admins, membership secretaries, State admins and State registrars can **Download** the lists they see. Each download is recorded: clubs find it in **Data and keys**, States in **Change log**.

Members open **My sailing record** in the Portal once their State is open. They create their own account, and nobody has to invite them.

- One adult with the account's confirmed email gets in at once. Anyone else picks their club and asks. The club answers in **Members**, under **People asking to see their record**. Tell clubs to make sure who is asking.
- A parent sees a junior's record when their account's email is the parent or guardian's email on that record. This ends when the junior turns 18.
- In a club that keeps its members in the Portal, a member's change applies straight away. The club opens the member, chooses **See what changed**, and can put the old details back.
- In a Feed club, a change waits under **Changes members ask for** until the club has made it in its own system. The State answers there for the name or date of birth of someone it has confirmed.

A class registrar checks hull numbers in **Boats**, once the class association is set up as an organisation and linked to its class (`classes.org_id`). Until then, a State registrar can settle a disputed owner.

## 9. Joining a club online

For clubs that keep their members in the Portal. A club whose own system sends its members keeps its own form. It works only while the State's member records are open (section 8) and the State has a published privacy policy.

1. A State admin opens **Fees and joining** and enters the State's fee for each kind of membership, with ARYA's part of it. Enter 0 where there is no fee. A club cannot offer a kind of membership until its State fee is there. A lower price for part of the season is optional.
2. On the same screen the State can change the dates: when renewals and applications open (1 June), the last day to renew (31 July), and the days to pay after a club approves (30). Later seasons follow the dates of the season before.
3. A club admin opens **Fees and joining** at the club, adds its memberships and prices, enters the bank account for EFT, chooses who approves, and presses **Open the form**. The club's page then shows those prices and links to the form.

What happens to an application:

| Step | Who | Where |
|---|---|---|
| Apply, change or withdraw | Applicant, signed in | **Join or renew** |
| Ask, decline or approve, and say whether the person is already recorded | Club admin, membership secretary, or whoever the club chose | **Applications** |
| Pay by EFT with the reference | Applicant | Bank |
| Mark the payment | Club admin, membership secretary or treasurer | **Applications** |

- Nobody becomes a member record before the payment is marked. Unpaid applications get two reminders and then end.
- The State's fee is charged once a season for each person, whichever club they joined first.
- Only a club admin or treasurer can change the bank account, and both get an email when it changes.
- **Fees and joining** shows what each club owes the State, and ARYA's part. It covers memberships that became active after the State entered its fee, also those from a club's own system.
- Drafts are deleted after 30 days, and finished applications after 7 years.

### Renewing

Each season the State and its Portal clubs enter their prices for the new season under **Fees and joining**, before renewals open. **Copy from** takes them over from the season before. Two weeks ahead, the Portal reminds anyone who has not done it. A club needs its prices and a bank account for this. The form for new members may stay closed.

- Members of last season get an email when renewals open, when the season starts, and in the last week. They sign in and press **Renew** under **Join or renew**. A parent renews for a junior, and one person renews a family that applied together.
- The same kind of membership as last season needs nobody's approval. It is renewed when the club marks the payment. A different kind goes to the club first.
- If someone pays the club without signing in, the club renews them under **Applications**, **Still to renew**.
- Life members with nothing to pay are renewed without doing anything.
- The day after the last day to renew, anyone who has not paid lapses and gets an email. Last season's record stays as it was. If a club enters its prices after that day, nobody there lapses.
- A boat stays registered until its owner's last day to renew.

### Email wording

A State admin and a club admin can write their own text for the emails members get, under **Email wording**. An email uses the club's words first, then its State's, then the standard ones. A system admin changes the standard ones under **System**.

- Words in {{double brackets}} are filled in by the Portal. Some have to stay, such as the bank account in an email about paying.
- **Send me a test** sends the text to the person who writes it, with made-up details.
- A change counts for new emails straight away. The State's **Change log** keeps the earlier words.
- Emails to people who run a club or a State, such as a new ticket, always use the standard words.

### Boats without a hull number, and old records

- An owner gets one email a season about boats that have no hull number, a week after the club adds them.
- Every Sunday the Portal removes what is past its time: the details of people 7 years after their last membership, change logs after 7 years, and closed requests for help after 3 years. This cannot be undone. **System** shows what was removed.


## 10. Opening results

Results are closed in every State until someone opens them, because they show people's names. While a State is closed, nobody can save results there and none are public. Before opening one:

1. Do the first two steps of section 8. The privacy policy has to say that results show members' names, and that each member chooses how in My sailing record.
2. Give a State results approver, or a State admin, two-step login. They approve the results of State and Regional events.

Then a system admin opens **ARYA > System > Results** in the Portal, presses **Open results** beside the State, and confirms each check. The line for ARYA is for the events it hosts itself. None can be opened without a published privacy policy of its own, which is written under **Help and privacy**. **Close results** closes it again: that takes every result off the public site, which follows within the hour, and keeps the records. The Change log keeps who did it.

- A club's race officers, results officers and admins enter results in **Results**, or read them from a CSV or a race day file. A club day is published when they finish it.
- On the day they can record races at the lake with **Race day**, on a phone, with or without a signal. **Practice** on that page saves nothing.
- The State sees what is waiting in **Approvals**. Results are never approved without someone looking.
- **Results** has the races, series and rankings in lists on the left, and shows the one you choose on the right. Series, formats and handicap start times are set up behind the settings icon of **Series**. Four standard formats come with the Portal.
- When a club's results stay on mySailingResults, the Portal reads them from there each time someone opens a race, a series or a club's class ranking, and keeps no copy. Standings and club rankings count them with the results in the Portal. The public pages do not show them.
- A series for members only, and a club's rankings of those race days, count everyone until the club has members in the Portal for that season.
- The public pages change with the next hourly site build.
- A club that keeps results in its own system has them sent or read. A State admin opens the club's **Data and keys** and switches **Results of club events** to Feed, or to **Read from mySailingResults** when its events are read from there too. With Feed, the club creates a key with **Results** ticked and sends to `POST /results`.
- From mySailingResults, results are provisional for three days after the event and then final. Recent events are read every hour and older ones once a week, for a year.
- **Judges:** the host gives them the role Judge under **Access**. They give yellow cards and umpire penalties on **Race day** or under **Results**, and the scores follow. Check the steps in `card_rules` with a judge before the first event that uses Appendix P.
- **Rankings** start by themselves for the State: the State championship and the best 4 other events. A club has one for each class it sails, once it, or its State, says how many rounds (race days) count, and whether big rounds are worth more: **Results > Class rankings**, then the settings icon. General has no ranking. They follow new results every hour, and memberships every night. For the first year to be right, enter or read in last season's State championship results.
- Every night the Portal looks for members among the helms it did not know, so results that came first get their people later.
- Reminders about missing or waiting results follow the switch in **Portal > System > Event reminders**.

## 11. Putting another State on the site

Queensland, South Australia, Tasmania, Victoria and Western Australia are set up with their clubs, and visitors do not see them. When a State agrees:

1. In the Portal, open **ARYA > States** and give the State an admin, who turns on two-step login.
2. The State agrees in writing that NSWRYA owns the system and the data entered in it (section 12).
3. The State admin uploads the clubs' contacts (**Contacts > Upload contacts**, where **For** is the person's role, such as Secretary), invites each club's first admin (**Clubs > Invite first admins**), checks the clubs, the calendar and the committees, and publishes a privacy policy under **Help and privacy**. It says that NSWRYA owns the system and the data, and that the State and its clubs keep contacts, if they do.
4. An ARYA admin chooses **Put on the site**. The State shows with the next hourly build. **Take off the site** undoes it, and deletes nothing.
5. A system admin switches on the State's email (section 5).

To set up a State that is not in the list, add a migration that calls `app.set_up_state` and `app.load_club`, like `20270115000100_more_states.sql`.

## 12. Accounts that belong to NSWRYA

NSWRYA owns the system and the data entered in it, so it owns the accounts they run on. Each account needs two NSWRYA people who can open it. Add the new owner first, check that they can sign in, and only then remove the old one.

| Account | What to do |
|---|---|
| **Supabase** (database, sign-in, functions) | In the organisation's **Team**, invite NSWRYA's address as **Owner**. NSWRYA adds its own card under **Billing** |
| **GitHub organisation** (code and public site) | Under **People**, invite NSWRYA's account as **Owner**. The web address does not change |
| **Gmail** (sends all email) | NSWRYA makes its own Google account. Then repeat section 5, "Gmail, for the pilot", with that address, send a test, and delete the old app password |
| **Tokens** | From NSWRYA's accounts, make a new site build token (section 4) and a new `SUPABASE_ACCESS_TOKEN` (section 2). Revoke the old ones |
| **mySailingResults key for the Portal** | Ask for it in NSWRYA's name |
| **System admins** | NSWRYA names at least two. They can see every State's records, so this is its decision |

Keep the passwords and recovery codes in a password manager that NSWRYA holds. Never put them in this repository.
