-- Recording races at the water's edge: who can, several scorers at once, and what is posted.
begin;
create extension if not exists pgtap with schema extensions;
select no_plan();
create temp table t (k text primary key, id uuid default gen_random_uuid());
create function pg_temp.t(text) returns uuid language sql security definer as 'select id from pg_temp.t where k = $1';
grant select on t to authenticated, anon;
insert into t (k) values ('raceU'),('annU'),('otherU'),('ann'),('day'),('far'),('state');
insert into auth.users (id, instance_id, aud, role, email, email_confirmed_at) select id, '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', lower(k) || '@test.example', now() from t where k like '%U';
insert into t select 'nsw', id from orgs where slug = 'nsw'; insert into t select 'IOM', id from classes where code = 'IOM'; insert into t select 'season', id from seasons where org_id = pg_temp.t('nsw') and label = '2026-27'; insert into t select 'handicap', id from racing_formats where org_id is null and name = 'Handicap';
with x as (insert into orgs (type, name, slug, state_id, status) values ('club','Lake Club','lake-club',pg_temp.t('nsw'),'active') returning id) insert into t select 'club', id from x;
insert into user_roles (auth_user_id, org_id, role) values (pg_temp.t('raceU'), pg_temp.t('club'), 'race_officer');
insert into people (id, given_name, family_name, auth_user_id) values (pg_temp.t('ann'), 'Ann', 'Able', pg_temp.t('annU'));
insert into state_members (person_id, state_id, parent_club_id) values (pg_temp.t('ann'), pg_temp.t('nsw'), pg_temp.t('club'));
insert into memberships (state_member_id, club_id, season_id, state_id, status) select sm.id, pg_temp.t('club'), pg_temp.t('season'), pg_temp.t('nsw'), 'active' from state_members sm where sm.person_id = pg_temp.t('ann');
insert into events (id, org_id, state_id, name, start_date, end_date, tier, status, class_ids) select pg_temp.t(k), pg_temp.t('club'), pg_temp.t('nsw'), n, d, d, x, 'sanctioned', array[pg_temp.t('IOM')] from (values ('day','Lake Day',(now() at time zone 'Australia/Sydney')::date,'club'), ('far','Far Day',current_date + 30,'club')) v(k, n, d, x);
create function pg_temp.as(k text, q text) returns text language plpgsql as $$
declare v text; begin
  perform set_config('request.jwt.claims', json_build_object('sub', pg_temp.t(k), 'role', 'authenticated', 'aal', 'aal2')::text, true); perform set_config('role', 'authenticated', true);
  begin execute q into v; exception when others then v := sqlstate || ' ' || sqlerrm; end;
  perform set_config('role', 'postgres', true); perform set_config('request.jwt.claims', '{}', true); return v;
end $$;
create function pg_temp.n(p_helm text) returns uuid language sql security definer as $$ select n.id from public.result_entries n join public.result_sets s on s.id = n.set_id where s.event_id = pg_temp.t('day') and s.status = 'draft' and n.helm = p_helm $$;
-- order: helms over the line. codes: helm => code.
create function pg_temp.race(p_order text[], p_codes jsonb default '{}', p_more jsonb default '{}') returns jsonb language sql security definer as $$
  select jsonb_build_object('results', coalesce((select jsonb_agg(jsonb_build_object('entry', pg_temp.n(h), 'place', i)) from unnest(p_order) with ordinality u(h, i)), '[]') || coalesce((select jsonb_agg(jsonb_build_object('entry', pg_temp.n(k), 'code', v)) from jsonb_each_text(p_codes) u(k, v)), '[]')) || p_more $$;
create function pg_temp.save(k text, p_no int, p_version int, p jsonb) returns text language plpgsql as $$
declare v text := pg_temp.as(k, format('select public.race_day_save(pg_temp.t(''day''), %s, %s, %L)', p_no, p_version, p)); begin
  return case when v ~ '^\{' then case when v::jsonb ? 'stale' then 'stale' else 'saved' end else v end; end $$;
create function pg_temp.draft() returns text language sql security definer as $$ select string_agg(n.helm || ' ' || coalesce(n.nett::float::text, '-'), ', ' order by n.rank, n.helm) from public.result_entries n join public.result_sets s on s.id = n.set_id where s.event_id = pg_temp.t('day') and s.status = 'draft' $$;
create function pg_temp.enter(k text, p text, p_event text default 'day') returns text language plpgsql as $$
declare v text := pg_temp.as(k, format('select public.race_day_entries(pg_temp.t(%L), %L, pg_temp.t(''handicap''))', p_event, p)); begin return case when v ~ '^\{' then 'saved' else v end; end $$;
grant execute on all functions in schema pg_temp to authenticated;
create temp table four as select '[{"sail_no":"1","helm":"Ann Able"},{"sail_no":"2","helm":"Bob Baker"},{"sail_no":"3","helm":"Cat Cole"},{"sail_no":"4","helm":"Dan Dee"}]'::text as v;

update feature_flags set enabled = false where key = 'results';
select is(pg_temp.enter('raceU', (select v from four)), '22023 Results are not open in this State yet', 'closed until the State opens them');
update feature_flags set enabled = true where key = 'results' and scope_org_id = pg_temp.t('nsw');
select is(pg_temp.as('raceU', 'select string_agg(x ->> ''name'', '','') from jsonb_array_elements(public.race_days()) x'), 'Lake Day', 'the list has this week''s days');
select is(pg_temp.enter('raceU', (select v from four), 'far'), '22023 This event is more than a week away', 'and no others open');
select matches(pg_temp.enter('annU', (select v from four)), '^42501', 'a sailor does not choose the boats');
select is(pg_temp.save('raceU', 1, 0, '{"results":[]}'), '22023 Choose the boats first', 'boats come first');
select is(pg_temp.enter('raceU', (select v from four)), 'saved', 'the race officer chooses them');
select is((select count(person_id) from result_entries where set_id = app.race_day_draft(pg_temp.t('day'))), 1::bigint, 'a member is found by name');
select is(pg_temp.enter('raceU', '[{"sail_no":"1","helm":"X Y"},{"sail_no":"2"}]'), '22023 Each boat needs a helm and a sail number', 'each line is a boat');
select is(pg_temp.draft(), 'Ann Able -, Bob Baker -, Cat Cole -, Dan Dee -', 'and a refused list changes nothing');

-- ------------------------------------------------------------ races
select is(pg_temp.save('raceU', 1, 0, pg_temp.race('{Ann Able,Bob Baker,Cat Cole}', '{"Dan Dee":"DNF"}')), 'saved', 'a race');
select is(pg_temp.draft(), 'Ann Able 1, Bob Baker 2, Cat Cole 3, Dan Dee 5', 'is scored at once');
select is(pg_temp.save('raceU', 1, 0, pg_temp.race('{Ann Able,Bob Baker,Cat Cole}', '{"Dan Dee":"DNF"}')), 'saved', 'the same again, after a lost answer, counts once');
select is(pg_temp.save('annU', 1, 0, pg_temp.race('{Bob Baker,Ann Able,Cat Cole}', '{"Dan Dee":"DNF"}')), 'stale', 'another order from another phone does not win');
select is(pg_temp.draft(), 'Ann Able 1, Bob Baker 2, Cat Cole 3, Dan Dee 5', 'and changes nothing');
select is(pg_temp.save('annU', 2, 0, pg_temp.race('{Bob Baker,Ann Able,Cat Cole,Dan Dee}')), 'saved', 'someone who sails today can record a race');
select is(pg_temp.save('annU', 4, 0, pg_temp.race('{Bob Baker}')), 'stale', 'in order');
select is(pg_temp.save('annU', 3, 0, pg_temp.race('{Bob Baker}', '{"Ann Able":"RDG"}')), '22023 The code RDG is not one you can give here', 'but not give redress');
select matches(pg_temp.save('otherU', 3, 0, pg_temp.race('{Bob Baker}')), '^42501', 'nobody else can');
select matches(pg_temp.as('otherU', 'select public.race_day(pg_temp.t(''day''))::text'), '^42501', 'or look');
select is(pg_temp.save('raceU', 3, 0, pg_temp.race('{Bob Baker,Bob Baker}')), '22023 A boat is in this race twice', 'a boat is there once');
select is(pg_temp.save('raceU', 3, 0, pg_temp.race('{Bob Baker}', '{"Ann Able":"DUTY","Cat Cole":"DUTY"}')), '22023 A race has one race officer', 'and one boat has the duty');
select is(pg_temp.save('raceU', 1, 1, pg_temp.race('{Dan Dee,Bob Baker,Cat Cole}', '{"Ann Able":"DNF"}')), 'saved', 'a race can be changed');
select is(pg_temp.save('raceU', 1, 0, pg_temp.race('{Cat Cole,Dan Dee,Ann Able,Bob Baker}', '{}', '{"insert":true}')), 'saved', 'or put in between');
select is(pg_temp.save('raceU', 1, 0, pg_temp.race('{Cat Cole,Dan Dee,Ann Able,Bob Baker}', '{}', '{"insert":true}')), 'saved', 'sent again after a lost answer, it goes in once');
select is((select string_agg(race_no || ':' || version, ' ' order by race_no) from races where set_id = app.race_day_draft(pg_temp.t('day'))), '1:1 2:3 3:2', 'and the others move up');
select matches(pg_temp.as('annU', 'select public.race_day_delete(pg_temp.t(''day''), 1, 1)::text'), '^42501', 'a sailor cannot delete one');
select ok(pg_temp.as('raceU', 'select public.race_day_delete(pg_temp.t(''day''), 1, 9)::text')::jsonb ? 'stale', 'nor the race officer, when it has changed');
select ok(not pg_temp.as('raceU', 'select public.race_day_delete(pg_temp.t(''day''), 1, 1)::text')::jsonb ? 'stale', 'otherwise they can');
select is((select string_agg(race_no::text, ' ' order by race_no) from races where set_id = app.race_day_draft(pg_temp.t('day'))), '1 2', 'and the others move down');
select is(pg_temp.save('raceU', 3, 0, '{"status":"abandoned","results":[]}'), 'saved', 'an abandoned race keeps its number');
select is((select string_agg(n.helm || ' ' || t.offset_after::float, ', ' order by t.offset_after desc, n.helm) from results t join races c on c.id = t.race_id join result_entries n on n.id = t.entry_id where c.set_id = app.race_day_draft(pg_temp.t('day')) and c.race_no = 2), 'Bob Baker 10, Ann Able 5, Cat Cole -5, Dan Dee -10', 'start times carry on from race to race');

-- ------------------------------------------------------------ the boats, later
select matches(pg_temp.enter('raceU', '[]'), '^22023 .* has a result today, so stays in the list', 'a boat that raced stays');
select is(pg_temp.enter('raceU', (select jsonb_agg(jsonb_build_object('id', n.id, 'helm', n.helm, 'sail_no', case when n.helm = 'Bob Baker' then '22' else n.sail_no end))::text from result_entries n where n.set_id = app.race_day_draft(pg_temp.t('day')))), 'saved', 'a helm can change boats');
select is((select sail_no from result_entries where id = pg_temp.n('Bob Baker')), '22', 'and keeps their line');
create function pg_temp.all_and(p text) returns text language sql security definer as $$ select (jsonb_agg(jsonb_build_object('id', n.id, 'helm', n.helm, 'sail_no', n.sail_no)) || p::jsonb)::text from public.result_entries n where n.set_id = app.race_day_draft(pg_temp.t('day')) $$;
select is(pg_temp.enter('raceU', pg_temp.all_and('[{"helm":"Eve Ellis","sail_no":"5"}]')), 'saved', 'a late boat can join after race 3');
select is(pg_temp.save('raceU', 4, 0, pg_temp.race('{Ann Able,Eve Ellis,Bob Baker,Cat Cole,Dan Dee}')), 'saved', 'race 4');
select is(pg_temp.enter('raceU', pg_temp.all_and('[{"helm":"Fay Fox","sail_no":"6"}]')), '22023 Entries close when race 4 starts. Not added: Fay Fox', 'and not after race 4');

-- ------------------------------------------------------------ posting
select is((select count(*)::int from results_public where event_id = pg_temp.t('day')), 0, 'nothing is public yet');
select matches(pg_temp.as('annU', 'select public.race_day_post(pg_temp.t(''day''))::text'), '^42501', 'a sailor cannot post');
select is(pg_temp.as('raceU', 'select public.race_day_post(pg_temp.t(''day''), ''Light wind'') -> ''live'' ->> ''status'''), 'provisional', 'the race officer can');
select is((select report from results_public where event_id = pg_temp.t('day')), 'Light wind', 'with a report');
select is(pg_temp.save('raceU', 5, 0, '{"results":[]}'), '22023 Choose the boats first', 'then it is closed');
select is(pg_temp.enter('raceU', '[]'), '22023 These results are posted. Open them again to go on', 'and says how to go on');
select is((select (pg_temp.as('raceU', 'select public.race_day_reopen(pg_temp.t(''day''))::text')::jsonb -> 'races') is not null), true, 'it can be opened again');
select is((select string_agg(helm || nett::text, ',' order by helm) from result_entries where set_id = app.race_day_draft(pg_temp.t('day'))), (select string_agg(n.helm || n.nett::text, ',' order by n.helm) from result_entries n join result_sets s on s.id = n.set_id where s.event_id = pg_temp.t('day') and s.status = 'provisional'), 'with the same scores');
select is((select version from results_public where event_id = pg_temp.t('day')), 1, 'while the public sees the first');
update club_data_config set source = 'feed' where club_id = pg_temp.t('club') and area = 'results'; insert into club_data_config (club_id, area, source) values (pg_temp.t('club'), 'results', 'feed') on conflict do nothing;
select matches(pg_temp.enter('raceU', '[]'), 'come from its own system', 'a club with its own system records there');
select is((select string_agg((select string_agg(app.offset_step(f.specs -> 0 -> 'config', i, n)::float::text, ' ' order by i) from generate_series(1, n) i), ' | ' order by n) from racing_formats f, unnest('{3,4,6,8,14}'::int[]) n where f.org_id is null and f.name = 'Handicap'),
  '0 0 0 | 10 5 -5 -10 | 10 5 0 0 -5 -10 | 15 10 5 0 0 -5 -10 -15 | 20 15 10 5 0 0 0 0 0 0 -5 -10 -15 -20', 'the start steps the race day page also works out (tests/unit.test.mjs)');
select matches(pg_temp.as('raceU', 'select count(*)::text from public.race_day_people'), '^42501', 'who is recording is not a table anyone reads');
select * from finish();
rollback;
