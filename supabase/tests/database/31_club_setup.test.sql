-- The State's contacts file, the first club admins, the set-up list and the short menu.
begin;
create extension if not exists pgtap with schema extensions;
select no_plan();
create temp table t (k text primary key, id uuid);
insert into t select 'nsw', id from orgs where type = 'state' and slug = 'nsw';
grant select on t to authenticated;
create function pg_temp.t(text) returns uuid language sql as 'select id from pg_temp.t where k = $1';
create function pg_temp.err(q text) returns text language plpgsql as $$ begin execute q; return 'ok'; exception when others then return sqlerrm; end $$;
create function pg_temp.as(u text, aal text default 'aal2') returns void language sql as $$ select set_config('request.jwt.claims', format('{"sub":"%s","role":"authenticated","aal":"%s"}', u, aal), true) $$;
with x as (insert into orgs (type, name, short_name, slug, state_id, parent_id, status) values
  ('club','Setup Lake Club','SLC','setup-a',pg_temp.t('nsw'),pg_temp.t('nsw'),'active'), ('club','Setup Bay Club',null,'setup-b',pg_temp.t('nsw'),pg_temp.t('nsw'),'active'), ('club','Setup Pending Club',null,'setup-c',pg_temp.t('nsw'),pg_temp.t('nsw'),'pending') returning slug, id)
insert into t select slug, id from x;
insert into auth.users (id, instance_id, aud, role, email, email_confirmed_at) values
  ('00000000-0000-4000-8000-0000000000d1', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'stateadmin@setup.example', now()),
  ('00000000-0000-4000-8000-0000000000d2', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'clubadmin@setup.example', now());
insert into user_roles (auth_user_id, org_id, role) values ('00000000-0000-4000-8000-0000000000d1', pg_temp.t('nsw'), 'state_admin'), ('00000000-0000-4000-8000-0000000000d2', pg_temp.t('setup-b'), 'club_admin');

-- ------------------------------------------------------------ the file
select pg_temp.as('00000000-0000-4000-8000-0000000000d2');
select is(pg_temp.err(format('select import_contacts(%L, ''[{"line":2,"club":"x","name":"Ann"}]'', false)', pg_temp.t('nsw'))), 'You cannot upload contacts here', 'a club admin cannot upload for the State');
select pg_temp.as('00000000-0000-4000-8000-0000000000d1', 'aal1');
select is(pg_temp.err(format('select import_contacts(%L, ''[{"line":2,"club":"x","name":"Ann"}]'', false)', pg_temp.t('nsw'))), 'You cannot upload contacts here', 'a State admin without two-step login cannot either');
select pg_temp.as('00000000-0000-4000-8000-0000000000d1');
create function pg_temp.imp(rows jsonb, save boolean) returns text language sql as $$
  select string_agg(coalesce(x ->> 'status', '-') || coalesce(' ' || (x ->> 'reason'), ''), '; ' order by (x ->> 'line')::int) from jsonb_array_elements(public.import_contacts(pg_temp.t('nsw'), rows, save) -> 'rows') x $$;
create function pg_temp.rows() returns jsonb language sql as $$ select '[
  {"line":2,"club":"Setup Lake Club","name":"Ann Able","email":"Ann@Setup.example","phone":"0400 000 111","role":"President"},
  {"line":3,"club":"SLC","name":"Bob Best","email":"bob@setup.example","role":"treasurer"},
  {"line":4,"club":"setup-b","name":"Cat Cole","phone":"0400 000 222"},
  {"line":5,"club":"No Such Club","name":"Dan Dee","email":"dan@setup.example"},
  {"line":6,"club":"Setup Bay Club","name":"Eve Eff"},
  {"line":7,"club":"Setup Bay Club","name":"Fay Gee","email":"fay"},
  {"line":8,"club":"Setup Bay Club","name":"Gus Hall","email":"gus@setup.example","role":"fun"}]'::jsonb $$;
select is(pg_temp.imp(pg_temp.rows(), false), 'created; created; created; rejected No club with this name in this State; rejected Add an email or a phone number; rejected The email address is not complete; rejected For must be a role in the list, such as President, Secretary, Treasurer or Race officer', 'the check says what each row does');
select is((select count(*)::int from org_contacts where org_id in (pg_temp.t('setup-a'), pg_temp.t('setup-b'))), 0, 'and saves nothing');
select is(pg_temp.imp(pg_temp.rows(), true), 'created; created; created; rejected No club with this name in this State; rejected Add an email or a phone number; rejected The email address is not complete; rejected For must be a role in the list, such as President, Secretary, Treasurer or Race officer', 'a save does the same');
select is((select string_agg(name || ' ' || is_primary::text, ', ' order by name) from org_contacts where org_id = pg_temp.t('setup-a')), 'Ann Able true, Bob Best false', 'the first with an email is the Primary Contact');
select is((select contact_email from orgs where id = pg_temp.t('setup-a')), 'ann@setup.example', 'and is the club''s contact email, in lower case');
select is(pg_temp.imp(pg_temp.rows(), true), 'unchanged; unchanged; unchanged; rejected No club with this name in this State; rejected Add an email or a phone number; rejected The email address is not complete; rejected For must be a role in the list, such as President, Secretary, Treasurer or Race officer', 'the same file again changes nothing');
select is(pg_temp.imp('[{"line":2,"club":"SLC","name":"Robert Best","email":"bob@setup.example","role":"Treasurer"}]', true), 'updated', 'a changed name is an update');
select is(pg_temp.imp('[{"line":2,"club":"SLC","name":"Robert Best","email":"bob@setup.example","role":"Race Officer"}]', true), 'created', 'a second role is a second contact');
select is(pg_temp.imp('[{"line":2,"club":"setup-b","name":"Cat Cole","phone":"0400 000 222","role":"Commodore"}]', true), 'updated', 'a contact with no role takes the one in the file');
select is(pg_temp.imp('[{"line":2,"club":"setup-b","name":"Cat Cole","phone":"0400 000 222"}]', true), 'unchanged', 'and a row with no role leaves it');
select is((select string_agg(name || ' ' || position_code, ', ' order by name, position_code) from org_contacts where org_id in (pg_temp.t('setup-a'), pg_temp.t('setup-b'))), 'Ann Able president, Cat Cole president, Robert Best race_officer, Robert Best treasurer', 'the roles are those of the file, and Commodore is the president');
select is(pg_temp.err(format('select import_contacts(%L, ''[]'', false)', pg_temp.t('nsw'))), 'A file has 1 to 300 rows. Split a longer one', 'an empty file is refused');

-- ------------------------------------------------------------ the first admins
select is(pg_temp.err(format('select invite_first_admins(%L, %L)', pg_temp.t('nsw'), array[pg_temp.t('setup-a')])) , 'ok', 'a State admin invites');
select is((select count(*)::int from role_invites where org_id = pg_temp.t('setup-a') and role = 'club_admin' and email = 'ann@setup.example' and accepted_at is null), 1, 'the Primary Contact is invited as club admin');
select is(public.invite_first_admins(pg_temp.t('nsw'), array[pg_temp.t('setup-a'), pg_temp.t('setup-b'), pg_temp.t('setup-c')]) #>> '{skipped}', '[{"club": "Setup Bay Club", "reason": "The club has an admin already"}, {"club": "Setup Pending Club", "reason": "The club is not active"}]', 'a club with an admin and a club that is not active are skipped, and said so');
select is(public.invite_first_admins(pg_temp.t('nsw'), array[(select id from orgs where type = 'club' and state_id = pg_temp.t('nsw') and slug not like 'setup-%' limit 1)]) #>> '{skipped,0,reason}', 'There is no Primary Contact with an email', 'a club with no contact is skipped');
select pg_temp.as('00000000-0000-4000-8000-0000000000d2');
select is(pg_temp.err(format('select invite_first_admins(%L, %L)', pg_temp.t('nsw'), array[pg_temp.t('setup-a')])), 'You cannot invite club admins', 'a club admin cannot');

-- ------------------------------------------------------------ the set-up list
select is((select string_agg(step || ' ' || done::text, ', ' order by sort) from club_setup(pg_temp.t('setup-b'))), 'details false, contact false, committee false, admins false', 'the list for a new club: a contact with only a phone is not a Primary Contact');
select is(pg_temp.err(format('select club_setup(%L)', pg_temp.t('setup-a'))), 'You cannot see this', 'and only for its own club');
select pg_temp.as('00000000-0000-4000-8000-0000000000d1');
insert into org_contacts (org_id, name, email) values (pg_temp.t('setup-b'), 'Hal Ing', 'hal@setup.example');
insert into officials (org_id, person_name, title, position_code) select pg_temp.t('setup-b'), p, p, p from unnest(array['president','secretary','treasurer']) p;
update orgs set location = 'The lake' where id = pg_temp.t('setup-b');
select is((select string_agg(step || ' ' || done::text, ', ' order by sort) from club_setup(pg_temp.t('setup-b'))), 'details true, contact true, committee true, admins false', 'steps tick as they are done');

-- ------------------------------------------------------------ the short menu
select is((select count(*)::int from org_modules where org_id in (pg_temp.t('setup-a'), pg_temp.t('setup-b'))), 0, 'a new club has none of the optional parts');
select is(pg_temp.err(format('select set_club_modules(%L, %L)', pg_temp.t('setup-a'), array['racing', 'website'])), 'ok', 'the State switches parts on');
select is((select string_agg(module, ',' order by module) from org_modules where org_id = pg_temp.t('setup-a')), 'racing,website', 'and they are there');
select set_club_modules(pg_temp.t('setup-a'), array['fees']);
select is((select string_agg(module, ',') from org_modules where org_id = pg_temp.t('setup-a')), 'fees', 'a new choice replaces the old');
select is(pg_temp.err(format('select set_club_modules(%L, %L)', pg_temp.t('setup-a'), array['nonsense'])), 'Unknown part', 'an unknown part is refused');
select pg_temp.as('00000000-0000-4000-8000-0000000000d2');
set local role authenticated;
select is(pg_temp.err(format('select set_club_modules(%L, %L)', pg_temp.t('setup-b'), array['racing'])), 'ok', 'a club''s own admin switches its parts on');
select is(pg_temp.err(format('select set_club_modules(%L, %L)', pg_temp.t('setup-a'), array['racing'])), 'You cannot change this', 'but not those of another club');
select is(pg_temp.err('insert into org_modules (org_id, module) values (''' || pg_temp.t('setup-b') || ''', ''racing'')'), 'permission denied for table org_modules', 'and cannot write the table');
select is((select count(*)::int from org_modules where org_id = pg_temp.t('setup-b')), 1, 'it reads its own parts');
reset role;
select * from finish();
rollback;
