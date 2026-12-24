-- Regional, State and National events from mySailingResults: matching, adding, following, and who may decide.
begin;
create extension if not exists pgtap with schema extensions;
select no_plan();
create temp table t (k text primary key, id uuid default gen_random_uuid());
grant select on t to authenticated, anon;
create function pg_temp.t(text) returns uuid language sql as 'select id from pg_temp.t where k = $1';
insert into t (k) values ('reg'),('sadmW'),('arya'),('cadm');
insert into auth.users (id, instance_id, aud, role, email, email_confirmed_at) select id, '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', lower(k) || '@test.example', now() from t;
insert into t select slug, id from orgs where type = 'state' and slug in ('nsw','wa'); insert into t select 'national', id from orgs where type = 'national'; insert into t select code, id from classes where code in ('IOM','RM');
with x as (insert into orgs (type, name, slug, state_id, parent_id, status) values ('club','Read Club N','rdn',pg_temp.t('nsw'),pg_temp.t('nsw'),'active'), ('club','Read Club W','rdw',pg_temp.t('wa'),pg_temp.t('wa'),'active') returning id, slug) insert into t select slug, id from x;
insert into club_msr_config (club_id, enabled, msr_club_id) values (pg_temp.t('rdw'), false, 99001);
insert into user_roles (auth_user_id, org_id, role) values (pg_temp.t('reg'),pg_temp.t('nsw'),'regatta_officer'), (pg_temp.t('sadmW'),pg_temp.t('wa'),'state_admin'), (pg_temp.t('arya'),pg_temp.t('national'),'arya_events'), (pg_temp.t('cadm'),pg_temp.t('rdn'),'club_admin');
delete from msr_found; update msr_calendars set mode = 'match', last_read_at = now();
create function pg_temp.login(k text) returns void language plpgsql as $$
begin perform set_config('request.jwt.claims', json_build_object('sub', pg_temp.t(k), 'role', 'authenticated', 'aal', 'aal2')::text, true); perform set_config('role', 'authenticated', true); end $$;
create function pg_temp.logout() returns void language plpgsql as $$ begin perform set_config('role', 'postgres', true); perform set_config('request.jwt.claims', '{}', true); end $$;
create function pg_temp.try(q text) returns text language plpgsql as $$ declare v text; begin execute q into v; return coalesce(v, 'ok'); exception when others then return sqlerrm; end $$;
create function pg_temp.r(id int, title text, d int, ty int, more jsonb default '{}') returns jsonb language sql as $$ select jsonb_build_object('id', 9000000 + id, 'title', title, 'start_date', current_date + d, 'end_date', current_date + d, 'class_id', 1, 'type_id', ty, 'club_id', 1, 'club', 'Nobody', 'venue', 'Lake', 'cancelled', false, 'postponed', false, 'results', false) || more $$;
insert into events (org_id, state_id, name, start_date, end_date, tier, status, class_ids) values (pg_temp.t('nsw'), pg_temp.t('nsw'), 'Zed Titles', current_date + 500, current_date + 501, 'state', 'sanctioned', array[pg_temp.t('IOM')]), (pg_temp.t('nsw'), pg_temp.t('nsw'), 'Our Own Name', current_date + 510, current_date + 510, 'regional', 'sanctioned', array[pg_temp.t('IOM')]),
  (pg_temp.t('nsw'), pg_temp.t('nsw'), 'Other Class', current_date + 520, current_date + 520, 'regional', 'sanctioned', array[pg_temp.t('RM')]), (pg_temp.t('national'), null, 'Zed Nationals', current_date + 530, current_date + 533, 'national', 'sanctioned', array[pg_temp.t('IOM')]);
insert into t select name, id from events where name in ('Zed Titles','Our Own Name','Other Class','Zed Nationals');

-- ---------------------------------------------------------------- matching
select is(svc_msr_region('NSW', jsonb_build_array(pg_temp.r(1, 'Zed  titles', 505, 13), pg_temp.r(2, 'Their Name', 510, 2), pg_temp.r(3, 'Missing Here', 520, 2), pg_temp.r(4, 'Zed Nationals', 530, 3), pg_temp.r(5, 'Club Day', 530, 1), pg_temp.r(6, 'Bad', 530, 2, '{"start_date":"soon"}'), pg_temp.r(7, 'Past One', -40, 2, '{"results":true,"entries":8,"races":6}'))),
  '{"region":"NSW","found":5,"matched":3,"added":0,"changed":0,"rejected":1}'::jsonb, 'Five are for States and ARYA, three are here already, and a bad row stops nothing');
select is((select event_id from msr_found where msr_event_id = 9000001), pg_temp.t('Zed Titles'), 'The same name is the same event, on another day too');
select is((select event_id from msr_found where msr_event_id = 9000002), pg_temp.t('Our Own Name'), 'So is the only one of its class on that day');
select is((select event_id from msr_found where msr_event_id = 9000003), null, 'Another class is another event');
select is((select org_id from msr_found where msr_event_id = 9000004), pg_temp.t('national'), 'A National event is ARYA''s');
select is((select count(*)::int from events where source = 'msr' and name = 'Missing Here'), 0, 'Nothing is added without being asked');

-- ---------------------------------------------------------------- the State decides
select pg_temp.login('cadm');
select is(jsonb_array_length(msr_calendar(pg_temp.t('rdn')) -> 'rows'), 0, 'A club has no list');
select is(pg_temp.try('select decide_msr_event(9000003, ''add'')'), 'You cannot change this calendar', 'and adds nothing');
select is_empty('select 1 from msr_found', 'and reads nothing');
select pg_temp.login('sadmW');
select is(pg_temp.try('select decide_msr_event(9000003, ''add'')'), 'You cannot change this calendar', 'Nor does another State');
select is(pg_temp.try(format('select set_msr_calendar(%L, ''off'', true)', pg_temp.t('nsw'))), 'You cannot change this calendar', 'It cannot change the setting');
select throws_ok('update msr_found set left_out = true', '42501', null, 'Nobody writes to the list');
select pg_temp.login('reg');
select is(pg_temp.try('select decide_msr_event(9000004, ''add'')'), 'You cannot change this calendar', 'A State does not decide on a National event');
select is((select count(*)::int from jsonb_array_elements(msr_calendar(pg_temp.t('nsw')) -> 'rows') x where (x ->> 'id')::int > 9000000), 4, 'The State sees its four');
select matches(pg_temp.try('select decide_msr_event(9000003, ''add'')'), '^[0-9a-f-]{36}$', 'It adds one');
select is((select concat_ws('|', name, status, tier, source, start_date - current_date, venue_text, org_id = state_id) from events where ext_id = 'msr:9000003'), 'Missing Here|sanctioned|regional|msr|520|Lake|t', 'with what the list said, and the State as host');
select matches(pg_temp.try('select decide_msr_event(9000007, ''add'')'), '^[0-9a-f-]{36}$', 'and one that is over');
select is((select status || ' ' || results_url from events where ext_id = 'msr:9000007'), 'completed https://mysailingresults.com/results/9000007', 'with the link to its results');
select is(pg_temp.try('select decide_msr_event(9000003, ''back'')'), 'This event came from mySailingResults. Cancel it here instead', 'An event from there is cancelled, not unmatched');
select is(pg_temp.try('select decide_msr_event(9000002, ''back'')'), 'ok', 'A wrong match is undone');
select is(pg_temp.try(format('select decide_msr_event(9000002, ''same'', %L)', pg_temp.t('Zed Titles'))), 'That event is matched to another one there already', 'One event here is one there');
select is(pg_temp.try(format('select decide_msr_event(9000002, ''same'', %L)', pg_temp.t('Zed Nationals'))), 'Choose an event on this calendar', 'and on the same calendar');
select is(pg_temp.try(format('select decide_msr_event(9000002, ''same'', %L)', pg_temp.t('Other Class'))), pg_temp.t('Other Class')::text, 'The State says which it is');
select pg_temp.logout();

-- ---------------------------------------------------------------- following it
select is(svc_msr_region('NSW', jsonb_build_array(pg_temp.r(1, 'Zed titles', 505, 13), pg_temp.r(2, 'Their Name', 511, 2), pg_temp.r(3, 'Missing Here', 522, 2), pg_temp.r(4, 'Zed Nationals', 530, 3))) ->> 'changed', '1', 'A new date there moves the event that came from there');
select is((select string_agg(name || ' ' || (start_date - current_date), ', ' order by start_date) from events where name in ('Zed Titles','Other Class','Missing Here')), 'Zed Titles 500, Other Class 520, Missing Here 522', 'and no other');
select pg_temp.login('reg'); update events set name = 'Our New Name' where ext_id = 'msr:9000003'; select pg_temp.logout();
select is(svc_msr_region('NSW', jsonb_build_array(pg_temp.r(3, 'Missing Here', 525, 2), pg_temp.r(1, 'Zed titles', 505, 13), pg_temp.r(2, 'Their Name', 511, 2))) ->> 'changed', '0', 'Once changed here, it is ours');
select is((select status from msr_found where msr_event_id = 9000004), 'gone', 'One that is missing from the list is marked');
select is((select status from events where id = pg_temp.t('Zed Nationals')), 'sanctioned', 'but our own event stays');
select is(svc_msr_region('NSW', '[]') ->> 'found', '0', 'An empty list');
select is((select count(*)::int from msr_found where msr_event_id > 9000000 and status = 'gone'), 1, 'means nothing');

-- ---------------------------------------------------------------- a State that keeps its calendar there
select pg_temp.login('sadmW'); select is(pg_temp.try(format('select set_msr_calendar(%L, ''add'', true)', pg_temp.t('wa'))), '', 'WA takes its calendar from there'); select pg_temp.logout();
select is(svc_msr_region('WA', jsonb_build_array(pg_temp.r(21, 'West One', 500, 2, '{"club_id":99001}'), pg_temp.r(22, 'West Two', 501, 13, '{"club":"read club w"}'), pg_temp.r(23, 'West Three', 502, 2, '{"cancelled":true}'))) ->> 'added', '2', 'Missing events are added, but not a cancelled one');
select is((select count(*)::int from events where source = 'msr' and name like 'West %' and org_id = pg_temp.t('rdw')), 2, 'The host is found by its number or its name');
select is(svc_msr_region('WA', jsonb_build_array(pg_temp.r(21, 'West One', 500, 2, '{"cancelled":true}'))) ->> 'changed', '1', 'Cancelled there');
select is((select string_agg(name || ' ' || status, ', ' order by name) from events where source = 'msr' and name like 'West %'), 'West One withdrawn, West Two withdrawn', 'is cancelled here, and so is one that has gone');
select is(svc_msr_region('WA', jsonb_build_array(pg_temp.r(21, 'West One', 500, 2), pg_temp.r(22, 'West Two', 501, 13))) ->> 'changed', '2', 'and back again');

-- ---------------------------------------------------------------- when to read, and results
update msr_calendars set last_read_at = now(); select is(svc_msr_regions(), '[]', 'Once a day');
update msr_calendars set last_read_at = null where org_id = pg_temp.t('nsw'); select is(svc_msr_regions(), '["NSW"]', 'One State''s turn');
update msr_calendars set last_read_at = null where org_id = pg_temp.t('national'); select is(jsonb_array_length(svc_msr_regions()), 8, 'ARYA''s turn reads them all'); select svc_msr_regions_done(); 
insert into feature_flags (key, scope_org_id, enabled) values ('results', pg_temp.t('nsw'), true) on conflict do nothing; update feature_flags set enabled = true where key = 'results' and scope_org_id = pg_temp.t('nsw');
create function pg_temp.due() returns int language sql as $$ select count(*)::int from jsonb_array_elements(svc_msr_results_due(500)) x where (x ->> 'msr_event_id')::int = 9000007 $$;
select is(pg_temp.due(), 1, 'Results of a matched event are due');
insert into t select 'past', id from events where ext_id = 'msr:9000007';
select is(svc_msr_results(pg_temp.t('past'), jsonb_build_object('entries', (select jsonb_agg(jsonb_build_object('sail_no', i::text, 'helm', 'Helm ' || i, 'class', 'IOM')) from generate_series(1, 6) i), 'races', (select jsonb_agg(jsonb_build_object('no', n, 'results', (select jsonb_agg(jsonb_build_object('e', i - 1, 'place', i)) from generate_series(1, 6) i))) from generate_series(1, 4) n))) ->> 'results_status', 'submitted', 'They wait for the State');
select is((select count(*)::int from app.ranking_events(pg_temp.t('nsw'), pg_temp.t('IOM')) where event_id = pg_temp.t('past')), 0, 'and count in no ranking yet');
insert into t select 'set', id from result_sets where event_id = pg_temp.t('past');
select pg_temp.login('sadmW'); select throws_ok(format('select decide_results(%L, true)', pg_temp.t('set')), '42501', null, 'Another State does not decide'); select pg_temp.logout();
insert into t select 'sadm', gen_random_uuid(); insert into auth.users (id, instance_id, aud, role, email, email_confirmed_at) values (pg_temp.t('sadm'), '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'sadm@test.example', now()); insert into user_roles (auth_user_id, org_id, role) values (pg_temp.t('sadm'), pg_temp.t('nsw'), 'results_approver');
select pg_temp.login('sadm'); select lives_ok(format('select decide_results(%L, true)', pg_temp.t('set')), 'The State approves them'); select pg_temp.logout();
select is((select entries || ' ' || races from app.ranking_events(pg_temp.t('nsw'), pg_temp.t('IOM')) where event_id = pg_temp.t('past')), '6 4', 'Then they count');
select pg_temp.login('reg'); select throws_ok(format('select svc_msr_results(%L, null)', pg_temp.t('past')), '42501', null, 'Only the service reads them'); select pg_temp.logout();
update result_sets set source = 'typed' where event_id = pg_temp.t('past'); delete from msr_result_reads;
select is(pg_temp.due(), 0, 'Results that the host entered here are left alone');
select is(svc_msr_results(pg_temp.t('past'), '{}') ->> 'status', 'rejected', 'by the service too');
update result_sets set source = 'msr' where event_id = pg_temp.t('past'); update msr_calendars set results = false where org_id = pg_temp.t('nsw');
select is(pg_temp.due(), 0, 'The State can turn results off');
select * from finish();
rollback;
