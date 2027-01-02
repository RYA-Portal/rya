-- Rankings: which events and races count, who is in them, how ties are settled, and what the public sees.
begin;
create extension if not exists pgtap with schema extensions;
select no_plan();
create temp table t (k text primary key, id uuid default gen_random_uuid());
create function pg_temp.t(text) returns uuid language sql security definer as 'select id from pg_temp.t where k = $1';
grant select on t to authenticated, anon;
insert into t (k) values ('stateU'),('clubU'),('otherU'),('secU'),('Ann'),('Bob'),('Cat'),('Dan'),('Eve'),('Fay');
insert into auth.users (id, instance_id, aud, role, email, email_confirmed_at) select id, '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', lower(k) || '@test.example', now() from t where k like '%U';
insert into t select 'nsw', id from orgs where type = 'state' and slug = 'nsw'; insert into t select code, id from classes where code in ('IOM','DF65'); insert into t select 'season', id from seasons where org_id = pg_temp.t('nsw') and current_date between start_date and end_date;
with x as (insert into orgs (type, name, slug, state_id, status) values ('club','Rank Club','rank-club',pg_temp.t('nsw'),'active') returning id) insert into t select 'club', id from x;
with x as (insert into orgs (type, name, slug, state_id, status) values ('club','Rank Other','rank-other',pg_temp.t('nsw'),'active') returning id) insert into t select 'other', id from x;
insert into user_roles (auth_user_id, org_id, role) values (pg_temp.t('stateU'), pg_temp.t('nsw'), 'state_admin'), (pg_temp.t('clubU'), pg_temp.t('club'), 'race_officer'), (pg_temp.t('otherU'), pg_temp.t('other'), 'club_admin'), (pg_temp.t('secU'), pg_temp.t('club'), 'membership_secretary');
insert into people (id, given_name, family_name, dob, public_name_mode) select id, k, 'Rank', '1970-01-01', case when k = 'Cat' then 'hidden' end from t where k in ('Ann','Bob','Cat','Dan','Eve','Fay');
update people set dob = null where id = pg_temp.t('Dan');
insert into state_members (person_id, state_id, parent_club_id) select id, pg_temp.t('nsw'), pg_temp.t('club') from people where family_name = 'Rank';
insert into memberships (state_member_id, club_id, season_id, state_id, status) select sm.id, pg_temp.t('club'), pg_temp.t('season'), pg_temp.t('nsw'), 'active' from state_members sm where sm.parent_club_id = pg_temp.t('club');
insert into boats (id, class_id, hrn) select gen_random_uuid(), pg_temp.t('IOM'), upper(k) || '1' from t where k in ('Ann','Bob','Cat','Dan','Eve','Fay');
create function pg_temp.as(k text, q text) returns text language plpgsql as $$
declare v text; begin
  perform set_config('request.jwt.claims', json_build_object('sub', pg_temp.t(k), 'role', 'authenticated', 'aal', 'aal2')::text, true); perform set_config('role', 'authenticated', true);
  begin execute q into v; exception when others then v := sqlstate || ' ' || sqlerrm; end;
  perform set_config('role', 'postgres', true); perform set_config('request.jwt.claims', '{}', true); return v;
end $$;
-- An event with published results. Each race is a list of helms in the order they finished. After a slash, those that did not. H: starts it for a handicap race.
create function pg_temp.day(p_name text, p_tier text, p_ago int, p_races text[], p_other text default '') returns uuid language plpgsql as $$
declare v_event uuid; v_set uuid; v_all text[] := (select array_agg(distinct x) from unnest(p_races) r, regexp_split_to_table(regexp_replace(r, '^H:', ''), '[ /]+') x where x <> ''); begin
  insert into public.events (org_id, state_id, name, start_date, end_date, tier, status, class_ids) values (case when p_tier = 'club' then pg_temp.t('club') else pg_temp.t('nsw') end, pg_temp.t('nsw'), p_name, current_date - p_ago, current_date - p_ago, p_tier, 'completed', array[pg_temp.t('IOM'), pg_temp.t('DF65')]) returning id into v_event;
  v_set := app.save_results(v_event, jsonb_build_object('entries', (select jsonb_agg(jsonb_build_object('helm', x || ' Rank', 'sail_no', i, 'class', case when x = any (string_to_array(p_other, ' ')) then 'DF65' else 'IOM' end, 'is_guest', left(x, 1) = 'G') order by i) from unnest(v_all) with ordinality u(x, i)),
    'races', (select jsonb_agg(jsonb_build_object('no', n, 'type', case when r like 'H:%' then 'handicap' else 'scratch' end, 'results', (select jsonb_agg(jsonb_build_object('e', array_position(v_all, x) - 1) || case when y = 1 then jsonb_build_object('place', i) else '{"code":"DNF"}' end)
      from regexp_split_to_table(regexp_replace(r, '^H:', ''), '/') with ordinality p(part, y), regexp_split_to_table(btrim(part), ' ') with ordinality q(x, i) where x <> '')) order by n) from unnest(p_races) with ordinality z(r, n))), 'typed');
  update public.result_entries e set person_id = p.id, boat_id = (select b.id from public.boats b where b.hrn = upper(p.given_name) || '1') from public.people p where e.set_id = v_set and e.helm = p.given_name || ' Rank' and p.family_name = 'Rank';
  perform app.publish_results(v_set); return v_event;
end $$;
create function pg_temp.four(p text) returns text[] language sql as $$ select array[p, p, p, p] $$;
create function pg_temp.now(p_org text) returns text language sql security definer as $$
  select string_agg(e.rank || coalesce('(' || e.was || ')', '') || ' ' || p.given_name || ' ' || trim_scale(e.total), ', ' order by e.rank, p.given_name) from public.ranking_entries e join public.people p on p.id = e.person_id
  where e.snapshot_id = (select id from public.ranking_snapshots where org_id = pg_temp.t(p_org) and class_id = pg_temp.t('IOM') order by computed_at desc limit 1) $$;
create function pg_temp.why(p_org text) returns text language sql security definer as $$ select string_agg(name || ': ' || coalesce(note, 'yes'), ', ' order by on_date) from app.ranking_events(pg_temp.t(p_org), pg_temp.t('IOM')) $$;
grant execute on all functions in schema pg_temp to authenticated;

-- ------------------------------------------------------------ the State
select is(pg_temp.as('stateU', 'select public.rank_now(pg_temp.t(''nsw''))'), '22023 Results are not open in this State yet', 'closed with the results');
update feature_flags set enabled = true where key = 'results' and scope_org_id = pg_temp.t('nsw');
select pg_temp.day('Older State Championship', 'state', 800, pg_temp.four('Fay Eve Dan Cat Bob Ann')); select pg_temp.day('Old State Championship', 'state', 400, pg_temp.four('Bob Ann Cat Dan Eve Fay'));
select pg_temp.day('Old GP', 'regional', 390, pg_temp.four('Fay Bob Ann Cat Dan Eve')); select pg_temp.day('GP 1', 'regional', 60, pg_temp.four('Ann Bob Cat Dan Eve Fay')); select pg_temp.day('GP 2', 'regional', 50, pg_temp.four('Bob Ann Cat Dan Eve Fay'));
select pg_temp.day('Small', 'regional', 40, pg_temp.four('Ann Bob Cat Dan Eve')); select pg_temp.day('Short', 'regional', 35, array['Ann Bob Cat Dan Eve Fay','Ann Bob Cat Dan Eve Fay','Ann Bob Cat Dan Eve Fay']); select pg_temp.day('Handicap', 'regional', 30, pg_temp.four('H:Ann Bob Cat Dan Eve Fay')); select pg_temp.day('GP 3', 'regional', 20, pg_temp.four('Fay Ann Bob Cat Dan Gus'));
select is(pg_temp.why('nsw'), 'Old State Championship: yes, GP 1: yes, GP 2: yes, Small: Fewer than 6 boats, Short: Fewer than 4 races, Handicap: Handicap races, GP 3: yes', '12 months, the last State championship, 6 boats, 4 races, and no handicap');
select is(app.run_rankings(), 1, 'the hourly job finds the changed results');
select is(pg_temp.now('nsw'), '1 Bob 7, 2 Ann 7, 3 Cat 13, 4 Dan 17, 5 Fay 19, 6 Eve 22', 'the State championship and the others. Missing is one more than those ranked, and more wins settles a tie');
select is(app.run_rankings(true), 0, 'nothing new, nothing kept');
select is(pg_temp.as('stateU', $$ select public.save_ranking_rules(pg_temp.t('nsw'), 'state', '[{"best":1}]') $$), '1', 'the State chooses how many others count');
select is(pg_temp.now('nsw'), '1(1) Bob 2, 2(2) Ann 3, 3(3) Cat 6, 4(5) Fay 7, 5(4) Dan 8, 6(6) Eve 10', 'and the place before is kept');
select is((select count(*)::int from ranking_entries e, jsonb_array_elements(e.scores) x where e.person_id = pg_temp.t('Cat') and (x ->> 'counted')::boolean and e.snapshot_id = (select id from ranking_snapshots where org_id = pg_temp.t('nsw') order by computed_at desc limit 1)), 2, 'two of them count');
select pg_temp.day('New State Championship', 'state', 10, pg_temp.four('Cat Ann Bob Dan Eve Fay')) as new \gset
select app.rank_org(pg_temp.t('nsw'));
select is(pg_temp.now('nsw'), '1(2) Ann 3, 2(3) Cat 4, 3(1) Bob 4, 4(4) Fay 7, 5(5) Dan 8, 6(6) Eve 10', 'a new championship takes over, and the latest event settles a tie that is left');
update boats set hrn = null where hrn = 'DAN1'; update memberships m set status = 'lapsed' from state_members sm where sm.id = m.state_member_id and sm.person_id = pg_temp.t('Eve');
select app.rank_org(pg_temp.t('nsw'));
select is(pg_temp.now('nsw'), '1(1) Ann 3, 2(2) Cat 4, 3(3) Bob 4, 4(4) Fay 7', 'members with registered boats only, and the places at an event stay as they were');
select is((select string_agg(distinct (x ->> 'helm') || ': ' || (x ->> 'why'), ', ') from jsonb_array_elements(pg_temp.as('stateU', $$ select public.ranking_sheet(pg_temp.t('nsw'), pg_temp.t('IOM')) -> 'out' $$)::jsonb) x), 'Dan Rank: Boat not registered, Eve Rank: Not a member now, Gus Rank: Not matched to a member', 'and the State sees who is out, and why');
update boats set hrn = 'DAN1' where id in (select boat_id from result_entries where helm = 'Dan Rank'); update memberships m set status = 'active' from state_members sm where sm.id = m.state_member_id and sm.person_id = pg_temp.t('Eve');
update result_sets set status = 'withdrawn' where event_id = :'new'; select app.rank_org(pg_temp.t('nsw'));
select is(pg_temp.now('nsw'), '1(3) Bob 2, 2(1) Ann 3, 3(2) Cat 6, 4(4) Fay 7, 5 Dan 8, 6 Eve 10', 'results that are taken down no longer count');
update orgs set status = 'suspended' where id = pg_temp.t('club');
select is(pg_temp.why('club'), null, 'a suspended club''s events do not count'); update orgs set status = 'active' where id = pg_temp.t('club');

-- ------------------------------------------------------------ a club
select pg_temp.day('Club day', 'club', 15, array['Pip Ann Quy Bob Cat Dan','Bob Pip Ann Cat Quy / Dan','H:Dan Cat Bob Ann Pip Quy'], 'Pip Quy'); select pg_temp.day('Three boats', 'club', 14, array['Eve Ann Bob']); select pg_temp.day('Handicap day', 'club', 13, array['H:Dan Cat Bob Ann']);
select is(pg_temp.why('club'), 'Club day: yes, Three boats: No scratch races that count, Handicap day: No scratch races that count', 'only scratch races with enough boats');
-- An inactive club keeps what it finished. A suspended one does not.
insert into events (org_id, state_id, name, start_date, end_date, tier, status) values (pg_temp.t('club'), pg_temp.t('nsw'), 'Day to come', current_date + 5, current_date + 5, 'club', 'sanctioned');
create function pg_temp.seen() returns text language sql security definer as $f$ select (select count(*) from calendar_public where host_id = pg_temp.t('club') and start_date > current_date) || ' ' || (select count(*) from calendar_public c where c.host_id = pg_temp.t('club') and c.name = 'Club day') || ' ' || (select count(*) from results_public r join events e on e.id = r.event_id where e.org_id = pg_temp.t('club') and e.name = 'Club day') || ' ' || (select count(*) from clubs_public where id = pg_temp.t('club')) $f$;
select is(pg_temp.seen(), '1 1 1 1', 'an active club: the day to come, the day with results, the results, and the club');
update orgs set status = 'inactive' where id = pg_temp.t('club');
select is(pg_temp.seen(), '0 1 1 0', 'an inactive club: only the day with results, and the results');
select matches(pg_temp.why('club'), '^Club day: yes', 'which still count');
update orgs set status = 'suspended' where id = pg_temp.t('club');
select is(pg_temp.seen() || coalesce(pg_temp.why('club'), ' none'), '0 0 0 0 none', 'a suspended club: nothing');
update orgs set status = 'active' where id = pg_temp.t('club'); delete from events where name = 'Day to come';
select is(app.rank_org(pg_temp.t('club')), 0, 'no ranking until someone says how many races count');
select is(pg_temp.as('stateU', $$ select public.save_ranking_rules(pg_temp.t('nsw'), 'club', '[{"best":1}]') $$), '0', 'the State can say it for every club'); select app.run_rankings(true);
select is(pg_temp.now('club'), '1 Bob 100, 2 Ann 75, 3 Cat 50, 4 Dan 25', 'by place in the class on the day, whoever else was in the race');
select is(pg_temp.as('clubU', $$ select public.save_ranking_rules(pg_temp.t('club'), 'club', '[{"best":20}]') $$), '1', 'or the club for itself');
select is(pg_temp.now('club'), '1(1) Bob 100, 2(2) Ann 75, 3(3) Cat 50, 4(4) Dan 25', 'all its rounds when there are fewer');
-- 100 x (boats - place + 1) / boats. Eight boats, and Cat finishes no race
select pg_temp.day('Big day', 'club', 12, array['Ann Ga Gb Gc Bob Gd Eve / Cat']) as big \gset
create function pg_temp.rules(p text) returns text language sql as $f$ select pg_temp.as('clubU', format('select public.save_ranking_rules(pg_temp.t(''club''), ''club'', %L)', p)) || ' ' || pg_temp.now('club') $f$;
select is(pg_temp.rules('[{"best":1}]'), '1 1(2) Ann 100, 2(1) Bob 100, 3(3) Cat 50, 4(4) Dan 25, 5 Eve 25', 'the best round. A tie goes to more wins, then seconds and so on, and then to the latest round');
select is(pg_temp.rules('[{"best":8}]'), '1 1(1) Ann 175, 2(2) Bob 150, 3(3) Cat 50, 4(4) Dan 25, 5(5) Eve 25', 'the rounds are added up. A missed round is 0, and so is one with no race finished');
select is(pg_temp.rules('[{"best":8,"dnf_last":true}]'), '1 1(1) Ann 175, 2(2) Bob 150, 3(3) Cat 62.5, 4(4) Dan 25, 5(5) Eve 25', 'or the points for last place, for turning up');
select is(pg_temp.rules('[{"best":8,"weighted":true}]'), '1 1(1) Ann 153, 2(2) Bob 120.7, 3(3) Cat 35.4, 4(5) Eve 25, 5(4) Dan 17.7', 'big rounds can be worth more: 4 boats of 8 is the square root of a half');
select is((select r.weighted::text || r.dnf_last from rankings_public r where r.org_id = pg_temp.t('club') and r.class = 'IOM'), 'truefalse', 'and the public page can say how it is scored');
select is((select x ->> 'points' || ' ' || (x ->> 'place') || ' ' || (x ->> 'field') from ranking_lines_public l join rankings_public r on r.id = l.ranking_id and r.org_id = pg_temp.t('club'), jsonb_array_elements(l.scores) x where l.name = 'Bob Rank' and x ->> 'event' = :'big'), '50 5 8', 'with each round');
select pg_temp.rules('[{"best":8}]'); select pg_temp.day('Tied day', 'club', 11, array['Ann Bob Cat Dan']) as tied \gset
update results t set place = 2 from result_entries n join result_sets q on q.id = n.set_id where n.id = t.entry_id and q.event_id = :'tied' and n.helm = 'Cat Rank';
select is((select string_agg(helm || ' ' || trim_scale(place) || ' ' || trim_scale(points), ', ' order by helm) from app.ranking_scores(pg_temp.t('club'), pg_temp.t('IOM')) where event_id = :'tied' and place between 1.1 and 3), 'Bob Rank 2.5 62.5, Cat Rank 2.5 62.5', 'a tie on the day shares the points of its places');
update result_sets set status = 'withdrawn' where event_id in (:'big', :'tied');
select is(pg_temp.as('clubU', format('select public.save_ranking_rules(pg_temp.t(''club''), ''club'', ''[{"best":20},{"class_id":"%s","best":0}]'')', pg_temp.t('IOM'))), '1', 'a class can have none');
select is((select count(*)::int from rankings_public where level = 'club'), 0, 'then nothing shows'); select pg_temp.as('clubU', $$ select public.save_ranking_rules(pg_temp.t('club'), 'club', '[{"best":2}]') $$);

-- ------------------------------------------------------------ the classes a club sails, and never General
insert into t select 'GEN', id from classes where code = 'GEN';
select is(pg_temp.as('clubU', format('select public.save_ranking_rules(pg_temp.t(''club''), ''club'', ''[{"best":2},{"class_id":"%s","best":5}]'')', pg_temp.t('GEN'))), '22023 General has no ranking', 'General has no number of its own');
select is(array[app.ranking_best(pg_temp.t('club'), pg_temp.t('GEN')), app.ranking_best(pg_temp.t('nsw'), pg_temp.t('GEN')), app.ranking_best(pg_temp.t('club'), pg_temp.t('IOM'))], array[0, 0, 2], 'and the number for every class leaves it out, at a club and in a State');
create function pg_temp.shown() returns text language sql as $f$ select pg_temp.as('clubU', $$ select string_agg((r ->> 'code') || ' ' || (r ->> 'people') || ' ' || jsonb_array_length(r -> 'lines'), ', ') from jsonb_array_elements(public.ranking_list(pg_temp.t('club')) -> 'rankings') r $$) $f$;
select is(pg_temp.shown(), 'IOM 4 4', 'a club that has not chosen its classes sees those with someone in them');
insert into org_classes (org_id, class_id) select pg_temp.t('club'), pg_temp.t(x) from unnest(array['IOM','DF65','GEN']) x;
select is(pg_temp.shown(), 'IOM 4 4, DF65 0 0', 'then each class it sails, with the people in it, and not General');
delete from org_classes where org_id = pg_temp.t('club') and class_id = pg_temp.t('IOM'); select app.rank_org(pg_temp.t('club'));
select is(pg_temp.shown() || ', public ' || (select count(*) from rankings_public where level = 'club'), 'DF65 0 0, public 0', 'a class it stops sailing goes');
delete from org_classes where org_id = pg_temp.t('club'); select app.rank_org(pg_temp.t('club'));

-- ------------------------------------------------------------ who can change and see what
select is((select string_agg(k || ' ' || left(pg_temp.as(k, $$ select public.save_ranking_rules(pg_temp.t('club'), 'club', '[{"best":2}]') $$), 5), ', ' order by k) from unnest(array['clubU','otherU','secU','stateU']) k), 'clubU 0, otherU 42501, secU 42501, stateU 0', 'the club''s race people, and its State');
select is((select string_agg(k || ' ' || left(pg_temp.as(k, $$ select public.ranking_sheet(pg_temp.t('nsw'), pg_temp.t('IOM')) ->> 'best' $$), 5), ', ' order by k) from unnest(array['clubU','otherU','stateU']) k), 'clubU 42501, otherU 42501, stateU 1', 'a club does not see who the State left out');
select is(pg_temp.as('clubU', $$ select public.save_ranking_rules(pg_temp.t('club'), 'state', '[]') $$), '22023 There is no such ranking here', 'a club has no State ranking');
select is(pg_temp.as('clubU', $$ select public.save_ranking_rules(pg_temp.t('club'), 'club', '[{"best":500}]') $$), '22023 Each number is from 0 to 200', 'a number that cannot be right');
select is(pg_temp.as('clubU', $$ select (public.ranking_list(pg_temp.t('club')) #>> '{state,0,best}') || (public.ranking_list(pg_temp.t('club')) #>> '{mine,0,best}') || (public.ranking_list(pg_temp.t('club')) #>> '{rankings,0,people}') $$), '124', 'the club sees the State''s rule, its own, and its rankings');
select is((select string_agg(x, ', ' order by x) from unnest(array['ranking_rules','ranking_snapshots','ranking_entries']) x where pg_temp.as('stateU', 'select count(*)::text from public.' || x) !~ '^42501' or not (select relrowsecurity from pg_class where oid = ('public.' || x)::regclass)), null, 'nobody reads the tables themselves');
select set_config('test.season', (select label from seasons where id = pg_temp.t('season')), true);
set local role anon;
select is((select string_agg(level || ' ' || class || ' ' || best_n || ' ' || coalesce(season, '-') , ', ' order by level) from rankings_public where org_id in (pg_temp.t('nsw'), pg_temp.t('club'))), 'club IOM 2 ' || current_setting('test.season') || ', state IOM 1 -', 'the public sees the latest of each');
select is((select string_agg(l.rank || ' ' || l.name, ', ' order by l.rank) from ranking_lines_public l join rankings_public r on r.id = l.ranking_id where r.level = 'state'), '1 Bob Rank, 2 Ann Rank, 3 Name withheld, 4 Fay Rank, 5 D. Rank, 6 Eve Rank', 'with names as each person chose');
reset role;
update feature_flags set enabled = false where key = 'results';
select is((select count(*)::int from rankings_public), 0, 'and nothing when the State closes results');
select * from finish();
rollback;
