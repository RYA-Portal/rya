-- Results that go on to mySailingResults: which, with what names and scores, and what each answer means.
begin;
create extension if not exists pgtap with schema extensions;
select no_plan();
create temp table t (k text primary key, id uuid default gen_random_uuid());
create function pg_temp.t(text) returns uuid language sql security definer as 'select id from pg_temp.t where k = $1';
grant select on t to authenticated, anon, service_role;
insert into t (k) values ('raceU'),('secU'),('sysU'),('ann'),('bob');
insert into auth.users (id, instance_id, aud, role, email, email_confirmed_at) select id, '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', lower(k) || '@test.example', now() from t where k like '%U';
insert into t select 'nsw', id from orgs where type = 'state' and slug = 'nsw'; insert into t select 'arya', id from orgs where type = 'national'; insert into t select code, id from classes where code in ('IOM','DF65');
with x as (insert into orgs (type, name, slug, state_id, status) values ('club','Up Club','up-club',pg_temp.t('nsw'),'active') returning id) insert into t select 'club', id from x;
delete from user_roles where org_id = pg_temp.t('arya');
insert into user_roles (auth_user_id, org_id, role) values (pg_temp.t('raceU'), pg_temp.t('club'), 'race_officer'), (pg_temp.t('secU'), pg_temp.t('club'), 'membership_secretary'), (pg_temp.t('sysU'), pg_temp.t('arya'), 'system_admin');
insert into people (id, given_name, family_name, dob, public_name_mode) values (pg_temp.t('ann'),'Ann','Able','1970-01-01',null), (pg_temp.t('bob'),'Bob','Baker','1980-01-01','hidden');
update club_msr_config set enabled = false;
insert into club_msr_config (club_id, enabled, msr_club_id, api_key_ref) values (pg_temp.t('club'), true, 888888, 'MSR_API_KEY_PORTAL');
update feature_flags set enabled = true where key = 'results' and scope_org_id = pg_temp.t('nsw');
create function pg_temp.e(n text) returns uuid language sql security definer as $$ select id from public.events where name = n $$;
create function pg_temp.day(n text, p_tier text default 'club', p_classes text[] default '{IOM}') returns uuid language plpgsql as $$
declare v uuid; begin
  insert into public.events (org_id, state_id, name, start_date, end_date, tier, status, class_ids) values (pg_temp.t('club'), pg_temp.t('nsw'), n, '2026-12-05', '2026-12-05', p_tier, 'sanctioned', (select array_agg(pg_temp.t(x)) from unnest(p_classes) x)) returning id into v;
  insert into public.msr_event_links (event_id, class_id, external_event_id, msr_event_id, msr_status, state) select v, pg_temp.t(x), v || x, 7000 + (select count(*) from public.msr_event_links), 'published', 'synced' from unnest(p_classes) x; return v;
end $$;
-- Five races, one of them abandoned, so there is a drop.
create function pg_temp.results(n text, p_entries jsonb default '[{"sail_no":"07","helm":"Ann Able"},{"sail_no":"21","helm":"Bob Baker"},{"sail_no":"3","helm":"Gus Guest","club":"Far Club","is_guest":true},{"sail_no":"4","helm":"Hal Hope","is_guest":true},{"sail_no":"5","helm":"Ida Ives","is_guest":true}]', p_format text default 'Scratch') returns uuid language plpgsql as $$
declare v uuid := app.save_results(pg_temp.e(n), jsonb_build_object('format_id', (select id from public.racing_formats where org_id is null and name = p_format), 'entries', p_entries, 'races', '[{"no":1,"results":[{"e":0,"place":1},{"e":1,"place":2},{"e":2,"place":3},{"e":4,"place":4},{"e":3,"code":"DNF"}]},{"no":2,"status":"abandoned"},{"no":3,"results":[{"e":1,"place":1},{"e":0,"place":2},{"e":2,"place":3},{"e":3,"place":4},{"e":4,"place":5}]},{"no":4,"results":[{"e":0,"place":1},{"e":1,"place":2},{"e":2,"place":3},{"e":4,"place":4},{"e":3,"code":"DUTY"}]},{"no":5,"results":[{"e":0,"place":5},{"e":1,"place":2},{"e":2,"place":3},{"e":3,"place":1},{"e":4,"place":4}]}]'::jsonb), 'typed'); begin
  update public.result_entries set person_id = case helm when 'Ann Able' then pg_temp.t('ann') when 'Bob Baker' then pg_temp.t('bob') end where set_id = v and helm in ('Ann Able','Bob Baker'); return v;
end $$;
create function pg_temp.answer(n text, p_http int, p_body jsonb default '{}') returns text language sql as $$ select svc_msr_upload_result(l.event_id, l.class_id, l.results_set_id, p_http, 'h' || p_http, p_body) from public.msr_event_links l where l.event_id = pg_temp.e(n) $$;
create function pg_temp.at(n text) returns text language sql as $$ select concat_ws(' ', results_state, results_error) from public.msr_event_links where event_id = pg_temp.e(n) $$;
create function pg_temp.names(p jsonb) returns text language sql as $$ select string_agg(e.name, ',' order by e.name) from jsonb_array_elements(p) x join public.events e on e.id = (x ->> 'event')::uuid $$;

select pg_temp.day('Up One'); select pg_temp.day('Up State', 'state'); select pg_temp.day('Up Draft');
select pg_temp.results('Up One') as one \gset
select app.publish_results(pg_temp.results('Up State')); select app.post_results(pg_temp.results('Up Draft'));
select is(svc_msr_upload_claim(), '[]', 'provisional results stay here, and State events are not ours to send');
select app.publish_results(:'one');
select svc_msr_upload_claim() as job \gset
select is(pg_temp.names(:'job'), 'Up One', 'a club''s published results go');
select is((:'job'::jsonb #> '{0,body}') - 'competitors' - 'event_id', '{"result_date":"2026-12-05","race_count":4}', 'races that did not count are left out');
select is(:'job'::jsonb #> '{0,body,competitors,0}', '{"position":1,"name":"Ann Able","sail_number":"07","country":"AUS","boat_design":"IOM","races":{"r1":1,"r2":2,"r3":1,"r4":5},"discarded_races":[4]}', 'with points, drops and the sail number as it is written');
select is((select string_agg(x ->> 'name' || ' ' || coalesce(x ->> 'race_codes', '-'), ', ' order by x ->> 'position') from jsonb_array_elements(:'job'::jsonb #> '{0,body,competitors}') x), 'Ann Able -, Name withheld -, H. Hope {"r1": "DNF", "r3": "RDGa"}, G. Guest -, I. Ives -', 'names as each person chose, and their codes');
select is(svc_msr_upload_claim(), '[]', 'one at a time');
select is(pg_temp.answer('Up One', 0), 'waiting', 'no answer'); select is(svc_msr_upload_claim(), '[]', 'it waits a while');
update msr_event_links set results_next_at = now() where results_state = 'waiting';
select ok((svc_msr_upload_claim() #>> '{0,look_first}')::boolean, 'then it looks first, because the results may have got through');
select is(pg_temp.answer('Up One', 200, '{"results_url":"/results/7000"}'), 'sent', 'sent');
select is((select results_url from msr_event_links where event_id = pg_temp.e('Up One')), 'https://mysailingresults.com/results/7000', 'with the address');
select is(pg_temp.answer('Up One', 200), 'ignored', 'an answer counts once');
update msr_event_links l set results_hash = md5((app.msr_results_body(l.results_set_id, l.class_id) -> 'body')::text) where event_id = pg_temp.e('Up One');
select is(app.recheck_msr_results(), 0, 'nothing has changed'); update people set public_name_mode = 'initial' where id = pg_temp.t('ann');
select is(app.recheck_msr_results(), 1, 'someone changed how their name shows');
select is(svc_msr_upload_claim() #>> '{0,body,competitors,0,name}', 'A. Able', 'so the table goes again');
select is(pg_temp.answer('Up One', 422, '{"error":"Bad scores"}'), 'needs_review', 'a refusal waits for someone'); select is(pg_temp.at('Up One'), 'needs_review Bad scores', 'and says why');
select is(svc_msr_upload_claim(), '[]', 'and is not tried again by itself');

create function pg_temp.as(k text, q text) returns text language plpgsql as $$
declare v text; begin
  perform set_config('request.jwt.claims', json_build_object('sub', pg_temp.t(k), 'role', 'authenticated', 'aal', 'aal2')::text, true); perform set_config('role', 'authenticated', true);
  begin execute q into v; exception when others then v := sqlstate || ' ' || sqlerrm; end;
  perform set_config('role', 'postgres', true); perform set_config('request.jwt.claims', '{}', true); return v;
end $$;
grant execute on all functions in schema pg_temp to authenticated;
select matches(pg_temp.as('secU', $$ select public.msr_results_again(pg_temp.e('Up One')) $$), '^42501', 'not everyone can send again');
select is(pg_temp.as('raceU', $$ select public.msr_results_again(pg_temp.e('Up One')) $$), '', 'the race people can');
select matches(pg_temp.as('raceU', 'select public.svc_msr_upload_claim()'), '^42501', 'the sending itself is for the server');
select is(jsonb_array_length(svc_msr_upload_claim()), 1, 'and it goes');
select is(pg_temp.answer('Up One', 401), 'waiting', 'a key that is refused'); select is((select key_status from club_msr_config where club_id = pg_temp.t('club')), 'rejected', 'stops everything');
select is((select string_agg(recipient, ',') from email_outbox where code = 'MSR_KEY_REJECTED' and recipient like '%@test.example'), 'sysu@test.example', 'and tells the system admin'); select is(svc_msr_upload_claim(), '[]', 'until it is replaced');
update club_msr_config set key_status = 'missing' where club_id = pg_temp.t('club'); select is(jsonb_array_length(svc_msr_upload_claim()), 1, 'then it goes on by itself'); select pg_temp.answer('Up One', 200);

select pg_temp.day('Up Mixed', 'club', '{IOM,DF65}'); select app.publish_results(pg_temp.results('Up Mixed', '[{"sail_no":"1","helm":"Ann Able","class":"IOM"},{"sail_no":"2","helm":"Kim Keel","class":"DF65"},{"sail_no":"3","helm":"Gus Guest","class":"IOM"},{"sail_no":"4","helm":"Hal Hope","class":"IOM"},{"sail_no":"5","helm":"Ida Ives","class":"IOM"}]'));
select svc_msr_upload_claim() as mixed \gset
select is((select string_agg((x ->> 'position') || ' ' || (x ->> 'sail_number') || ' ' || (x #>> '{races,r1}'), ', ' order by (x ->> 'position')::int) from jsonb_array_elements(:'mixed'::jsonb #> '{0,body,competitors}') x where jsonb_array_length(:'mixed'::jsonb) = 1), '1 1 1, 2 3 2, 3 4 5, 4 5 3', 'with other classes in the races, a class is scored on its own');
select is((select results_error from msr_event_links where event_id = pg_temp.e('Up Mixed') and class_id = pg_temp.t('DF65')), 'mySailingResults needs at least 2 boats', 'a class with one boat cannot go');
select pg_temp.day('Up High'); select app.publish_results(pg_temp.results('Up High', p_format => 'Pursuit')); select svc_msr_upload_claim();
select matches(pg_temp.at('Up High'), '^needs_review mySailingResults takes low point', 'nor can high point');
select pg_temp.day('Up Elsewhere'); select app.publish_results(pg_temp.results('Up Elsewhere')); insert into club_data_config (club_id, area, source) values (pg_temp.t('club'), 'events', 'feed') on conflict (club_id, area) do update set source = 'feed';
select is(svc_msr_upload_claim(), '[]', 'a club whose own system sends its events sends its results too');
select * from finish();
rollback;
