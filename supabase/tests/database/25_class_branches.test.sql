-- Class associations and their branches: who sets them up, what a branch's registrar can do, and where its events and boats stop.
begin;
create extension if not exists pgtap with schema extensions;
select no_plan();
create temp table t (k text primary key, id uuid default gen_random_uuid());
grant select on t to authenticated, anon;
create function pg_temp.t(text) returns uuid language sql as 'select id from pg_temp.t where k = $1';
insert into t (k) values ('arya'),('reg'),('breg'),('sadm'),('sadmW'),('cadm'),('nobody');
insert into auth.users (id, instance_id, aud, role, email, email_confirmed_at) select id, '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', lower(k) || '@test.example', now() from t;
insert into t select slug, id from orgs where type = 'state' and slug in ('nsw','wa'); insert into t select 'national', id from orgs where type = 'national';
update classes set org_id = null where code in ('IOM','RM');
insert into t select code, id from classes where code in ('IOM','RM');
with x as (insert into orgs (type, name, slug, state_id, parent_id, status) values ('club','Branch Club N','brn',pg_temp.t('nsw'),pg_temp.t('nsw'),'active'), ('club','Branch Club W','brw',pg_temp.t('wa'),pg_temp.t('wa'),'active') returning id, slug) insert into t select slug, id from x;
insert into user_roles (auth_user_id, org_id, role) values (pg_temp.t('arya'),pg_temp.t('national'),'arya_admin'), (pg_temp.t('sadm'),pg_temp.t('nsw'),'state_admin'), (pg_temp.t('sadmW'),pg_temp.t('wa'),'state_admin'), (pg_temp.t('cadm'),pg_temp.t('brn'),'club_admin');
create function pg_temp.login(k text, a text default 'aal2') returns void language plpgsql as $$
begin perform set_config('request.jwt.claims', json_build_object('sub', pg_temp.t(k), 'role', 'authenticated', 'aal', a)::text, true); perform set_config('role', 'authenticated', true); end $$;
create function pg_temp.logout() returns void language plpgsql as $$ begin perform set_config('role', 'postgres', true); perform set_config('request.jwt.claims', '{}', true); end $$;
create function pg_temp.try(q text) returns text language plpgsql as $$ declare v text; begin execute q into v; return coalesce(v, 'ok'); exception when others then return sqlerrm; end $$;

-- ---------------------------------------------------------------- setting up
select pg_temp.login('sadm');
select is(pg_temp.try(format('select save_class_association(null, %L, %L, %L)', 'Test Metre Class', 'TMC', array[pg_temp.t('IOM')])), 'Only ARYA sets up class associations', 'A State cannot add an association');
select pg_temp.login('arya', 'aal1');
select is(pg_temp.try(format('select save_class_association(null, %L, %L, %L)', 'Test Metre Class', 'TMC', array[pg_temp.t('IOM')])), 'Only ARYA sets up class associations', 'Nor can ARYA without the second step');
select pg_temp.login('arya');
select is(pg_temp.try('select save_class_association(null, ''Test Metre Class'', ''TMC'', ''{}'')'), 'Choose at least one class', 'An association looks after a class');
select matches(pg_temp.try(format('select save_class_association(null, %L, %L, %L)', 'Test Metre Class', 'TMC', array[pg_temp.t('IOM')])), '^[0-9a-f-]{36}$', 'ARYA adds an association');
select pg_temp.logout(); insert into t select 'assoc', id from orgs where type = 'class' and slug = 'tmc'; select pg_temp.login('arya');
select matches(pg_temp.try(format('select save_class_association(null, %L, %L, %L)', 'Another', 'ANO', array[pg_temp.t('IOM')])), '^Another association already', 'A class has one association');
select lives_ok(format('select grant_role(p_org_id := %L, p_email := ''reg@test.example'', p_role := ''class_registrar'')', pg_temp.t('assoc')), 'ARYA names the registrar');
select pg_temp.login('sadm');
select is(pg_temp.try(format('select open_class_branch(%L, %L)', pg_temp.t('assoc'), pg_temp.t('nsw'))), 'Only the class association opens a branch', 'A State does not open a branch');
select pg_temp.login('reg');
select matches(pg_temp.try(format('select open_class_branch(%L, %L)', pg_temp.t('assoc'), pg_temp.t('nsw'))), '^[0-9a-f-]{36}$', 'The registrar opens a branch');
select is(pg_temp.try(format('select open_class_branch(%L, %L)', pg_temp.t('brn'), pg_temp.t('nsw'))), 'Choose a class association and a State', 'A club has no branches');
select pg_temp.logout(); insert into t select 'branch', id from orgs where type = 'class' and state_id = pg_temp.t('nsw') and parent_id = pg_temp.t('assoc'); 
select is((select name || '|' || short_name || '|' || time_zone from orgs where id = pg_temp.t('branch')), 'Test Metre Class, New South Wales|TMC NSW|Australia/Sydney', 'The branch is named for its class and State');
select is(sends_email(pg_temp.t('branch')), false, 'A branch follows its State''s email switch');
select pg_temp.login('reg');
select lives_ok(format('select grant_role(p_org_id := %L, p_email := ''breg@test.example'', p_role := ''class_registrar'')', pg_temp.t('branch')), 'The association names the branch''s registrar');
select is((select count(*)::int from class_associations()), 2, 'The association sees itself and its branch');
select pg_temp.login('breg');
select is((select array_agg(id) from class_associations()), array[pg_temp.t('branch')], 'The branch sees only itself');
select is(pg_temp.try(format('select grant_role(p_org_id := %L, p_email := ''nobody@test.example'', p_role := ''class_registrar'')', pg_temp.t('assoc'))) = 'ok', false, 'The branch cannot name the association''s registrar');
select is(pg_temp.try(format('select open_class_branch(%L, %L)', pg_temp.t('assoc'), pg_temp.t('wa'))), 'Only the class association opens a branch', 'Nor open another branch');
select throws_ok(format('update orgs set name = ''Mine'' where id = %L', pg_temp.t('branch')), '42501', null, 'Nor rename itself');
select lives_ok(format('update orgs set website_url = ''https://class.example'' where id = %L', pg_temp.t('branch')), 'It keeps its own details');
select is_empty(format('select 1 from orgs where id in (%L, %L)', pg_temp.t('nsw'), pg_temp.t('brn')), 'It cannot read the State or its clubs');
select ok((select count(*) from state_names()) >= 2, 'It can name the States');
select pg_temp.login('sadm');
select is((select count(*)::int from orgs where id = pg_temp.t('branch')), 1, 'The State sees a branch in it');
select pg_temp.login('sadmW');
select is((select count(*)::int from orgs where id = pg_temp.t('branch')), 0, 'Another State does not');

-- ---------------------------------------------------------------- events
select pg_temp.login('breg');
select lives_ok(format('insert into events (org_id, name, start_date, end_date, tier, class_ids, show_on_state, source) values (%L, ''Branch Day'', current_date + 9, current_date + 9, ''club'', array[%L::uuid], true, ''portal'')', pg_temp.t('branch'), pg_temp.t('IOM')), 'The branch adds its own event');
select is((select state_id || ' ' || status from events where name = 'Branch Day'), pg_temp.t('nsw') || ' sanctioned', 'It is in the branch''s State, and needs no approval');
select throws_ok(format('insert into events (org_id, name, start_date, end_date, tier, source) values (%L, ''Too High'', current_date + 9, current_date + 9, ''state'', ''portal'')', pg_temp.t('branch')), '42501', null, 'A State event is the State''s to add');
select throws_ok(format('insert into events (org_id, name, start_date, end_date, tier, source) values (%L, ''Not Mine'', current_date + 9, current_date + 9, ''club'', ''portal'')', pg_temp.t('assoc')), '42501', null, 'So is the association''s to the association');
select pg_temp.login('reg');
select lives_ok(format('insert into events (org_id, name, start_date, end_date, tier, source) values (%L, ''From Above'', current_date + 12, current_date + 12, ''club'', ''portal'')', pg_temp.t('branch')), 'The association can add one for its branch');
select pg_temp.login('sadm');
select lives_ok(format('insert into events (org_id, state_id, name, start_date, end_date, tier, source) values (%L, %L, ''State Titles'', current_date + 40, current_date + 41, ''state'', ''portal'')', pg_temp.t('branch'), pg_temp.t('nsw')), 'The State can name the branch as host');
select pg_temp.logout(); set local role anon;
select is((select host_type || ' ' || host_name || ' ' || state_slug from calendar_public where name = 'Branch Day'), 'class Test Metre Class, New South Wales nsw', 'The public sees it, with its host');
select pg_temp.logout();

-- ---------------------------------------------------------------- boats
with p as (insert into people (given_name, family_name) values ('Nell','North'), ('Wes','West') returning id, given_name) insert into t select given_name, id from p;
insert into state_members (person_id, state_id, parent_club_id) values (pg_temp.t('Nell'), pg_temp.t('nsw'), pg_temp.t('brn')), (pg_temp.t('Wes'), pg_temp.t('wa'), pg_temp.t('brw'));
with b as (insert into boats (class_id, hrn, name) values (pg_temp.t('IOM'),'BRN1','bn'), (pg_temp.t('IOM'),'BRW1','bw'), (pg_temp.t('RM'),'BRR1','br') returning id, name) insert into t select name, id from b;
insert into club_boats (boat_id, club_id, state_id) values (pg_temp.t('bn'), pg_temp.t('brn'), pg_temp.t('nsw')), (pg_temp.t('br'), pg_temp.t('brn'), pg_temp.t('nsw')), (pg_temp.t('bw'), pg_temp.t('brw'), pg_temp.t('wa'));
insert into boat_owners (boat_id, person_id, club_id, status) values (pg_temp.t('bn'), pg_temp.t('Nell'), pg_temp.t('brn'), 'current'), (pg_temp.t('bw'), pg_temp.t('Wes'), pg_temp.t('brw'), 'current');
select pg_temp.login('breg');
select is((select string_agg(hrn || ' ' || owner, ', ') from boat_list(pg_temp.t('branch')) where hrn like 'BR%'), 'BRN1 Nell North', 'A branch sees its class''s boats in its State');
select is((select count(*)::int from boat_list(pg_temp.t('assoc'))), 0, 'and not the association''s list');
select is((select count(*)::int from boats where hrn in ('BRN1','BRW1','BRR1')), 1, 'The table agrees');
select lives_ok(format('select check_boat(%L, true)', pg_temp.t('bn')), 'It checks a hull number');
select throws_ok(format('select check_boat(%L, true)', pg_temp.t('bw')), '42501', null, 'but not in another State');
select throws_ok(format('select check_boat(%L, true)', pg_temp.t('br')), '42501', null, 'or another class');
select pg_temp.login('reg');
select is((select string_agg(hrn, ', ' order by hrn) from boat_list(pg_temp.t('assoc')) where hrn like 'BR%'), 'BRN1, BRW1', 'The association sees every State');
select is((select string_agg(hrn, ', ') from boat_list(pg_temp.t('branch')) where hrn like 'BR%'), 'BRN1', 'and its branch''s list');

-- ---------------------------------------------------------------- closing
select matches(pg_temp.try(format('select close_class_branch(%L)', pg_temp.t('branch'))), '^This branch has coming events', 'A branch with coming events stays open');
select pg_temp.logout(); update events set status = 'withdrawn' where org_id = pg_temp.t('branch');
select pg_temp.login('breg');
select is(pg_temp.try(format('select close_class_branch(%L)', pg_temp.t('branch'))), 'Only the class association closes a branch', 'It does not close itself');
select pg_temp.login('reg');
select is(pg_temp.try(format('select close_class_branch(%L)', pg_temp.t('branch'))), '', 'The association closes it');
select pg_temp.login('breg');
select is((select count(*)::int from class_associations()), 0, 'Its registrar has no more access');
select pg_temp.login('reg');
select is(pg_temp.try(format('select open_class_branch(%L, %L)', pg_temp.t('assoc'), pg_temp.t('nsw'))), pg_temp.t('branch')::text, 'Opening it again brings the same branch back');
select pg_temp.logout();
select is(has_function_privilege('anon', 'public.class_associations()', 'execute') or has_function_privilege('anon', 'public.save_class_association(uuid,text,text,uuid[])', 'execute'), false, 'Visitors cannot call these');
select * from finish();
rollback;
