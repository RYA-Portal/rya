-- Feed upserts, keys, mySailingResults, invitations, new clubs, tickets and access recovery.
begin;
create extension if not exists pgtap with schema extensions;
select no_plan();
create temp table t (k text primary key, id uuid default gen_random_uuid());
create temp table kv (k text primary key, v jsonb);
grant select, insert on t, kv to authenticated;
create function pg_temp.t(text) returns uuid language sql as 'select id from pg_temp.t where k = $1';
create function pg_temp.v(text) returns jsonb language sql as 'select v from pg_temp.kv where k = $1';
insert into t (k) values ('sys'),('nswU'),('adminA'),('official'),('stranger'),('founder');
insert into auth.users (id, instance_id, aud, role, email, email_confirmed_at) select id, '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', lower(k) || '@test.example', now() from t;
insert into t select 'nsw', id from orgs where type = 'state' and slug = 'nsw';
insert into t select 'arya', id from orgs where type = 'national';
with x as (insert into orgs (type, name, slug, state_id, status) values ('club','Svc Club A','svc-a',pg_temp.t('nsw'),'active'), ('club','Svc Club B','svc-b',pg_temp.t('nsw'),'active') returning id, slug) insert into t select slug, id from x;
insert into user_roles (auth_user_id, org_id, role) values (pg_temp.t('sys'), pg_temp.t('arya'), 'system_admin'), (pg_temp.t('nswU'), pg_temp.t('nsw'), 'state_admin'), (pg_temp.t('adminA'), pg_temp.t('svc-a'), 'club_admin');
insert into officials (org_id, person_name, title, email) values (pg_temp.t('svc-b'), 'Olive Official', 'Secretary', 'official@test.example');
create function pg_temp.login(k text) returns void language plpgsql as $$
begin
  perform set_config('request.jwt.claims', json_build_object('sub', pg_temp.t(k), 'role', 'authenticated', 'aal', 'aal2')::text, true);
  perform set_config('role', 'authenticated', true);
end $$;
create function pg_temp.logout() returns void language plpgsql as $$
begin perform set_config('role', 'postgres', true); perform set_config('request.jwt.claims', '{}', true); end $$;
create function pg_temp.sha(text) returns text language sql as $$ select encode(extensions.digest($1, 'sha256'), 'hex') $$;

-- ------------------------------------------------------------ keys
select pg_temp.login('adminA');
insert into kv values ('key', issue_sync_key(pg_temp.t('svc-a'), 'Club system', array['events','officials','status']));
select throws_ok(format('select issue_sync_key(%L, %L, %L)', pg_temp.t('svc-b'), 'Other', '{events}'), '42501', null, 'no keys for another club');
select pg_temp.logout();
select is(svc_check_key(pg_temp.sha(pg_temp.v('key') ->> 'key'), 'events') ->> 'error', 'AREA_IS_PORTAL', 'a Portal area refuses the Feed');
insert into club_data_config (club_id, area, source) values (pg_temp.t('svc-a'), 'events', 'feed'), (pg_temp.t('svc-a'), 'officials', 'feed');
select is((svc_check_key(pg_temp.sha(pg_temp.v('key') ->> 'key'), 'events') ->> 'club_id')::uuid, pg_temp.t('svc-a'), 'the key resolves to its club');
select is(svc_check_key(pg_temp.sha(pg_temp.v('key') ->> 'key'), 'club') ->> 'error', 'KEY_SCOPE', 'a key works only for its areas');
select is(svc_check_key(pg_temp.sha('rya_nope'), 'events') ->> 'error', 'KEY_INVALID', 'an unknown key is refused');
select pg_temp.login('adminA');
select throws_ok(format('insert into events (org_id, name, start_date, end_date, tier) values (%L, %L, %L, %L, %L)', pg_temp.t('svc-a'), 'By hand', '2027-02-06', '2027-02-06', 'club'), '42501', null, 'a Feed area is read-only in the Portal');
insert into kv values ('key2', regenerate_sync_key((pg_temp.v('key') ->> 'id')::uuid));
select pg_temp.logout();
select is((svc_check_key(pg_temp.sha(pg_temp.v('key') ->> 'key'), 'events') ->> 'club_id')::uuid, pg_temp.t('svc-a'), 'the old key still works after a replacement');
select ok((select expires_at < now() + interval '8 days' from sync_keys where id = (pg_temp.v('key') ->> 'id')::uuid), 'but only for 7 days');
select pg_temp.login('adminA');
select revoke_sync_key((pg_temp.v('key2') ->> 'id')::uuid);
select pg_temp.logout();
select is(svc_check_key(pg_temp.sha(pg_temp.v('key2') ->> 'key'), 'events') ->> 'error', 'KEY_INVALID', 'a revoked key stops at once');

-- ------------------------------------------------------------ feed events and officials
insert into kv values ('r1', svc_feed_events(pg_temp.t('svc-a'), '[
  {"ext_id":"1","name":"Feed race","start_date":"2027-02-06","start_time":"13:00","classes":["iom"],"venue":"The Lake"},
  {"ext_id":"2","name":"Bad class","start_date":"2027-02-06","classes":["XYZ"]},
  {"ext_id":"3","name":"Bad date","start_date":"6/2/27x"},
  {"ext_id":"4","start_date":"2027-02-06"},
  {"name":"No id","start_date":"2027-02-06"},
  {"ext_id":"5","name":"Sneaky champs","start_date":"2027-02-06","tier":"state"}]'));
select is(pg_temp.v('r1') -> 'summary', '{"created":1,"updated":0,"unchanged":0,"rejected":5}'::jsonb, 'good rows go in, bad rows are reported one by one');
select is((select jsonb_agg(x -> 'code') from jsonb_array_elements(pg_temp.v('r1') -> 'results') x where x ->> 'status' = 'rejected'), '["UNKNOWN_CLASS","INVALID_FORMAT","MISSING_FIELD","EXT_ID_MISSING","TIER_NOT_ALLOWED"]'::jsonb, 'each with its own code');
select is(svc_feed_events(pg_temp.t('svc-a'), '[{"ext_id":"1","name":"Feed race","start_date":"2027-02-06","start_time":"13:00","classes":["IOM"],"venue":"The Lake"}]') #>> '{results,0,status}', 'unchanged', 'sending the same row again changes nothing');
select is(svc_feed_events(pg_temp.t('svc-a'), '[{"ext_id":"1","name":"Feed race moved","start_date":"2027-02-13","classes":["IOM"]}]') #>> '{results,0,status}', 'updated', 'a changed row updates');
select is(svc_feed_events(pg_temp.t('svc-a'), '[{"ext_id":"1","deleted":true}]') #>> '{results,0,status}', 'updated', 'a deleted row cancels the event');
select is((select status from events where org_id = pg_temp.t('svc-a') and ext_id = '1'), 'withdrawn', 'and it stays in iCal as cancelled');
select is(svc_feed_events(pg_temp.t('svc-b'), '[{"ext_id":"1","name":"Other club","start_date":"2027-02-06"}]') #>> '{results,0,status}', 'created', 'the same ext_id at another club is a different row');
select is(svc_feed_officials(pg_temp.t('svc-a'), '[{"ext_id":"o1","name":"Fay Feed","title":"Commodore"},{"ext_id":"o2","name":"No title"}]') -> 'summary', '{"created":1,"updated":0,"unchanged":0,"rejected":1}'::jsonb, 'officials feed');
select is(jsonb_array_length(svc_feed_status(pg_temp.t('svc-a'), now() - interval '1 hour') -> 'rejected'), 2, 'status lists rejected batches');

-- ------------------------------------------------------------ mySailingResults: clubs in
insert into kv values ('m1', svc_msr_club_added('{"msr_club_id":9001,"name":"MSR New Club","short_name":"MNC","state":"NSW","country_code":"AUS","classes":["IOM","DF65"],"website":"https://mnc.example"}'));
select is((pg_temp.v('m1') ->> 'http') || (pg_temp.v('m1') #>> '{body,status}'), '201created', 'a new club is created');
select is((select status || source || slug from orgs where name = 'MSR New Club'), 'activemsrmnc', 'active, marked as from MSR');
select is((select array_agg(c order by c) from clubs_public, unnest(classes) c where name = 'MSR New Club'), array['DF65','IOM'], 'with its classes');
select is(svc_msr_club_added('{"msr_club_id":9001,"name":"MSR New Club","short_name":"MNC","state":"NSW","country_code":"AUS"}') ->> 'http', '200', 'sending it again is safe');
select is((select count(*)::int from orgs where name = 'MSR New Club'), 1, 'and makes no duplicate');
select is(svc_msr_club_added('{"msr_club_id":9002,"name":"msr new club","state":"NSW","country_code":"AUS"}') ->> 'http', '409', 'same name with another number is a conflict');
select is(svc_msr_club_added('{"msr_club_id":9003,"name":"Nowhere","state":"XX","country_code":"AUS","classes":["ZZ"]}') #> '{body,fields}', '["state","classes:ZZ"]'::jsonb, 'bad fields are named');
select is(svc_msr_club_added(jsonb_build_object('msr_club_id', 9004, 'name', 'Svc Club A', 'state', 'NSW', 'country_code', 'AUS', 'website', 'https://other.example')) #>> '{body,club_id}', pg_temp.t('svc-a')::text, 'an existing club is matched by name');
select is((select website_url from orgs where id = pg_temp.t('svc-a')), null, 'and its Portal fields are left alone');

-- ------------------------------------------------------------ mySailingResults: events out
insert into venues (org_id, name) values (pg_temp.t('svc-b'), 'B Lake');
update club_data_config set source = 'portal' where club_id = pg_temp.t('svc-a');
insert into club_msr_config (club_id, enabled, msr_club_id, api_key_ref) values (pg_temp.t('svc-b'), true, 777, 'MSR_API_KEY_SVC_B');
insert into events (org_id, name, start_date, end_date, tier, class_ids) values (pg_temp.t('svc-b'), 'Push me', current_date + 30, current_date + 30, 'club', array[(select id from classes where code = 'IOM')]);
insert into kv values ('j1', svc_msr_claim());
select is(jsonb_array_length(pg_temp.v('j1')), 1, 'a new club event is queued once');
select is(pg_temp.v('j1') #>> '{0,method}', 'POST', 'as a create');
select is((pg_temp.v('j1') #> '{0,payload}') - 'start_date', jsonb_build_object('external_event_id', 'svc-b-iom-' || (current_date + 30), 'name', 'Push me', 'status', 'published', 'club_id', 777, 'class_id', 1, 'event_type_id', 10, 'region_code', 'NSW', 'country_code', 'AUS'), 'with the mapped fields');
select is(svc_msr_result((pg_temp.v('j1') #>> '{0,job}')::bigint, 503, 'h', 'published', '{}'), 'pending', 'a server error is retried');
select is(jsonb_array_length(svc_msr_claim()), 0, 'after a wait');
update msr_sync_queue set next_attempt_at = now() where club_id = pg_temp.t('svc-b');
insert into kv values ('j2', svc_msr_claim());
select is(pg_temp.v('j2') #> '{0,payload}', pg_temp.v('j1') #> '{0,payload}', 'with exactly the same id and payload');
select is(svc_msr_result((pg_temp.v('j2') #>> '{0,job}')::bigint, 201, pg_temp.v('j2') #>> '{0,hash}', 'published', '{"event_id":5551,"status":"published"}'), 'done', 'success is stored');
insert into events (org_id, name, start_date, end_date, tier, class_ids) values (pg_temp.t('svc-b'), 'Mixed fleet', current_date + 31, current_date + 31, 'club', array[(select id from classes where code = 'GEN')]);
select is(jsonb_array_length(svc_msr_claim()), 0, 'a class with no mySailingResults number is not sent');
select is((select classes from calendar_public where name = 'Mixed fleet'), array['GEN'], 'but it is on the calendar');
update events set name = 'Push me again' where name = 'Push me';
insert into kv values ('j3', svc_msr_claim());
select is(pg_temp.v('j3') #>> '{0,method}' || (pg_temp.v('j3') #>> '{0,msr_event_id}'), 'PATCH5551', 'a change is a PATCH to the same event');
select is(svc_msr_result((pg_temp.v('j3') #>> '{0,job}')::bigint, 422, 'h', 'published', '{"error":"invalid","fields":["name"]}'), 'needs_review', 'a rejected field waits for a person');
update events set status = 'withdrawn' where name = 'Push me again';
insert into kv values ('j4', svc_msr_claim());
select is(pg_temp.v('j4') #> '{0,payload}', '{"status":"cancelled_hidden"}'::jsonb, 'a cancelled session is hidden');
select is(svc_msr_result((pg_temp.v('j4') #>> '{0,job}')::bigint, 401, 'h', 'cancelled_hidden', '{}'), 'pending', 'a rejected key keeps the job');
select is((select key_status from club_msr_config where club_id = pg_temp.t('svc-b')), 'rejected', 'and stops the club');
select is(jsonb_array_length(svc_msr_claim()), 0, 'nothing more is sent until the key is replaced');
-- The Portal's own key, shared by every club that has none of its own.
select pg_temp.login('adminA');
select set_msr_config(pg_temp.t('svc-a'), true, 778, null, false);
select pg_temp.logout();
select is((select api_key_ref from club_msr_config where club_id = pg_temp.t('svc-a')), 'MSR_API_KEY_PORTAL', 'a club uses the Portal key unless it has its own');
insert into orgs (type, name, slug, state_id, status) select 'club', 'Shared Key Club', 'svc-shared', id, 'active' from orgs where type = 'state' and slug = 'nsw';
insert into club_msr_config (club_id, enabled, msr_club_id, api_key_ref) select id, true, 779, 'MSR_API_KEY_PORTAL' from orgs where slug = 'svc-shared';
insert into events (org_id, name, start_date, end_date, tier, class_ids) select pg_temp.t('svc-a'), 'Shared ' || d, current_date + d, current_date + d, 'club', array[(select id from classes where code = 'IOM')] from unnest(array[41, 42]) d;
insert into kv values ('k1', svc_msr_claim());
select is(svc_msr_result((pg_temp.v('k1') #>> '{0,job}')::bigint, 403, 'h', 'published', '{}'), 'pending', 'a key that may not act for one club keeps the job');
select is((select array_agg(key_status order by msr_club_id) from club_msr_config where msr_club_id in (777, 778, 779)), array['rejected','rejected','missing'], 'and stops only that club');
update club_msr_config set key_status = 'ok' where msr_club_id = 778;
select is(svc_msr_result((pg_temp.v('k1') #>> '{1,job}')::bigint, 401, 'h', 'published', '{}'), 'pending', 'a refused Portal key keeps the job');
select is((select array_agg(key_status order by msr_club_id) from club_msr_config where msr_club_id in (778, 779)), array['rejected','rejected'], 'and stops every club that uses it');
select pg_temp.login('adminA');
select set_msr_config(pg_temp.t('svc-a'), true, null, null, false);
select pg_temp.logout();
select is((select array_agg(key_status order by msr_club_id) from club_msr_config where msr_club_id in (777, 778, 779)), array['rejected','missing','missing'], 'saving again restarts them, but not a club with its own key');
-- A Feed club's own system sends to mySailingResults, so the Portal must not.
update msr_sync_queue set next_attempt_at = now() where club_id = pg_temp.t('svc-a');
select is((select count(*)::int from msr_sync_queue where club_id = pg_temp.t('svc-a') and status = 'pending'), 2, 'two jobs are waiting');
update club_data_config set source = 'feed' where club_id = pg_temp.t('svc-a') and area = 'events';
insert into events (org_id, name, start_date, end_date, tier, class_ids) values (pg_temp.t('svc-a'), 'From the feed', current_date + 43, current_date + 43, 'club', array[(select id from classes where code = 'IOM')]);
select is((select count(*)::int from msr_sync_queue where club_id = pg_temp.t('svc-a') and status = 'pending'), 2, 'a Feed club''s new event is not queued');
select is((select count(*)::int from jsonb_array_elements(svc_msr_claim()) j join msr_sync_queue q on q.id = (j ->> 'job')::bigint where q.club_id = pg_temp.t('svc-a')), 0, 'and its waiting jobs are not sent');
select pg_temp.login('adminA');
select throws_ok(format('select set_msr_config(%L, true, null, null, false)', pg_temp.t('svc-a')), '22023', null, 'a Feed club cannot switch sending on');
select throws_ok(format('select msr_push_season(%L)', pg_temp.t('svc-a')), '22023', null, 'or send its season');
select pg_temp.logout();

-- A club that already sends to mySailingResults itself: the Portal reads its events from there.
insert into orgs (type, name, slug, state_id, status) select 'club', 'Read Club', 'svc-read', id, 'active' from orgs where type = 'state' and slug = 'nsw';
insert into t select slug, id from orgs where slug = 'svc-read';
insert into venues (org_id, name) values (pg_temp.t('svc-read'), 'Test Lake');
insert into club_msr_config (club_id, enabled, msr_club_id) values (pg_temp.t('svc-read'), false, 780);
insert into events (org_id, ext_id, name, start_date, end_date, start_time, end_time, tier, class_ids)
select pg_temp.t('svc-read'), 'season:' || n, n, current_date + d, current_date + d, '11:00', '13:00', 'club', case when n like 'IOM%' then array[(select id from classes where code = 'IOM')] else '{}' end
from (values ('IOM Racing, Race day 6', 10), ('Social Sailing', 11)) x(n, d);
insert into msr_event_links (event_id, class_id, external_event_id, msr_event_id, msr_status, state)
select id, class_ids[1], 'svc-read-1', 8001, 'published', 'synced' from events where org_id = pg_temp.t('svc-read') and name like 'IOM%';
create function pg_temp.msr(p_id int, p_title text, p_days int, p_extra jsonb default '{}') returns jsonb language sql as $$
  select jsonb_build_object('id', p_id, 'title', p_title, 'start_date', current_date + p_days, 'end_date', current_date + p_days, 'start_time', '14:00:00', 'end_time', '16:00:00',
    'class_id', 1, 'type_id', 1, 'cancelled', false, 'postponed', false, 'venue', 'Test Lake, Main Road, Town', 'results', false) || p_extra $$;
select is(svc_msr_read(pg_temp.t('svc-read'), jsonb_build_array(pg_temp.msr(8001, 'IOM Racing', 10)), true) ->> 'error', 'NOT_READ_FROM_MSR', 'nothing is read for a club that keeps its events here');
select throws_ok(format('insert into club_data_config (club_id, area, source) values (%L, ''officials'', ''msr'')', pg_temp.t('svc-read')), '23514', null, 'only events can come from mySailingResults');
insert into club_data_config (club_id, area, source) values (pg_temp.t('svc-read'), 'events', 'msr');
select is(svc_msr_read_clubs() @> jsonb_build_array(jsonb_build_object('club', pg_temp.t('svc-read'), 'msr_club_id', 780)), true, 'the club is on the list to read');
insert into kv values ('msr1', jsonb_build_array(pg_temp.msr(8001, 'IOM Racing', 10, '{"start_time":"00:00:00","end_time":"00:00:00"}'), pg_temp.msr(8002, 'Soling Scratch', 12, '{"class_id":11}'),
  pg_temp.msr(8003, 'Soling Scratch', -20, '{"class_id":11,"results":true}'), pg_temp.msr(8004, 'State GP', 30, '{"type_id":2}'), pg_temp.msr(8005, 'Bad date', 5, '{"start_date":"0000-00-00"}')));
select is(svc_msr_read(pg_temp.t('svc-read'), pg_temp.v('msr1'), true), '{"created":2,"updated":1,"unchanged":0,"rejected":1}'::jsonb, 'events are added or matched, and a bad one does not stop the rest');
select results_eq(format('select name, start_time, status, results_url from events where org_id = %L order by start_date', pg_temp.t('svc-read')),
  $$values ('Soling Scratch'::text, '14:00'::time, 'completed'::text, 'https://mysailingresults.com/results/8003'::text), ('IOM Racing, Race day 6', '11:00', 'sanctioned', null),
    ('Social Sailing', '11:00', 'sanctioned', null), ('Soling Scratch', '14:00', 'sanctioned', null)$$, 'loaded sessions keep their race day and time, regional events are left out');
select is((select results_url || ' ' || venue_name || ' ' || classes[1] from calendar_public where host_slug = 'svc-read' and results_url is not null), 'https://mysailingresults.com/results/8003 Test Lake SOL', 'visitors get the results link');
select is(svc_msr_read(pg_temp.t('svc-read'), pg_temp.v('msr1') - 4, true) ->> 'unchanged', '3', 'reading again changes nothing');
select is((select count(*)::int from sync_log where club_id = pg_temp.t('svc-read')), 1, 'and is not logged');
select is(svc_msr_read(pg_temp.t('svc-read'), '[]', true) ->> 'updated', '0', 'an empty list takes nothing off');
select is(svc_msr_read(pg_temp.t('svc-read'), jsonb_build_array(pg_temp.msr(8001, 'IOM Racing', 17, '{"start_time":"00:00:00","end_time":"00:00:00"}')), true) ->> 'updated', '2', 'one moves and one is gone');
select results_eq(format('select name, start_date, status from events where org_id = %L and start_date > current_date order by start_date', pg_temp.t('svc-read')),
  $$values ('Social Sailing'::text, current_date + 11, 'sanctioned'::text), ('Soling Scratch', current_date + 12, 'withdrawn'), ('IOM Racing, Race day 6', current_date + 17, 'sanctioned')$$, 'an event they never had stays');
select is(svc_msr_read(pg_temp.t('svc-read'), jsonb_build_array(pg_temp.msr(8001, 'IOM Racing', 17, '{"cancelled":true}'), pg_temp.msr(8002, 'Soling Scratch', 12, '{"class_id":11,"postponed":true}')), true) ->> 'updated', '2', 'cancelled and postponed follow');
select is((select array_agg(status order by start_date) from events where org_id = pg_temp.t('svc-read') and ext_id is distinct from 'season:Social Sailing' and start_date > current_date), array['postponed','withdrawn'], 'with the right status');
select is((select count(*)::int from msr_sync_queue where club_id = pg_temp.t('svc-read')), 0, 'and nothing is sent back');

-- ------------------------------------------------------------ invitations and new clubs
select pg_temp.login('adminA');
select grant_role('stranger@test.example', pg_temp.t('svc-a'), 'race_officer');
select grant_role('later@test.example', pg_temp.t('svc-a'), 'treasurer');
select is((select count(*)::int from org_access(pg_temp.t('svc-a')) where kind = 'invite'), 1, 'someone with no login yet shows as invited');
select is((select count(*)::int from org_access(pg_temp.t('svc-b'))), 0, 'another club''s access list is empty to me');
select pg_temp.logout();
select pg_temp.login('stranger');
select is((select role from my_roles()), 'race_officer', 'an existing login has the role at once');
select throws_ok(format('select grant_role(%L, %L, %L)', 'stranger@test.example', pg_temp.t('svc-a'), 'club_admin'), '42501', null, 'and cannot promote itself');
select pg_temp.logout();
select pg_temp.login('founder');
insert into kv values ('new', to_jsonb(apply_new_club(pg_temp.t('nsw'), 'Brand New RYC', 'BNRYC', 'New Lake')));
select throws_ok(format('select apply_new_club(%L, %L, %L, %L)', pg_temp.t('nsw'), 'brand new ryc', 'X', 'Y'), '22023', null, 'the same name twice is refused');
select throws_ok('select decide_new_club((select id from approvals), true)', '42501', null, 'the applicant cannot approve it');
select pg_temp.logout();
select is((select count(*)::int from clubs_public where name = 'Brand New RYC'), 0, 'a pending club is not public');
select pg_temp.login('nswU');
select lives_ok('select decide_new_club((select id from approvals where decision = ''submitted''), true, ''Welcome'')', 'the state approves');
select pg_temp.logout();
select is((select count(*)::int from clubs_public where name = 'Brand New RYC'), 1, 'now it is on the register');
select pg_temp.login('founder');
select is((select role from my_roles()), 'club_admin', 'and the applicant is its first admin');
select pg_temp.logout();

-- ------------------------------------------------------------ tickets
select pg_temp.login('adminA');
insert into kv values ('ref', to_jsonb(raise_ticket(pg_temp.t('svc-a'), 'content', 'normal', 'How do I add a venue', 'Cannot find it')));
select matches(pg_temp.v('ref') #>> '{}', '^NSW-[0-9]{4}-[0-9]{4}$', 'ticket reference');
select is((select assigned_org_id from tickets where subject = 'How do I add a venue'), pg_temp.t('nsw'), 'a club admin''s ticket goes to the state');
select pg_temp.logout();
select pg_temp.login('stranger');
select is((select count(*)::int from tickets), 0, 'others cannot see it');
select pg_temp.logout();
select pg_temp.login('nswU');
select reply_ticket((select id from tickets where subject = 'How do I add a venue'), 'Internal thought', true);
select escalate_ticket((select id from tickets where subject = 'How do I add a venue'), 'Needs a fix');
select is((select status from tickets where subject = 'How do I add a venue'), 'escalated', 'the state passes it up and can still read it');
select throws_ok('select reply_ticket((select id from tickets where subject = ''How do I add a venue''), ''x'')', '42501', null, 'but no longer handles it');
select pg_temp.logout();
select pg_temp.login('adminA');
select is((select count(*)::int from ticket_messages), 1, 'the raiser does not see internal notes');
select pg_temp.logout();

-- ------------------------------------------------------------ access recovery
update app_settings set value = '"send"' where key = 'email_mode'; update feature_flags set enabled = true where key = 'email';
select pg_temp.login('official');
select is(request_club_access(pg_temp.t('svc-b')), 'cooling_off', 'a listed official starts the 72 hours');
select is((select count(*)::int from my_roles()), 0, 'without access yet');
select pg_temp.logout();
select is(app.finish_access_requests(), 0, 'nothing happens early');
update access_requests set cooling_off_until = now() - interval '1 minute';
select is(app.finish_access_requests(), 1, 'after 72 hours');
select pg_temp.login('official');
select is((select role from my_roles()), 'club_admin', 'the official is club admin');
select pg_temp.logout();
select pg_temp.login('stranger');
select is(request_club_access(pg_temp.t('svc-b'), 'Please'), 'pending', 'with an admin in place, the admin decides');
select throws_ok('select decide_access_request((select id from access_requests where status = ''pending''), ''approve'')', '42501', null, 'not the requester');
select pg_temp.logout();
select pg_temp.login('official');
select decide_access_request((select id from access_requests where status = 'pending'), 'block', 'Unknown person');
select pg_temp.logout();
select is((select t2.assigned_org_id from access_requests a join tickets t2 on t2.id = a.ticket_id where a.status = 'blocked'), pg_temp.t('arya'), 'a blocked request goes to the system admin');
select * from finish();
rollback;
