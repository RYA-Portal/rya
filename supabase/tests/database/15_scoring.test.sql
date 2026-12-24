-- How races and series are scored. Every expected number here was worked out by hand from the rules in series-scoring.md.
begin;
create extension if not exists pgtap with schema extensions;
select no_plan();
create temp table t (k text primary key, id uuid);
create function pg_temp.t(text) returns uuid language sql as 'select id from pg_temp.t where k = $1';
insert into t select 'nsw', id from orgs where type = 'state' and slug = 'nsw';
insert into t select code, id from classes where code in ('IOM','DF65');
with x as (insert into orgs (type, name, slug, state_id, status) values ('club','Score Club','score-club',pg_temp.t('nsw'),'active') returning id) insert into t select 'club', id from x;
with x as (insert into seasons (org_id, label, start_date, end_date) values (pg_temp.t('nsw'), '2030-31', '2030-07-01', '2031-06-30') returning id) insert into t select 'season', id from x;
insert into t select name, id from racing_formats where org_id is null;

-- A race day. p: {"boats":["A","B"],"races":[{"p":["A","B"],"dns":["C"],...}]}. Boats are named by their sail number.
create function pg_temp.day(p_name text, p_date date, p_format jsonb, p jsonb, p_series uuid default null, p_class text default 'IOM') returns uuid language plpgsql as $$
declare v_event uuid; v_set uuid; v_race uuid; r record; c record; b text;
begin
  insert into public.events (org_id, state_id, name, start_date, end_date, tier, class_ids, series_id) values (pg_temp.t('club'), pg_temp.t('nsw'), p_name, p_date, p_date, 'club', array[pg_temp.t(p_class)], p_series) returning id into v_event;
  insert into public.result_sets (event_id, version, status, format) values (v_event, 1, 'provisional', p_format) returning id into v_set;
  for b in select * from jsonb_array_elements_text(p -> 'boats') loop
    insert into public.result_entries (set_id, sail_no, helm, class_id, start_offset) values (v_set, b, 'Helm ' || b, pg_temp.t(p_class), app.start_offset(v_event, 'n:helm ' || lower(b), pg_temp.t(p_class)));
  end loop;
  for r in select x, i from jsonb_array_elements(p -> 'races') with ordinality u(x, i) loop
    insert into public.races (set_id, race_no, type, weight, status) values (v_set, r.i, app.race_spec(p_format -> 'specs', r.i::int) ->> 'type', coalesce((app.race_spec(p_format -> 'specs', r.i::int) ->> 'weight')::numeric, 1), coalesce(r.x ->> 'status', 'sailed')) returning id into v_race;
    for c in select upper(k) as k, y, j from jsonb_each(r.x - 'status') e(k, v), jsonb_array_elements_text(v) with ordinality w(y, j) loop
      insert into public.results (race_id, entry_id, place, code) select v_race, e.id, case when c.k = 'P' then c.j end, nullif(c.k, 'P') from public.result_entries e where e.set_id = v_set and e.sail_no = c.y
      on conflict (race_id, entry_id) do update set place = coalesce(public.results.place, excluded.place), code = coalesce(public.results.code, excluded.code);
    end loop;
  end loop;
  perform app.score_set(v_set); return v_set;
end $$;
create function pg_temp.f(p_name text, p_more jsonb default '{}') returns jsonb language sql as $$ select app.format_json(pg_temp.t(p_name)) || p_more $$;
-- "A 1:3/2" is rank 1, gross 3, nett 2.
create function pg_temp.table_of(p_set uuid) returns text language sql as $$ select string_agg(sail_no || ' ' || coalesce(rank::text, '-') || ':' || coalesce(gross::text, '-') || '/' || coalesce(nett::text, '-'), ', ' order by rank, sail_no) from (select sail_no, rank, trim_scale(gross) as gross, trim_scale(nett) as nett from public.result_entries where set_id = p_set) x $$;
create function pg_temp.points(p_set uuid, p_sail text) returns text language sql as $$ select string_agg(coalesce(trim_scale(r.points)::text, '-') || case when r.dropped then 'x' else '' end, ' ' order by c.race_no) from public.races c join public.results r on r.race_id = c.id join public.result_entries e on e.id = r.entry_id where c.set_id = p_set and e.sail_no = p_sail $$;
create function pg_temp.offsets(p_set uuid, p_sail text) returns text language sql as $$ select string_agg(trim_scale(r.offset_before) || '>' || trim_scale(r.offset_after), ' ' order by c.race_no) from public.races c join public.results r on r.race_id = c.id join public.result_entries e on e.id = r.entry_id where c.set_id = p_set and e.sail_no = p_sail and c.type = 'handicap' $$;
create function pg_temp.standing(p_series uuid) returns text language sql as $$ select string_agg(e.sail_no || ' ' || coalesce(s.rank::text, '-') || ':' || trim_scale(s.gross) || '/' || trim_scale(s.nett), ', ' order by s.rank nulls last, e.sail_no) from public.series_standings s join public.result_entries e on e.id = s.entry_id where s.series_id = p_series $$;

-- ------------------------------------------------------------ the parts
select is((select string_agg(app.drops('4,8,16,+8', n)::text, ' ' order by n) from unnest(array[0,3,4,7,8,15,16,23,24,32]) n), '0 0 1 1 2 2 3 3 4 5', 'drops: 1 from 4, 2 from 8, 3 from 16, then one for every 8');
select is(app.drops('4', 30) || ' ' || app.drops('', 30) || ' ' || app.drops('4,8,16,24', 30), '1 0 4', 'a short rule, none, and the handicap one');
select is((select string_agg(app.valid_drops(x)::text, ' ' order by i) from unnest(array['','4','4,8,+8','8,4','4,','+8','4,x']) with ordinality u(x, i)), 'true true true false false false false', 'only rules that can be read are kept');
select is((select string_agg(trim_scale(app.offset_step(pg_temp.f('Handicap') -> 'specs' -> 0 -> 'config', p, 5))::text, ' ' order by p) from generate_series(1, 5) p), '10 5 0 -5 -10', '5 boats: 4th is also last but one, and the number that is not 0 counts');
select is((select string_agg(trim_scale(app.offset_step(pg_temp.f('Handicap') -> 'specs' -> 0 -> 'config', p, 4))::text, ' ' order by p) from generate_series(1, 4) p), '10 5 -5 -10', '4 boats');
select is((select string_agg(trim_scale(app.offset_step(pg_temp.f('Handicap') -> 'specs' -> 0 -> 'config', p, 14))::text, ' ' order by p) from generate_series(1, 14) p), '20 15 10 5 0 0 0 0 0 0 -5 -10 -15 -20', '14 boats');
select is((select string_agg(app.race_spec(pg_temp.f('Hybrid 2-5') -> 'specs', n) ->> 'type', ' ' order by n) from generate_series(1, 9) n), 'scratch scratch handicap handicap handicap handicap handicap handicap handicap', 'a hybrid day: 2 scratch, then handicap for as long as it goes on');
select ok(not app.valid_specs('[{"type":"handicap","count":3}]') and not app.valid_specs('[]') and not app.valid_specs('[{"type":"scratch","count":"x"}]'), 'a format that cannot be sailed is refused');

-- ------------------------------------------------------------ a day, low point
insert into t select 'd1', pg_temp.day('Low day', '2030-08-03', pg_temp.f('Scratch'), '{"boats":["A","B","C","D","E"],"races":[
  {"p":["A","B","C","D","E"]}, {"p":["B","A","C","D"],"dnf":["E"]}, {"p":["C","A","B"],"dns":["D"],"ret":["E"]}, {"p":["A","C","B","E"]}]}');
select is(pg_temp.table_of(pg_temp.t('d1')), 'A 1:6/4, C 2:9/6, B 3:9/6, D 4:20/14, E 5:21/15', 'places, codes at boats + 1, one drop from the 4th race. B and C both keep 1, 2, 3, and C won the last race of the two');
select is(pg_temp.points(pg_temp.t('d1'), 'D'), '4 4 6x', 'a race with nothing entered has no row of its own');
select is((select nett from result_entries where set_id = pg_temp.t('d1') and sail_no = 'D'), 14::numeric, 'and counts as not coming to the start');
insert into t select 'd2', pg_temp.day('Last race', '2030-08-04', pg_temp.f('Scratch', '{"drop_after":""}'), '{"boats":["A","B","C","D"],"races":[{"p":["A","B","C","D"]},{"p":["B","A","D","C"]}]}');
select is(pg_temp.table_of(pg_temp.t('d2')), 'B 1:3/3, A 2:3/3, D 3:7/7, C 4:7/7', 'the same scores: the last race decides');
insert into t select 'd3', pg_temp.day('Codes', '2030-08-05', pg_temp.f('Scratch', '{"drop_after":"4"}'), '{"boats":["A","B","C","D","E"],"races":[
  {"p":["A","B","C","D","E"],"dsq":["A"]}, {"p":["A","B","C","D","E"],"zfp":["B"]}, {"p":["B","C","D","E"],"duty":["A"]}, {"p":["B","C","D","E"],"dne":["A"]}, {"p":["C","D","E"],"status":["x"]}]}'::jsonb #- '{races,4}');
select is(pg_temp.points(pg_temp.t('d3'), 'A'), '6x 1 4.3 6', 'disqualified: last place + 1. Race officer: the average of 6, 1 and 6. DNE stays, so the DSQ is dropped');
select is(pg_temp.points(pg_temp.t('d3'), 'B'), '1 3x 1 1', 'the boats behind a disqualified one move up. 20% of 5 boats is one more place');
select is(pg_temp.points(pg_temp.t('d3'), 'C'), '2 3x 2 2', 'and a penalty does not move the boats behind it');
insert into t select 'd4', pg_temp.day('Tie', '2030-08-06', pg_temp.f('Scratch'), '{"boats":["A","B","C","D"],"races":[{"p":["A","B","C","D"]},{"p":["A","B","C","D"]}]}');
update results r set place = 2 from result_entries e where e.id = r.entry_id and e.set_id = pg_temp.t('d4') and e.sail_no = 'C';
select app.score_set(pg_temp.t('d4'));
select is(pg_temp.table_of(pg_temp.t('d4')), 'A 1:2/2, B 2:5/5, C 2:5/5, D 4:8/8', 'boats that cross together share the places, and can share the day');
insert into t select 'd5', pg_temp.day('Small', '2030-08-07', pg_temp.f('Scratch'), '{"boats":["A","B","C","D"],"races":[{"p":["A","B","C"]},{"p":["A","B","C","D"]}]}');
select is(pg_temp.table_of(pg_temp.t('d5')), 'A 1:1/1, B 2:2/2, C 3:3/3, D 4:4/4', 'a race with 3 boats has no result');
select is((select string_agg(counted::text, ' ' order by race_no) from races where set_id = pg_temp.t('d5')), 'false true', 'and says so');
insert into t select 'd6', pg_temp.day('Three', '2030-08-08', pg_temp.f('Scratch'), '{"boats":["A","B","C"],"races":[{"p":["A","B","C"]}]}');
select is(pg_temp.table_of(pg_temp.t('d6')), 'A -:-/-, B -:-/-, C -:-/-', 'nor does a day with 3');
insert into t select 'd7', pg_temp.day('Weights', '2030-08-09', pg_temp.f('Scratch', '{"specs":[{"type":"scratch","count":1,"weight":2},{"type":"scratch","count":9,"weight":1}]}'), '{"boats":["A","B","C","D","E"],"races":[{"p":["A","B","C","E"],"dnf":["D"]},{"p":["D","C","B","E"],"duty":["A"]}]}');
select is(pg_temp.table_of(pg_temp.t('d7')), 'A 1:3/3, B 2:7/7, C 3:8/8, E 4:12/12, D 5:13/13', 'a race that counts double, for a place, a DNF and the average');
update races set status = 'abandoned' where set_id = pg_temp.t('d1') and race_no = 2; select app.score_set(pg_temp.t('d1'));
select is(pg_temp.table_of(pg_temp.t('d1')), 'A 1:4/4, C 2:6/6, B 3:8/8, E 4:15/15, D 5:16/16', 'an abandoned race has no scores, and with 3 races there is no drop');
update races set status = 'sailed' where set_id = pg_temp.t('d1'); select app.score_set(pg_temp.t('d1'));

-- ------------------------------------------------------------ a day, high point
insert into t select 'h1', pg_temp.day('High', '2030-08-10', pg_temp.f('Pursuit'), '{"boats":["A","B","C","D"],"races":[{"p":["A","B","C","D"]},{"p":["B","A","C"],"dnf":["D"]},{"p":["A","B","C","D"]},{"p":["D","B","A","C"]}]}');
select is(pg_temp.table_of(pg_temp.t('h1')), 'A 1:13/11, B 2:13/10, D 3:6/6, C 4:7/6', 'high point: a point for each boat behind and one more, and the lowest is dropped');
insert into t select 'h2', pg_temp.day('Turnout', '2030-08-11', pg_temp.f('Pursuit', '{"turnout":true}'), '{"boats":["A","B","C","D","E","F"],"races":[{"p":["A","B","C","D","E"],"dns":["F"]}]}');
select is((select string_agg(trim_scale(points)::text, ' ' order by points desc) from app.score_races(pg_temp.t('h2'), pg_temp.f('Pursuit', '{"turnout":true}'), 'all', null, 10)), '6 5.4 4.8 4.2 3.6 0', '6 of 10 came: first is 0.6 x 10');

-- ------------------------------------------------------------ start times
insert into club_schedules (club_id, name, weekday, week_of_month, months, time_slots) values (pg_temp.t('club'), 'Racing', 6, '{1}', '{8,9}', '[{"start":"11:00","end":"13:00"}]');
with x as (insert into club_series (club_id, schedule_id, name, class_id, scoring, week_of_month, slot_start) select pg_temp.t('club'), id, 'Handicap', pg_temp.t('IOM'), 'handicap', '{1}', '11:00' from club_schedules where name = 'Racing' and club_id = pg_temp.t('club') returning id) insert into t select 'slot', id from x;
with x as (insert into series (org_id, season_id, club_series_id, name, slug, format_id) values (pg_temp.t('club'), pg_temp.t('season'), pg_temp.t('slot'), 'Handicap', 'handicap', pg_temp.t('Handicap')) returning id) insert into t select 'series', id from x;
insert into t select 'o1', pg_temp.day('Day H1', '2030-09-07', pg_temp.f('Handicap'), '{"boats":["A","B","C","D","E"],"races":[{"p":["A","B","C","D","E"]},{"p":["E","A","B","C","D"]},{"p":["A","B","C"]}]}', pg_temp.t('slot'));
select is(pg_temp.offsets(pg_temp.t('o1'), 'A') || ' | ' || pg_temp.offsets(pg_temp.t('o1'), 'E'), '0>10 10>15 15>15 | 0>-10 -10>0', 'each race moves the next start, except one with too few boats');
insert into t select 'o2', pg_temp.day('Day H2', '2030-09-14', pg_temp.f('Handicap'), '{"boats":["A","B","F","D","E"],"races":[{"p":["F","B","A","D","E"]}]}', pg_temp.t('slot'));
select is(pg_temp.offsets(pg_temp.t('o2'), 'A') || ' ' || pg_temp.offsets(pg_temp.t('o2'), 'F'), '15>15 0>10', 'the next race day carries on from there, and a new boat starts at 0');
insert into club_handicap_settings (club_id, recalc) values (pg_temp.t('club'), 'per_event');
select app.score_set(pg_temp.t('o1'));
select is(pg_temp.offsets(pg_temp.t('o1'), 'A') || ' | ' || pg_temp.offsets(pg_temp.t('o1'), 'D'), '0>0 0>0 0>10 | 0>0 0>-10', 'once a day: the day''s place moves the next day');
update club_handicap_settings set recalc = 'medal_round';
insert into t select 'o3', pg_temp.day('Day H3', '2030-09-21', pg_temp.f('Handicap'), '{"boats":["A","B","C","D"],"races":[{"p":["D","C","B","A"]}]}', pg_temp.t('slot'));
select is(pg_temp.offsets(pg_temp.t('o3'), 'A'), '0>0', 'with medal rounds, nothing moves before the first one is complete');
delete from club_handicap_settings;

-- ------------------------------------------------------------ a series
delete from events where id = (select event_id from result_sets where id = pg_temp.t('o3'));
select app.score_series(pg_temp.t('series'));
-- Day 1 (2 races count, 5 boats): A 1+2, B 2+3, C 3+4, D 4+5, E 5+1. Day 2 (1 race, 5 boats): F 1, B 2, A 3, D 4, E 5. Absent: C 6 on day 2, F 6+6 on day 1.
select is((select string_agg(e.sail_no || trim_scale(s.nett), ' ' order by s.rank) from series_standings s join result_entries e on e.id = s.entry_id where s.series_id = pg_temp.t('series')), 'A6 B7 E11 F13 C13 D13', 'days add up, an absent helm scores boats + 1 for each race, and ties count back');
select is((select days -> 1 ->> 'absent' from series_standings where series_id = pg_temp.t('series') and helm_key = 'n:helm c'), 'true', 'the table says who was away');
select is((select count(*)::int from series_standings where series_id = pg_temp.t('series') and qualified), 0, 'nobody has 4 races yet');
update series set status = 'completed' where id = pg_temp.t('series'); select app.score_series(pg_temp.t('series'));
select is((select count(rank)::int from series_standings where series_id = pg_temp.t('series')), 0, 'so at the end nobody has a place');
update series set status = 'active', min_races = 2 where id = pg_temp.t('series');
select pg_temp.day('Day H' || n, ('2030-10-01'::date + n), pg_temp.f('Handicap'), '{"boats":["A","B","C","D","E"],"races":[{"p":["A","B","C","D","E"]}]}', pg_temp.t('slot')) from generate_series(3, 4) n;
select app.score_series(pg_temp.t('series'));
select is((select string_agg(e.sail_no || trim_scale(s.gross) || '/' || trim_scale(s.nett), ' ' order by s.rank) from series_standings s join result_entries e on e.id = s.entry_id where s.series_id = pg_temp.t('series')), 'A8/5 B11/6 C19/12 D21/12 F25/13 E21/15', 'from the 4th race day the worst day is dropped');
insert into t select 'df', pg_temp.day('Mixed', '2030-10-12', pg_temp.f('Scratch'), '{"boats":["A","B","C","D","E"],"races":[{"p":["E","A","B","C","D"]}]}');
update result_entries set class_id = pg_temp.t('DF65') where set_id = pg_temp.t('df') and sail_no = 'E';
with x as (insert into series (org_id, season_id, name, slug, format_id, restrictions, min_races) values (pg_temp.t('club'), pg_temp.t('season'), 'IOM only', 'iom', pg_temp.t('Scratch'), app.clean_restrictions(jsonb_build_object('class_ids', jsonb_build_array(pg_temp.t('IOM')), 'junk', 1)), 1) returning id) insert into t select 'iom', id from x;
insert into series_events select pg_temp.t('iom'), event_id from result_sets where id = pg_temp.t('df');
select app.score_series_of((select event_id from result_sets where id = pg_temp.t('df')));
select is(pg_temp.standing(pg_temp.t('iom')), 'A 1:1/1, B 2:2/2, C 3:3/3, D 4:4/4', 'a series for one class leaves the others out, and the rest move up');
update series set restrictions = '{"sails":"1-99, a c D","class_ids":null}' where id = pg_temp.t('iom');
select is((select string_agg(e.sail_no || coalesce(' ' || app.not_eligible(pg_temp.t('iom'), e.id), ''), ', ' order by e.sail_no) from result_entries e where e.set_id = pg_temp.t('df')), 'A Another class, B Another class, C Another class, D Another class, E Another class', 'a null list lets nobody in, so it is cleaned out when saved');
update series set restrictions = app.clean_restrictions(restrictions) where id = pg_temp.t('iom');
select is((select string_agg(e.sail_no || coalesce(' ' || app.not_eligible(pg_temp.t('iom'), e.id), ''), ', ' order by e.sail_no) from result_entries e where e.set_id = pg_temp.t('df')), 'A, B Sail number not in this series, C, D, E Sail number not in this series', 'sail numbers and ranges');
update series set restrictions = E'{"helms":"helm  a\\nHelm B "}' where id = pg_temp.t('iom');
select is((select count(*)::int from result_entries e where e.set_id = pg_temp.t('df') and app.not_eligible(pg_temp.t('iom'), e.id) is null), 2, 'a list of names');
update series set restrictions = '{"members_only":true}' where id = pg_temp.t('iom');
select is((select count(*)::int from result_entries e where e.set_id = pg_temp.t('df') and app.not_eligible(pg_temp.t('iom'), e.id) is null), 5, 'members only, while the Portal has no members of the club: everyone');
with p as (insert into people (given_name, family_name) values ('Only', 'Member') returning id), m as (insert into state_members (person_id, state_id, parent_club_id) select id, pg_temp.t('nsw'), pg_temp.t('club') from p returning id)
  insert into memberships (state_member_id, club_id, season_id, state_id, status) select m.id, pg_temp.t('club'), s.season_id, pg_temp.t('nsw'), 'active' from m, series s where s.id = pg_temp.t('iom');
select is((select count(*)::int from result_entries e where e.set_id = pg_temp.t('df') and app.not_eligible(pg_temp.t('iom'), e.id) is null), 0, 'members only');
select * from finish();
rollback;
