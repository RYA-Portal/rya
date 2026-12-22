-- Access rules: 2 states, 3 clubs, a class association and one person per role.
-- security-privacy.md s4 asks for allowed access to pass and cross-club, cross-state and anonymous access to fail.
begin;
create extension if not exists pgtap with schema extensions;
select no_plan();

-- ------------------------------------------------------------ fixtures
create temp table u (k text primary key, id uuid default gen_random_uuid());
create temp table o (k text primary key, id uuid);
grant select on u, o to authenticated, anon;
insert into u (k) values ('sys'),('arya'),('nsw'),('wa'),('officer'),('clubA'),('clubB'),('clubW'),('race'),('class'),('nobody');
insert into auth.users (id, instance_id, aud, role, email, email_confirmed_at)
  select id, '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', lower(k) || '@test.example', now() from u;
insert into o select 'arya', id from orgs where type = 'national';
insert into o select 'nsw', id from orgs where type = 'state' and slug = 'nsw';
insert into o select 'wa', id from orgs where type = 'state' and slug = 'wa';
create function pg_temp.o(text) returns uuid language sql as 'select id from pg_temp.o where k = $1';
create function pg_temp.u(text) returns uuid language sql as 'select id from pg_temp.u where k = $1';
with x as (insert into orgs (type, name, slug, state_id, parent_id, status) values
  ('club','Test Club A','test-a',pg_temp.o('nsw'),pg_temp.o('nsw'),'active'), ('club','Test Club B','test-b',pg_temp.o('nsw'),pg_temp.o('nsw'),'active'),
  ('club','Test Club W','test-w',pg_temp.o('wa'),pg_temp.o('wa'),'active'), ('class','Test Class Assoc','test-class',null,pg_temp.o('arya'),'active') returning id, slug)
insert into o select slug, id from x;
insert into user_roles (auth_user_id, org_id, role) values
  (pg_temp.u('sys'),pg_temp.o('arya'),'system_admin'), (pg_temp.u('arya'),pg_temp.o('arya'),'arya_admin'), (pg_temp.u('nsw'),pg_temp.o('nsw'),'state_admin'),
  (pg_temp.u('wa'),pg_temp.o('wa'),'state_admin'), (pg_temp.u('officer'),pg_temp.o('nsw'),'regatta_officer'), (pg_temp.u('clubA'),pg_temp.o('test-a'),'club_admin'),
  (pg_temp.u('clubB'),pg_temp.o('test-b'),'club_admin'), (pg_temp.u('clubW'),pg_temp.o('test-w'),'club_admin'), (pg_temp.u('race'),pg_temp.o('test-a'),'race_officer'),
  (pg_temp.u('class'),pg_temp.o('test-class'),'class_registrar');
insert into officials (org_id, person_name, title, email) values (pg_temp.o('test-a'),'Alex Able','Commodore','alex@test.example'), (pg_temp.o('test-w'),'Will West','Secretary','will@test.example');
insert into events (org_id, name, start_date, end_date, tier) values (pg_temp.o('test-a'),'A club day','2027-02-06','2027-02-06','club'), (pg_temp.o('test-w'),'W club day','2027-02-06','2027-02-06','club');

create function pg_temp.login(k text, aal text default 'aal1') returns void language plpgsql as $$
begin
  perform set_config('request.jwt.claims', json_build_object('sub', pg_temp.u(k), 'role', 'authenticated', 'aal', aal)::text, true);
  perform set_config('role', 'authenticated', true);
end $$;
create function pg_temp.logout() returns void language plpgsql as $$
begin perform set_config('role', 'postgres', true); perform set_config('request.jwt.claims', '{}', true); end $$;
-- Runs a statement and says how many rows it touched, or the error code.
create function pg_temp.try(q text) returns text language plpgsql as $$
declare n int;
begin execute q; get diagnostics n = row_count; return n::text;
exception when others then return sqlstate; end $$;

-- ------------------------------------------------------------ structure
select is((select count(*)::int from pg_class c join pg_namespace n on n.oid = c.relnamespace where n.nspname = 'public' and c.relkind = 'r' and not c.relrowsecurity), 0, 'every table has RLS on');
select is((select count(*)::int from information_schema.role_table_grants where table_schema = 'public' and grantee = 'anon' and privilege_type <> 'SELECT'), 0, 'anonymous visitors can write nothing');
select is((select array_agg(distinct table_name::text order by table_name::text) from information_schema.role_table_grants where table_schema = 'public' and grantee = 'anon'),
  array['calendar_public','classes_public','club_sites_public','clubs_public','help_public','key_dates_public','officials_public','privacy_public','states_public','venues_public'], 'anonymous visitors read the public views only');
select is((select count(*)::int from pg_proc p join pg_namespace n on n.oid = p.pronamespace where n.nspname in ('public','app') and p.prosecdef and not coalesce(p.proconfig::text like '%search_path=%', false)), 0, 'every definer function fixes its search_path');
select is((select count(*)::int from pg_proc p join pg_namespace n on n.oid = p.pronamespace where n.nspname in ('public','app') and has_function_privilege('anon', p.oid, 'execute')), 0, 'anonymous visitors can call no functions');
select is((select count(*)::int from pg_proc p join pg_namespace n on n.oid = p.pronamespace where n.nspname = 'public' and p.proname like 'svc\_%' and has_function_privilege('authenticated', p.oid, 'execute')), 0, 'signed-in users cannot call service functions');
select is((select count(*)::int from information_schema.columns where table_schema = 'public' and table_name like '%\_public' and column_name ~ 'email|phone|dob|hash'), 0, 'no contact details or hashes in public views');

-- ------------------------------------------------------------ anonymous
select set_config('role', 'anon', true);
select is(pg_temp.try('select 1 from public.orgs'), '42501', 'anon cannot read orgs');
select is(pg_temp.try('select 1 from public.officials'), '42501', 'anon cannot read officials');
select isnt((select count(*)::int from clubs_public where slug = 'test-a'), 0, 'anon sees the club register');
select is((select person_name from officials_public where org_id = pg_temp.o('test-a')), 'Alex Able', 'anon sees the public name and title of an official');
select pg_temp.logout();

-- ------------------------------------------------------------ club admin
select pg_temp.login('clubA');
select is((select count(*)::int from orgs where id = pg_temp.o('test-a')), 1, 'club admin reads own club');
select is((select count(*)::int from orgs where id in (pg_temp.o('test-b'), pg_temp.o('test-w'), pg_temp.o('nsw'))), 0, 'club admin cannot read other clubs or the state');
select is((select count(*)::int from officials where org_id = pg_temp.o('test-w')), 0, 'club admin cannot read another club''s officials');
select is((select count(*)::int from audit_log), 0, 'club admin cannot read the audit log');
select is(pg_temp.try(format('update orgs set location = %L where id = %L', 'New lake', pg_temp.o('test-a'))), '1', 'club admin edits own profile');
select is(pg_temp.try(format('update orgs set location = %L where id = %L', 'Hack', pg_temp.o('test-b'))), '0', 'club admin cannot edit another club');
select is(pg_temp.try(format('update orgs set status = %L where id = %L', 'suspended', pg_temp.o('test-a'))), '42501', 'club admin cannot change own status');
select is(pg_temp.try(format('update orgs set name = %L where id = %L', 'New name', pg_temp.o('test-a'))), '42501', 'club admin cannot rename the club');
select is(pg_temp.try(format('update orgs set state_id = %L where id = %L', pg_temp.o('wa'), pg_temp.o('test-a'))), '42501', 'club admin cannot move the club to another state');
select is(pg_temp.try(format('insert into officials (org_id, person_name, title) values (%L, %L, %L)', pg_temp.o('test-a'), 'Bo Bell', 'Secretary')), '1', 'club admin adds an official');
select is(pg_temp.try(format('insert into officials (org_id, person_name, title) values (%L, %L, %L)', pg_temp.o('test-b'), 'Bo Bell', 'Secretary')), '42501', 'club admin cannot add one to another club');
select is(pg_temp.try(format('insert into user_roles (auth_user_id, org_id, role) values (%L, %L, %L)', pg_temp.u('clubA'), pg_temp.o('nsw'), 'state_admin')), '42501', 'nobody writes roles directly');
select throws_ok(format('select grant_role(%L, %L, %L)', 'x@test.example', pg_temp.o('nsw'), 'state_admin'), '42501', null, 'club admin cannot grant a state role');
select throws_ok(format('select grant_role(%L, %L, %L)', 'x@test.example', pg_temp.o('test-b'), 'club_admin'), '42501', null, 'club admin cannot grant at another club');
select is(grant_role('X@test.example', pg_temp.o('test-a'), 'race_officer'), 'invited', 'club admin invites a race officer');
select is(pg_temp.try(format('insert into club_data_config (club_id, area, source) values (%L, %L, %L)', pg_temp.o('test-a'), 'events', 'feed')), '42501', 'club admin cannot switch an area to Feed');
select is(pg_temp.try('select key_hash from sync_keys'), '42501', 'key hashes cannot be read');
select is(pg_temp.try('update app_settings set value = ''"send"'''), '0', 'club admin cannot change settings');
select pg_temp.logout();

-- ------------------------------------------------------------ club without a role, and a race officer
select pg_temp.login('nobody');
select is((select count(*)::int from orgs) + (select count(*)::int from events) + (select count(*)::int from officials) + (select count(*)::int from user_roles), 0, 'a login with no role reads nothing');
select pg_temp.logout();
select pg_temp.login('race');
select is(pg_temp.try(format('insert into events (org_id, name, start_date, end_date, tier) values (%L, %L, %L, %L, %L)', pg_temp.o('test-a'), 'Race officer day', '2027-03-06', '2027-03-06', 'club')), '1', 'race officer adds a club event');
select is(pg_temp.try(format('insert into officials (org_id, person_name, title) values (%L, %L, %L)', pg_temp.o('test-a'), 'Cy Cole', 'Treasurer')), '42501', 'race officer cannot add officials');
select pg_temp.logout();

-- ------------------------------------------------------------ state admin and two-step login
select pg_temp.login('nsw', 'aal1');
select is((select count(*)::int from orgs), 0, 'state admin without two-step login gets nothing');
select is((select active from my_roles()), false, 'my_roles says the role is waiting for two-step login');
select pg_temp.logout();
select pg_temp.login('nsw', 'aal2');
select is((select count(*)::int from orgs where id in (pg_temp.o('nsw'), pg_temp.o('test-a'), pg_temp.o('test-b'))), 3, 'state admin reads the state and its clubs');
select is((select count(*)::int from orgs where id in (pg_temp.o('wa'), pg_temp.o('test-w'))), 0, 'state admin cannot read another state');
select is((select count(*)::int from events where org_id = pg_temp.o('test-w')), 0, 'state admin cannot read another state''s club events');
select is((select count(*)::int from audit_log where state_id = pg_temp.o('wa')), 0, 'state admin cannot read another state''s audit log');
select isnt((select count(*)::int from audit_log where org_id = pg_temp.o('test-a')), 0, 'state admin reads own state''s audit log');
select is(pg_temp.try(format('update orgs set status = %L where id = %L', 'lapsed', pg_temp.o('test-b'))), '1', 'state admin changes a club''s status');
select is(pg_temp.try(format('update orgs set status = %L where id = %L', 'lapsed', pg_temp.o('test-w'))), '0', 'but not in another state');
select is(pg_temp.try(format('update orgs set name = %L where id = %L', 'Own State', pg_temp.o('nsw'))), '42501', 'state admin cannot rename the state');
select throws_ok(format('select grant_role(%L, %L, %L)', 'y@test.example', pg_temp.o('test-a'), 'club_admin'), '42501', null, 'state admin cannot add a club admin where one exists');
select is(grant_role('y@test.example', pg_temp.o('nsw'), 'regatta_officer'), 'invited', 'state admin grants a state role');
select throws_ok(format('select grant_role(%L, %L, %L)', 'y@test.example', pg_temp.o('wa'), 'state_admin'), '42501', null, 'state admin cannot grant in another state');
select throws_ok(format('select grant_role(%L, %L, %L)', 'y@test.example', pg_temp.o('arya'), 'arya_admin'), '42501', null, 'state admin cannot grant a national role');
select is(pg_temp.try(format('insert into events (org_id, name, start_date, end_date, tier) values (%L, %L, %L, %L, %L)', pg_temp.o('test-a'), 'A State Champs', '2027-04-03', '2027-04-04', 'state')), '1', 'state admin adds a State event');
select is(pg_temp.try(format('insert into events (org_id, name, start_date, end_date, tier) values (%L, %L, %L, %L, %L)', pg_temp.o('test-a'), 'Fake Nationals', '2027-04-03', '2027-04-04', 'national')), '42501', 'state admin cannot add a National event');
select is((select status from events where name = 'A State Champs'), 'provisional', 'a State event starts provisional');
select pg_temp.logout();

-- ------------------------------------------------------------ ARYA, system admin, class registrar
select pg_temp.login('arya', 'aal2');
select is((select count(*)::int from orgs where id in (pg_temp.o('test-a'), pg_temp.o('test-w'))), 2, 'ARYA reads every club');
select is(pg_temp.try(format('update orgs set location = %L where id = %L', 'X', pg_temp.o('test-a'))), '0', 'ARYA cannot edit a club''s data');
select is(grant_role('z@test.example', pg_temp.o('wa'), 'state_admin'), 'invited', 'ARYA grants a state admin');
select throws_ok(format('select grant_role(%L, %L, %L)', 'z@test.example', pg_temp.o('arya'), 'system_admin'), '42501', null, 'ARYA admin cannot grant system admin');
select pg_temp.logout();
select pg_temp.login('class', 'aal2');
select is((select count(*)::int from orgs), 1, 'class registrar reads own class only');
select is(pg_temp.try(format('update orgs set registration_url = %L where id = %L', 'https://class.example', pg_temp.o('test-class'))), '1', 'class registrar edits own class');
select pg_temp.logout();
select pg_temp.login('sys', 'aal1');
select is((select count(*)::int from orgs), 0, 'system admin without two-step login gets nothing');
select pg_temp.logout();

-- ------------------------------------------------------------ suspension
update orgs set status = 'suspended' where id = pg_temp.o('test-a');
select pg_temp.login('clubA');
select is((select count(*)::int from orgs), 0, 'a suspended club''s admin loses access');
select pg_temp.logout();
select is((select count(*)::int from clubs_public where slug = 'test-a') + (select count(*)::int from calendar_public where host_slug = 'test-a'), 0, 'a suspended club and its events leave the public site');
select isnt((select count(*)::int from calendar_public where host_slug = 'test-w'), 0, 'other clubs stay');
update orgs set status = 'lapsed' where id = pg_temp.o('test-a');
select isnt((select count(*)::int from calendar_public where host_slug = 'test-a'), 0, 'a lapsed club keeps its events');

-- ------------------------------------------------------------ audit never copies key values
select is((select count(*)::int from audit_log where table_name = 'sync_keys' and (old is not null or new is not null)), 0, 'audit log holds no key values');

select * from finish();
rollback;
