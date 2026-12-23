-- Notice of Race reminders, papers on the web, and a club's season Notice of Race.
begin;
create extension if not exists pgtap with schema extensions;
select no_plan();
create temp table t (k text primary key, id uuid default gen_random_uuid());
create function pg_temp.t(text) returns uuid language sql as 'select id from pg_temp.t where k = $1';
grant select on t to authenticated, anon;
insert into t (k) values ('nswU'),('clubU'),('otherU'),('aryaU'),('secU'),('waU');
insert into auth.users (id, instance_id, aud, role, email, email_confirmed_at) select id, '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', lower(k) || '@test.example', now() from t;
insert into t select 'nsw', id from orgs where type = 'state' and slug = 'nsw';
insert into t select 'wa', id from orgs where type = 'state' and slug = 'wa';
insert into t select 'arya', id from orgs where type = 'national';
insert into t select 'IOM', id from classes where code = 'IOM';
with x as (insert into orgs (type, name, slug, state_id, status) values ('club','Rem Club','rem-club',pg_temp.t('nsw'),'active') returning id) insert into t select 'club', id from x;
with x as (insert into orgs (type, name, slug, state_id, status) values ('club','Rem Other','rem-other',pg_temp.t('nsw'),'active') returning id) insert into t select 'other', id from x;
update orgs set contact_email = null where type = 'national';
delete from user_roles where org_id in (pg_temp.t('arya'), pg_temp.t('nsw'));
insert into user_roles (auth_user_id, org_id, role) values (pg_temp.t('nswU'), pg_temp.t('nsw'), 'regatta_officer'), (pg_temp.t('waU'), pg_temp.t('wa'), 'state_admin'), (pg_temp.t('clubU'), pg_temp.t('club'), 'club_admin'), (pg_temp.t('otherU'), pg_temp.t('other'), 'club_admin'), (pg_temp.t('secU'), pg_temp.t('club'), 'membership_secretary');
create function pg_temp.login(k text) returns void language plpgsql as $$
begin
  perform set_config('request.jwt.claims', json_build_object('sub', pg_temp.t(k), 'role', 'authenticated', 'aal', 'aal2')::text, true);
  perform set_config('role', 'authenticated', true);
end $$;
create function pg_temp.logout() returns void language plpgsql as $$
begin perform set_config('role', 'postgres', true); perform set_config('request.jwt.claims', '{}', true); end $$;
create function pg_temp.e(n text) returns uuid language sql security definer as $$ select id from public.events where name = n $$;
create function pg_temp.mails(p_code text) returns text language sql as $$ select coalesce(string_agg(split_part(recipient, '@', 1), ',' order by recipient), '') from public.email_outbox where code = p_code and recipient like '%@test.example' $$;
grant execute on all functions in schema pg_temp to authenticated;

-- ------------------------------------------------------------ reminders
select is(app.setting('event_reminders'), 'false', 'reminders start switched off');
update events set status = 'withdrawn' where tier <> 'club';
delete from email_outbox;
create function pg_temp.day() returns date language sql as $$ select (now() at time zone 'Australia/Sydney')::date $$;
insert into events (org_id, state_id, name, start_date, end_date, tier, venue_text, class_ids) values (pg_temp.t('club'), pg_temp.t('nsw'), 'Rem Cup', pg_temp.day() + 57, pg_temp.day() + 57, 'state', 'Lake', array[pg_temp.t('IOM')]);
update app_settings set value = 'true' where key = 'event_reminders';
select is(app.send_reminders(), 0, 'nothing is sent before 8 weeks');
create function pg_temp.at(d int) returns text language plpgsql as $$
begin
  delete from public.email_outbox; perform app.allow_guarded(true);
  update public.events set start_date = pg_temp.day() + d, end_date = pg_temp.day() + d where name = 'Rem Cup';
  -- The same event, some weeks later: its earlier reminders stay on record.
  update public.event_reminders set start_date = pg_temp.day() + d where event_id = pg_temp.e('Rem Cup');
  perform app.allow_guarded(false); delete from public.email_outbox;
  return app.send_reminders() || ':' || pg_temp.mails('NOR_REMINDER');
end $$;
insert into user_roles (auth_user_id, org_id, role) values (pg_temp.t('aryaU'), pg_temp.t('arya'), 'arya_events');
select is(pg_temp.at(56), '1:clubu,nswu', '8 weeks: the host and the State');
select is(app.send_reminders(), 0, 'each reminder goes once');
select is(pg_temp.at(42), '1:clubu', '6 weeks: the host');
select is(pg_temp.at(41), '0:', 'and not again the next day');
select is(pg_temp.at(28), '1:clubu,nswu', '4 weeks: the host and the State');
select is((select nor_late from calendar_public where id = pg_temp.e('Rem Cup')), false, 'the public page says nothing yet');
select is(pg_temp.at(14), '1:aryau,clubu,nswu', '2 weeks: the host, the State and ARYA');
select is((select nor_late from calendar_public where id = pg_temp.e('Rem Cup')), true, 'and the public page says it is late');
select is((select body like '%starts in 14 days%' from email_outbox where code = 'NOR_REMINDER' limit 1), true, 'the email has the days left');
delete from event_reminders;
select is(pg_temp.at(20), '1:clubu,nswu', 'an event added late gets one reminder, not three');
insert into nors (event_id, version, status) values (pg_temp.e('Rem Cup'), 1, 'submitted');
delete from event_reminders;
select is(pg_temp.at(42), '1:nswu', 'while the State checks it, only the State is reminded');
delete from nors where event_id = pg_temp.e('Rem Cup');

-- The switch
select is((select note is not null from app_settings where key = 'event_reminders'), true, 'there is a switch');
select pg_temp.login('nswU'); update app_settings set value = 'false' where key = 'event_reminders'; select pg_temp.logout();
select is(app.setting('event_reminders'), 'true', 'that a State cannot change');
update app_settings set value = 'false' where key = 'event_reminders'; delete from event_reminders;
select is(pg_temp.at(28) || (select count(*) from event_reminders), '0:0', 'off: nothing goes, and nothing is marked as sent');
update app_settings set value = 'true' where key = 'event_reminders';
select is(pg_temp.at(28), '1:clubu,nswu', 'on again: the latest one goes');

-- A State's own days
select pg_temp.login('nswU');
select lives_ok($$ insert into event_trigger_rules (org_id, trigger_code, days, active) values (pg_temp.t('nsw'), 'NOR_REQUEST', 50, true), (pg_temp.t('nsw'), 'NOR_WARNING', 28, false) $$, 'a State sets its own days');
select throws_ok($$ insert into event_trigger_rules (org_id, trigger_code, days) values (pg_temp.t('wa'), 'NOR_REQUEST', 50) $$, '42501', null, 'not those of another State');
select throws_ok($$ insert into event_trigger_rules (org_id, trigger_code, days) values (pg_temp.t('club'), 'SI_DUE', 5) $$, '42501', null, 'a club has none');
update event_trigger_rules set days = 1 where org_id = pg_temp.t('arya');
select pg_temp.logout();
select is((select days from event_trigger_rules where org_id = pg_temp.t('arya') and trigger_code = 'NOR_REQUEST'), 42, 'nor ARYA''s');
delete from event_reminders;
select is(pg_temp.at(50), '1:clubu', 'the State''s day counts');
select is(pg_temp.at(27), '0:', 'a reminder that is off does not go');

-- ------------------------------------------------------------ papers on the web
select pg_temp.login('clubU');
select throws_ok($$ select set_event_papers(pg_temp.e('Rem Cup'), null, 'https://x.example/nor.pdf') $$, '42501', null, 'a club cannot go around the State with a link');
select throws_ok($$ select set_event_papers(pg_temp.e('Rem Cup'), 'javascript:alert(1)', null) $$, '22023', null, 'only a web address');
select lives_ok($$ select set_event_papers(pg_temp.e('Rem Cup'), 'https://x.example/si.pdf', null) $$, 'the host adds the sailing instructions');
select pg_temp.logout();
select pg_temp.login('otherU');
select throws_ok($$ select set_event_papers(pg_temp.e('Rem Cup'), null, null) $$, '42501', null, 'another club cannot');
select pg_temp.logout();
select is((select status || si_url from calendar_public where id = pg_temp.e('Rem Cup')), 'provisionalhttps://x.example/si.pdf', 'they are public');
select pg_temp.login('nswU');
select set_event_papers(pg_temp.e('Rem Cup'), null, 'https://x.example/nor.pdf');
select pg_temp.logout();
select is((select status || nor_late || coalesce(si_url, '-') from calendar_public where id = pg_temp.e('Rem Cup')), 'sanctionedfalse-', 'the State''s link to a notice made elsewhere confirms the event');
select is(pg_temp.at(10), '0:', 'and stops the reminders');
select is(pg_temp.at(7) || pg_temp.mails('SI_REMINDER'), '1:clubu', 'the sailing instructions are asked for in the last week');
select is((select count(*)::int from event_audit where event_id = pg_temp.e('Rem Cup') and action = 'papers'), 2, 'the history has both changes');

-- ------------------------------------------------------------ the season
insert into seasons (org_id, label, start_date, end_date) values (pg_temp.t('nsw'), '2030-31', '2030-07-01', '2031-06-30'), (pg_temp.t('wa'), '2030-31', '2030-07-01', '2031-06-30');
insert into t select 'season', id from seasons where org_id = pg_temp.t('nsw') and label = '2030-31';
insert into t select 'waSeason', id from seasons where org_id = pg_temp.t('wa') and label = '2030-31';
select pg_temp.login('clubU');
select lives_ok($$ select save_season_nor(pg_temp.t('club'), pg_temp.t('season'), '{"contact_name":" Pat ","other":"x","contact_public":"no"}') $$, 'a club saves a draft');
select is((select details from season_nors where club_id = pg_temp.t('club')), '{"contact_name":"Pat"}'::jsonb, 'only known fields are kept');
select throws_ok($$ select save_season_nor(pg_temp.t('club'), pg_temp.t('waSeason'), '{}') $$, '22023', null, 'not for a season of another State');
select throws_ok($$ select save_season_nor(pg_temp.t('other'), pg_temp.t('season'), '{}') $$, '42501', null, 'not for another club');
select throws_ok($$ select publish_season_nor((select id from season_nors)) $$, '22023', 'Still needed: race days in the calendar for this season; a contact''s email address; who can race; where to find the sailing instructions', 'it says what is missing');
insert into venues (org_id, name, address) values (pg_temp.t('club'), 'Rem Lake', '1 Lake Rd');
insert into club_schedules (club_id, name, weekday, week_of_month, months, time_slots, venue_id) values (pg_temp.t('club'), 'Rem Racing', 6, '{1,3}', '{8,9}', '[{"start":"11:00","end":"13:00"}]', (select id from venues where name = 'Rem Lake'));
insert into club_series (club_id, schedule_id, name, class_id, scoring, week_of_month, slot_start) values (pg_temp.t('club'), (select id from club_schedules where name = 'Rem Racing'), 'Rem Scratch', pg_temp.t('IOM'), 'scratch', '{1}', '11:00');
select roll_forward_season((select id from club_schedules where name = 'Rem Racing'), pg_temp.t('season'), '{2030-08-17}');
select is((select jsonb_array_length(f -> 'days') || (f -> 'patterns' -> 0 ->> 'venue') || (f -> 'patterns' -> 0 -> 'series' -> 0 ->> 'class') || (f -> 'venues' ->> 0) from season_facts(pg_temp.t('club'), pg_temp.t('season')) f), '3Rem LakeInternational One MetreRem Lake, 1 Lake Rd', 'the calendar fills the rest');
select save_season_nor(pg_temp.t('club'), pg_temp.t('season'), '{"contact_name":"Pat","contact_email":"pat@test.example","eligibility":"Members","instructions":"At the lake"}');
select lives_ok($$ select publish_season_nor((select id from season_nors)) $$, 'the club publishes it, with no approval');
select throws_ok($$ select publish_season_nor((select id from season_nors)) $$, '22023', null, 'once');
select throws_ok($$ select delete_season_nor((select id from season_nors)) $$, '22023', null, 'and cannot delete it');
select throws_ok($$ update season_nors set status = 'draft' $$, '42501', null, 'nor change it directly');
select pg_temp.logout();
select is(pg_temp.mails('SEASON_NOR'), 'aryau', 'ARYA gets it');
select is((select body like '%/nsw/c/rem-club/season/2030-31/%' and body like '%3 race sessions%' from email_outbox where code = 'SEASON_NOR'), true, 'with the address of the page');
select is((select status from club_schedule_seasons where club_id = pg_temp.t('club')), 'submitted', 'the season is marked');
set local role anon;
select is((select (details ->> 'contact_name') || coalesce(details ->> 'contact_email', '-') from season_nor_public where facts ->> 'club' = 'Rem Club'), 'Pat-', 'visitors see the name and not the address');
reset role;
select is(app.tell_arya(), 0, 'nothing has changed yet');
select pg_temp.login('clubU');
select roll_forward_season((select id from club_schedules where name = 'Rem Racing'), pg_temp.t('season'), '{2030-09-07}');
select pg_temp.logout();
select app.tell_arya();
select is((select substring(body from E'(?s)2030-31:\n\n(.*)$') from email_outbox where code = 'SEASON_CHANGED'), E'Added: 17 Aug 2030 11:00, Rem Racing\nDropped: 7 Sep 2030 11:00, Rem Scratch, Race day 2', 'ARYA hears which race days changed');
select is(app.tell_arya(), 0, 'once');
select pg_temp.login('clubU');
select save_season_nor(pg_temp.t('club'), pg_temp.t('season'), '{"contact_name":"Pat","contact_email":"pat@test.example","contact_public":"yes","eligibility":"Everyone","instructions":"At the lake"}');
select throws_ok($$ select publish_season_nor((select id from season_nors where status = 'draft')) $$, '22023', 'Still needed: what has changed since the last version', 'a new version says what changed');
select save_season_nor(pg_temp.t('club'), pg_temp.t('season'), (select details from season_nors where status = 'draft'), 'Open to everyone');
select publish_season_nor((select id from season_nors where status = 'draft'));
select pg_temp.logout();
select is((select version || (details ->> 'contact_email') from season_nor_public where facts ->> 'club' = 'Rem Club'), '2pat@test.example', 'the new one replaces it');

-- Who can read and write them
create function pg_temp.sees(k text) returns text language plpgsql as $$
declare v text; begin
  perform pg_temp.login(k);
  v := (select count(*) from public.season_nors) || ':';
  begin perform public.save_season_nor(pg_temp.t('club'), pg_temp.t('season'), '{}'); v := v || 'writes'; exception when insufficient_privilege then v := v || 'no'; end;
  perform pg_temp.logout(); return v;
end $$;
select is(pg_temp.sees('nswU'), '2:writes', 'the State reads and writes it');
select is(pg_temp.sees('secU'), '3:no', 'a membership secretary only reads it');
select is(pg_temp.sees('otherU') || pg_temp.sees('waU'), '0:no0:no', 'another club and another State do neither');

-- ------------------------------------------------------------ emails open the right screen
select is(app.email_path('NOR_REMINDER', null, 'event', pg_temp.e('Rem Cup')), '/org/' || pg_temp.t('club') || '/nor/' || pg_temp.e('Rem Cup'), 'a reminder opens the notice');
select is(app.email_path('SEASON_NOR', null, 'season_nor', (select id from season_nors where status = 'published')), '/org/' || pg_temp.t('club') || '/season-nor/' || pg_temp.t('season'), 'the season email opens the season');
select ok(app.run_daily_jobs() ? 'reminders', 'the daily job does it');
select * from finish();
rollback;
