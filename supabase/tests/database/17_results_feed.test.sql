-- Results sent by a club's own system, or read from mySailingResults.
begin;
create extension if not exists pgtap with schema extensions;
select no_plan();
create temp table t (k text primary key, id uuid default gen_random_uuid());
create function pg_temp.t(text) returns uuid language sql security definer as 'select id from pg_temp.t where k = $1';
insert into t (k) values ('ann'),('own'),('state'),('next'),('msr'),('late');
insert into t select 'nsw', id from orgs where slug = 'nsw'; insert into t select 'IOM', id from classes where code = 'IOM'; insert into t select 'season', id from seasons where org_id = pg_temp.t('nsw') and label = '2026-27';
with x as (insert into orgs (type, name, slug, state_id, status) values ('club','Feed Res Club','feed-res',pg_temp.t('nsw'),'active') returning id) insert into t select 'club', id from x;
insert into club_data_config (club_id, area, source) values (pg_temp.t('club'), 'results', 'feed'), (pg_temp.t('club'), 'events', 'feed');
insert into events (id, org_id, state_id, ext_id, name, start_date, end_date, tier, status, class_ids) values
  (pg_temp.t('own'), pg_temp.t('club'), pg_temp.t('nsw'), 'r1', 'Own Day', current_date - 5, current_date - 5, 'club', 'sanctioned', array[pg_temp.t('IOM')]), (pg_temp.t('state'), pg_temp.t('club'), pg_temp.t('nsw'), null, 'Feed Cup', current_date - 5, current_date - 5, 'state', 'sanctioned', array[pg_temp.t('IOM')]),
  (pg_temp.t('next'), pg_temp.t('club'), pg_temp.t('nsw'), 'r2', 'Next Day', current_date + 5, current_date + 5, 'club', 'sanctioned', array[pg_temp.t('IOM')]);
-- r: one row. Gives "status results_status version", or the code and the reason.
create function pg_temp.send(r jsonb) returns text language sql as $$
  select concat_ws(' ', x ->> 'status', x ->> 'results_status', x ->> 'version', x ->> 'code', x ->> 'reason', x ->> 'warning') from (select public.svc_feed_results(pg_temp.t('club'), jsonb_build_array(r)) -> 'results' -> 0 as x) y $$;
create function pg_temp.day(p jsonb default '{}') returns jsonb language sql as $$
  select '{"ext_id":"r1","entries":[{"ref":"a","sail_no":"1","helm":"Ann Able"},{"ref":"b","sail_no":"2","helm":"Bob Baker"},{"ref":"c","sail_no":"3","helm":"Cat Cole"},{"ref":"d","sail_no":"4","helm":"Dan Dee"}],
    "races":[{"no":1,"order":["a","b","c"],"results":[{"ref":"d","code":"dnf"}]},{"no":2,"order":["b","a","c","d"],"results":[{"ref":"a","code":"SCP","points":3}]}]}'::jsonb || p $$;
create function pg_temp.nett(p_event text) returns text language sql as $$ select string_agg(l.rank || ' ' || l.name || ' ' || l.nett::float, ', ' order by l.rank) from public.result_lines_public l join public.results_public r on r.id = l.set_id where r.event_id = pg_temp.t(p_event) $$;

update feature_flags set enabled = false where key = 'results';
select is(svc_feed_results(pg_temp.t('club'), '[]') ->> 'error', 'RESULTS_CLOSED', 'closed until the State opens them');
update feature_flags set enabled = true where key = 'results' and scope_org_id = pg_temp.t('nsw');
select is(pg_temp.send('{}'), 'rejected EXT_ID_MISSING Every row needs the event''s ext_id, or the event_id that GET /status gives', 'a row needs its event');
select is(pg_temp.send('{"ext_id":"zz"}'), 'rejected UNKNOWN_EVENT Your club has no event with this id. Send it to /events first', 'and an event the club has');
select is(pg_temp.send(pg_temp.day('{"ext_id":"r2"}')), 'rejected INVALID_FIELD This event has not started', 'that has started');
select is(pg_temp.send(pg_temp.day('{"format":"Nope"}')), 'rejected UNKNOWN_FORMAT Unknown format: Nope. Use the name of a format in Portal > Results, or its name in your own system', 'the format is known');
select is(pg_temp.send(pg_temp.day('{"races":[{"no":1,"order":["a","z"]}]}')), 'rejected INVALID_FIELD Race 1: z is not in the entries', 'and every boat');
select is(pg_temp.send(pg_temp.day('{"races":[{"no":1,"order":["a","b"],"results":[{"ref":"a","code":"DSQ"}]}]}')), 'rejected INVALID_FIELD Race 1: a is in order and has the code DSQ. Leave it out of order', 'a disqualified boat has no place');
select is(pg_temp.send(pg_temp.day('{"protest_until":"soon"}')), 'rejected INVALID_FORMAT Check the numbers, true or false values, and that times are such as 2027-01-31T17:00:00+11:00', 'a time is a time');
select is((select count(*)::int from result_sets where event_id = pg_temp.t('own')), 0, 'a refused row leaves nothing behind');

select is(pg_temp.send(pg_temp.day()), 'created provisional 1', 'not final: public as provisional');
select is(pg_temp.nett('own'), '1 B. Baker 3, 2 A. Able 4, 3 C. Cole 6, 4 D. Dee 9', 'scored here, and helms nobody knows show by initial');
select is(pg_temp.send(pg_temp.day()), 'unchanged provisional 1', 'the same again changes nothing');
select is(pg_temp.send(pg_temp.day('{"final":true}')), 'updated published 1', 'the same and final: published');
select is(pg_temp.send(pg_temp.day('{"final":true}')), 'unchanged published 1', 'once');
select matches(pg_temp.send(pg_temp.day('{"report":"Windy"}')), '^rejected INVALID_FIELD These results are final already', 'final results do not go back to provisional');
select is(pg_temp.send(pg_temp.day('{"report":"Windy","final":true}')), 'updated published 2', 'a correction is a new version');
select is((select reason from results_public where event_id = pg_temp.t('own')), 'Corrected by the club', 'with a reason, theirs or this');
select is(pg_temp.send(pg_temp.day(jsonb_build_object('report', 'Late', 'final', true, 'protest_until', now() + interval '1 day'))), 'updated draft 3 Not ready yet: Protests can still be lodged until ' || to_char((now() + interval '1 day') at time zone 'Australia/Sydney', 'FMDD Mon, HH24:MI'), 'not while protests are open');
select is((select version from results_public where event_id = pg_temp.t('own')), 2, 'and the last final version stays');
select is(pg_temp.send(pg_temp.day('{"deleted":true,"reason":"Wrong day"}')), 'updated withdrawn', 'they can be taken down');
select is(pg_temp.send(pg_temp.day('{"deleted":true}')), 'unchanged', 'once');
select is((select status || ': ' || reason from results_public where event_id = pg_temp.t('own')), 'withdrawn: Wrong day', 'and the public page says why');

-- A State event that the club runs.
select is(pg_temp.send(pg_temp.day(jsonb_build_object('ext_id', null, 'event_id', pg_temp.t('state'), 'final', true))), 'created submitted 1', 'a State event waits for the State');
select is((select x ->> 'results_status' from jsonb_array_elements(svc_feed_status(pg_temp.t('club'), '2020-01-01', false, false, true) -> 'results') x where x ->> 'id' = pg_temp.t('state')::text), 'submitted', 'status says so');
select ok(not svc_feed_status(pg_temp.t('club'), '2020-01-01') ? 'results', 'only for a key that may send results');
update result_sets set status = 'provisional', comment = 'Check race 2' where event_id = pg_temp.t('state');
select is(pg_temp.send(pg_temp.day(jsonb_build_object('event_id', pg_temp.t('state'), 'ext_id', null, 'final', true))), 'unchanged provisional 1', 'the same results are not sent to the State twice');
select is(pg_temp.send(pg_temp.day(jsonb_build_object('event_id', pg_temp.t('state'), 'ext_id', null, 'final', true, 'report', 'Fixed'))), 'updated submitted 2', 'changed ones are');

-- ------------------------------------------------------------ mySailingResults
update club_data_config set source = 'msr' where club_id = pg_temp.t('club') and area = 'results';
insert into events (id, org_id, state_id, ext_id, name, start_date, end_date, tier, status, class_ids, results_url) values
  (pg_temp.t('msr'), pg_temp.t('club'), pg_temp.t('nsw'), 'msr:71', 'IOM Handicap', current_date - 5, current_date - 5, 'club', 'completed', array[pg_temp.t('IOM')], 'https://mysailingresults.com/results/71'), (pg_temp.t('late'), pg_temp.t('club'), pg_temp.t('nsw'), 'msr:72', 'IOM Scratch', current_date - 1, current_date - 1, 'club', 'completed', array[pg_temp.t('IOM')], 'https://mysailingresults.com/results/72');
create function pg_temp.due() returns text language sql as $$ select coalesce(string_agg(x ->> 'msr_event_id', ',' order by x ->> 'msr_event_id'), '') from jsonb_array_elements(svc_msr_results_due()) x where (x ->> 'event')::uuid in (select id from t) $$;
create function pg_temp.msr(p_event text, p jsonb) returns text language sql as $$ select concat_ws(' ', x ->> 'status', x ->> 'results_status', x ->> 'version', x ->> 'reason', x ->> 'warning') from svc_msr_results(pg_temp.t(p_event), p) x $$;
create function pg_temp.sheet(p_check jsonb) returns jsonb language sql as $$ select '{"entries":[{"sail_no":"1","helm":"Ann Able"},{"sail_no":"2","helm":"Bob Baker"},{"sail_no":"3","helm":"Cat Cole"},{"sail_no":"4","helm":"Dan Dee"}],"races":[{"no":1,"results":[{"e":0,"place":1},{"e":1,"place":2},{"e":2,"place":3},{"e":3,"code":"DNF"}]}]}'::jsonb || jsonb_build_object('check', p_check) $$;
select is(pg_temp.due(), '71,72', 'both are read');
select is(pg_temp.msr('late', pg_temp.sheet('[1,2,3,5]')), 'created provisional 1', 'provisional for three days');
select is(pg_temp.msr('msr', pg_temp.sheet('[1,2,3,6]')), 'created published 1 1 boat has another nett score where these results come from. Check the format', 'then final, and a score that differs is pointed out');
select is((select format ->> 'name' from result_sets where event_id = pg_temp.t('msr')), 'Handicap', 'the event''s name says how it was sailed');
select is(pg_temp.due(), '', 'neither is due again at once');
update msr_result_reads set read_at = now() - interval '2 hours';
select is(pg_temp.due(), '71,72', 'recent ones are read every hour');
update events set end_date = current_date - 30, start_date = current_date - 30 where id = pg_temp.t('msr');
select is(pg_temp.due(), '72', 'older ones once a week');
select is(pg_temp.msr('msr', null), 'rejected', 'an answer that cannot be read changes nothing');
select is((select status from result_sets where event_id = pg_temp.t('msr')), 'published', 'and what is there stays');
select ok(not has_table_privilege('authenticated', 'msr_result_reads', 'select') and not has_function_privilege('authenticated', 'svc_msr_results(uuid, jsonb)', 'execute') and not has_function_privilege('anon', 'svc_feed_results(uuid, jsonb)', 'execute'), 'only the services use these');

-- ------------------------------------------------------------ a member who is added later
insert into people (id, given_name, family_name, dob) values (pg_temp.t('ann'), 'Ann', 'Able', '1970-01-01');
insert into state_members (person_id, state_id, parent_club_id) values (pg_temp.t('ann'), pg_temp.t('nsw'), pg_temp.t('club'));
insert into memberships (state_member_id, club_id, season_id, state_id, status) select sm.id, pg_temp.t('club'), pg_temp.t('season'), pg_temp.t('nsw'), 'active' from state_members sm where sm.person_id = pg_temp.t('ann');
select ok(app.rematch_results() >= 2, 'their results are found');
select matches(pg_temp.nett('msr'), '^1 Ann Able 1,', 'and show their name as they chose');
select is(app.rematch_results(), 0, 'once');
select * from finish();
rollback;
