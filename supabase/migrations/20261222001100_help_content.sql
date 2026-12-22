-- First help articles and the draft privacy policy. Edited later in Portal > Help and Portal > Settings.
insert into public.help_articles (org_id, slug, audience, category, title, body_md, status, sort)
select o.id, x.slug, x.audience, x.category, x.title, x.body, 'published', x.sort from public.orgs o, (values
('signing-in','public','Getting started','Signing in to the Portal',
$md$Use your email address and a password, or ask for a sign-in link by email. The first time, you confirm your email address before you can go further.

If you were invited to a role, sign in with the address the invitation went to. The role appears as soon as you are in.$md$, 10),
('two-step-login','public','Getting started','Two-step login',
$md$ARYA, State, class and system admins need a second step at login. Club admins can turn it on too, and we recommend it.

1. Install an authenticator app on your phone.
2. In the Portal, open **My account** and scan the code.
3. Type the 6-digit number the app shows.

Until you finish the second step, an admin role shows as locked and gives no access.$md$, 20),
('lost-access','public','Getting started','Nobody at our club can get in',
$md$Open **My account > Ask for club access** in the Portal.

- If your club has an admin, that person approves or blocks the request.
- If it has none and you are a listed official with the same email address, access starts after 72 hours. The club's officials and the State are told, and any of them can block it.
- Otherwise the request goes to the system admin, who checks it by hand.$md$, 30),
('subscribe-calendar','public','Events','Put the calendar on your phone',
$md$Every calendar page has a **Subscribe** link. Copy it into your calendar app as a subscribed calendar. Changes and cancellations then show up by themselves, usually within a day.$md$, 40),
('event-labels','public','Events','What the event labels mean',
$md$- **Provisional**: the date is held, and the Notice of Race is not out yet.
- **Date under review**: the host has asked for a new date. The original date stands until the State or ARYA decides.
- **Postponed**: it will not run on that date, and a new date is not set.
- **Cancelled**: it will not run.$md$, 50),
('reschedule-event','club_admin','Events','Move a State or Regional event',
$md$Open the event in **Portal > Calendar** and choose **Ask for a new date**. The Portal lists any clash before you send it. The State or ARYA then accepts or rejects the new date. The original date is held until then.

Your own club events can be moved directly.$md$, 60),
('season-calendar','club_admin','Events','Set up the season calendar',
$md$1. In **Portal > Season**, add the pattern, such as every Saturday from July to November.
2. Pin each series to its week and time slot.
3. Choose **Create sessions**. The Portal adds every date to your calendar.

Run it again at any time. It adds what is missing and leaves days you cancelled by hand alone.$md$, 70),
('feed-errors','feeder','Feed API','Feed error codes',
$md$The Feed checks each row on its own, so one bad row never stops the others.

### Key invalid
The key is missing, wrong, expired or revoked. Create a new one in **Portal > Club settings > Feed keys**.

### Club not active
The club is pending or suspended. Contact your State admin.

### Key scope
The key is not allowed to use this area. Create a key that covers it.

### Area is portal
Your club keeps this area in the Portal. Your State admin can switch it to Feed.

### Rate limited
More than 60 requests in a minute. Wait a minute, and send rows in batches of up to 500.

### Ext id missing
Every row needs `ext_id`, your own id for the record. It is how a repeat updates the same record.

### Missing field
An event needs `name` and `start_date`. An official needs `name` and `title`.

### Invalid format
Dates are `2027-01-31`, times are `14:00`, and flags are `true` or `false`.

### Invalid field
A value is not allowed. Check that the end is after the start and that web addresses start with `http`.

### Unknown class
Use one of the class codes: IOM, 10R, A, RM, DF65, DF95, RCL or SOL.

### Tier not allowed
The Feed carries club events only. State and National events are entered in the Portal.$md$, 80)
) x(slug, audience, category, title, body, sort) where o.type = 'national';

insert into public.privacy_policies (org_id, version, status, body_md)
select id, '1', 'draft', $md$## What this covers
This policy covers the RYA Portal and its public website. The Privacy Act 1988 and the Australian Privacy Principles apply.

## What we hold now
- The names and titles of club and State officials who agree to be listed.
- The email address and roles of people who sign in to the Portal.
- Support requests, and a record of who changed what.

We do not hold member lists, dates of birth, or medical or emergency contact details. If that changes, a new version of this policy comes first.

## What is public
Club names, venues, events, and the names and titles of listed officials. Email addresses are never public.

## Where it is kept
In a database in Sydney.

## Your choices
You can ask to see, correct or remove what we hold about you. Raise a ticket in the Portal with the category Privacy. We answer within 30 days.

## If something goes wrong
We follow the Notifiable Data Breaches scheme. We contain the problem, assess it within 30 days, and tell you and the regulator if serious harm is likely.$md$
from public.orgs where type = 'national';
