-- Lists in and out: downloads and their log, checking and saving an upload, and undoing it.
begin;
create extension if not exists pgtap with schema extensions;
select no_plan();
create temp table t (k text primary key, id uuid default gen_random_uuid());
create temp table kv (k text primary key, v jsonb);
grant select on t to authenticated; grant select, insert on kv to authenticated;
create function pg_temp.t(text) returns uuid language sql as 'select id from pg_temp.t where k = $1';
create function pg_temp.v(text) returns jsonb language sql as 'select v from pg_temp.kv where k = $1';
insert into t (k) values ('secA'),('secB'),('race'),('reg'),('regW'),('sys'),('season'),('next'),('old'),('seasonW');
insert into auth.users (id, instance_id, aud, role, email, email_confirmed_at) select id, '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'l' || lower(k) || '@test.example', now() from t where k in ('secA','secB','race','reg','regW','sys');
insert into t select slug, id from orgs where type = 'state' and slug in ('nsw','wa');
with x as (insert into orgs (type, name, slug, state_id, status) values ('club','List Club A','list-a',pg_temp.t('nsw'),'active'), ('club','List Club B','list-b',pg_temp.t('nsw'),'active') returning id, slug) insert into t select slug, id from x;
insert into seasons (id, org_id, label, start_date, end_date) values (pg_temp.t('season'), pg_temp.t('nsw'), '2090-91', current_date - 30, current_date + 300), (pg_temp.t('next'), pg_temp.t('nsw'), '2091-92', current_date + 301, current_date + 660),
  (pg_temp.t('old'), pg_temp.t('nsw'), '2089-90', current_date - 400, current_date - 31), (pg_temp.t('seasonW'), pg_temp.t('wa'), '2090-91', current_date - 30, current_date + 300);
insert into user_roles (auth_user_id, org_id, role) values (pg_temp.t('secA'), pg_temp.t('list-a'), 'membership_secretary'), (pg_temp.t('secB'), pg_temp.t('list-b'), 'club_admin'), (pg_temp.t('race'), pg_temp.t('list-a'), 'race_officer'),
  (pg_temp.t('reg'), pg_temp.t('nsw'), 'state_admin'), (pg_temp.t('regW'), pg_temp.t('wa'), 'state_admin'), (pg_temp.t('sys'), (select id from orgs where type = 'national'), 'system_admin');
create function pg_temp.login(k text) returns void language plpgsql as $$
begin
  perform set_config('request.jwt.claims', json_build_object('sub', pg_temp.t(k), 'role', 'authenticated', 'aal', 'aal2')::text, true);
  perform set_config('role', 'authenticated', true);
end $$;
create function pg_temp.logout() returns void language plpgsql as $$
begin perform set_config('role', 'postgres', true); perform set_config('request.jwt.claims', '{}', true); end $$;
create function pg_temp.up(p_rows jsonb, p_save boolean default false, p_area text default 'memberships', p_club text default 'list-a', p_season text default 'season', p_map jsonb default null, p_end uuid[] default '{}') returns jsonb language plpgsql as $$
begin return import_list(pg_temp.t(p_club), p_area, pg_temp.t(p_season), (select jsonb_agg(x || jsonb_build_object('line', n + 1)) from jsonb_array_elements(p_rows) with ordinality y(x, n)), p_save, p_map, p_end);
exception when others then return jsonb_build_object('error', sqlstate, 'message', sqlerrm); end $$;
create function pg_temp.absent(j jsonb) returns text language sql as $$ select string_agg(coalesce(x ->> 'name', x #>> '{}'), ', ' order by n) from jsonb_array_elements(j -> 'absent') with ordinality y(x, n) $$;
-- The outcome of each row, in order.
create function pg_temp.outcome(j jsonb) returns text language sql as $$ select coalesce(j ->> 'message', (select string_agg(x ->> 'status', ' ' order by n) from jsonb_array_elements(j -> 'rows') with ordinality y(x, n))) $$;
create function pg_temp.try(q text) returns text language plpgsql as $$ begin execute q; return 'ok'; exception when others then return sqlstate; end $$;
create function pg_temp.get(p_family text, p_given text, p_col text) returns text language sql as $$ select to_jsonb(c) ->> p_col from club_members(pg_temp.t('list-a'), pg_temp.t('season')) c where family_name = p_family and given_name = p_given $$;
insert into kv values ('file', '[{"ext_id":"007","given_name":"Ann","family_name":"Able","dob":"1970-01-01","email":"able@test.example","phone":"0400 000 001","type":"senior","paid":"true"},
  {"ext_id":"8","given_name":"Bo","family_name":"Able","email":"able@test.example","type":"junior"}, {"given_name":"Cy","family_name":"Cole","email":"not an email"}, {"given_name":"Di"},
  {"given_name":"Ed","family_name":"East","dob":"31/31/1970"}, {"given_name":"Flo","family_name":"Fox","home_club":"List Club B"}, {"given_name":"Flo","family_name":"Fox"}]');

-- ------------------------------------------------------------ who may upload, and when
select pg_temp.login('secA');
select is(pg_temp.outcome(pg_temp.up(pg_temp.v('file'))), 'Member records are not open in this State yet', 'nothing goes in while the State is closed');
select pg_temp.logout();
update feature_flags set enabled = true where key = 'members';
select pg_temp.login('secB');
select is(pg_temp.up(pg_temp.v('file')) ->> 'error', '42501', 'not into another club');
select pg_temp.logout();
select pg_temp.login('race');
select is(pg_temp.up(pg_temp.v('file')) ->> 'error', '42501', 'nor by a race officer');
select pg_temp.logout();
select pg_temp.login('regW');
select is(pg_temp.up(pg_temp.v('file')) ->> 'error', '42501', 'nor by another State');
select pg_temp.logout();
select pg_temp.login('sys');
select is(pg_temp.up(pg_temp.v('file')) ->> 'error', '42501', 'nor by a system admin');
select pg_temp.logout();

-- ------------------------------------------------------------ checking, then saving
select pg_temp.login('secA');
select is(pg_temp.up(pg_temp.v('file'), p_season => 'seasonW') ->> 'error', '22023', 'the season is this State''s');
select is(pg_temp.up(pg_temp.v('file'), p_season => 'old') ->> 'error', '22023', 'and has not ended');
select is(pg_temp.up('[]') ->> 'error', '22023', 'a file with no rows is refused');
select is(pg_temp.up((select jsonb_agg('{"given_name":"A"}'::jsonb) from generate_series(1, 301))) ->> 'error', '22023', 'and one that is too long');
insert into kv values ('check', pg_temp.up(pg_temp.v('file')));
select is(pg_temp.outcome(pg_temp.v('check')), 'created created rejected rejected rejected created rejected', 'the check says what each row will do');
select is((select string_agg(x ->> 'reason', ' | ') from jsonb_array_elements(pg_temp.v('check') -> 'rows') x where x ? 'reason'), 'Check the email | Needs a given name and a family name | Check the dates and the yes or no columns | This person is in the file twice', 'with a reason for each refusal');
select is(pg_temp.v('check') #>> '{rows,1,line}', '3', 'and the line in the file');
select pg_temp.logout();
select is((select count(*)::int from memberships where club_id = pg_temp.t('list-a')) + (select count(*)::int from people where family_name in ('Able','Fox')) + (select count(*)::int from sync_log where club_id = pg_temp.t('list-a')), 0, 'a check saves nothing');
select pg_temp.login('secA');
insert into kv values ('save', pg_temp.up(pg_temp.v('file'), true, p_map => '{"Surname":"family_name"}'));
select is(pg_temp.outcome(pg_temp.v('save')), pg_temp.outcome(pg_temp.v('check')), 'saving does what the check said');
select is(pg_temp.get('Able','Ann','status') || ' ' || pg_temp.get('Able','Ann','paid') || ' ' || pg_temp.get('Able','Bo','type'), 'pending true junior', 'the members wait for the State, with their details');
select is(pg_temp.get('Fox','Flo','parent_club'), 'List Club B', 'a home club in the State is the parent club');
select is((select csv_mapping ->> 'Surname' from club_data_config where club_id = pg_temp.t('list-a') and area = 'memberships'), 'family_name', 'the columns are kept for next time');
select pg_temp.logout();
select is((select concat_ws(' ', source, created, updated, unchanged, rejected, reasons, by_user = pg_temp.t('secA')) from sync_log where club_id = pg_temp.t('list-a')), 'csv 3 0 0 4 [] t', 'the upload is logged with counts and no names');
select is((select string_agg(distinct source, ' ') from memberships where club_id = pg_temp.t('list-a')), 'csv', 'and the memberships say where they came from');

-- ------------------------------------------------------------ the same file again, and changes
select pg_temp.login('secA');
select is(pg_temp.outcome(pg_temp.up('[{"ext_id":"7","given_name":"ANN","family_name":"Able","phone":"0400000001","email":"","paid":"true"},{"given_name":"Flo","family_name":"Fox"}]', true)), 'unchanged unchanged', 'lost zeros, capitals, spaces and empty cells change nothing');
select is(pg_temp.get('Able','Ann','ext_id') || pg_temp.get('Able','Ann','email'), '007able@test.example', 'and clear nothing');
insert into kv values ('ch', pg_temp.up('[{"ext_id":"007","given_name":"Ann","family_name":"Baker","phone":"0400 000 009"}]', true));
select is(pg_temp.v('ch') #> '{rows,0,changes}', '[{"field":"phone","new":"0400 000 009","old":"0400 000 001"},{"field":"family_name","new":"Baker","old":"Able"}]', 'a change is shown with the old value');
select is(pg_temp.get('Baker','Ann','phone'), '0400 000 009', 'and made');
select is(pg_temp.absent(pg_temp.v('ch')), 'Bo Able, Flo Fox', 'members who are not in the file are listed');
select is(pg_temp.get('Able','Bo','status'), 'pending', 'and left alone');
select is(pg_temp.up('[{"ext_id":"8","given_name":"Zed","family_name":"Zane"}]') #>> '{rows,0,reason}', 'Member number 8 belongs to Bo Able. Check the number', 'a number that belongs to someone else is stopped');
select lives_ok(format('select end_membership(%L, true)', pg_temp.get('Fox','Flo','membership_id')), 'a membership ends');
select is(pg_temp.outcome(pg_temp.up('[{"given_name":"Flo","family_name":"Fox"}]', true)) || ' ' || pg_temp.get('Fox','Flo','status'), 'back pending', 'and a file with the member takes them back');

-- ------------------------------------------------------------ someone who may already be recorded
select is(pg_temp.outcome(pg_temp.up('[{"given_name":"Annie","family_name":"Baker","email":"able@test.example"}]', true)), 'possible', 'a shared email is a question');
insert into kv values ('ask', pg_temp.up('[{"given_name":"Ann","family_name":"Baker","email":"other@test.example"}]'));
select is(pg_temp.v('ask') #>> '{rows,0,matches,0,why}', 'name, in this club', 'and so is the same name with another email');
select is(pg_temp.absent(pg_temp.v('ask')) like '%Ann Baker%', false, 'who is not called missing');
select is(pg_temp.outcome(pg_temp.up(jsonb_build_array(jsonb_build_object('given_name','Ann','family_name','Baker','email','other@test.example','person_id',pg_temp.v('ask') #>> '{rows,0,matches,0,person_id}')), true)), 'updated', 'the answer "same person" updates them');
select is(pg_temp.outcome(pg_temp.up('[{"given_name":"Ann","family_name":"Baker","email":"new@test.example","new":true}]', true)), 'created', 'and "someone else" adds them');
select is(pg_temp.up(jsonb_build_array(jsonb_build_object('given_name','Not','family_name','Her','person_id',pg_temp.v('ask') #>> '{rows,0,matches,0,person_id}'))) #>> '{rows,0,reason}', 'That person does not match these details', 'nobody is linked to someone who does not match');
select pg_temp.logout();
select ok((select count(*) from sensitive_read_log where user_id = pg_temp.t('secA')) >= 2, 'a match shown in a check is logged');

-- ------------------------------------------------------------ details another club keeps, or the State has confirmed
select pg_temp.login('secB');
insert into kv values ('b', pg_temp.up('[{"ext_id":"B1","given_name":"Gus","family_name":"Good","arya_no":"G1","dob":"1960-02-02","phone":"0411 111 111"}]', true, p_club => 'list-b'));
select pg_temp.logout();
select pg_temp.login('secA');
insert into kv values ('g', pg_temp.up('[{"given_name":"Gus","family_name":"Good","arya_no":"g1","phone":"0422 222 222"}]', true));
select is(pg_temp.outcome(pg_temp.v('g')), 'created', 'an ARYA number links to the person in the other club');
select matches(pg_temp.v('g') #>> '{rows,0,warning}', '^List Club B keeps', 'and says who keeps the details');
insert into kv values ('g2', pg_temp.up('[{"given_name":"Gus","family_name":"Good","arya_no":"g1","phone":"0411 111 111","dob":"1960-02-02"}]')), ('g3', pg_temp.up('[{"given_name":"Gus","family_name":"Good","arya_no":"g1","phone":"0499 999 999","dob":"1950-01-01"}]'));
select is(pg_temp.v('g2'), pg_temp.v('g3'), 'a right guess at hidden details looks the same as a wrong one');
select is((select concat(x ->> 'phone', x ->> 'dob', x ->> 'news') from jsonb_array_elements(export_members(pg_temp.t('list-a'), pg_temp.t('season'))) x where x ->> 'family_name' = 'Good'), '', 'and hidden details are not in the download');
select pg_temp.logout();
select is((select phone from state_members s join people p on p.id = s.person_id where p.arya_no = 'G1'), '0411 111 111', 'the other club''s details stay');
select pg_temp.login('reg');
select ok((decide_members(array[pg_temp.get('Able','Bo','membership_id')::uuid, pg_temp.get('Fox','Flo','membership_id')::uuid], true, null) ->> 'decided')::int >= 1, 'the State approves one');
select pg_temp.logout();
update people set confirmed_at = now() where family_name = 'Fox';
select pg_temp.login('secA');
insert into kv values ('conf', pg_temp.up('[{"given_name":"Flo","family_name":"Fox","dob":"1980-08-08","type":"social"}]', true));
select is(pg_temp.outcome(pg_temp.v('conf')) || ' ' || (pg_temp.get('Fox','Flo','dob') is null) || ' ' || pg_temp.get('Fox','Flo','type'), 'updated true social', 'a confirmed person keeps their date of birth, and the rest is saved');
select matches(pg_temp.v('conf') #>> '{rows,0,warning}', 'State has confirmed', 'with a warning');

-- ------------------------------------------------------------ next season from this one
insert into kv values ('roll', pg_temp.up((select jsonb_agg(x - array['paid','paid_on','status','news','parent_club','details_hidden']) from jsonb_array_elements(export_members(pg_temp.t('list-a'), pg_temp.t('season'))) x), true, p_season => 'next'));
select is((select string_agg(distinct x ->> 'status', ' ') from jsonb_array_elements(pg_temp.v('roll') -> 'rows') x), 'renewed', 'a downloaded list goes into the next season with no questions');
select is((select count(*)::int from club_members(pg_temp.t('list-a'), pg_temp.t('next'))), (select count(*)::int from club_members(pg_temp.t('list-a'), pg_temp.t('season'))), 'for everyone');
select is((select ext_id || paid from club_members(pg_temp.t('list-a'), pg_temp.t('next')) where ext_id = '007'), '007false', 'with their number, and not paid');

-- ------------------------------------------------------------ boats
insert into kv values ('boats', pg_temp.up('[{"ext_id":"1","class":"iom","hrn":"L 100","sail_no":"07","model":"Britpop","owner_no":"7"},{"class":"DF65","sail_no":"42","owner":"flo fox"},{"class":"Tugboat"},{"class":"IOM","hrn":"L100"},{"class":"DF95","sail_no":"5","owner":"No Body"}]', true, 'boats'));
select is(pg_temp.outcome(pg_temp.v('boats')), 'created created rejected rejected created', 'boats go in the same way');
select is((select string_agg(concat_ws(' ', class, sail_no, sail_no_type, owner), ', ' order by class desc, sail_no) from boat_list(pg_temp.t('list-a'))), 'IOM 07 class Ann Baker, DF95 5 club, DF65 42 club Flo Fox', 'with owners by number or name');
select matches(pg_temp.v('boats') #>> '{rows,4,warning}', 'not one of the club', 'and a warning about an owner nobody knows');
insert into kv values ('b2', pg_temp.up('[{"class":"IOM","sail_no":"7","hrn":"L100"},{"class":"DF65","sail_no":"42","colour":"Red"}]', true, 'boats'));
select is(pg_temp.outcome(pg_temp.v('b2')), 'unchanged updated', 'found again by hull or sail number');
select is(pg_temp.absent(pg_temp.v('b2')), 'DF95 5', 'and the boat left out is listed');
select is((select x ->> 'owner_no' from jsonb_array_elements(export_boats(pg_temp.t('list-a'))) x where x ->> 'hrn' = 'L100'), '007', 'a boat''s download has the owner''s member number');

-- ------------------------------------------------------------ downloads
select is((select count(*)::int from jsonb_array_elements(export_members(pg_temp.t('list-a'), pg_temp.t('season')))), (select count(*)::int from club_members(pg_temp.t('list-a'), pg_temp.t('season'))), 'the download has every member');
select is(pg_temp.try(format('select export_members(%L, %L)', pg_temp.t('list-b'), pg_temp.t('season'))), '42501', 'not of another club');
select is(pg_temp.try(format('select export_members(%L, %L)', pg_temp.t('nsw'), pg_temp.t('season'))), '42501', 'nor of the State');
select is(pg_temp.try(format('select export_boats(%L)', pg_temp.t('nsw'))), '42501', 'nor its boats');
select is((select count(*)::int from export_log) + (select count(*)::int from export_list(pg_temp.t('list-a'))), 0, 'a membership secretary does not read the log');
select is(pg_temp.try('delete from export_log'), '42501', 'and nobody changes it');
select pg_temp.logout();
select pg_temp.login('reg');
select is((select string_agg(distinct x ->> 'club', ', ' order by x ->> 'club') from jsonb_array_elements(export_members(pg_temp.t('nsw'), pg_temp.t('season'))) x), 'List Club A, List Club B', 'the State downloads all its clubs');
select ok(jsonb_array_length(export_boats(pg_temp.t('nsw'))) >= 3, 'and their boats');
select is((select string_agg(distinct who, ' ') from export_list(pg_temp.t('nsw')) where org = 'List Club A' and list = 'members'), 'lseca@test.example', 'and sees who downloaded what');
select pg_temp.logout();
select pg_temp.login('regW');
select is(pg_temp.try(format('select export_members(%L, %L)', pg_temp.t('nsw'), pg_temp.t('season'))), '42501', 'another State cannot');
select is((select count(*)::int from export_list(pg_temp.t('nsw'))) + (select count(*)::int from export_log where org_id = pg_temp.t('list-a')), 0, 'nor see the log');
select pg_temp.logout();
select pg_temp.login('sys');
select is(pg_temp.try(format('select export_members(%L, %L)', pg_temp.t('list-a'), pg_temp.t('season'))), '42501', 'a system admin does not download members');
select pg_temp.logout();
select is(has_function_privilege('anon', f, 'execute'), false, 'visitors cannot call ' || f) from unnest(array['public.export_members(uuid, uuid)','public.export_boats(uuid)','public.export_list(uuid)','public.import_list(uuid, text, uuid, jsonb, boolean, jsonb, uuid[])','public.recent_imports(uuid, text)','public.undo_import(bigint)']) f;

-- ------------------------------------------------------------ undo
-- One transaction has one time, so everything so far is moved to yesterday. The next upload is then the only thing made now.
update people set created_at = now() - interval '1 day'; update state_members set created_at = now() - interval '1 day'; update boats set created_at = now() - interval '1 day'; update boat_owners set created_at = now() - interval '1 day'; update sail_numbers set created_at = now() - interval '1 day';
create function pg_temp.last(p_area text) returns bigint language sql security definer as $$ select max(id) from public.sync_log where club_id = pg_temp.t('list-a') and area = p_area $$;
insert into kv select 'before', jsonb_build_array((select count(*) from people), (select count(*) from state_members), (select count(*) from memberships), (select count(*) from boats), (select count(*) from boat_owners), (select count(*) from sail_numbers), (select count(*) from club_boats));
select pg_temp.login('secA');
select is(pg_temp.outcome(pg_temp.up('[{"ext_id":"50","given_name":"Hal","family_name":"Hill"},{"ext_id":"51","given_name":"Ivy","family_name":"Hill"},{"ext_id":"52","given_name":"Jo","family_name":"Hill"},{"ext_id":"8","given_name":"Bo","family_name":"Able","phone":"0433 333 333"}]', true)), 'created created created updated', 'a wrong file goes in');
insert into kv values ('m1', to_jsonb(pg_temp.last('memberships')));
select is(pg_temp.outcome(pg_temp.up('[{"class":"IOM","hrn":"L200","sail_no":"77","sail_no_type":"personal","owner_no":"50"},{"class":"IOM","hrn":"L100","colour":"Blue"}]', true, 'boats')), 'created updated', 'and its boats');
insert into kv values ('b1', to_jsonb(pg_temp.last('boats')));
select is((select undone from recent_imports(pg_temp.t('list-a'), 'boats') order by id desc limit 1), false, 'the club sees its uploads');
select pg_temp.logout();
select pg_temp.login('secB');
select is(pg_temp.try(format('select undo_import(%s)', pg_temp.v('m1'))), '42501', 'another club cannot undo it');
select is((select count(*)::int from recent_imports(pg_temp.t('list-a'), 'memberships')), 0, 'or see it');
select pg_temp.logout();
select pg_temp.login('reg');
select is(decide_members(array[pg_temp.get('Hill','Jo','membership_id')::uuid], true, null) ->> 'decided', '1', 'the State approves one of them');
select pg_temp.logout();
select pg_temp.login('secA');
select is(undo_import((pg_temp.v('b1') #>> '{}')::bigint), '{"back":0,"kept":0,"removed":1}', 'undo takes the new boat away');
select is(undo_import((pg_temp.v('m1') #>> '{}')::bigint), '{"back":0,"kept":1,"removed":2}', 'and the new members, but not the one the State approved');
select is(pg_temp.try(format('select undo_import(%s)', pg_temp.v('m1'))), '22023', 'once');
select is(pg_temp.get('Able','Bo','phone'), '0433 333 333', 'a changed detail stays, and goes back from the member''s own history');
select pg_temp.logout();
select is(jsonb_build_array((select count(*) from people), (select count(*) from state_members), (select count(*) from memberships), (select count(*) from boats), (select count(*) from boat_owners), (select count(*) from sail_numbers), (select count(*) from club_boats)),
  (select jsonb_build_array((v ->> 0)::int + 1, (v ->> 1)::int + 1, (v ->> 2)::int + 1, v -> 3, v -> 4, v -> 5, v -> 6) from kv where k = 'before'), 'nothing else is left behind or taken away');
-- Ending those who are not in the file.
create function pg_temp.live() returns text language sql as $$ select string_agg(name || ' ' || status, ', ' order by name, membership_id) from club_members(pg_temp.t('list-a'), pg_temp.t('season')) where status <> 'lapsed' $$;
create function pg_temp.ids(j jsonb) returns uuid[] language sql as $$ select array_agg((x ->> 'id')::uuid) from jsonb_array_elements(j -> 'absent') x $$;
select pg_temp.login('secA');
insert into kv values ('live', to_jsonb(pg_temp.live())), ('part', pg_temp.up('[{"ext_id":"8","given_name":"Bo","family_name":"Able"},{"ext_id":"52","given_name":"Jo","family_name":"Hill"}]'));
select ok(cardinality(pg_temp.ids(pg_temp.v('part'))) >= 3, 'the check says who is not in the file');
select is(pg_temp.up('[{"ext_id":"8","given_name":"Bo","family_name":"Able"},{"given_name":"Jo"}]', true, p_end => pg_temp.ids(pg_temp.v('part'))) ->> 'message', 'Fix or answer every row first, so that nobody in the file loses their membership', 'nobody is ended while a row is refused');
select is(to_jsonb(pg_temp.live()), pg_temp.v('live'), 'and nothing is saved');
select is(pg_temp.up('[{"ext_id":"8","given_name":"Bo","family_name":"Able"}]', true, p_end => array[pg_temp.get('Able','Bo','membership_id')::uuid]) ->> 'ended', '0', 'someone who is in the file is never ended');
select is((pg_temp.up('[{"ext_id":"8","given_name":"Bo","family_name":"Able"},{"ext_id":"52","given_name":"Jo","family_name":"Hill"}]', true, p_end => pg_temp.ids(pg_temp.v('part')) || (select id from memberships where club_id = pg_temp.t('list-a') and season_id = pg_temp.t('next') limit 1)) ->> 'ended')::int, cardinality(pg_temp.ids(pg_temp.v('part'))), 'the ones the club was shown are ended, and no other season''s');
select is(pg_temp.live(), 'Bo Able ' || pg_temp.get('Able','Bo','status') || ', Jo Hill active', 'those in the file stay');
select is((undo_import(pg_temp.last('memberships')) ->> 'back')::int, cardinality(pg_temp.ids(pg_temp.v('part'))), 'undo gives them back');
select is(to_jsonb(pg_temp.live()), pg_temp.v('live'), 'with the status they had, so the State does not approve them again');
select pg_temp.logout();
-- Someone who joined online is not ended or removed by a file.
select pg_temp.login('secA');
select is(pg_temp.outcome(pg_temp.up('[{"given_name":"Lou","family_name":"Lake"}]', true)), 'created', 'a member comes in by file');
insert into kv values ('lou', to_jsonb(pg_temp.last('memberships')));
select pg_temp.logout();
with t as (insert into membership_tiers (club_id, season_id, name) values (pg_temp.t('list-a'), pg_temp.t('season'), 'Full') returning id),
  a as (insert into applications (club_id, state_id, season_id, tier_id, email, status) select pg_temp.t('list-a'), pg_temp.t('nsw'), pg_temp.t('season'), id, 'lou@test.example', 'state_review' from t returning id)
insert into application_people (application_id, position, given_name, membership_id) select a.id, 1, 'Lou', (select id from memberships where import_id = (pg_temp.v('lou') #>> '{}')::bigint) from a;
select pg_temp.login('secA');
select is(pg_temp.absent(pg_temp.up('[{"ext_id":"8","given_name":"Bo","family_name":"Able"}]')) like '%Lou Lake%', false, 'an online applicant who waits for the State is not offered for ending');
select is(undo_import((pg_temp.v('lou') #>> '{}')::bigint), '{"back":0,"kept":1,"removed":0}', 'and undo leaves a membership that someone has since paid for online');
select pg_temp.logout();
update sync_log set at = now() - interval '8 days', undone_at = null where id = (pg_temp.v('b1') #>> '{}')::bigint;
select pg_temp.login('secA');
select is(pg_temp.try(format('select undo_import(%s)', pg_temp.v('b1'))), '22023', 'not after 7 days');
select pg_temp.logout();
insert into club_data_config (club_id, area, source) values (pg_temp.t('list-a'), 'memberships', 'feed') on conflict (club_id, area) do update set source = 'feed';
select pg_temp.login('secA');
select is(pg_temp.up('[{"given_name":"Kay","family_name":"King"}]') ->> 'error', '42501', 'a club whose own system keeps its members cannot upload');
select ok(jsonb_array_length(export_members(pg_temp.t('list-a'), pg_temp.t('season'))) > 0, 'but it can download');
select pg_temp.logout();

-- The State's file is a check and a save for each club, so its limit an hour is higher than a club's.
update club_data_config set source = 'portal' where club_id = pg_temp.t('list-a') and area = 'memberships';
delete from rate_limits where bucket like 'list_upload:%';
insert into rate_limits (bucket, window_start, hits) select 'list_upload:' || pg_temp.t(k), to_timestamp(floor(extract(epoch from now()) / 3600) * 3600), 60 from unnest(array['secA','reg']) k;
select pg_temp.login('secA');
select is(pg_temp.up('[{"given_name":"Kay","family_name":"King"}]') ->> 'error', '22023', 'a club has 60 uploads an hour');
select pg_temp.logout();
select pg_temp.login('reg');
select is(pg_temp.outcome(pg_temp.up('[{"given_name":"Kay","family_name":"King"}]')), 'created', 'the State has more, for its clubs');
select is(pg_temp.outcome(pg_temp.up('[{"given_name":"Kay","family_name":"King"}]', p_club => 'list-b')), 'created', 'for each of them');
select pg_temp.logout();
select pg_temp.login('regW');
select is(pg_temp.up('[{"given_name":"Kay","family_name":"King"}]') ->> 'error', '42501', 'and not for a club of another State');
select pg_temp.logout();

select * from finish();
rollback;
