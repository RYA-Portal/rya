-- Calendar rules: reschedules, clashes, season NoR, schedules.
begin;
create extension if not exists pgtap with schema extensions;
select no_plan();
update orgs set on_site = true where type = 'state';   -- these cases are about access, not about which States are on the site (test 27)
create temp table t (k text primary key, id uuid default gen_random_uuid());
create function pg_temp.t(text) returns uuid language sql as 'select id from pg_temp.t where k = $1';
grant select on t to authenticated;
insert into t (k) values ('nswU'),('clubU'),('waU');
insert into auth.users (id, instance_id, aud, role, email, email_confirmed_at) select id, '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', lower(k) || '@test.example', now() from t;
insert into t select 'nsw', id from orgs where type = 'state' and slug = 'nsw';
insert into t select 'wa', id from orgs where type = 'state' and slug = 'wa';
insert into t select 'IOM', id from classes where code = 'IOM';
insert into t select 'A', id from classes where code = 'A';
insert into t select 'season', id from seasons where org_id = pg_temp.t('nsw');
insert into t select 'waseason', id from seasons where org_id = pg_temp.t('wa');
with x as (insert into orgs (type, name, slug, state_id, status) values ('club','Cal Club','cal-club',pg_temp.t('nsw'),'active') returning id) insert into t select 'club', id from x;
with x as (insert into venues (org_id, name) values (pg_temp.t('club'), 'Cal Lake') returning id) insert into t select 'venue', id from x;
insert into user_roles (auth_user_id, org_id, role) values (pg_temp.t('nswU'), pg_temp.t('nsw'), 'state_admin'), (pg_temp.t('clubU'), pg_temp.t('club'), 'club_admin'), (pg_temp.t('waU'), pg_temp.t('wa'), 'state_admin');
create function pg_temp.login(k text) returns void language plpgsql as $$
begin
  perform set_config('request.jwt.claims', json_build_object('sub', pg_temp.t(k), 'role', 'authenticated', 'aal', 'aal2')::text, true);
  perform set_config('role', 'authenticated', true);
end $$;
create function pg_temp.logout() returns void language plpgsql as $$
begin perform set_config('role', 'postgres', true); perform set_config('request.jwt.claims', '{}', true); end $$;

-- A date far from the seeded events.
select pg_temp.login('nswU');
insert into events (org_id, name, start_date, end_date, tier, class_ids, venue_id) values (pg_temp.t('club'), 'Champs One', '2028-05-06', '2028-05-07', 'state', array[pg_temp.t('IOM')], pg_temp.t('venue'));
select is((select severity from check_clashes('2028-05-07','2028-05-08', array[pg_temp.t('IOM')], null, 'state', pg_temp.t('nsw'), pg_temp.t('club'))), 'clash', 'same class over a State event is a clash');
select is((select count(*)::int from check_clashes('2028-05-07','2028-05-08', array[pg_temp.t('A')], null, 'state', pg_temp.t('nsw'), pg_temp.t('club'))), 0, 'another class is fine');
select is((select rule from check_clashes('2028-05-07','2028-05-08', array[pg_temp.t('A')], pg_temp.t('venue'), 'state', pg_temp.t('nsw'), pg_temp.t('club'))), 'Same venue', 'same venue is a warning');
insert into state_key_dates (org_id, label, start_date, end_date, kind) values (pg_temp.t('nsw'), 'State AGM', '2028-06-03', '2028-06-03', 'closed');
select is((select rule from check_clashes('2028-06-03','2028-06-04', array[pg_temp.t('A')], null, 'state', pg_temp.t('nsw'), pg_temp.t('club'))), 'Closed date: State AGM', 'closed key date is a warning');
insert into events (org_id, name, start_date, end_date, tier, class_ids) values (pg_temp.t('club'), 'Champs Two', '2028-05-07', '2028-05-07', 'regional', array[pg_temp.t('IOM')]);
select is((select array_agg(event_name) from state_clashes(pg_temp.t('nsw'), '2028-05-01', '2028-05-31')), array['Champs Two'], 'the clash is raised once, against the later event');
select throws_ok('update events set start_date = ''2028-05-13'', end_date = ''2028-05-14'' where name = ''Champs One''', '22023', null, 'published State dates cannot be edited directly');
select throws_ok('update events set status = ''sanctioned'' where name = ''Champs One''', '22023', null, 'nobody sanctions an event by hand');
select pg_temp.logout();

select pg_temp.login('clubU');
select lives_ok($$ select propose_reschedule((select id from events where name = 'Champs One'), '2028-05-20', '2028-05-21', 'Lake closed') $$, 'the host club asks for a new date');
select is((select status from events where name = 'Champs One'), 'reschedule_pending', 'event waits for a decision');
select is((select start_date from events where name = 'Champs One'), '2028-05-06'::date, 'the original date is still held');
select throws_ok($$ select decide_reschedule((select id from event_reschedules where status = 'pending'), true) $$, '42501', null, 'the club cannot accept its own request');
select throws_ok($$ select propose_reschedule((select id from events where name = 'Champs One'), '2028-05-27', '2028-05-28') $$, '22023', null, 'one open request at a time');
select pg_temp.logout();
select pg_temp.login('waU');
select throws_ok(format('select decide_reschedule(%L, true)', (select id from event_reschedules where status = 'pending')), '42501', null, 'another state cannot decide');
select pg_temp.logout();
select pg_temp.login('nswU');
select lives_ok($$ select decide_reschedule((select id from event_reschedules where status = 'pending'), false, 'Clashes with GP') $$, 'state rejects');
select is((select status || start_date from events where name = 'Champs One'), 'provisional2028-05-06', 'rejected: original date and status stand');
select lives_ok($$ select propose_reschedule((select id from events where name = 'Champs One'), '2028-05-20', '2028-05-21') $$, 'state proposes');
select pg_temp.logout();
update event_reschedules set created_at = now() - interval '15 days' where status = 'pending';
select is(app.auto_accept_reschedules(), 1, 'a request with no objection in 14 days is accepted');
select is((select status || start_date from events where name = 'Champs One'), 'provisional2028-05-20', 'accepted: new date applies');
select is((select moved_from_start from calendar_public where name = 'Champs One'), '2028-05-06'::date, 'the old date shows for 14 days');
select isnt((select count(*)::int from email_outbox where code = 'EVENT_RESCHEDULE_DECISION'), 0, 'the decision is in the email log');
select is((select count(*)::int from email_outbox where status <> 'logged'), 0, 'no email is queued for sending in log mode');

-- National events in a draft schedule stay private.
insert into schedules (org_id, season_id, name) values (pg_temp.t('wa'), pg_temp.t('waseason'), 'WA draft');
insert into events (org_id, name, start_date, end_date, tier, schedule_id) values (pg_temp.t('wa'), 'Secret WA Champs', '2027-05-01', '2027-05-02', 'state', (select id from schedules where name = 'WA draft'));
select is((select count(*)::int from calendar_public where name = 'Secret WA Champs'), 0, 'a draft schedule is not public');
select pg_temp.login('nswU');
select throws_ok(format('select publish_schedule(%L)', (select id from schedules where name = 'WA draft')), '42501', null, 'another state cannot publish it');
select pg_temp.logout();
select pg_temp.login('waU');
select lives_ok($$ update events set start_date = '2027-05-08', end_date = '2027-05-09' where name = 'Secret WA Champs' $$, 'dates in a draft schedule can be edited');
select is(publish_schedule((select id from schedules where name = 'WA draft')), 1, 'the state publishes its schedule');
select pg_temp.logout();
select is((select count(*)::int from calendar_public where name = 'Secret WA Champs'), 1, 'now it is public');

-- Season NoR. 1st and 3rd Saturdays in February and March 2027: 6 Feb, 20 Feb, 6 Mar, 20 Mar.
select pg_temp.login('clubU');
insert into club_schedules (club_id, name, weekday, week_of_month, months, time_slots, venue_id) values (pg_temp.t('club'), 'Saturdays', 6, '{1,3}', '{2,3}', '[{"start":"11:00","end":"13:00"},{"start":"14:00","end":"16:00"}]', pg_temp.t('venue'));
insert into club_series (club_id, schedule_id, name, class_id, scoring, week_of_month, slot_start) values (pg_temp.t('club'), (select id from club_schedules where name = 'Saturdays'), 'IOM Scratch', pg_temp.t('IOM'), 'scratch', '{1}', '14:00');
select is((select array_agg(distinct session_date order by session_date) from preview_season((select id from club_schedules where name = 'Saturdays'), pg_temp.t('season'))), array['2027-02-06','2027-02-20','2027-03-06','2027-03-20']::date[], 'the pattern gives the right dates');
select is((roll_forward_season((select id from club_schedules where name = 'Saturdays'), pg_temp.t('season')) ->> 'added')::int, 8, 'two slots on four dates');
select is((roll_forward_season((select id from club_schedules where name = 'Saturdays'), pg_temp.t('season')) ->> 'added')::int, 0, 'running it again adds nothing');
select is((select array_agg(name order by start_date) from events where org_id = pg_temp.t('club') and series_id is not null), array['IOM Scratch, Race day 1','IOM Scratch, Race day 2'], 'series sessions are numbered');
select is((roll_forward_season((select id from club_schedules where name = 'Saturdays'), pg_temp.t('season'), array['2027-02-20'::date]) ->> 'withdrawn')::int, 2, 'an exception withdraws that day');
select is((roll_forward_season((select id from club_schedules where name = 'Saturdays'), pg_temp.t('season'), '{}') ->> 'restored')::int, 2, 'removing the exception brings it back');
update events set status = 'withdrawn' where org_id = pg_temp.t('club') and start_date = '2027-03-20';
select is((roll_forward_season((select id from club_schedules where name = 'Saturdays'), pg_temp.t('season')) ->> 'restored')::int, 0, 'a day the club cancelled by hand stays cancelled');
select throws_ok(format('select roll_forward_season(%L, %L)', (select id from club_schedules where name = 'Saturdays'), pg_temp.t('waseason')), '22023', null, 'another state''s season is refused');
update events set start_date = '2027-02-07', end_date = '2027-02-07' where org_id = pg_temp.t('club') and name = 'IOM Scratch, Race day 1';
select is((select start_date from events where name = 'IOM Scratch, Race day 1' and org_id = pg_temp.t('club')), '2027-02-07'::date, 'a club moves its own event directly');
select pg_temp.logout();

-- Daily job
select pg_temp.logout();
insert into events (org_id, name, start_date, end_date, tier) values (pg_temp.t('club'), 'Long gone', '2025-01-04', '2025-01-04', 'club');
select lives_ok('select app.run_daily_jobs()', 'the daily job runs');
select is((select status from events where name = 'Long gone'), 'completed', 'a past event is completed');
select * from finish();
rollback;
