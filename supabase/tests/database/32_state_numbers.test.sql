-- State membership numbers, one file for all clubs, parent clubs, and the State's list of people.
begin;
create extension if not exists pgtap with schema extensions;
select no_plan();
create temp table t (k text primary key, id uuid);
insert into t select 'nsw', id from orgs where type = 'state' and slug = 'nsw';
insert into t select 'wa', id from orgs where type = 'state' and slug = 'wa';
insert into t select 'season', id from seasons where org_id = (select id from t where k = 'nsw') and current_date between start_date and end_date;
grant select on t to authenticated;
create function pg_temp.t(text) returns uuid language sql as 'select id from pg_temp.t where k = $1';
create function pg_temp.err(q text) returns text language plpgsql as $$ begin execute q; return 'ok'; exception when others then return sqlerrm; end $$;
create function pg_temp.login(u text) returns void language sql as $$ select set_config('request.jwt.claims', format('{"sub":"00000000-0000-4000-8000-0000000000%s","role":"authenticated","aal":"aal2"}', u), true), set_config('role', 'authenticated', true) $$;
create function pg_temp.logout() returns void language sql as $$ select set_config('role', 'postgres', true), set_config('request.jwt.claims', '', true) $$;
with x as (insert into orgs (type, name, short_name, slug, state_id, parent_id, status)
  select 'club', 'Number Club ' || upper(k), 'NUM' || upper(k), 'num-' || k, pg_temp.t(s), pg_temp.t(s), 'active' from (values ('a','nsw'),('b','nsw'),('c','nsw'),('w','wa')) v(k, s) returning id, slug)
insert into t select slug, id from x;
insert into auth.users (id, instance_id, aud, role, email, email_confirmed_at) select ('00000000-0000-4000-8000-0000000000' || u)::uuid, '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', u || '@number.example', now() from unnest(array['e1','e2','e3']) u;
insert into user_roles (auth_user_id, org_id, role) values ('00000000-0000-4000-8000-0000000000e1', pg_temp.t('nsw'), 'registrar'), ('00000000-0000-4000-8000-0000000000e2', pg_temp.t('num-b'), 'membership_secretary'), ('00000000-0000-4000-8000-0000000000e3', pg_temp.t('wa'), 'registrar');
update feature_flags set enabled = true where key = 'members' and scope_org_id = pg_temp.t('nsw');
create function pg_temp.up(p_rows jsonb, p_save boolean default false) returns text language sql as $$
  select string_agg((x ->> 'line') || ' ' || (x ->> 'status') || coalesce(': ' || (x ->> 'reason'), ''), '; ' order by (x ->> 'line')::int) from jsonb_array_elements(import_state_members(pg_temp.t('nsw'), pg_temp.t('season'),
    (select jsonb_agg(r || jsonb_build_object('line', n + 1, 'club_id', pg_temp.t('num-' || (r ->> 'c'))) - 'c') from jsonb_array_elements(p_rows) with ordinality q(r, n)), p_save) -> 'rows') x $$;
create function pg_temp.who(p_family text) returns text language sql as $$
  select string_agg(x ->> 'given_name' || ' @' || (x ->> 'parent_club') || case when x ->> 'full_at' is null then '' else '*' end || ' [' || (select string_agg(m ->> 'club' || ' ' || (m ->> 'type'), ', ' order by m ->> 'club') from jsonb_array_elements(x -> 'memberships') m) || ']', '; ' order by x ->> 'given_name', x ->> 'parent_club')
  from jsonb_array_elements(state_member_list(pg_temp.t('nsw'), pg_temp.t('season'))) x where x ->> 'family_name' = p_family $$;

-- ------------------------------------------------------------ one file, one person
create temp table f as select '[
  {"c":"b","person_key":"1","given_name":"Thomas","family_name":"Numb","email":"tom@number.example","type":"affiliate","home_club":"Number Club A"},
  {"c":"a","person_key":"1","given_name":"Tom","family_name":"Numb","email":"other@number.example","type":"senior","home_club":"Number Club A"},
  {"c":"a","person_key":"2","given_name":"Una","family_name":"Numb","email":"tom@number.example","type":"senior"},
  {"c":"b","person_key":"2","given_name":"Una","family_name":"Numb","type":"senior","home_club":"Number Club A"},
  {"c":"c","person_key":"3","given_name":"Una","family_name":"Numb","email":"tom@number.example","type":"senior"}]'::jsonb as j;
grant select on f to authenticated;
select pg_temp.login('e1');
select is(pg_temp.up((select j from f)), '2 created; 3 created; 4 created; 5 created; 6 created', 'the check reads every club together');
select is(pg_temp.who('Numb'), null, 'and saves nobody');
select is(pg_temp.up((select j from f), true), '2 created; 3 created; 4 created; 5 created; 6 created', 'the file is saved');
select is(pg_temp.who('Numb'), 'Thomas @Number Club A [Number Club A senior, Number Club B affiliate]; Una @Number Club A* [Number Club A senior, Number Club B senior]; Una @Number Club C [Number Club C senior]',
  'one record for each number in the Person column, with the home club as parent, and a star for two full memberships only');
select is(pg_temp.up((select j from f)), '2 unchanged; 3 updated; 4 updated; 5 unchanged; 6 unchanged', 'the same file again makes nobody new. The two spellings of one person change the record, one after the other');
select is(pg_temp.up('[{"c":"a","given_name":"Vic","family_name":"Numb","email":"vic@number.example"},{"c":"b","given_name":"Vic","family_name":"Numb","email":"vic@number.example"}]'),
  '2 created; 3 rejected: May be Vic Numb, who is also in this file. In the Person column, give both rows the same number if it is one person, or different numbers if not', 'without a number, a likely match in the file is not guessed');
select is(pg_temp.up('[{"c":"a","person_key":"9","given_name":"Wes","family_name":"Numb"},{"c":"a","person_key":"9","given_name":"Wes","family_name":"Numb"}]'), '2 created; 3 rejected: This person is in the file twice for this club', 'one row for each club');
select is(pg_temp.up('[{"c":"b","given_name":"Thomas","family_name":"Numb","email":"tom@number.example","person_key":"7"},{"c":"c","person_key":"7","given_name":"Thomas","family_name":"Numb","email":"tom@number.example"}]') like '2 unchanged; 3 created', true, 'someone the State has already is followed to a new club');
select is(pg_temp.err(format('select import_state_members(%L, %L, ''[{"line":2,"club_id":"%s","given_name":"X","family_name":"Y"}]'')', pg_temp.t('nsw'), pg_temp.t('season'), pg_temp.t('num-w'))), 'Every row needs a club in this State', 'not for a club of another State');
select pg_temp.login('e2');
select is(pg_temp.err(format('select import_state_members(%L, %L, ''[]'')', pg_temp.t('nsw'), pg_temp.t('season'))), 'Your role cannot upload a list here', 'a club cannot upload for the State');
select is(pg_temp.err(format('select state_member_list(%L, %L)', pg_temp.t('nsw'), pg_temp.t('season'))), 'Your role cannot see this list', 'or see the State''s people');
select pg_temp.login('e3');
select is(pg_temp.err(format('select state_member_list(%L, %L)', pg_temp.t('nsw'), pg_temp.t('season'))), 'Your role cannot see this list', 'nor can another State');

-- ------------------------------------------------------------ the State's number
select pg_temp.logout();
select is((select count(*)::int from state_members where member_no is not null and state_id = pg_temp.t('nsw') and parent_club_id in (select id from t)), 3, 'each new person has a number as soon as the club''s list is in');
select pg_temp.login('e1');
select pg_temp.logout();
select is((select count(distinct member_no)::int from state_members where parent_club_id = pg_temp.t('num-a')), 2, 'each person gets one number, whichever clubs they are in');
select ok((select bool_and(member_no ~ '^NSW-\d{4,}$') from state_members where parent_club_id = pg_temp.t('num-a')), 'it starts with the State''s letters');
select isnt((select member_no from state_members where parent_club_id = pg_temp.t('num-c')), null, 'everyone has one');
select pg_temp.login('e2');
select is((select count(*)::int from club_members(pg_temp.t('num-b'), pg_temp.t('season')) where state_no ~ '^NSW-'), 2, 'the clubs see the numbers');
select is((select count(*)::int from jsonb_array_elements(export_members(pg_temp.t('num-b'), pg_temp.t('season'))) x where x ->> 'state_no' ~ '^NSW-' and not x ? 'full_at'), 2, 'also in their download');
select pg_temp.logout();
select is((select count(*)::int from jsonb_array_elements(svc_feed_status(pg_temp.t('num-b'), now() - interval '1 day', true) -> 'memberships') x where x ->> 'state_no' ~ '^NSW-'), 2, 'and a club''s own system reads them');
create temp table n as select person_id, member_no from state_members where parent_club_id in (pg_temp.t('num-a'), pg_temp.t('num-c'));
grant select on n to authenticated;
-- Merging a numbered person into one without a number keeps the number.
select pg_temp.logout(); update state_members set member_no = null where parent_club_id = pg_temp.t('num-c'); update n set member_no = null where person_id in (select person_id from state_members where parent_club_id = pg_temp.t('num-c'));
select pg_temp.login('e1');
select lives_ok(format('select merge_people(%L, %L)', (select person_id from n where member_no is null), (select n.person_id from n join people p on p.id = n.person_id where n.member_no is not null and p.given_name = 'Una')), 'two records of one person are merged');
select pg_temp.logout();
select is((select s.member_no from state_members s where s.person_id = (select person_id from n where member_no is null)), (select n.member_no from n where n.member_no is not null and not exists (select 1 from people where id = n.person_id)), 'and the number stays');
select is(has_table_privilege('authenticated', 'state_member_counters', 'select'), false, 'nobody reads the counter');
select is(has_table_privilege('anon', 'state_member_counters', 'select'), false, 'visitors neither');
select is((select relrowsecurity from pg_class where oid = 'public.state_member_counters'::regclass), true, 'and it has row level security');

-- ------------------------------------------------------------ parent clubs
select set_config('test.sm', (select s.id::text from state_members s join people p on p.id = s.person_id where p.given_name = 'Thomas' and p.family_name = 'Numb'), true);
select pg_temp.login('e2');
select is(pg_temp.err(format('select set_parent_club(%L, %L)', current_setting('test.sm'), pg_temp.t('num-b'))), 'Only the State can change a parent club', 'a club cannot take a member over');
select pg_temp.login('e3');
select is(pg_temp.err(format('select set_parent_club(%L, %L)', current_setting('test.sm'), pg_temp.t('num-b'))), 'Only the State can change a parent club', 'nor can another State');
select pg_temp.login('e1');
select is(pg_temp.err(format('select set_parent_club(%L, %L)', current_setting('test.sm'), pg_temp.t('num-w'))), 'Choose an active club in this State', 'the parent club is in the State');
select is(pg_temp.err(format('select set_parent_club(%L, %L)', current_setting('test.sm'), pg_temp.t('num-b'))), 'ok', 'the State changes it');
select is(pg_temp.who('Numb') like 'Thomas @Number Club B [%', true, 'and it shows');
select pg_temp.logout();
select is(has_function_privilege('anon', f, 'execute'), false, 'visitors cannot call ' || f) from unnest(array['public.club_members(uuid, uuid)','public.set_parent_club(uuid, uuid)','public.state_member_list(uuid, uuid)','public.import_state_members(uuid, uuid, jsonb, boolean)']) f;

select * from finish();
rollback;
