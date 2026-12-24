-- Series standings with race days whose results stay on mySailingResults. They are scored like any others, and nothing is kept.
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
select pg_temp.event('day1', 'IOM Scratch', 9, 'IOM', 'msr'); select pg_temp.event('day2', 'iom scratch', 8, 'IOM', 'msr'); select pg_temp.event('class', 'IOM Scratch', 7, 'DF65', 'msr'); select pg_temp.event('typed', 'IOM Scratch', 6, 'IOM', 'portal'); select pg_temp.event('name', 'Christmas Cup', 5, 'IOM', 'msr');
with x as (insert into series (org_id, season_id, club_series_id, name, slug, format_id, min_races, restrictions) select pg_temp.t('club'), pg_temp.t('season'), pg_temp.t('slot'), 'IOM Championship', 'iom-championship', id, 1, jsonb_build_object('members_only', true, 'class_ids', jsonb_build_array(pg_temp.t('IOM'))) from racing_formats where org_id is null and name = 'Scratch' returning id) insert into t select 'series', id from x;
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
create function pg_temp.preview(k text, p_days jsonb) returns jsonb language plpgsql as $$ declare v text := pg_temp.as(k, format('select public.series_preview(%L, %L)', pg_temp.t('series'), p_days)); begin return case when v like '{%' then v::jsonb else to_jsonb(v) end; end $$;
create function pg_temp.lines(p jsonb) returns text language sql as $$ select string_agg((l ->> 'rank') || ' ' || split_part(l ->> 'helm', ' ', 1) || ' ' || (l ->> 'nett')::float, ', ' order by (l ->> 'rank')::int, l ->> 'helm') from jsonb_array_elements(p -> 'lines') l $$;

select is((select string_agg(x.k, ' ' order by d.n) from app.series_days(pg_temp.t('series')) d join t x on x.id = d.event_id), 'day1 day2', 'days read from there join the slot with their name and class');
select is(pg_temp.as('raceU', $$ select (x ->> 'url') || coalesce(x ->> 'status', ' none') from jsonb_array_elements(public.series_table(pg_temp.t('series')) -> 'days') x limit 1 $$), 'https://mysailingresults.com/results/9 none', 'the Portal is told where the results of a day are');
create temp table kept as select (select count(*) from result_sets) as sets, (select count(*) from result_entries) as entries, (select count(*) from series_standings) as standings, (select count(*) from audit_log) as log, (select count(*) from email_outbox) as mails;
select jsonb_build_array(pg_temp.day('day1', array['Ann Bob Cat Dan','Bob Ann Cat Dan']), pg_temp.day('day2', array['Ann Bob Cat Dan Eve'])) as days \gset
select is(pg_temp.lines(pg_temp.preview('raceU', :'days')), '1 Ann 4, 2 Bob 5, 3 Cat 9, 4 Dan 12, 5 Eve 15', 'the days are scored and added up: Eve missed two races of four boats');
select is(pg_temp.preview('raceU', :'days') -> 'members_known', 'false', 'with no members in the Portal, everyone counts, and the screen can say so');
select is((select array[(select count(*) from result_sets), (select count(*) from result_entries), (select count(*) from series_standings), (select count(*) from audit_log), (select count(*) from email_outbox)]), (select array[sets, entries, standings, log, mails] from kept), 'and nothing is kept: no results, names, standings, log or email');
select is(pg_temp.preview('raceU', jsonb_build_array(pg_temp.day('name', array['Ann Bob Cat Dan']))) -> 'lines', '[]', 'an event outside the series is not counted');
select matches(pg_temp.preview('raceU', jsonb_build_array(pg_temp.day('day1', array['Ann Bob Cat Dan']), jsonb_build_object('event', pg_temp.t('day2'), 'entries', '[{"helm":"Ann","sail_no":"1"}]'::jsonb, 'races', '[{"no":1,"results":[{"e":0,"code":"ODD"}]}]'::jsonb))::jsonb) ->> 'failed', 'the code ODD is not known', 'a day that cannot be read is named');
select is(pg_temp.lines(pg_temp.preview('raceU', jsonb_build_array(pg_temp.day('day1', array['Ann Bob Cat Dan']), jsonb_build_object('event', pg_temp.t('day2'))))), '1 Ann 1, 2 Bob 2, 3 Cat 3, 4 Dan 4', 'and the others still count');
select matches(pg_temp.preview('otherU', :'days') #>> '{}', '^42501', 'another club cannot open it');
select matches(pg_temp.preview('raceU', '{}') #>> '{}', '^22023', 'only a list of days');

insert into people (id, given_name, family_name, dob) values (pg_temp.t('Ann'), 'Ann', 'Away', '1970-01-01'); insert into state_members (person_id, state_id, parent_club_id) values (pg_temp.t('Ann'), pg_temp.t('nsw'), pg_temp.t('club'));
insert into memberships (state_member_id, club_id, season_id, state_id, status) select id, pg_temp.t('club'), pg_temp.t('season'), pg_temp.t('nsw'), 'active' from state_members where person_id = pg_temp.t('Ann');
select is((select string_agg(distinct x ->> 'why', ', ') from jsonb_array_elements(pg_temp.preview('raceU', :'days') -> 'left_out') x), 'Not a member of the club this season', 'once there are members, a series for members is theirs only');
select app.save_results(pg_temp.t('day1'), pg_temp.day('day1', array['Dan Cat Bob Ann']), 'typed') as own \gset
update result_sets set status = 'provisional' where id = :'own'; update series set restrictions = '{}' where id = pg_temp.t('series'); select app.score_series(pg_temp.t('series'));
select is(pg_temp.lines(pg_temp.preview('raceU', :'days')), '1 Ann 5, 2 Dan 5, 3 Bob 5, 4 Cat 5, 5 Eve 10', 'results in the Portal are used for a day that has them. More wins, then the latest race, settles a tie');
select * from finish();
rollback;
