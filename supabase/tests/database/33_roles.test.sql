-- Roles on their own: the list each club, State and ARYA starts with, the standard position, people in roles, and the Member role.
begin;
create extension if not exists pgtap with schema extensions;
select no_plan();
create temp table t (k text primary key, id uuid);
insert into t select slug, id from orgs where (type = 'state' and slug = 'nsw') or type = 'national';
create function pg_temp.t(text) returns uuid language sql as 'select id from pg_temp.t where k = $1';
create function pg_temp.err(q text) returns text language plpgsql as $$ begin execute q; return 'ok'; exception when others then return sqlerrm; end $$;
create function pg_temp.role(o text, n text) returns uuid language sql as $$ select id from org_roles where org_id = pg_temp.t(o) and name = n $$;
create function pg_temp.who(o text) returns text language sql as $$ select string_agg(concat_ws(' ', person_name, title, coalesce(position_code, '-')), ', ' order by sort, person_name) from officials where org_id = pg_temp.t(o) $$;
create function pg_temp.change(o text, n text, what text) returns text language sql as $$ select pg_temp.err(format('update org_roles set %s where id = %L', what, pg_temp.role(o, n))) $$;
create function pg_temp.drop_role(o text, n text) returns text language sql as $$ select pg_temp.err(format('delete from org_roles where id = %L', pg_temp.role(o, n))) $$;
create function pg_temp.join_role(o text, who text, r uuid) returns text language sql as $$ select pg_temp.err(format('insert into officials (org_id, person_name, role_id) values (%L, %L, %L)', pg_temp.t(o), who, r)) $$;
select set_config('request.jwt.claims', '{}', true);
with x as (insert into orgs (type, name, slug, state_id, parent_id, status) values ('club','Role Club','role-a',pg_temp.t('nsw'),pg_temp.t('nsw'),'active'), ('club','Role Club 2','role-b',pg_temp.t('nsw'),pg_temp.t('nsw'),'active') returning slug, id) insert into t select slug, id from x;

-- ------------------------------------------------------------ the list to start with
select is((select string_agg(name, ', ' order by sort) from org_roles where org_id = pg_temp.t('role-a') and is_exec), 'President, Vice president, Secretary, Treasurer', 'a new club has the executive roles');
select is((select string_agg(name, ', ' order by sort) from org_roles where org_id = pg_temp.t('role-a') and is_committee and not is_exec), 'Club captain, Committee member', 'and the rest of the committee');
select is((select count(*)::int from org_roles where org_id = pg_temp.t('role-a') and (purpose is null or not active)), 0, 'each with a purpose, and in use');
select is((select count(*)::int from officials where org_id = pg_temp.t('role-a')), 0, 'with nobody in them');
select is((select string_agg(o.slug || ' ' || r.position_code, ', ' order by o.slug) from org_roles r join orgs o on o.id = r.org_id where o.id in (select id from t) and r.position_code in ('regatta_officer','class_captain')), 'arya regatta_officer, nsw regatta_officer, role-a class_captain, role-b class_captain', 'a regatta officer for the State and ARYA, and a class captain for a club');
select is((select count(*)::int from audit_log where table_name = 'org_roles' and org_id = pg_temp.t('role-a')), 0, 'the list to start with is not in the change log');

-- ------------------------------------------------------------ each one its own
select is(pg_temp.change('role-a', 'President', 'name = ''  Commodore '', is_exec = false'), 'ok', 'a club changes a role');
select is((select name || ' ' || position_code || ' ' || is_exec from org_roles where id = pg_temp.role('role-a', 'Commodore')), 'Commodore president false', 'so it has its own name for the president, and its own ticks');
select is((select name || ' ' || is_exec from org_roles where org_id = pg_temp.t('role-b') and position_code = 'president'), 'President true', 'and another club keeps its own');
select matches(pg_temp.err(format('insert into org_roles (org_id, name) values (%L, %L)', pg_temp.t('role-a'), 'commodore')), 'org_roles_name', 'a name is used once in a club');
insert into org_roles (org_id, name, purpose) values (pg_temp.t('role-a'), 'Barbecue cook', 'Feeds everyone.');
select is((select count(*)::int from audit_log where table_name = 'org_roles' and org_id = pg_temp.t('role-a')), 2, 'changes are in the change log');

-- ------------------------------------------------------------ people in roles
insert into officials (org_id, person_name, role_id, email) values (pg_temp.t('role-a'), 'Kay Cook', pg_temp.role('role-a', 'Barbecue cook'), 'kay@club.example'), (pg_temp.t('role-a'), 'Cam Modore', pg_temp.role('role-a', 'Commodore'), 'cam@club.example');
select is(pg_temp.who('role-a'), 'Cam Modore Commodore president, Kay Cook Barbecue cook -', 'someone in a role has its name and standard position, in the order of the roles');
select is(pg_temp.join_role('role-a', 'No Way', pg_temp.role('role-b', 'President')), 'Choose one of the roles in the list', 'a role of another club is refused');
select is(pg_temp.change('role-a', 'Barbecue cook', 'name = ''Chief cook'', position_code = ''coach'', sort = 1'), 'ok', 'a role changes while someone has it');
select is(pg_temp.who('role-a'), 'Kay Cook Chief cook coach, Cam Modore Commodore president', 'and it reaches them');
select is((select string_agg(title, ',' order by sort) from officials_public where org_id = pg_temp.t('role-a')), 'Chief cook,Commodore', 'and the public site');
select is((select position_code from org_contacts where org_id = pg_temp.t('role-a')), 'coach', 'and their contact');
update officials set role_id = pg_temp.role('role-a', 'Measurer') where person_name = 'Kay Cook';
select is(pg_temp.who('role-a'), 'Cam Modore Commodore president, Kay Cook Measurer measurer', 'someone moves to another role');
insert into officials (org_id, person_name, title, position_code) values (pg_temp.t('role-a'), 'Ty Tle', 'Patron', 'president'), (pg_temp.t('role-a'), 'Sec One', 'SECRETARY', null);
select is((select string_agg(f.title || ' ' || f.position_code || ' ' || r.is_exec, ', ' order by f.title) from officials f join org_roles r on r.id = f.role_id where f.org_id = pg_temp.t('role-a') and person_name in ('Ty Tle','Sec One')), 'Patron president true, Secretary secretary true', 'a title finds its role, or adds it');

-- ------------------------------------------------------------ how many people it is for
select is((select string_agg(name || ' ' || positions, ', ' order by sort) from org_roles where org_id = pg_temp.t('role-b') and is_committee), 'President 1, Vice president 1, Club captain 1, Secretary 1, Treasurer 1, Committee member 3', 'a committee starts with three ordinary members, and one of each other role');
select matches(pg_temp.change('role-a', 'Secretary', 'positions = 0'), 'positions_check', 'a role is for at least one person');
select is(pg_temp.join_role('role-a', 'Sec Two', pg_temp.role('role-a', 'Secretary')), 'ok', 'two people can have a role for one while they change over');

-- ------------------------------------------------------------ what stays
select is(pg_temp.drop_role('role-a', 'Measurer'), 'Someone has this role, or had it before. Take away the tick at In use instead', 'a role with someone in it stays');
select is(pg_temp.change('role-a', 'Measurer', 'active = false'), 'Someone has this role now. Set their Until date first', 'and stays in use');
update officials set from_date = '2020-01-01', to_date = '2021-01-01' where person_name = 'Kay Cook';
select is(pg_temp.change('role-a', 'Measurer', 'active = false'), 'ok', 'until they step down');
select is(pg_temp.drop_role('role-a', 'Coach'), 'ok', 'a role nobody had can go');

-- ------------------------------------------------------------ every member is a Member
select is(pg_temp.join_role('role-a', 'Mem Ber', pg_temp.role('role-a', 'Member')), 'Everyone with a current membership has this role, so nobody is added to it', 'nobody is added to the Member role');
select is(pg_temp.drop_role('role-a', 'Member'), 'Every member has this role, so it stays', 'it cannot be deleted');
select is(pg_temp.change('role-a', 'Secretary', 'position_code = ''member'''), 'The standard position Member belongs to one role, which every member has', 'and there is one');
select is(pg_temp.change('role-a', 'Member', 'name = ''Sailor'''), 'ok', 'a club can give it another name');

-- ------------------------------------------------------------ a club's own system
select is(svc_feed_officials(pg_temp.t('role-b'), '[{"ext_id":"1","name":"Fay Feed","title":"Rear Commodore"},{"ext_id":"2","name":"Mem Ber","title":"Member"},{"ext_id":"3","name":"Tess Feed","title":"treasurer"}]') -> 'summary', '{"created":2,"updated":0,"unchanged":0,"rejected":1}'::jsonb, 'a title that is sent finds or adds a role, and a bad row stops no other');
select is(pg_temp.who('role-b'), 'Fay Feed Rear Commodore vice_president, Tess Feed Treasurer treasurer', 'with its standard position');
select is(svc_feed_officials(pg_temp.t('role-b'), '[{"ext_id":"3","name":"Tess Feed","title":"treasurer"}]') -> 'summary' ->> 'unchanged', '1', 'the same row again changes nothing');
select is(pg_temp.change('role-b', 'Treasurer', 'name = ''Bursar'''), 'Your club''s own system sends the name of this role. Change it there', 'a name that is sent is changed in that system');
select is(pg_temp.change('role-b', 'Treasurer', 'is_exec = false, purpose = ''Money'''), 'ok', 'and the rest here');

-- ------------------------------------------------------------ the State finds each president
insert into auth.users (id, instance_id, aud, role, email, email_confirmed_at) values ('00000000-0000-4000-8000-0000000000d1', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'state@role.example', now());
insert into user_roles (auth_user_id, org_id, role) values ('00000000-0000-4000-8000-0000000000d1', pg_temp.t('nsw'), 'state_admin');
select set_config('request.jwt.claims', '{"sub":"00000000-0000-4000-8000-0000000000d1","role":"authenticated","aal":"aal2"}', true);
select is((select string_agg(concat_ws(' ', name, title, is_committee, is_exec), ', ' order by name) from committee_list(pg_temp.t('nsw')) where position_code = 'president' and org_id = pg_temp.t('role-a')), 'Cam Modore Commodore t f, Ty Tle Patron t t', 'by the standard position, with each club''s own name and ticks');
select * from finish();
rollback;
