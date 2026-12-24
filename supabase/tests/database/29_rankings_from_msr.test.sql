-- Club rankings with race days whose results stay on mySailingResults. Everyone counts until the club has members in the Portal, and nothing is kept.
begin;
create extension if not exists pgtap with schema extensions;
select no_plan();
create temp table t (k text primary key, id uuid default gen_random_uuid());
create function pg_temp.t(text) returns uuid language sql security definer as 'select id from pg_temp.t where k = $1';
insert into t (k) values ('raceU'),('otherU'),('Ann');
insert into auth.users (id, instance_id, aud, role, email, email_confirmed_at) select id, '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', lower(k) || '@test.example', now() from t where k like '%U';
insert into t select 'nsw', id from orgs where type = 'state' and slug = 'nsw'; insert into t select code, id from classes where code in ('IOM','DF65'); insert into t select 'season', id from seasons where org_id = pg_temp.t('nsw') and current_date between start_date and end_date;
with x as (insert into orgs (type, name, slug, state_id, status) values ('club','Away Club','away-club',pg_temp.t('nsw'),'active') returning id) insert into t select 'club', id from x;
with x as (insert into orgs (type, name, slug, state_id, status) values ('club','Away Other','away-other',pg_temp.t('nsw'),'active') returning id) insert into t select 'other', id from x;
insert into user_roles (auth_user_id, org_id, role) values (pg_temp.t('raceU'), pg_temp.t('club'), 'race_officer'), (pg_temp.t('otherU'), pg_temp.t('other'), 'club_admin');
insert into club_schedules (club_id, name, weekday, week_of_month, months, time_slots) values (pg_temp.t('club'), 'Racing', 6, '{1}', '{8,9}', '[{"start":"11:00","end":"13:00"}]');
with x as (insert into club_series (club_id, schedule_id, name, class_id, scoring, week_of_month, slot_start) select pg_temp.t('club'), id, 'IOM Scratch', pg_temp.t('IOM'), 'scratch', '{1}', '11:00' from club_schedules where club_id = pg_temp.t('club') returning id) insert into t select 'slot', id from x;
create function pg_temp.event(k text, p_name text, p_ago int, p_class text, p_source text) returns void language sql as $$
  with x as (insert into public.events (org_id, state_id, name, start_date, end_date, tier, status, class_ids, source, results_url) values (pg_temp.t('club'), pg_temp.t('nsw'), p_name, current_date - p_ago, current_date - p_ago, 'club', 'completed', array[pg_temp.t(p_class)], p_source, 'https://mysailingresults.com/results/' || p_ago) returning id) insert into t select k, id from x $$;
select pg_temp.event('late', 'IOM Scratch', 1, 'IOM', 'msr'); select pg_temp.event('hcp', 'IOM Handicap', 4, 'IOM', 'msr'); select pg_temp.event('day1', 'IOM Scratch', 9, 'IOM', 'msr'); select pg_temp.event('day2', 'iom scratch', 8, 'IOM', 'msr'); select pg_temp.event('class', 'IOM Scratch', 7, 'DF65', 'msr'); select pg_temp.event('typed', 'IOM Scratch', 6, 'IOM', 'portal'); select pg_temp.event('name', 'Christmas Cup', 5, 'IOM', 'msr');
insert into org_classes (org_id, class_id) values (pg_temp.t('club'), pg_temp.t('IOM')); insert into ranking_rules (org_id, level, best_n) values (pg_temp.t('club'), 'club', 2);
grant select on t to authenticated; grant execute on all functions in schema pg_temp to authenticated;
create function pg_temp.as(k text, q text) returns text language plpgsql as $$
declare v text; begin
  perform set_config('request.jwt.claims', json_build_object('sub', pg_temp.t(k), 'role', 'authenticated', 'aal', 'aal2')::text, true); perform set_config('role', 'authenticated', true);
  begin execute q into v; exception when others then v := sqlstate || ' ' || sqlerrm; end;
  perform set_config('role', 'postgres', true); perform set_config('request.jwt.claims', '{}', true); return v;
end $$;
-- Each race is a list of helms in the order they finished.
create function pg_temp.day(k text, p_races text[]) returns jsonb language sql as $$
  with h as (select helm, row_number() over (order by helm) - 1 as e from (select distinct unnest(string_to_array(r, ' ')) as helm from unnest(p_races) r) x)
  select jsonb_build_object('event', pg_temp.t(k), 'entries', (select jsonb_agg(jsonb_build_object('helm', helm || ' Away', 'sail_no', e + 1) order by e) from h),
    'races', (select jsonb_agg(jsonb_build_object('no', n, 'results', (select jsonb_agg(jsonb_build_object('e', h.e, 'place', i)) from unnest(string_to_array(r, ' ')) with ordinality u(helm, i) join h using (helm))) order by n) from unnest(p_races) with ordinality z(r, n))) $$;
create function pg_temp.preview(k text, p_days jsonb) returns jsonb language plpgsql as $$ declare v text := pg_temp.as(k, format('select public.ranking_preview(%L, %L, %L)', pg_temp.t('club'), pg_temp.t('IOM'), p_days)); begin return case when v like '{%' then v::jsonb else to_jsonb(v) end; end $$;
create function pg_temp.lines(p jsonb) returns text language sql as $$ select string_agg((l ->> 'rank') || ' ' || split_part(l ->> 'helm', ' ', 1) || ' ' || (l ->> 'total')::float, ', ' order by (l ->> 'rank')::int, l ->> 'helm') from jsonb_array_elements(p -> 'lines') l $$;

select is(pg_temp.as('raceU', $$ select string_agg(x ->> 'url', ' ') from jsonb_array_elements(public.ranking_list(pg_temp.t('club')) #> '{rankings,0,away}') x $$), 'https://mysailingresults.com/results/9 https://mysailingresults.com/results/8 https://mysailingresults.com/results/6 https://mysailingresults.com/results/5 https://mysailingresults.com/results/4 https://mysailingresults.com/results/1', 'the Portal is told which days of the class are there, and not those of another class');
select is(app.ranking_away(pg_temp.t('club'), pg_temp.t('DF65')), '[]', 'a class the club does not rank has none');
create temp table kept as select array[(select count(*) from result_sets), (select count(*) from result_entries), (select count(*) from people), (select count(*) from state_members), (select count(*) from memberships), (select count(*) from ranking_snapshots), (select count(*) from audit_log), (select count(*) from email_outbox)] as n;
select jsonb_build_array(pg_temp.day('day1', array['Ann Bob Cat Dan','Bob Ann Cat Dan']), pg_temp.day('day2', array['Bob Ann Cat Dan Eve']), pg_temp.day('hcp', array['Dan Cat Bob Ann']), pg_temp.day('late', array['Dan Cat Bob Ann'])) as days \gset
select is(pg_temp.lines(pg_temp.preview('raceU', :'days')), '1 Bob 2, 2 Ann 3, 3 Cat 6, 4 Dan 8, 5 Eve 11', 'the best two scratch races of each helm. A missing score is one more than those ranked. Handicap races, and a day that is not final yet, do not count');
select is(pg_temp.preview('raceU', :'days') -> 'members_known', 'false', 'with no members in the Portal everyone counts, and the screen can say so');
select is((select string_agg((x ->> 'name') || ': ' || coalesce(x ->> 'note', 'yes'), ', ') from jsonb_array_elements(pg_temp.preview('raceU', :'days') -> 'events') x), 'IOM Scratch: yes, iom scratch: yes, IOM Handicap: No scratch races that count', 'and it says which days count');
select is((select array[(select count(*) from result_sets), (select count(*) from result_entries), (select count(*) from people), (select count(*) from state_members), (select count(*) from memberships), (select count(*) from ranking_snapshots), (select count(*) from audit_log), (select count(*) from email_outbox)]), (select n from kept), 'nothing is kept: no results, people, members, ranking, log or email');
select matches(pg_temp.preview('raceU', jsonb_build_array(jsonb_build_object('event', pg_temp.t('day1')))) ->> 'failed', 'cannot be read', 'a day that cannot be read is named');
select matches(pg_temp.preview('otherU', :'days') #>> '{}', '^42501', 'another club cannot open it');
select matches(pg_temp.preview('raceU', '{}') #>> '{}', '^22023', 'only a list of days');

insert into people (id, given_name, family_name, dob) values (pg_temp.t('Ann'), 'Ann', 'Away', '1970-01-01'); insert into state_members (person_id, state_id, parent_club_id) values (pg_temp.t('Ann'), pg_temp.t('nsw'), pg_temp.t('club'));
insert into memberships (state_member_id, club_id, season_id, state_id, status) select id, pg_temp.t('club'), pg_temp.t('season'), pg_temp.t('nsw'), 'active' from state_members where person_id = pg_temp.t('Ann');
select is(pg_temp.lines(pg_temp.preview('raceU', :'days')), '1 Ann 3', 'once there are members, the ranking is theirs only');
select is((select string_agg(distinct x ->> 'why', ', ') from jsonb_array_elements(pg_temp.preview('raceU', :'days') -> 'out') x), 'Not matched to a member', 'and the others are named with the reason');
select * from finish();
rollback;
