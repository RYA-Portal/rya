-- On-water cards: what a yellow flag or an umpire's penalty does to the scores, who can give one, and who sees it.
begin;
create extension if not exists pgtap with schema extensions;
select no_plan();
create temp table t (k text primary key, id uuid default gen_random_uuid());
create function pg_temp.t(text) returns uuid language sql security definer as 'select id from pg_temp.t where k = $1';
grant select on t to authenticated, anon;
insert into t (k) values ('raceU'),('judgeU'),('annU'),('otherU'),('stateU'),('ann'),('ann2'),('day'),('c1'),('c2'),('c3'),('c4');
insert into auth.users (id, instance_id, aud, role, email, email_confirmed_at) select id, '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', lower(k) || '@test.example', now() from t where k like '%U';
insert into t select 'nsw', id from orgs where slug = 'nsw'; insert into t select 'IOM', id from classes where code = 'IOM'; insert into t select 'season', id from seasons where org_id = pg_temp.t('nsw') and label = '2026-27';
with x as (insert into orgs (type, name, slug, state_id, status) values ('club','Lake Club','lake-club',pg_temp.t('nsw'),'active'), ('club','Hill Club','hill-club',pg_temp.t('nsw'),'active') returning id, slug) insert into t select split_part(slug, '-', 1), id from x;
insert into user_roles (auth_user_id, org_id, role) values (pg_temp.t('raceU'), pg_temp.t('lake'), 'race_officer'), (pg_temp.t('judgeU'), pg_temp.t('lake'), 'judge'), (pg_temp.t('otherU'), pg_temp.t('hill'), 'judge'), (pg_temp.t('stateU'), pg_temp.t('nsw'), 'state_admin');
insert into people (id, given_name, family_name, dob, auth_user_id) values (pg_temp.t('ann'), 'Ann', 'Able', '1970-01-01', pg_temp.t('annU'));
insert into state_members (person_id, state_id, parent_club_id) values (pg_temp.t('ann'), pg_temp.t('nsw'), pg_temp.t('lake'));
insert into memberships (state_member_id, club_id, season_id, state_id, status) select sm.id, pg_temp.t('lake'), pg_temp.t('season'), pg_temp.t('nsw'), 'active' from state_members sm where sm.person_id = pg_temp.t('ann');
insert into events (id, org_id, state_id, name, start_date, end_date, tier, status, class_ids) select pg_temp.t('day'), pg_temp.t('lake'), pg_temp.t('nsw'), 'Lake Day', d, d, 'club', 'sanctioned', array[pg_temp.t('IOM')] from (select (now() at time zone 'Australia/Sydney')::date) v(d);
create function pg_temp.as(k text, q text) returns text language plpgsql as $$
declare v text; begin
  perform set_config('request.jwt.claims', json_build_object('sub', pg_temp.t(k), 'role', 'authenticated', 'aal', 'aal2')::text, true); perform set_config('role', 'authenticated', true);
  begin execute q into v; exception when others then v := sqlstate || ' ' || sqlerrm; end;
  perform set_config('role', 'postgres', true); perform set_config('request.jwt.claims', '{}', true); return v;
end $$;
create function pg_temp.card(k text, c text, p jsonb) returns text language sql as $$ select case when r like '[%' then 'saved' else r end from pg_temp.as(k, format('select public.save_card(pg_temp.t(''day''), %L)::text', jsonb_build_object('id', pg_temp.t(c)) || p)) r $$;
create function pg_temp.decide(k text, c text, s text, why text default null) returns text language sql as $$ select case when r like '[%' then 'saved' else r end from pg_temp.as(k, format('select public.decide_card(%L, %L, %L)::text', pg_temp.t(c), s, why)) r $$;
-- The points of a helm in each race of the version people work on, then the total that counts.
create function pg_temp.line(p_helm text) returns text language sql security definer as $$
  select string_agg(concat_ws(' ', trim_scale(x.points), x.code), ', ' order by x.race_no) || ' = ' || trim_scale((select nett from public.result_entries where id = min(x.entry_id::text)::uuid))
  from public.result_sets s, app.score_races(s.id, s.format) x join public.result_entries n on n.id = x.entry_id where s.id = app.cards_set(pg_temp.t('day')) and n.helm = p_helm
$$;
create function pg_temp.stops() returns text language sql security definer as $$ select string_agg(problem, '; ' order by problem) from app.results_problems(app.cards_set(pg_temp.t('day'))) where stop and problem like 'Card%' $$;
create function pg_temp.enter() returns uuid language sql as $$ select app.save_results(pg_temp.t('day'), jsonb_build_object('reason', 'Jury', 'reason_code', 'protest_decision', 'entries', '[{"sail_no":"1","helm":"Ann Able"},{"sail_no":"2","helm":"Bob Baker"},{"sail_no":"3","helm":"Cat Cole"},{"sail_no":"4","helm":"Dan Dee"},{"sail_no":"5","helm":"Eve East"}]'::jsonb,
  'races', '[{"no":1,"results":[{"e":0,"place":1},{"e":1,"place":2},{"e":2,"place":3},{"e":3,"place":4}]},{"no":2,"results":[{"e":0,"place":1},{"e":1,"place":2},{"e":2,"place":3},{"e":3,"code":"DNF"},{"e":4,"place":4}]},{"no":3,"results":[{"e":0,"place":1},{"e":1,"place":2},{"e":2,"place":3},{"e":3,"place":4},{"e":4,"place":5}]},{"no":4,"results":[{"e":0,"place":1},{"e":1,"place":2},{"e":2,"place":3},{"e":3,"place":4},{"e":4,"place":5}]}]'::jsonb), 'typed') $$;

-- ------------------------------------------------------------ who
select is(pg_temp.card('judgeU', 'c1', '{"helm":"Ann Able","race":1}'), '22023 Results are not open in this State yet', 'nothing until the State opens results');
update feature_flags set enabled = true where key = 'results' and scope_org_id = pg_temp.t('nsw');
select is(pg_temp.card('judgeU', 'c1', '{"helm":"Ann Able","race":1}'), '22023 Ann Able is not in the entries of this event', 'boats come first');
select pg_temp.enter();
select is(pg_temp.line('Ann Able'), '1, 1, 1, 1 = 3', 'before any card');
select matches(pg_temp.card('otherU', 'c1', '{"helm":"Ann Able","race":1}'), '^42501', 'a judge of another club cannot give one');
select matches(pg_temp.card('annU', 'c1', '{"helm":"Bob Baker","race":1}'), '^42501', 'nor a sailor');
select matches(pg_temp.as('judgeU', 'select count(*)::text from public.cards'), '^42501', 'and nobody reads the table');
select ok(pg_temp.as('judgeU', 'select public.race_days()::text')::jsonb -> 0 ->> 'judge' = 'true', 'a judge finds the race day');
select ok(pg_temp.as('judgeU', 'select public.race_day(pg_temp.t(''day''))::text')::jsonb @> '{"give":true,"officer":false,"sails":false}', 'and opens it for cards');
select matches(pg_temp.as('judgeU', 'select public.race_day_save(pg_temp.t(''day''), 1, 1, ''{"results":[]}'')::text'), '^42501', 'but does not record races');

-- ------------------------------------------------------------ the first card
select is(pg_temp.card('judgeU', 'c1', '{"helm":"ann  able","race":2,"judge":"J Judge","note":"Rocking","new":true}'), 'saved', 'the club''s judge can');
select is(pg_temp.line('Ann Able'), '1, 1, 1, 1 = 3', 'nobody has said if she took her turns, so the score stays');
select is(pg_temp.stops(), 'Card for Ann Able, race 2: say if the boat took its penalty', 'and the results wait for it');
select is(pg_temp.card('judgeU', 'c1', '{"helm":"Ann Able","race":2,"taken":true}'), 'saved', 'she did');
select is(pg_temp.line('Ann Able') || coalesce(pg_temp.stops(), ''), '1, 1, 1, 1 = 3', 'no change to her score');
select is(pg_temp.card('judgeU', 'c1', '{"helm":"Bob Baker","race":4,"new":true}'), 'saved', 'the first message again, sent late');
select is((select helm || race_no || taken from cards), 'Ann Able2true', 'changes nothing');
select is(pg_temp.card('raceU', 'c1', '{"helm":"Ann Able","race":2,"taken":false}'), 'saved', 'the race officer can correct it: she did not');
select is(pg_temp.line('Ann Able'), '1, 6 DSQ, 1, 1 = 3', 'disqualified in that race, and it can be dropped');
select is(pg_temp.line('Bob Baker'), '2, 1, 2, 2 = 5', 'and the boats behind move up');

-- ------------------------------------------------------------ the second and third
select is(pg_temp.card('judgeU', 'c2', '{"helm":"Ann Able","race":3,"taken":true}'), 'saved', 'a second card, and she retired');
select is(pg_temp.line('Ann Able'), '1, 6 DSQ, 6 RET, 1 = 8', 'RET');
select is(pg_temp.card('judgeU', 'c2', '{"helm":"Ann Able","race":3,"taken":false}'), 'saved', 'she did not retire');
select is(pg_temp.line('Ann Able'), '1, 6 DSQ, 6 DNE, 1 = 8', 'DNE, which cannot be dropped');
select is(pg_temp.card('judgeU', 'c3', '{"helm":"Ann Able","race":4,"taken":true}'), 'saved', 'a third, and she retired');
select is(pg_temp.line('Ann Able'), '1, 6 DSQ, 6 DNE, 6 DNE = 13', 'DNE all the same');
select is(pg_temp.card('judgeU', 'c3', '{"helm":"Ann Able","race":4,"taken":false}'), 'saved', 'she sailed on');
select is(pg_temp.line('Ann Able'), '6 DNE, 6 DNE, 6 DNE, 6 DNE = 24', 'DNE in every race');
select is((select string_agg(problem, '') from app.results_problems(app.cards_set(pg_temp.t('day'))) where not stop and problem like 'Card%'), 'Card for Ann Able, race 4: the protest committee looks at a hearing under rule 69.2', 'and a note about a hearing');
select is(pg_temp.line('Bob Baker'), '1, 1, 1, 1 = 3', 'the others move up in each');

-- ------------------------------------------------------------ other kinds and codes
select is(pg_temp.card('judgeU', 'c4', '{"helm":"Dan Dee","race":2,"kind":"umpire","taken":false}'), 'saved', 'an umpire''s penalty not taken');
select is(split_part(pg_temp.line('Dan Dee'), ', ', 2), '6 DSQ', 'is DSQ, even for a boat that did not finish');
select is(pg_temp.card('judgeU', 'c4', '{"helm":"Dan Dee","race":2,"kind":"umpire","taken":true}'), 'saved', 'taken');
select is(split_part(pg_temp.line('Dan Dee'), ', ', 2), '6 DNF', 'its own code stays');
select is(pg_temp.card('judgeU', 'c4', '{"helm":"Dan Dee","race":9,"taken":true}'), 'saved', 'a race that is not there');
select is(pg_temp.stops(), 'Card for Dan Dee, race 9: the race is not in the results', 'has to be put right');
select matches(pg_temp.card('judgeU', 'c4', '{"helm":"Dan Dee","race":"x"}'), '^22023 This card cannot be read', 'a race is a number');

-- ------------------------------------------------------------ contested
select matches(pg_temp.decide('judgeU', 'c1', 'contested'), '^42501', 'a judge does not decide');
select is(pg_temp.decide('judgeU', 'c4', 'overturned', 'Wrong boat'), 'saved', 'but takes back their own card');
select is(pg_temp.decide('raceU', 'c1', 'upheld'), '22023 This card has changed. Look at it again', 'upheld comes after contested');
select is(pg_temp.decide('raceU', 'c1', 'contested'), 'saved', 'the first card is contested');
select is(pg_temp.stops(), 'Card for Ann Able, race 2: it is contested. Say if it stands', 'and the results wait');
select is(pg_temp.decide('raceU', 'c1', 'overturned'), '22023 Say why', 'a reason');
select is(pg_temp.decide('raceU', 'c1', 'overturned', 'Judge error'), 'saved', 'overturned');
select is(pg_temp.line('Ann Able'), '1, 1, 6 DSQ, 6 DNE = 8', 'the others count as first and second now');
select is(pg_temp.card('raceU', 'c1', '{"helm":"Ann Able","race":2}'), '22023 This card is decided', 'a decided card does not change');

-- ------------------------------------------------------------ races move, cards follow
select is(pg_temp.as('raceU', 'select public.race_day_delete(pg_temp.t(''day''), 3, 1)::text'), '22023 A boat has a card in this race. Take the card back first', 'a race with a card stays');
select ok(not pg_temp.as('raceU', 'select public.race_day_delete(pg_temp.t(''day''), 1, 1)::text')::jsonb ? 'stale', 'another race goes');
select is((select string_agg(race_no::text, ' ' order by race_no) from cards where status <> 'overturned'), '2 3', 'and the cards move with their races');

-- ------------------------------------------------------------ published
select pg_temp.enter(); update cards set race_no = race_no + 1 where status <> 'overturned';
select is(pg_temp.as('raceU', format('select public.guests_in_results(%L)::text', app.cards_set(pg_temp.t('day')))), '', 'the others are guests');
select is(pg_temp.as('raceU', format('select public.finish_results(%L)', app.cards_set(pg_temp.t('day')))), 'published', 'published');
select is((select scores - '1' from result_lines_public l join results_public r on r.id = l.set_id where r.event_id = pg_temp.t('day') and l.name = 'Ann Able'), '{"2":{"points":1},"3":{"points":6,"code":"DSQ","card":1,"dropped":true},"4":{"points":6,"code":"DNE","card":1}}'::jsonb, 'everyone sees the race, the mark and the code, and no mark for a card that was overturned');
select is(pg_temp.as('raceU', 'select public.event_cards(pg_temp.t(''day'')) ->> ''changed'''), 'false', 'nothing newer');
select is(pg_temp.decide('stateU', 'c3', 'overturned', 'Appeal'), '42501 You cannot decide this card', 'a club day is the club''s');
update result_sets set published_at = published_at - interval '1 minute' where event_id = pg_temp.t('day');
select is(pg_temp.decide('raceU', 'c3', 'contested'), 'saved', 'contested after they are published');
select is(pg_temp.decide('raceU', 'c3', 'overturned', 'Hearing'), 'saved', 'and overturned');
select is(pg_temp.line('Ann Able'), '1, 1, 6 DSQ, 6 DNE = 8', 'the published version keeps its scores');
select is(pg_temp.as('raceU', 'select public.event_cards(pg_temp.t(''day'')) ->> ''changed'''), 'true', 'the race officer sees they need a new version');
select pg_temp.enter();
select is(pg_temp.line('Ann Able'), '1, 1, 6 DSQ, 1 = 3', 'which has the decision in it');

-- ------------------------------------------------------------ who sees them
select is((select string_agg(x ->> 'race', ',') from jsonb_array_elements(pg_temp.as('annU', 'select public.my_cards()::text')::jsonb) x), '1,3,4', 'a member sees their own');
select is(pg_temp.as('otherU', 'select public.my_cards()::text'), '[]', 'and nobody else''s');
select is(jsonb_array_length(pg_temp.as('judgeU', format('select public.card_register(%L)::text', pg_temp.t('lake')))::jsonb), 4, 'the club has its list');
select is(jsonb_array_length(pg_temp.as('stateU', format('select public.card_register(%L)::text', pg_temp.t('nsw')))::jsonb), 4, 'and the State');
select matches(pg_temp.as('otherU', format('select public.card_register(%L)::text', pg_temp.t('lake'))), '^42501', 'not another club');
insert into people (id, given_name, family_name) values (pg_temp.t('ann2'), 'Anne', 'Able');
update result_entries set person_id = pg_temp.t('ann2') where person_id = pg_temp.t('ann');
select is((select count(*)::int from cards where person_id = pg_temp.t('ann2')), 3, 'cards follow a record that is merged');
update people set anonymised_at = now() where id = pg_temp.t('ann2');
select is((select string_agg(distinct helm, ',') from cards where race_no <> 9), 'Name withheld', 'and lose the name with the results');
select * from finish();
rollback;
