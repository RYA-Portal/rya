-- Results: who can enter them, how they are checked, who approves them, and what the public sees.
begin;
create extension if not exists pgtap with schema extensions;
select no_plan();
create temp table t (k text primary key, id uuid default gen_random_uuid());
create function pg_temp.t(text) returns uuid language sql security definer as 'select id from pg_temp.t where k = $1';
grant select on t to authenticated, anon;
insert into t (k) values ('stateU'),('checkU'),('clubU'),('raceU'),('otherU'),('secU'),('waU'),('aryaU'),('ann'),('bob'),('cat'),('dan'),('eve');
insert into auth.users (id, instance_id, aud, role, email, email_confirmed_at) select id, '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', lower(k) || '@test.example', now() from t where k like '%U';
insert into t select slug, id from orgs where type = 'state' and slug in ('nsw','wa');
insert into t select 'arya', id from orgs where type = 'national';
insert into t select code, id from classes where code in ('IOM','DF65');
insert into t select 'season', id from seasons where org_id = pg_temp.t('nsw') and label = '2026-27';
with x as (insert into orgs (type, name, slug, state_id, status) values ('club','Res Club','res-club',pg_temp.t('nsw'),'active') returning id) insert into t select 'club', id from x;
with x as (insert into orgs (type, name, slug, state_id, status) values ('club','Res Other','res-other',pg_temp.t('nsw'),'active') returning id) insert into t select 'other', id from x;
delete from user_roles where org_id in (pg_temp.t('arya'), pg_temp.t('nsw'));
insert into user_roles (auth_user_id, org_id, role) values (pg_temp.t('stateU'), pg_temp.t('nsw'), 'state_admin'), (pg_temp.t('checkU'), pg_temp.t('nsw'), 'results_approver'), (pg_temp.t('waU'), pg_temp.t('wa'), 'state_admin'), (pg_temp.t('aryaU'), pg_temp.t('arya'), 'arya_events'),
  (pg_temp.t('clubU'), pg_temp.t('club'), 'results_officer'), (pg_temp.t('raceU'), pg_temp.t('club'), 'race_officer'), (pg_temp.t('otherU'), pg_temp.t('other'), 'club_admin'), (pg_temp.t('secU'), pg_temp.t('club'), 'membership_secretary');
insert into people (id, given_name, family_name, dob, public_name_mode) values (pg_temp.t('ann'),'Ann','Able','1970-01-01',null), (pg_temp.t('bob'),'Bob','Baker','2012-01-01',null), (pg_temp.t('cat'),'Cat','Cole','1980-01-01','hidden'), (pg_temp.t('dan'),'Dan','Van Dyk','1980-01-01','initial'), (pg_temp.t('eve'),'Eve','Ellis',null,null);
insert into state_members (person_id, state_id, parent_club_id) select id, pg_temp.t('nsw'), pg_temp.t('club') from t where k in ('ann','bob','cat','dan','eve');
insert into memberships (state_member_id, club_id, season_id, state_id, status) select sm.id, pg_temp.t('club'), pg_temp.t('season'), pg_temp.t('nsw'), 'active' from state_members sm where sm.parent_club_id = pg_temp.t('club');
create function pg_temp.login(k text) returns void language plpgsql as $$
begin
  perform set_config('request.jwt.claims', json_build_object('sub', pg_temp.t(k), 'role', 'authenticated', 'aal', 'aal2')::text, true);
  perform set_config('role', 'authenticated', true);
end $$;
create function pg_temp.logout() returns void language plpgsql as $$
begin perform set_config('role', 'postgres', true); perform set_config('request.jwt.claims', '{}', true); end $$;
create function pg_temp.as(k text, q text) returns text language plpgsql as $$
declare v text; begin
  perform pg_temp.login(k);
  begin execute q into v; exception when others then v := sqlstate || ' ' || sqlerrm; end;
  perform pg_temp.logout(); return v;
end $$;
create function pg_temp.e(n text) returns uuid language sql security definer as $$ select id from public.events where name = n $$;
create function pg_temp.s(n text, p_status text) returns uuid language sql security definer as $$ select id from public.result_sets where event_id = pg_temp.e(n) and status = p_status $$;
create function pg_temp.mails(p_code text) returns text language sql as $$ select coalesce(string_agg(split_part(recipient, '@', 1), ',' order by recipient), '') from public.email_outbox where code = p_code and recipient like '%@test.example' $$;
insert into events (org_id, state_id, name, start_date, end_date, tier, status, class_ids) values
  (pg_temp.t('club'), pg_temp.t('nsw'), 'Res Day', '2026-11-07', '2026-11-07', 'club', 'completed', array[pg_temp.t('IOM')]), (pg_temp.t('club'), pg_temp.t('nsw'), 'Res Cup', '2026-11-14', '2026-11-14', 'state', 'completed', array[pg_temp.t('IOM')]),
  (pg_temp.t('nsw'), pg_temp.t('nsw'), 'Res State Own', '2026-11-15', '2026-11-15', 'regional', 'completed', array[pg_temp.t('IOM')]), (pg_temp.t('club'), pg_temp.t('nsw'), 'Res Future', '2030-11-15', '2030-11-15', 'club', 'provisional', array[pg_temp.t('IOM')]);
-- Ann, Bob, Cat, Dan and a guest, in that order, twice.
create function pg_temp.sheet(p_more jsonb default '{}') returns jsonb language sql as $$
  select jsonb_build_object('entries', '[{"sail_no":"1","helm":"Ann  Able"},{"sail_no":"2","helm":"bob baker"},{"sail_no":"3","helm":"Cat Cole"},{"sail_no":"4","helm":"Dan van Dyk"},{"sail_no":"5","helm":"Gus de Guest","club":"Far Club"}]'::jsonb,
    'races', '[{"no":1,"results":[{"e":0,"place":1},{"e":1,"place":2},{"e":2,"place":3},{"e":3,"place":4},{"e":4,"code":"dnf"}]},{"no":2,"results":[{"e":0,"place":1},{"e":1,"place":2},{"e":2,"place":3},{"e":3,"place":4},{"e":4,"place":5}]}]'::jsonb) || p_more $$;
grant execute on all functions in schema pg_temp to authenticated;
create function pg_temp.save(k text, n text, p jsonb default pg_temp.sheet()) returns text language sql as $$ select case when r ~ '^[0-9a-f-]{36}$' then 'ok' else r end from pg_temp.as(k, format('select public.save_results(pg_temp.e(%L), %L)', n, p)) r $$;

-- ------------------------------------------------------------ closed until a State opens them
select is(pg_temp.save('clubU', 'Res Day'), '22023 Results are not open in this State yet', 'closed to begin with');
update feature_flags set enabled = true where key = 'results' and scope_org_id = pg_temp.t('nsw');

-- ------------------------------------------------------------ who can enter them
select is((select string_agg(k || ' ' || left(pg_temp.save(k, 'Res Day'), 5), ', ' order by k) from unnest(array['clubU','raceU','otherU','secU','stateU','waU','aryaU']) k), 'aryaU 42501, clubU ok, otherU 42501, raceU ok, secU 42501, stateU 42501, waU 42501', 'a club day: its race people');
select is((select string_agg(k || ' ' || left(pg_temp.save(k, 'Res Cup'), 5), ', ' order by k) from unnest(array['clubU','raceU','otherU','secU','stateU','waU','aryaU']) k), 'aryaU 42501, clubU ok, otherU 42501, raceU ok, secU 42501, stateU ok, waU 42501', 'a State event: the host and the State');
select is((select count(*)::int from result_sets where event_id = pg_temp.e('Res Day')), 1, 'saving again changes the draft');
select is((select string_agg(e.sail_no || ':' || coalesce(p.given_name, '-') || ':' || k.code, ' ' order by e.sail_no) from result_entries e left join people p on p.id = e.person_id left join classes k on k.id = e.class_id where e.set_id = pg_temp.s('Res Day', 'draft')), '1:Ann:IOM 2:Bob:IOM 3:Cat:IOM 4:Dan:IOM 5:-:IOM', 'the host''s members are matched by name, and the class comes from the event');
select is(pg_temp.save('clubU', 'Res Day', pg_temp.sheet('{"entries":[{"sail_no":"1","helm":"Ann Able"},{"sail_no":"9","helm":"ann able"}],"races":[]}')), '22023 ann able is in the list twice. Each helm has one line', 'a helm has one line');
select is(pg_temp.save('clubU', 'Res Day', pg_temp.sheet('{"races":[{"no":1,"results":[{"e":9,"place":1}]}]}')), '22023 Race 1: a boat that is not in the list, or not in this fleet', 'every result is for a boat in the list');
select is(pg_temp.save('clubU', 'Res Day', pg_temp.sheet('{"races":[{"no":1,"results":[{"e":1,"code":"ABC"}]}]}')), '22023 Race 1: the code ABC is not known', 'a code that nobody knows is refused');
select is(pg_temp.save('clubU', 'Res Day', pg_temp.sheet('{"races":[{"no":1},{"no":1}]}')), '22023 A race number, or a boat in a race, is there twice', 'and a race that is there twice');
select is((select count(*)::int from results t join races c on c.id = t.race_id where c.set_id = pg_temp.s('Res Day', 'draft')), 10, 'a save that is refused changes nothing');
select is(pg_temp.as('clubU', 'update public.results set place = 9 returning 1'), '42501 permission denied for table results', 'nobody writes to the tables');
select is((select string_agg(k || pg_temp.as(k, 'select count(*) from public.result_sets where event_id = pg_temp.e(''Res Day'')'), ' ' order by k) from unnest(array['clubU','otherU','secU','stateU','waU']) k), 'clubU1 otherU0 secU1 stateU1 waU0', 'the club and its State can read a draft');

-- ------------------------------------------------------------ a club's own event
select is((select count(*)::int from results_public), 0, 'a draft is not public');
select is(pg_temp.as('clubU', $$ select public.finish_results(pg_temp.s('Res Day','draft')) $$), '22023 Not ready yet: 1 helm is not matched to a member: Gus de Guest. Check the names, or mark them as guests', 'every helm is a member or a guest');
select is(pg_temp.as('clubU', $$ select public.post_results(pg_temp.s('Res Day','draft')) $$), '', 'but it can be shown as provisional');
set local role anon;
select is((select status || ' ' || jsonb_array_length(races) from results_public), 'provisional 2', 'the public sees it, marked provisional');
select is((select string_agg(rank || ' ' || name, ', ' order by rank) from result_lines_public), '1 Ann Able, 2 B. Baker, 3 Name withheld, 4 D. Van Dyk, 5 G. de Guest', 'an adult in full, a junior and a guest by initial, and those who chose as they chose');
reset role;
select is(pg_temp.as('otherU', $$ select public.guests_in_results(pg_temp.s('Res Day','provisional')) $$), '42501 You cannot change these results', 'another club cannot touch it');
select pg_temp.as('raceU', $$ select public.guests_in_results(pg_temp.s('Res Day','provisional')) $$);
update result_sets set protest_until = now() + interval '1 hour', hearing_open = true where id = pg_temp.s('Res Day','provisional');
select matches(pg_temp.as('raceU', $$ select public.finish_results(pg_temp.s('Res Day','provisional')) $$), 'Protests can still be lodged until .*; A hearing is still open$', 'nothing is final before protests are over');
update result_sets set protest_until = now() - interval '1 hour', hearing_open = false where id = pg_temp.s('Res Day','provisional');
select is(pg_temp.as('raceU', $$ select public.finish_results(pg_temp.s('Res Day','provisional')) $$), 'published', 'a club publishes its own event');
select matches(pg_temp.as('raceU', $$ select public.finish_results(pg_temp.s('Res Day','published')) $$), 'sent already', 'once');

-- ------------------------------------------------------------ a correction
select pg_temp.save('raceU', 'Res Day', pg_temp.sheet('{"races":[{"no":1,"results":[{"e":0,"code":"DSQ"},{"e":1,"place":2},{"e":2,"place":3},{"e":3,"place":4},{"e":4,"place":5}]}]}'));
select is((select version || ' ' || status from results_public), '1 published', 'the published version stays while a new one is written');
select is(pg_temp.as('raceU', $$ select public.finish_results(pg_temp.s('Res Day','draft')) $$), '22023 Not ready yet: 1 helm is not matched to a member: Gus de Guest. Check the names, or mark them as guests; Say what has changed since the published results, and why', 'a new version needs a reason');
select pg_temp.save('raceU', 'Res Day', pg_temp.sheet('{"reason_code":"protest_decision","reason":"Boat 1 disqualified from race 1","races":[{"no":1,"results":[{"e":0,"code":"DSQ"},{"e":1,"place":2},{"e":2,"place":3},{"e":3,"place":4},{"e":4,"place":5}]}]}'));
select pg_temp.as('raceU', $$ select public.guests_in_results(pg_temp.s('Res Day','draft')) $$);
select is(pg_temp.as('raceU', $$ select public.finish_results(pg_temp.s('Res Day','draft')) $$), 'published', 'then it replaces the old one');
select is((select version || ' ' || reason from results_public), '2 Boat 1 disqualified from race 1', 'and the public page says what changed');
select is((select string_agg(rank || ' ' || sail_no, ', ' order by rank) from result_lines_public), '1 2, 2 3, 3 4, 4 5, 5 1', 'with the new places');
select is((select string_agg(status, ' ' order by version) from result_sets where event_id = pg_temp.e('Res Day')), 'replaced published', 'the old one is kept');

-- ------------------------------------------------------------ names
select is(pg_temp.as('raceU', format('select public.fix_result_entry(%L, %L)', (select id from result_entries where set_id = pg_temp.s('Res Day','published') and sail_no = '5'), jsonb_build_object('person_id', pg_temp.t('eve')))), '42501 Choose one of your own members', 'only someone the caller may see');
insert into user_roles (auth_user_id, org_id, role) values (pg_temp.t('raceU'), pg_temp.t('club'), 'club_admin');
select is(pg_temp.as('raceU', format('select public.fix_result_entry(%L, %L)', (select id from result_entries where set_id = pg_temp.s('Res Day','published') and sail_no = '5'), jsonb_build_object('person_id', pg_temp.t('eve')))), '', 'a name can be put right with no new version');
select is((select name from result_lines_public where sail_no = '5'), 'E. Ellis', 'and shows by initial when the age is not known');
select matches(pg_temp.as('raceU', format('select public.fix_result_entry(%L, %L)', (select id from result_entries where set_id = pg_temp.s('Res Day','published') and sail_no = '5'), jsonb_build_object('person_id', pg_temp.t('ann')))), 'already in these results', 'not someone who is there already');
update people set given_name = 'Former', family_name = 'member 1', dob = null, anonymised_at = now() where id = pg_temp.t('dan');
select is((select name || ' ' || (select helm from result_entries e where e.id = l.id) from result_lines_public l where sail_no = '4'), 'Name withheld Name withheld', 'an old record that is removed leaves the place and not the name');

-- ------------------------------------------------------------ a State event
select is(app.match_helm(pg_temp.e('Res State Own'), 'Eve Ellis', null, '77', pg_temp.t('IOM'), null), pg_temp.t('eve'), 'at a State event, the only member with that name');
select is(app.match_helm((select id from events where name = 'Res Day'), 'Eve Ellis', null, '77', null, 'Nowhere'), pg_temp.t('eve'), 'at a club day, a member of the host');
select pg_temp.as('clubU', $$ select public.guests_in_results(pg_temp.s('Res Cup','draft')) $$);
delete from email_outbox;
select is(pg_temp.as('clubU', $$ select public.finish_results(pg_temp.s('Res Cup','draft')) $$), 'submitted', 'the host sends it to the State');
select is(pg_temp.mails('RESULTS_SUBMITTED'), 'checku,stateu', 'which hears about it');
select is((select status from results_public where event_id = pg_temp.e('Res Cup')), 'submitted', 'the public sees that it is not final');
select matches(pg_temp.save('clubU', 'Res Cup'), 'being checked', 'it cannot change while it is checked');
select is((select string_agg(k || ' ' || left(pg_temp.as(k, $$ select public.decide_results(pg_temp.s('Res Cup','submitted'), false) $$), 5), ', ' order by k) from unnest(array['clubU','raceU','otherU','waU','aryaU','checkU']) k), 'aryaU 42501, checkU 22023, clubU 42501, otherU 42501, raceU 42501, waU 42501', 'only the State decides, and a no needs a reason');
select is(pg_temp.as('checkU', $$ select public.decide_results(pg_temp.s('Res Cup','submitted'), false, 'Boat 5 was in the wrong class') $$), '', 'sent back');
select is((select status || ' ' || comment from result_sets where event_id = pg_temp.e('Res Cup')) || ' ' || pg_temp.mails('RESULTS_RETURNED'), 'provisional Boat 5 was in the wrong class clubu,raceu', 'it is provisional again, and the host knows why');
select is(pg_temp.as('clubU', $$ select public.finish_results(pg_temp.s('Res Cup','provisional')) $$), 'submitted', 'sent again');
select is((select count(*)::int from app.results_problems(pg_temp.s('Res Cup','submitted')) where not stop), 6, 'the State sees what to look at: no notice, one guest, four boats with no record');
select is(pg_temp.as('checkU', $$ select public.decide_results(pg_temp.s('Res Cup','submitted'), true) $$), '', 'approved');
select is((select status from results_public where event_id = pg_temp.e('Res Cup')) || ' ' || pg_temp.mails('RESULTS_PUBLISHED'), 'published clubu,raceu', 'published, and the host knows');
select is((select string_agg(decision, ' ' order by decision) from approvals where process_code = 'RESULTS_PUBLISH' and to_org_id = pg_temp.t('nsw')), 'approved returned', 'both decisions are on record');
select is(pg_temp.as('clubU', $$ select public.withdraw_results(pg_temp.s('Res Cup','published'), 'x') $$), '42501 You cannot take down these results', 'the host cannot take approved results down');
select pg_temp.as('checkU', $$ select public.set_results_appeal(pg_temp.s('Res Cup','published'), true) $$);
select is((select under_appeal from results_public where event_id = pg_temp.e('Res Cup')), true, 'an appeal shows');
select is(pg_temp.as('checkU', $$ select public.withdraw_results(pg_temp.s('Res Cup','published'), 'Not sailed to its Notice of Race') $$), '', 'the State can take them down');
select is((select status || ' ' || reason from results_public where event_id = pg_temp.e('Res Cup')) || (select count(*) from result_lines_public l join results_public r on r.id = l.set_id where r.event_id = pg_temp.e('Res Cup')), 'withdrawn Not sailed to its Notice of Race0', 'the page says why, and shows no places');
select pg_temp.save('stateU', 'Res State Own'); select pg_temp.as('stateU', $$ select public.guests_in_results(pg_temp.s('Res State Own','draft')) $$);
select is(pg_temp.as('stateU', $$ select public.finish_results(pg_temp.s('Res State Own','draft')) $$), 'published', 'a State publishes an event it runs itself');
select pg_temp.save('clubU', 'Res Future');
select matches(pg_temp.as('clubU', $$ select public.finish_results(pg_temp.s('Res Future','draft')) $$), 'The event has not started', 'no results before the event');
select is(pg_temp.as('clubU', $$ select public.delete_results(pg_temp.s('Res Future','draft')) $$), '', 'a draft can go');

-- ------------------------------------------------------------ formats and series
select matches(pg_temp.as('otherU', $$ select public.save_format(pg_temp.t('club'), null, '{"name":"Mine","specs":[{"type":"scratch","count":5}]}') $$), '^42501', 'another club''s formats are its own');
select matches(pg_temp.as('raceU', $$ select public.save_format(pg_temp.t('club'), null, '{"name":"Mine","drop_after":"8,4","specs":[{"type":"scratch","count":5}]}') $$), 'Write the drops like', 'drops have to make sense');
select matches(pg_temp.as('raceU', $$ select public.save_format(pg_temp.t('club'), (select id from public.racing_formats where org_id is null limit 1), '{"name":"Mine","specs":[{"type":"scratch","count":5}]}') $$), 'Make a copy', 'the standard formats stay as they are');
insert into t select 'format', pg_temp.as('raceU', $$ select public.save_format(pg_temp.t('club'), null, '{"name":"Mine","drop_after":"","system":"low","duty_average":true,"specs":[{"type":"scratch","count":5}]}') $$)::uuid;
insert into t select 'series', pg_temp.as('raceU', $$ select public.save_series(pg_temp.t('club'), null, jsonb_build_object('name', 'Res Series', 'season_id', pg_temp.t('season'), 'format_id', pg_temp.t('format'), 'min_races', 1, 'events', jsonb_build_array(jsonb_build_object('id', pg_temp.e('Res Day')), jsonb_build_object('id', pg_temp.e('Res State Own'))))) $$)::uuid;
set local role anon;
select is((select string_agg(rank || ' ' || name || ' ' || trim_scale(nett), ', ' order by rank, name) from series_lines_public), '1 B. Baker 5, 2 Ann Able 8, 3 Name withheld 8, 4 D. van Dyk 14, 5 Name withheld 15, 6 E. Ellis 16, 7 G. de Guest 17', 'the series adds the days up, for the public');
select is((select season || ' ' || format || ' ' || slug from series_public), '2026-27 Mine res-series', 'under its own address');
reset role;
select is(pg_temp.as('raceU', $$ select public.finish_series(pg_temp.t('series'), true) $$), '', 'it can end');
select is((select status from series where id = pg_temp.t('series')), 'completed', 'and is final');
select matches(pg_temp.as('otherU', $$ select public.series_table(pg_temp.t('series'))::text $$), '^42501', 'another club cannot open it');
select ok(pg_temp.as('secU', $$ select public.series_table(pg_temp.t('series')) $$)::jsonb -> 'lines' -> 0 ->> 'helm' = 'bob baker', 'its own people can');
update series set restrictions = '{"members_only":true}' where id = pg_temp.t('series'); select app.score_series(pg_temp.t('series'));
select is((select count(*)::int from series_standings where series_id = pg_temp.t('series')), 5, 'a series for members leaves the guest out');
update feature_flags set enabled = false where key = 'results';
select is((select count(*)::int from results_public) + (select count(*)::int from result_lines_public) + (select count(*)::int from series_public) + (select count(*)::int from series_lines_public), 0, 'closing results takes all of them off the site');
update feature_flags set enabled = true where key = 'results';

-- ------------------------------------------------------------ reminders
insert into events (org_id, state_id, name, start_date, end_date, tier, status) values (pg_temp.t('club'), pg_temp.t('nsw'), 'Res Late', current_date - 4, current_date - 4, 'state', 'completed');
update events set results_url = 'https://x.example/' where tier <> 'club' and name <> 'Res Late' and org_id <> pg_temp.t('club'); delete from email_outbox;
select is(app.remind_results(), 0, 'no reminders while they are switched off');
update app_settings set value = 'true' where key = 'event_reminders'; select app.remind_results(); select app.remind_results();
select is(pg_temp.mails('RESULTS_DUE'), 'clubu,raceu', 'the host is reminded of results, once');
select pg_temp.save('clubU', 'Res Late', pg_temp.sheet('{"reason":"x","reason_code":"data_fix"}')); select pg_temp.as('clubU', $$ select public.guests_in_results(pg_temp.s('Res Late','draft')) $$); select pg_temp.as('clubU', $$ select public.finish_results(pg_temp.s('Res Late','draft')) $$);
update result_sets set submitted_at = now() - interval '6 days' where event_id = pg_temp.e('Res Late'); select app.remind_results(); select app.remind_results();
select is(pg_temp.mails('RESULTS_WAITING'), 'checku,stateu', 'after 5 days the State is reminded');
update result_sets set submitted_at = now() - interval '11 days' where event_id = pg_temp.e('Res Late'); delete from email_outbox; select app.remind_results();
select is(pg_temp.mails('RESULTS_WAITING'), 'stateu', 'after 10, its admin');
select is(app.email_path('RESULTS_RETURNED', null, 'event', pg_temp.e('Res Late')), '/org/' || pg_temp.t('club') || '/results/' || pg_temp.e('Res Late'), 'an email opens the results');

-- ------------------------------------------------------------ names offered while typing
select is(left(pg_temp.as('otherU', $$ select public.results_helms(pg_temp.e('Res Day')) $$), 5), '42501', 'another club gets no list of names');
select ok(pg_temp.as('raceU', $$ select public.results_helms(pg_temp.e('Res Cup'))::text $$) ~* 'ann able', 'the race officer gets the helms of the club''s other results');
select ok(pg_temp.as('raceU', $$ select public.results_helms(pg_temp.e('Res Cup'))::text $$) !~ 'Name withheld', 'and no name that was withheld');

-- ------------------------------------------------------------ one person, two records
insert into t values ('ann2'); insert into people (id, given_name, family_name) values (pg_temp.t('ann2'), 'Anne', 'Able');
insert into state_members (person_id, state_id, parent_club_id) values (pg_temp.t('ann2'), pg_temp.t('nsw'), pg_temp.t('club'));
select is(pg_temp.as('stateU', $$ select public.merge_people(pg_temp.t('ann2'), pg_temp.t('ann')) $$), '', 'two records are merged');
select ok((select count(*) from result_entries where person_id = pg_temp.t('ann2')) > 0, 'and the results go with the one that stays');
select * from finish();
rollback;
