-- Access rules: 2 states, 3 clubs, a class association and one person per role.
-- security-privacy.md s4 asks for allowed access to pass and cross-club, cross-state and anonymous access to fail.
begin;
create extension if not exists pgtap with schema extensions;
select no_plan();
update orgs set on_site = true where type = 'state';   -- these cases are about access, not about which States are on the site (test 27)

-- ------------------------------------------------------------ fixtures
create temp table u (k text primary key, id uuid default gen_random_uuid());
create temp table o (k text primary key, id uuid);
grant select on u, o to authenticated, anon;
insert into u (k) values ('sys'),('arya'),('nsw'),('wa'),('officer'),('clubA'),('clubB'),('clubW'),('race'),('class'),('nobody'),('secA'),('regNsw'),('member');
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
  (pg_temp.u('class'),pg_temp.o('test-class'),'class_registrar'), (pg_temp.u('secA'),pg_temp.o('test-a'),'membership_secretary'), (pg_temp.u('regNsw'),pg_temp.o('nsw'),'registrar');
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
  array['calendar_public','classes_public','club_sites_public','clubs_public','help_public','join_public','key_dates_public','nor_public','officials_public','privacy_public','ranking_lines_public','rankings_public','result_lines_public','results_public','season_nor_public','series_lines_public','series_public','state_sites_public','states_public','venues_public'], 'anonymous visitors read the public views only');
select is((select count(*)::int from pg_proc p join pg_namespace n on n.oid = p.pronamespace where n.nspname in ('public','app') and p.prosecdef and not coalesce(p.proconfig::text like '%search_path=%', false)), 0, 'every definer function fixes its search_path');
select is((select count(*)::int from pg_proc p join pg_namespace n on n.oid = p.pronamespace where n.nspname in ('public','app') and has_function_privilege('anon', p.oid, 'execute')), 0, 'anonymous visitors can call no functions');
select is((select count(*)::int from pg_proc p join pg_namespace n on n.oid = p.pronamespace where n.nspname = 'public' and p.proname like 'svc\_%' and has_function_privilege('authenticated', p.oid, 'execute')), 0, 'signed-in users cannot call service functions');
select is((select count(*)::int from information_schema.columns where table_schema = 'public' and table_name like '%\_public' and column_name ~ 'email|phone|dob|hash'), 0, 'no contact details or hashes in public views');

-- ------------------------------------------------------------ anonymous
select set_config('role', 'anon', true);
select is(pg_temp.try('select 1 from public.orgs'), '42501', 'anon cannot read orgs');
select is(pg_temp.try('select 1 from public.officials'), '42501', 'anon cannot read officials');
select is(pg_temp.try('select 1 from public.cards'), '42501', 'anon cannot read cards');
select isnt((select count(*)::int from clubs_public where slug = 'test-a'), 0, 'anon sees the club register');
select is((select person_name from officials_public where org_id = pg_temp.o('test-a')), 'Alex Able', 'anon sees the public name and title of an official');
select is(pg_temp.try('select class_ids from officials_public'), '42703', 'and not the classes they look after');
select pg_temp.logout();

-- ------------------------------------------------------------ State colours
select set_config('role', 'anon', true);
select is(pg_temp.try('select 1 from public.state_site'), '42501', 'anon cannot read a State''s draft colours');
select pg_temp.logout(); select pg_temp.login('clubA');
select is((select count(*)::int from state_site), 0, 'nor can a club admin');
select is(pg_temp.try(format('update state_site set brand_colour = %L where org_id = %L', '#ffffff', pg_temp.o('nsw'))), '0', 'or change them');
select is(pg_temp.try(format('insert into state_site (org_id) values (%L)', pg_temp.o('test-a'))), '42501', 'a club has no State colours');
select is(pg_temp.try(format('select publish_state_site(%L)', pg_temp.o('nsw'))), '42501', 'a club admin cannot publish them');
select pg_temp.logout(); select pg_temp.login('nsw', 'aal1');
select is(pg_temp.try(format('update state_site set brand_colour = %L where org_id = %L', '#ffffff', pg_temp.o('nsw'))), '0', 'nor can a State admin without two-step login');
select pg_temp.logout(); select pg_temp.login('nsw', 'aal2');
select is(pg_temp.try(format('update state_site set brand_colour = %L where org_id = %L', '#112233', pg_temp.o('nsw'))), '1', 'a State admin changes the State''s colours');
select is(pg_temp.try(format('update state_site set brand_colour = %L where org_id = %L', '#112233', pg_temp.o('wa'))), '0', 'but not another State''s');
select is(pg_temp.try(format('select publish_state_site(%L)', pg_temp.o('wa'))), '42501', 'and cannot publish another State''s');
select pg_temp.logout();

-- ------------------------------------------------------------ club admin
select pg_temp.login('clubA');
select is((select count(*)::int from orgs where id = pg_temp.o('test-a')), 1, 'club admin reads own club');
select is((select count(*)::int from orgs where id in (pg_temp.o('test-b'), pg_temp.o('test-w'), pg_temp.o('nsw'))), 0, 'club admin cannot read other clubs or the state');
select is((select count(*)::int from officials where org_id = pg_temp.o('test-w')), 0, 'club admin cannot read another club''s officials');
select is((select count(*)::int from audit_log), 0, 'club admin cannot read the audit log');
select is(pg_temp.try(format('update orgs set location = %L where id = %L', 'New lake', pg_temp.o('test-a'))), '1', 'club admin edits own profile');
select is(pg_temp.try(format('update orgs set location = %L where id = %L', 'Hack', pg_temp.o('test-b'))), '0', 'club admin cannot edit another club');
select is(pg_temp.try(format('update orgs set status = %L where id = %L', 'suspended', pg_temp.o('test-a'))), '42501', 'club admin cannot suspend the club');
select is(pg_temp.try(format('update orgs set status = %L where id = %L', 'lapsed', pg_temp.o('test-a'))), '42501', 'or mark it as lapsed');
select is(pg_temp.try(format('update orgs set status = %L, name = %L where id = %L', 'inactive', 'New name', pg_temp.o('test-a'))), '42501', 'or rename it on the way to inactive');
select is(pg_temp.try(format('update orgs set status = %L where id = %L', 'inactive', pg_temp.o('test-a'))), '1', 'club admin makes the club inactive');
select is(pg_temp.try(format('update orgs set status = %L where id = %L', 'active', pg_temp.o('test-a'))), '1', 'still has access, and makes it active again');
select is(pg_temp.try(format('update orgs set status = %L where id = %L', 'inactive', pg_temp.o('test-b'))), '0', 'but not another club');
select is(pg_temp.try(format('update orgs set name = %L where id = %L', 'New name', pg_temp.o('test-a'))), '42501', 'club admin cannot rename the club');
select is(pg_temp.try(format('update orgs set state_id = %L where id = %L', pg_temp.o('wa'), pg_temp.o('test-a'))), '42501', 'club admin cannot move the club to another state');
select is(pg_temp.try(format('insert into officials (org_id, person_name, title) values (%L, %L, %L)', pg_temp.o('test-a'), 'Bo Bell', 'Secretary')), '1', 'club admin adds an official');
select is(pg_temp.try(format('insert into officials (org_id, person_name, title) values (%L, %L, %L)', pg_temp.o('test-b'), 'Bo Bell', 'Secretary')), '42501', 'club admin cannot add one to another club');
insert into org_classes (org_id, class_id) select pg_temp.o('test-a'), id from classes where code = 'EC12';
select is(pg_temp.try(format('update officials set class_ids = array(select id from classes where code = %L) where org_id = %L and person_name = %L', 'EC12', pg_temp.o('test-a'), 'Alex Able')), '1', 'club admin links someone to a class the club sails');
select is((select cardinality(class_ids) from officials where org_id = pg_temp.o('test-a') and person_name = 'Alex Able'), 1, 'and reads it');
select is(pg_temp.try(format('update officials set class_ids = %L where org_id = %L', '{}', pg_temp.o('test-w'))), '0', 'and changes nobody at another club');
select is(pg_temp.try(format('insert into user_roles (auth_user_id, org_id, role) values (%L, %L, %L)', pg_temp.u('clubA'), pg_temp.o('nsw'), 'state_admin')), '42501', 'nobody writes roles directly');
select throws_ok(format('select grant_role(%L, %L, %L)', 'x@test.example', pg_temp.o('nsw'), 'state_admin'), '42501', null, 'club admin cannot grant a state role');
select throws_ok(format('select grant_role(%L, %L, %L)', 'x@test.example', pg_temp.o('test-b'), 'club_admin'), '42501', null, 'club admin cannot grant at another club');
select is(grant_role('X@test.example', pg_temp.o('test-a'), 'race_officer'), 'invited', 'club admin invites a race officer');
select is(pg_temp.try(format('insert into club_data_config (club_id, area, source) values (%L, %L, %L)', pg_temp.o('test-a'), 'events', 'feed')), '42501', 'club admin cannot switch an area to Feed');
select is(pg_temp.try('select key_hash from sync_keys'), '42501', 'key hashes cannot be read');
select is(pg_temp.try('update app_settings set value = ''"send"'''), '0', 'club admin cannot change settings');
select pg_temp.logout();

insert into club_msr_config (club_id, enabled, msr_club_id) values (pg_temp.o('test-a'), false, 990001);

-- ------------------------------------------------------------ club without a role, and a race officer
select pg_temp.login('nobody');
select is((select count(*)::int from orgs) + (select count(*)::int from events) + (select count(*)::int from officials) + (select count(*)::int from user_roles), 0, 'a login with no role reads nothing');
select pg_temp.logout();
select pg_temp.login('race');
select is(pg_temp.try(format('insert into events (org_id, name, start_date, end_date, tier) values (%L, %L, %L, %L, %L)', pg_temp.o('test-a'), 'Race officer day', '2027-03-06', '2027-03-06', 'club')), '1', 'race officer adds a club event');
select is(pg_temp.try(format('insert into officials (org_id, person_name, title) values (%L, %L, %L)', pg_temp.o('test-a'), 'Cy Cole', 'Treasurer')), '42501', 'race officer cannot add officials');
select is(pg_temp.try(format('update officials set class_ids = %L where org_id = %L', '{}', pg_temp.o('test-a'))), '0', 'nor change the classes they look after');
select is(msr_club_number(pg_temp.o('test-a')), 990001, 'race officer reads the club''s number on mySailingResults');
select is((select count(*)::int from club_msr_config), 0, 'but not the settings that name its key');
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
select pg_temp.logout(); select pg_temp.login('clubB', 'aal2');
select is(pg_temp.try(format('update orgs set status = %L where id = %L', 'active', pg_temp.o('test-b'))) || pg_temp.try(format('update orgs set status = %L where id = %L', 'inactive', pg_temp.o('test-b'))), '4250142501', 'a lapsed club''s admin cannot change that, or go round it');
select pg_temp.logout(); select pg_temp.login('nsw', 'aal2');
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

-- ------------------------------------------------------------ members: 2 states, 3 clubs and a junior
insert into u (k) values ('pAda'),('pBen'),('pJun'),('pWyn'),('pOld'),('smAda'),('smBen'),('smJun'),('smWyn'),('smOld'),('season'),('past'),('seasonW');
insert into seasons (id, org_id, label, start_date, end_date) values (pg_temp.u('season'), pg_temp.o('nsw'), '2090-91', current_date - 30, current_date + 300),
  (pg_temp.u('past'), pg_temp.o('nsw'), '2080-81', current_date - 1000, current_date - 640), (pg_temp.u('seasonW'), pg_temp.o('wa'), '2090-91', current_date - 30, current_date + 300);
insert into people (id, given_name, family_name, dob, email, auth_user_id) values (pg_temp.u('pAda'),'Ada','Able','1970-01-01','ada@test.example',pg_temp.u('member')), (pg_temp.u('pBen'),'Ben','Bell','1971-01-01','ben@test.example',null),
  (pg_temp.u('pJun'),'Jun','Able',current_date - 4000,'ada@test.example',null), (pg_temp.u('pWyn'),'Wyn','West','1972-01-01','wyn@test.example',null), (pg_temp.u('pOld'),'Old','Hand','1940-01-01','old@test.example',null);
insert into state_members (id, person_id, state_id, parent_club_id, phone) values (pg_temp.u('smAda'),pg_temp.u('pAda'),pg_temp.o('nsw'),pg_temp.o('test-a'),'0400 000 001'), (pg_temp.u('smBen'),pg_temp.u('pBen'),pg_temp.o('nsw'),pg_temp.o('test-b'),'0400 000 002'),
  (pg_temp.u('smJun'),pg_temp.u('pJun'),pg_temp.o('nsw'),pg_temp.o('test-a'),null), (pg_temp.u('smWyn'),pg_temp.u('pWyn'),pg_temp.o('wa'),pg_temp.o('test-w'),'0400 000 003'), (pg_temp.u('smOld'),pg_temp.u('pOld'),pg_temp.o('nsw'),pg_temp.o('test-a'),'0400 000 004');
-- Ben's parent club is B. The State rejected his membership of A.
insert into memberships (state_member_id, state_id, club_id, season_id, status) values (pg_temp.u('smAda'),pg_temp.o('nsw'),pg_temp.o('test-a'),pg_temp.u('season'),'active'), (pg_temp.u('smBen'),pg_temp.o('nsw'),pg_temp.o('test-b'),pg_temp.u('season'),'active'),
  (pg_temp.u('smBen'),pg_temp.o('nsw'),pg_temp.o('test-a'),pg_temp.u('season'),'returned'), (pg_temp.u('smJun'),pg_temp.o('nsw'),pg_temp.o('test-a'),pg_temp.u('season'),'active'),
  (pg_temp.u('smWyn'),pg_temp.o('wa'),pg_temp.o('test-w'),pg_temp.u('seasonW'),'active'), (pg_temp.u('smOld'),pg_temp.o('nsw'),pg_temp.o('test-a'),pg_temp.u('past'),'active');
insert into member_standing (person_id, org_id, with_body, note) values (pg_temp.u('pBen'), pg_temp.o('nsw'), 'state', 'Owes fees');
insert into privacy_policies (org_id, version, body_md, status, effective_from) values (pg_temp.o('nsw'), 'test', 'Test', 'published', current_date);
insert into consents (person_id, kind, given, given_by, policy_id) select pg_temp.u(k), 'policy', true, 'self', (select id from privacy_policies where version = 'test') from unnest(array['pAda','pBen','pWyn']) k;
create function pg_temp.seen() returns text language sql as $$ select coalesce(string_agg(given_name, ' ' order by given_name), '') from people where family_name in ('Able','Bell','West','Hand') $$;
create function pg_temp.phones() returns int language sql as $$ select count(*)::int from state_members where phone like '0400 000 00%' $$;
create function pg_temp.agreed() returns int language sql as $$ select count(*)::int from consents where kind = 'policy' $$;

select set_config('role', 'anon', true);
select is(pg_temp.try('select 1 from ' || t), '42501', 'anon cannot read ' || t) from unnest(array['public.people','public.state_members','public.memberships','public.consents','public.sensitive_read_log','public.export_log','public.member_standing']) t;
select pg_temp.logout();
select pg_temp.login('clubA');
select is((select count(*)::int from member_standing), 0, 'a club cannot read who is not in good standing');
select is(pg_temp.seen(), 'Ada Jun', 'club admin sees own members, not another club''s, a rejected second-club member, or someone who left over a year ago');
select is(pg_temp.phones(), 1, 'and only their contact details');
select is(pg_temp.agreed(), 1, 'and only their consents');
select is((select count(*)::int from memberships where club_id <> pg_temp.o('test-a')), 0, 'club admin cannot see what other clubs a member belongs to');
select is((select count(*)::int from sensitive_read_log), 0, 'club admin cannot read the log of who was looked up');
select is(pg_temp.try(q), '42501', 'nobody writes member tables directly: ' || q) from unnest(array['update people set email = null', 'delete from people', 'update state_members set phone = null', 'update memberships set status = ''active''', 'delete from memberships', 'update consents set given = true', 'delete from consents']) q;
select is((select string_agg(name || ':' || details_hidden, ' ') from club_members(pg_temp.o('test-a'), pg_temp.u('season'))), 'Ada Able:false Jun Able:false Ben Bell:true', 'the club list names a rejected second-club member');
select is((select concat(dob, email, phone, address) from club_members(pg_temp.o('test-a'), pg_temp.u('season')) where name = 'Ben Bell'), '', 'without their contact details');
select is((select count(*)::int from club_members(pg_temp.o('test-b'), pg_temp.u('season'))), 0, 'and another club''s list is empty');
select is((select count(*)::int from club_members(pg_temp.o('test-a'), pg_temp.u('past'))), 0, 'and so is a season that ended over a year ago');
select pg_temp.logout();
select pg_temp.login('secA');
select is(pg_temp.seen(), 'Ada Jun', 'membership secretary sees own club''s members');
select pg_temp.logout();
select pg_temp.login('clubB');
select is(pg_temp.seen(), 'Ben', 'another club admin sees only theirs');
select pg_temp.logout();
select pg_temp.login('race');
select is(pg_temp.seen() || pg_temp.phones() || pg_temp.agreed() || (select count(*) from memberships), '000', 'race officer sees no members');
select pg_temp.logout();
select pg_temp.login('regNsw', 'aal1');
select is(pg_temp.seen() || (select count(*) from member_standing), '0', 'State registrar without two-step login sees no members and no one''s standing');
select pg_temp.logout();
select pg_temp.login('regNsw', 'aal2');
select is(pg_temp.seen(), 'Ada Ben Jun Old', 'State registrar sees every member in the State, and none in another');
select is(pg_temp.phones(), 3, 'with their contact details');
select is((select string_agg(note, ' ') from member_standing), 'Owes fees', 'and who is not in good standing');
select is(pg_temp.try(q), '42501', 'not even the State writes good standing directly: ' || q) from unnest(array['update member_standing set ended_at = now()', 'delete from member_standing', 'insert into member_standing (person_id, org_id, with_body, note) select id, null, ''arya'', ''x'' from people limit 1']) q;
select pg_temp.logout();
select pg_temp.login('wa', 'aal2');
select is(pg_temp.seen() || (select count(*) from member_standing), 'Wyn0', 'the other State sees only its own, and not who is out of good standing here');
select pg_temp.logout();
select pg_temp.login('officer');
select is(pg_temp.seen(), '', 'regatta officer sees no members');
select pg_temp.logout();
select pg_temp.login('arya', 'aal2');
select is(pg_temp.seen() || (select count(*) from member_standing), '0', 'ARYA admin sees no members until the data-sharing agreement is signed');
select pg_temp.logout();
select pg_temp.login('class', 'aal2');
select is(pg_temp.seen(), '', 'class registrar sees no members');
select pg_temp.logout();
select pg_temp.login('member');
select is(pg_temp.seen() || (select count(*) from member_standing), 'Ada0', 'a member sees their own record and no one else''s, even with a shared email');
select is(pg_temp.phones() || ' ' || pg_temp.agreed() || ' ' || (select count(*) from memberships), '1 1 1', 'with their own contact details, consent and membership');
select pg_temp.logout();
select pg_temp.login('nobody');
select is(pg_temp.seen(), '', 'a login with no role sees no members');
select pg_temp.logout();

-- ------------------------------------------------------------ joining: fees, bank accounts and applications
insert into membership_settings (org_id, eft_name, eft_bsb, eft_account) values (pg_temp.o('test-a'),'Test Club A','111-111','11111'), (pg_temp.o('test-w'),'Test Club W','222-222','22222');
insert into membership_tiers (club_id, season_id, name) values (pg_temp.o('test-a'), pg_temp.u('season'), 'Full');
insert into state_fees (org_id, season_id, type, amount) values (pg_temp.o('nsw'), pg_temp.u('season'), 'senior', 60);
insert into applications (club_id, state_id, season_id, tier_id, auth_user_id, email, status) select club_id, pg_temp.o('nsw'), season_id, id, pg_temp.u('nobody'), 'nobody@test.example', 'submitted' from membership_tiers where club_id = pg_temp.o('test-a');
create function pg_temp.banks() returns text language sql as $$ select coalesce(string_agg(eft_name, ' ' order by eft_name), 'none') from membership_settings where eft_name like 'Test Club%' $$;
create function pg_temp.apps() returns text language sql as $$ select string_agg(jsonb_array_length(application_list(pg_temp.o(x)))::text, '' order by x) from unnest(array['nsw','test-a','test-b','test-w','wa']) x $$;
set local role anon;
select is(pg_temp.try('select 1 from public.' || t), '42501', 'anon cannot read ' || t) from unnest(array['applications','application_people','application_events','fees','state_fees','membership_tiers','membership_settings','membership_dates']) t;
reset role;
create function pg_temp.sees(k text, w text) returns setof text language plpgsql as $$
declare q text;
begin
  perform pg_temp.login(k, 'aal2');
  return next is(pg_temp.banks() || ' ' || pg_temp.apps(), w, k || ' sees bank accounts and applications: ' || w);
  foreach q in array array['select 1 from applications','update applications set status = ''approved''','select 1 from application_people','select 1 from application_events','select 1 from fees','update membership_settings set eft_account = ''99999''','insert into fees (line) values (''x'')'] loop
    return next is(pg_temp.try(q), '42501', k || ' cannot: ' || q);
  end loop;
  perform pg_temp.logout();
end $$;
select x.* from (values ('clubA','Test Club A 01000'), ('secA','Test Club A 01000'), ('race','none 00000'), ('clubB','none 00000'), ('clubW','Test Club W 00000'), ('regNsw','none 10000'), ('wa','none 00000'), ('arya','none 00000'), ('nobody','none 00000')) v(k, w), pg_temp.sees(v.k, v.w) x;
select pg_temp.login('regNsw', 'aal2');
select is(pg_temp.try(format('insert into state_fees (org_id, season_id, type, amount) values (%L, %L, ''life'', 0)', pg_temp.o('nsw'), pg_temp.u('season'))), '42501', 'a registrar does not set State fees');
select pg_temp.logout();

-- ------------------------------------------------------------ email wording
insert into email_wording (org_id, code, subject, body) values (pg_temp.o('test-a'), 'APP_APPROVED', 'A', 'A'), (pg_temp.o('nsw'), 'APP_APPROVED', 'N', 'N');
create function pg_temp.words() returns text language sql as $$ select string_agg(case when email_wording_list(pg_temp.o(x)) is null then '0' else '1' end, '' order by x) from unnest(array['nsw','test-a','test-b','test-w','wa']) x $$;
create function pg_temp.words_of(k text, w text) returns setof text language plpgsql as $$
begin
  perform pg_temp.login(k, 'aal2');
  return next is(pg_temp.words(), w, k || ' writes emails for: ' || w);
  return next is(pg_temp.try('select 1 from email_wording'), '42501', k || ' cannot read email_wording');
  return next is(pg_temp.try('update email_wording set body = ''x'''), '42501', k || ' cannot change email_wording');
  perform pg_temp.logout();
end $$;
select x.* from (values ('clubA','01000'), ('secA','00000'), ('race','00000'), ('clubB','00100'), ('clubW','00010'), ('regNsw','00000'), ('wa','00011'), ('nobody','00000')) v(k, w), pg_temp.words_of(v.k, v.w) x;
set local role anon;
select is(pg_temp.try('select 1 from public.email_wording'), '42501', 'anon cannot read email_wording');
reset role;

-- ------------------------------------------------------------ Notices of Race
insert into events (org_id, state_id, name, start_date, end_date, tier, venue_text, class_ids) select pg_temp.o(h), pg_temp.o(s), n, '2029-02-03', '2029-02-04', t, 'Lake', array[(select id from classes where code = 'IOM')]
  from (values ('test-a','nsw','NoR 1','state'), ('test-b','nsw','NoR 2','regional'), ('test-w','wa','NoR 3','state'), ('test-a','nsw','NoR 4','club'), ('arya',null,'NoR 5','national')) x(h, s, n, t);
insert into nors (event_id, version, details, status) select id, 1, '{}', 'submitted' from events where name in ('NoR 1','NoR 2','NoR 3','NoR 4','NoR 5');
create function pg_temp.nor(n text) returns uuid language sql security definer as $$ select r.id from public.nors r join public.events e on e.id = r.event_id where e.name = n and r.status = 'submitted' $$;
create function pg_temp.evt(n text) returns uuid language sql security definer as $$ select id from public.events where name = n $$;
-- For NoR 1 to NoR 5: can they read it, take it back, and send it back.
create function pg_temp.nors_of(k text, r text, w text, d text) returns setof text language plpgsql as $$
declare a text := ''; b text := ''; c text := ''; n text; x text;
begin
  perform pg_temp.login(k, 'aal2');
  foreach n in array array['NoR 1','NoR 2','NoR 3','NoR 4','NoR 5'] loop
    a := a || (select count(*) from nors where event_id = pg_temp.evt(n));
    x := pg_temp.try(format('select save_nor(%L, ''{}'')', pg_temp.evt(n)));          -- 22023: allowed, but it is being checked
    b := b || case x when '42501' then '0' when '22023' then '1' else '?' end;
    x := pg_temp.try(format('select decide_nor(%L, false)', pg_temp.nor(n)));           -- 22023: allowed, but it needs a comment
    c := c || case x when '42501' then '0' when '22023' then '1' else '?' end;
  end loop;
  return next is(a, r, k || ' reads the NoRs: ' || r);
  return next is(b, w, k || ' writes the NoRs: ' || w);
  return next is(c, d, k || ' decides the NoRs: ' || d);
  return next is(pg_temp.try('insert into nors (event_id, version) values (pg_temp.evt(''NoR 1''), 9)') || pg_temp.try('update nors set status = ''draft''') || pg_temp.try('delete from nors'), '425014250142501', k || ' changes no NoR directly');
  perform pg_temp.logout();
end $$;
select x.* from (values ('sys','11111','11111','11101'), ('arya','11111','00001','11101'), ('nsw','11010','11010','11000'), ('officer','11010','11010','11000'), ('wa','00100','00100','00100'), ('regNsw','11010','00000','00000'),
  ('clubA','10010','10010','00000'), ('race','10010','10010','00000'), ('secA','10010','00000','00000'), ('clubB','01000','01000','00000'), ('clubW','00100','00100','00000'), ('nobody','00000','00000','00000')) v(k, r, w, d), pg_temp.nors_of(v.k, v.r, v.w, v.d) x;
select pg_temp.login('nsw', 'aal1');
select is(pg_temp.try(format('select decide_nor(%L, true)', pg_temp.nor('NoR 1'))), '42501', 'a State admin without two-step login decides no NoR');
select pg_temp.logout();
set local role anon;
select is(pg_temp.try('select 1 from public.nors') || (select count(*) from nor_public where facts ->> 'name' like 'NoR _'), '425010', 'visitors see no NoR that is not published');
reset role;

-- ------------------------------------------------------------ contacts
insert into org_contacts (org_id, name, email, phone) select pg_temp.o(k), 'Contact ' || k, k || '@contact.example', '0400 000 000' from (values ('test-a'),('test-b'),('test-w'),('nsw')) x(k);
-- For clubs A, B and W and the State NSW: whose contacts they read, may add to, and may change. Then the State's lists: how many of its clubs' contacts, and whether the clubs list and the download open.
create function pg_temp.contacts_of(k text, r text, w text, l text) returns setof text language plpgsql as $$
declare a text := ''; b text := ''; c text := ''; e text := ''; n text; x text;
begin
  perform pg_temp.login(k, 'aal2');
  foreach n in array array['test-a','test-b','test-w','nsw'] loop
    a := a || (select count(*) from org_contacts where org_id = pg_temp.o(n) and email = n || '@contact.example');
    x := pg_temp.try(format('insert into org_contacts (org_id, name, email) values (%L, ''Added'', ''added@contact.example'')', pg_temp.o(n)));
    b := b || case x when '42501' then '0' when '1' then '1' else '?' end;
    x := pg_temp.try(format('update org_contacts set phone = ''0400 111 111'' where org_id = %L and email = %L', pg_temp.o(n), n || '@contact.example'));
    c := c || case when x in ('0','1') then x else '?' end;
    perform pg_temp.try(format('delete from org_contacts where org_id = %L and name = ''Added''', pg_temp.o(n)));
  end loop;
  e := (select count(*) from contact_list(pg_temp.o('nsw')) where email in ('test-a@contact.example','test-b@contact.example','test-w@contact.example'))
    || case pg_temp.try(format('select club_register(%L)', pg_temp.o('nsw'))) when '42501' then '0' else '1' end
    || case pg_temp.try(format('select export_register(%L, ''contacts'')', pg_temp.o('nsw'))) when '42501' then '0' else '1' end;
  return next is(a, r, k || ' reads contacts: ' || r);
  return next is(b, w, k || ' adds contacts: ' || w);
  return next is(c, w, k || ' changes contacts: ' || w);
  return next is(e, l, k || ' opens the State''s lists: ' || l);
  return next is(pg_temp.try('update org_contacts set is_primary = false') || pg_temp.try('insert into positions (code, label, kind) values (''x'', ''X'', ''role'')'), '4250142501', k || ' marks no Primary Contact directly, and adds no position');
  perform pg_temp.logout();
end $$;
select x.* from (values ('sys','1111','1111','210'), ('arya','0001','0001','000'), ('nsw','1101','1101','211'), ('regNsw','1101','0000','211'), ('officer','1101','0000','210'), ('wa','0010','0010','000'),
  ('clubA','1000','1000','000'), ('secA','1000','0000','000'), ('race','0000','0000','000'), ('clubB','0100','0100','000'), ('clubW','0010','0010','000'), ('class','0000','0000','000'), ('nobody','0000','0000','000')) v(k, r, w, l), pg_temp.contacts_of(v.k, v.r, v.w, v.l) x;
select pg_temp.login('clubA');
select is(pg_temp.try(format('select export_register(%L, ''committee'')', pg_temp.o('test-b'))), '42501', 'a club admin downloads no other club''s committee');
select is(pg_temp.try(format('select export_register(%L, ''contacts'')', pg_temp.o('test-a'))), '1', 'a club admin downloads the club''s own contacts');
select pg_temp.logout();
-- The phone numbers of a committee: only through the lists, for whoever may see contacts.
update officials set phone = '0400 000 055' where org_id = pg_temp.o('test-a') and person_name = 'Alex Able';
create function pg_temp.committee_phone(k text) returns text language plpgsql as $$
declare v text; begin
  perform pg_temp.login(k, 'aal2');
  v := pg_temp.try('select phone from officials') || ' ' || (select count(*) from contact_list(pg_temp.o('test-a')) where phone = '0400 000 055') || (select count(*) from committee_list(pg_temp.o('test-a')) where phone = '0400 000 055')
    || ' ' || pg_temp.try(format('select set_primary_official(%L)', (select id from officials where org_id = pg_temp.o('test-a') and person_name = 'Alex Able')));
  perform pg_temp.logout(); return v; end $$;
select is(pg_temp.committee_phone(k), v, k || ' and the phone numbers of a club''s committee: ' || v) from (values ('clubA','42501 11 1'), ('secA','42501 11 42501'), ('nsw','42501 11 1'), ('regNsw','42501 11 42501'), ('race','42501 00 42501'), ('clubB','42501 00 42501'), ('arya','42501 00 42501'), ('wa','42501 00 42501'), ('nobody','42501 00 42501')) x(k, v);
select pg_temp.login('nsw', 'aal2');
select is(pg_temp.try('select contact_email from orgs') || pg_temp.try('update orgs set contact_email = null') || pg_temp.try(format('update orgs set location = ''Lake'' where id = %L', pg_temp.o('test-a'))), '42501425011', 'the address on the club itself opens to nobody, and the rest can still change');
select pg_temp.logout();
select pg_temp.login('nsw', 'aal1');
select is((select count(*)::int from org_contacts) + (select count(*)::int from committee_list(pg_temp.o('nsw'))), 0, 'a State admin without two-step login sees no contacts');
select pg_temp.logout();
set local role anon;
select is(pg_temp.try('select 1 from public.org_contacts') || pg_temp.try('select 1 from public.positions'), '4250142501', 'visitors read no contacts');
reset role;

-- ------------------------------------------------------------ roles
insert into org_roles (org_id, name) select pg_temp.o(k), 'Role of ' || k from (values ('test-a'),('test-b'),('test-w'),('nsw'),('arya')) x(k);
-- For clubs A, B and W, the State NSW and ARYA: whose roles they read, then where they add, change and delete one.
create function pg_temp.roles_of(k text, r text, w text) returns setof text language plpgsql as $$
declare a text := ''; b text := ''; c text := ''; d text := ''; n text; x text;
begin
  perform pg_temp.login(k, 'aal2');
  foreach n in array array['test-a','test-b','test-w','nsw','arya'] loop
    a := a || (select count(*) from org_roles where org_id = pg_temp.o(n) and name = 'Role of ' || n);
    x := pg_temp.try(format('insert into org_roles (org_id, name) values (%L, %L)', pg_temp.o(n), 'Added')); b := b || case x when '42501' then '0' when '1' then '1' else '?' end;
    x := pg_temp.try(format('update org_roles set positions = 2, purpose = %L where org_id = %L and name = %L', 'Mine', pg_temp.o(n), 'Role of ' || n)); c := c || case when x in ('0','1') then x else '?' end;
    x := pg_temp.try(format('delete from org_roles where org_id = %L and name = %L', pg_temp.o(n), 'Added')); d := d || case when x in ('0','1') then x else '?' end;
  end loop;
  return next is(a, r, k || ' reads roles: ' || r);
  return next is(concat_ws(' ', b, c, d), concat_ws(' ', w, w, w), k || ' adds, changes and deletes roles: ' || w);
  return next is(pg_temp.try(format('update org_roles set org_id = %L', pg_temp.o('test-b'))), '42501', k || ' moves no role to another club');
  perform pg_temp.logout();
end $$;
select x.* from (values ('sys','11111','11111'), ('arya','11111','00011'), ('nsw','11010','11010'), ('regNsw','11010','00000'), ('wa','00100','00100'),
  ('clubA','10000','10000'), ('secA','10000','00000'), ('race','10000','00000'), ('clubB','01000','01000'), ('class','00000','00000'), ('nobody','00000','00000')) v(k, r, w), pg_temp.roles_of(v.k, v.r, v.w) x;
create temp table a_role as select name, id from org_roles where name in ('Role of test-a', 'Role of test-b'); grant select on a_role to authenticated;
select pg_temp.login('clubA');
select is(pg_temp.try(format('insert into officials (org_id, person_name, role_id) values (%L, %L, %L)', pg_temp.o('test-a'), 'Bo Bell', (select id from a_role where name = 'Role of test-a'))), '1', 'a club admin puts someone in a role');
select is(pg_temp.try(format('insert into officials (org_id, person_name, role_id) values (%L, %L, %L)', pg_temp.o('test-a'), 'Bo Bell', (select id from a_role where name = 'Role of test-b'))), '22023', 'and not in a role of another club');
select pg_temp.logout();
set local role anon;
select is(pg_temp.try('select 1 from public.org_roles'), '42501', 'visitors read no roles');
reset role;

-- ------------------------------------------------------------ the parts a club sees
insert into org_modules (org_id, module) values (pg_temp.o('test-a'), 'racing'), (pg_temp.o('test-b'), 'racing');
-- For clubs A and B: how many club's parts they read, then whether a direct write is refused.
create function pg_temp.modules_of(k text, r text) returns setof text language plpgsql as $$
begin
  perform pg_temp.login(k, 'aal2');
  return next is((select count(*)::int from org_modules where org_id = pg_temp.o('test-a')) || '' || (select count(*)::int from org_modules where org_id = pg_temp.o('test-b')), r, k || ' reads the parts: ' || r);
  return next is(pg_temp.try('insert into org_modules (org_id, module) values (pg_temp.o(''test-a''), ''fees'')') || pg_temp.try('delete from org_modules') || pg_temp.try('update org_modules set module = ''fees'''), '425014250142501', k || ' changes no part directly');
  perform pg_temp.logout();
end $$;
select x.* from (values ('sys','11'), ('arya','11'), ('nsw','11'), ('wa','00'), ('clubA','10'), ('clubB','01'), ('race','10'), ('nobody','00')) v(k, r), pg_temp.modules_of(v.k, v.r) x;
set local role anon;
select is(pg_temp.try('select 1 from public.org_modules'), '42501', 'visitors read no parts');
reset role;

-- ------------------------------------------------------------ suspension
update orgs set status = 'suspended' where id = pg_temp.o('test-a');
select pg_temp.login('clubA');
select is((select count(*)::int from orgs), 0, 'a suspended club''s admin loses access');
select pg_temp.logout();
select is((select count(*)::int from clubs_public where slug = 'test-a') + (select count(*)::int from calendar_public where host_slug = 'test-a'), 0, 'a suspended club and its events leave the public site');
select isnt((select count(*)::int from calendar_public where host_slug = 'test-w'), 0, 'other clubs stay');
select pg_temp.login('clubA');
select is(pg_temp.try(format('update orgs set status = %L where id = %L', 'active', pg_temp.o('test-a'))), '0', 'and its admin cannot lift the suspension');
select pg_temp.logout();
update orgs set status = 'inactive' where id = pg_temp.o('test-a');
select is((select count(*)::int from clubs_public where slug = 'test-a') + (select count(*)::int from calendar_public where host_slug = 'test-a') + (select count(*)::int from officials_public where org_id = pg_temp.o('test-a')) + (select count(*)::int from venues_public where org_id = pg_temp.o('test-a')), 0, 'an inactive club, its people and its events leave the public site');
select pg_temp.login('clubA');
select is((select count(*)::int from orgs where id = pg_temp.o('test-a')), 1, 'and its admin can still sign in to it');
select pg_temp.logout();
update orgs set status = 'lapsed' where id = pg_temp.o('test-a');
select isnt((select count(*)::int from calendar_public where host_slug = 'test-a'), 0, 'a lapsed club keeps its events');

-- ------------------------------------------------------------ audit never copies key values
select is((select count(*)::int from audit_log where table_name = 'sync_keys' and (old is not null or new is not null)), 0, 'audit log holds no key values');

select is(has_function_privilege('anon', 'public.msr_club_number(uuid)', 'execute'), false, 'visitors cannot ask for a club''s number');
select * from finish();
rollback;
