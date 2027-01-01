-- Contacts, the Primary Contact and its link to the club's contact email, and positions.
begin;
create extension if not exists pgtap with schema extensions;
select no_plan();
create temp table t (k text primary key, id uuid);
insert into t select 'nsw', id from orgs where type = 'state' and slug = 'nsw';
create function pg_temp.t(text) returns uuid language sql as 'select id from pg_temp.t where k = $1';
create function pg_temp.err(q text) returns text language plpgsql as $$ begin execute q; return 'ok'; exception when others then return sqlerrm; end $$;
create function pg_temp.main(k text) returns text language sql as $$ select name || ' ' || email from org_contacts where org_id = pg_temp.t(k) and is_primary $$;
create function pg_temp.mail(k text) returns text language sql as $$ select contact_email from orgs where id = pg_temp.t(k) $$;
with x as (insert into orgs (type, name, slug, state_id, parent_id, status, contact_email) values ('club','Contact Club','contact-a',pg_temp.t('nsw'),pg_temp.t('nsw'),'active',null), ('club','Contact Club 2','contact-b',pg_temp.t('nsw'),pg_temp.t('nsw'),'pending','First@Club.example') returning slug, id)
insert into t select slug, id from x;
select set_config('request.jwt.claims', '{}', true);

-- ------------------------------------------------------------ the first one, and the one address
insert into org_contacts (org_id, name, phone) values (pg_temp.t('contact-a'), 'Pat Phone', '0400 000 001');
select is(pg_temp.main('contact-a'), null, 'a contact with only a phone is not the Primary Contact');
insert into org_contacts (org_id, name, email, position_code) values (pg_temp.t('contact-a'), 'Ann Able', 'ann@club.example', 'secretary');
select is(pg_temp.main('contact-a') || ' ' || pg_temp.mail('contact-a'), 'Ann Able ann@club.example ann@club.example', 'the first contact with an email is the Primary Contact, and the club''s contact email');
insert into org_contacts (org_id, name, email) values (pg_temp.t('contact-a'), 'Bob Best', 'bob@club.example');
select is(pg_temp.main('contact-a'), 'Ann Able ann@club.example', 'the next one is not');
update org_contacts set email = 'ann2@club.example' where name = 'Ann Able';
select is(pg_temp.mail('contact-a'), 'ann2@club.example', 'a new address of the Primary Contact is the club''s');
select is(pg_temp.err('delete from org_contacts where name = ''Ann Able'''), 'Choose another Primary Contact first', 'the Primary Contact cannot just go');
select is(pg_temp.err('update org_contacts set email = null, phone = ''0400 000 002'' where name = ''Ann Able'''), 'The Primary Contact needs an email address', 'and keeps an email');
select matches(pg_temp.err(format('insert into org_contacts (org_id, name) values (%L, ''No Way'')', pg_temp.t('contact-a'))), 'contact_reachable', 'a contact has an email or a phone');

with x as (insert into orgs (type, name, slug, state_id, parent_id, status) values ('club','Contact Club 3','contact-c',pg_temp.t('nsw'),pg_temp.t('nsw'),'active') returning slug, id) insert into t select slug, id from x;
insert into org_contacts (org_id, name, email, position_code) select pg_temp.t('contact-c'), 'Two Hats', 'two@club.example', c from unnest(array['secretary','treasurer']) c;
select is((select string_agg(position_code || ' ' || is_primary, ', ' order by is_primary desc) from org_contacts where org_id = pg_temp.t('contact-c')), 'secretary true, treasurer false', 'someone with two roles, added at once, is the Primary Contact once');

-- ------------------------------------------------------------ another one, chosen by an admin
insert into auth.users (id, instance_id, aud, role, email, email_confirmed_at) values ('00000000-0000-4000-8000-0000000000c1', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'admin@contact.example', now());
insert into user_roles (auth_user_id, org_id, role) values ('00000000-0000-4000-8000-0000000000c1', pg_temp.t('contact-a'), 'club_admin');
select set_config('request.jwt.claims', '{"sub":"00000000-0000-4000-8000-0000000000c1","role":"authenticated","aal":"aal1"}', true);
select set_primary_contact((select id from org_contacts where name = 'Bob Best'));
select is(pg_temp.main('contact-a') || ' ' || pg_temp.mail('contact-a'), 'Bob Best bob@club.example bob@club.example', 'an admin chooses another Primary Contact');
select is(pg_temp.err(format('select set_primary_contact(%L)', (select id from org_contacts where name = 'Pat Phone'))), 'The Primary Contact needs an email address', 'someone without an email cannot be');
select is(pg_temp.err('delete from org_contacts where name = ''Ann Able'''), 'ok', 'the one before can go now');
select set_config('request.jwt.claims', '{}', true);
select ok(exists (select 1 from app.org_recipients(pg_temp.t('contact-a'), '{}') r where r = 'bob@club.example'), 'emails to the club reach the Primary Contact');

-- ------------------------------------------------------------ an address that comes from elsewhere
select is(pg_temp.main('contact-b'), 'Main contact first@club.example', 'an application for a new club gives it a contact');
update orgs set contact_email = 'second@club.example' where id = pg_temp.t('contact-b');
select is(pg_temp.main('contact-b') || ' ' || (select count(*) from org_contacts where org_id = pg_temp.t('contact-b')), 'Main contact second@club.example 1', 'a contact without a name follows the address');
update orgs set contact_email = 'feed@club.example' where id = pg_temp.t('contact-a');
select is(pg_temp.main('contact-a') || ' ' || (select count(*) from org_contacts where org_id = pg_temp.t('contact-a')), 'Main contact feed@club.example 3', 'a named one stays as a contact');
update orgs set contact_email = 'Bob@club.example' where id = pg_temp.t('contact-a');
select is(pg_temp.main('contact-a'), 'Bob Best bob@club.example', 'an address that is already a contact''s makes them the Primary Contact');
update orgs set contact_email = null where id = pg_temp.t('contact-a');
select is(pg_temp.main('contact-a'), null, 'no address, no Primary Contact');
insert into org_contacts (org_id, name, email) values (pg_temp.t('contact-a'), 'Cat Cole', 'cat@club.example');
select is(pg_temp.main('contact-a') || ' ' || pg_temp.mail('contact-a'), 'Cat Cole cat@club.example cat@club.example', 'the next contact with an email is');
select is(pg_temp.err(format('delete from orgs where id = %L', pg_temp.t('contact-b'))), 'ok', 'a club that goes takes its contacts');

-- ------------------------------------------------------------ positions
select is((select string_agg(coalesce(app.position_for(x), '-'), ' ' order by n) from unnest(array['Commodore','Vice  Commodore','Hon. Secretary','Club Treasurer','Committee member','Race Secretary','Club Captain','Membership Secretary','Webmaster']) with ordinality v(x, n)),
  'president vice_president secretary treasurer committee_member - club_captain membership_officer website_editor', 'titles lead to positions, and an unusual one to none');
insert into officials (org_id, person_name, title, email, source, ext_id) values (pg_temp.t('contact-a'), 'Fay Feed', 'Secretary', 'cat@club.example', 'feed', 'f1');
insert into officials (org_id, person_name, title, position_code) values (pg_temp.t('contact-a'), 'Pete Portal', 'Scribe', 'secretary');
select is((select string_agg(position_code, ' ') from officials where org_id = pg_temp.t('contact-a')), 'secretary secretary', 'a club''s own system sends a title, and a person chooses the position');
update officials set title = 'Treasurer' where person_name = 'Fay Feed'; update officials set title = 'Record keeper' where person_name = 'Pete Portal';
select is((select string_agg(position_code, ' ' order by person_name) from officials where org_id = pg_temp.t('contact-a')), 'treasurer secretary', 'the position follows a sent title only');

-- ------------------------------------------------------------ the lists
update org_contacts set phone = '0400 000 009' where name = 'Cat Cole';
select set_config('request.jwt.claims', '{"sub":"00000000-0000-4000-8000-0000000000c1","role":"authenticated","aal":"aal1"}', true);
select is((select phone from committee_list(pg_temp.t('contact-a')) where name = 'Fay Feed'), '0400 000 009', 'the committee list has the phone of the contact with the same email');
select is(jsonb_array_length(export_register(pg_temp.t('contact-a'), 'contacts')), 6, 'a club downloads its contacts, with its committee');
grant select on t to authenticated;
select set_config('role', 'authenticated', true);
select is(pg_temp.err('update org_contacts set position_code = ''race_officer'' where name = ''Cat Cole'''), 'ok', 'a club admin gives a contact a role');
select is((select position_code from contact_list(pg_temp.t('contact-a')) where name = 'Cat Cole'), 'race_officer', 'and the list has it');
select matches(pg_temp.err('update org_contacts set position_code = ''money'' where name = ''Cat Cole'''), 'foreign key', 'a role that is not in the list is refused');
select set_config('role', 'postgres', true);
select is((select list || ' ' || row_count from export_log where org_id = pg_temp.t('contact-a')), 'contacts 6', 'a download is logged');
insert into user_roles (auth_user_id, org_id, role) values ('00000000-0000-4000-8000-0000000000c1', pg_temp.t('nsw'), 'state_admin');
select set_config('request.jwt.claims', '{"sub":"00000000-0000-4000-8000-0000000000c1","role":"authenticated","aal":"aal2"}', true);
select is((select concat_ws(' ', contact, contacts, committee, admins, members, boats) from club_register(pg_temp.t('nsw')) where club_id = pg_temp.t('contact-a')), 'Cat Cole 6 2 1 0 0', 'the State sees what each club has filled in');
update user_roles set role = 'viewer' where org_id = pg_temp.t('nsw') and auth_user_id = '00000000-0000-4000-8000-0000000000c1';
update user_roles set ends_at = now() where org_id = pg_temp.t('contact-a');
select is((select concat_ws(' ', coalesce(contact, '-'), coalesce(contact_email, '-'), contacts) from club_register(pg_temp.t('nsw')) where club_id = pg_temp.t('contact-a')), '- - 6', 'a viewer at the State sees the numbers and not the contact');

-- ------------------------------------------------------------ a club's committee is what the State has as its contacts
select set_config('request.jwt.claims', '{}', true);
with x as (insert into orgs (type, name, slug, state_id, parent_id, status) values ('club','Contact Club 4','contact-d',pg_temp.t('nsw'),pg_temp.t('nsw'),'active') returning slug, id) insert into t select slug, id from x;
update user_roles set role = 'state_admin' where org_id = pg_temp.t('nsw') and auth_user_id = '00000000-0000-4000-8000-0000000000c1';
create function pg_temp.seen(k text) returns text language sql as $$
  select string_agg(concat_ws(' ', name, coalesce(position_code, title), phone, case when is_primary then 'primary' end, case when not on_committee then 'other' end), ', ' order by name, position_code) from contact_list(pg_temp.t('nsw')) where org_id = pg_temp.t(k) $$;
create function pg_temp.as(who text) returns void language sql as $$ select set_config('request.jwt.claims', case when who = '' then '{}' else '{"sub":"00000000-0000-4000-8000-0000000000c1","role":"authenticated","aal":"aal2"}' end, true) $$;
insert into officials (org_id, person_name, title, position_code, email, phone) values (pg_temp.t('contact-d'), 'Dee Dual', 'Secretary', 'secretary', 'dee@club.example', '0400 000 010'), (pg_temp.t('contact-d'), 'Dee Dual', 'Measurer', 'measurer', 'dee@club.example', '0400 000 010'),
  (pg_temp.t('contact-d'), 'Eve Email', 'Scribe', null, 'eve@club.example', null), (pg_temp.t('contact-d'), 'Nan Nothing', 'President', 'president', null, null);
insert into officials (org_id, person_name, title, from_date, to_date) values (pg_temp.t('contact-d'), 'Old Hand', 'Treasurer', '2020-01-01', '2021-01-01');
select pg_temp.as('state');
select is(pg_temp.seen('contact-d'), 'Dee Dual measurer 0400 000 010, Dee Dual secretary 0400 000 010 primary, Eve Email Scribe, Nan Nothing president', 'the State has everyone on the committee now, and the first with an email is the Primary Contact once');
select is((select contacts from club_register(pg_temp.t('nsw')) where club_id = pg_temp.t('contact-d')), 4, 'and counts them');
select pg_temp.as('');
update officials set person_name = 'Dee Double', email = 'dd@club.example', phone = '0400 000 011' where org_id = pg_temp.t('contact-d') and position_code = 'secretary';
select is(pg_temp.main('contact-d') || ' ' || pg_temp.mail('contact-d'), 'Dee Double dd@club.example dd@club.example', 'a change to the Primary Contact on the committee changes where the emails go');
update officials set person_name = 'Dee Double', email = 'dd@club.example' where org_id = pg_temp.t('contact-d') and position_code = 'measurer';
update org_contacts set phone = '0400 000 012' where org_id = pg_temp.t('contact-d');
select is((select string_agg(distinct phone, ',') from officials where org_id = pg_temp.t('contact-d') and person_name = 'Dee Double'), '0400 000 012', 'a new phone number from the State''s file is on each position');
update officials set phone = null where org_id = pg_temp.t('contact-d') and position_code = 'secretary';
select is((select phone from org_contacts where org_id = pg_temp.t('contact-d')), null, 'a number that is taken out is gone from the contact');
select is((select count(phone)::int from officials where org_id = pg_temp.t('contact-d')), 0, 'and from their other position');
-- chosen on the committee page
select pg_temp.as('state');
select is(pg_temp.err(format('select set_primary_official(%L)', (select id from officials where person_name = 'Nan Nothing'))), 'The Primary Contact needs an email address', 'someone without an email cannot be chosen');
select set_primary_official((select id from officials where person_name = 'Eve Email'));
select is(pg_temp.main('contact-d') || ' ' || pg_temp.mail('contact-d'), 'Eve Email eve@club.example eve@club.example', 'another one is chosen from the committee');
update officials set to_date = app.today() - 1, from_date = app.today() - 9 where person_name = 'Eve Email';
select matches(pg_temp.seen('contact-d'), 'Eve Email primary other', 'the Primary Contact who steps down stays until another is chosen');
select set_primary_official((select id from officials where person_name = 'Dee Double' and position_code = 'secretary'));
select is(pg_temp.seen('contact-d'), 'Dee Double measurer, Dee Double secretary primary, Nan Nothing president', 'and then goes');
select is((select count(*)::int from org_contacts where org_id = pg_temp.t('contact-d')), 1, 'so the club keeps one contact row');
insert into org_contacts (org_id, name, email, position_code) values (pg_temp.t('contact-d'), 'Zed Other', 'zed@club.example', 'coach'), (pg_temp.t('contact-d'), 'Nan Nothing', 'nan@club.example', 'president');
select matches(pg_temp.seen('contact-d'), 'Nan Nothing president, Zed Other coach other$', 'someone not on the committee shows too, and nobody shows twice');
delete from officials where person_name = 'Nan Nothing';
select is((select string_agg(name, ', ' order by name) from org_contacts where org_id = pg_temp.t('contact-d')), 'Dee Double, Zed Other', 'a contact goes with the position');
-- ------------------------------------------------------------ the classes each person looks after
select pg_temp.as('');
insert into org_classes (org_id, class_id) select pg_temp.t('contact-d'), id from classes where code in ('IOM','WW','SOL');
create function pg_temp.k(variadic codes text[]) returns uuid[] language sql security definer as $$ select array_agg(id) from public.classes where code = any (codes) $$;
create function pg_temp.look(c text, k uuid[]) returns text language sql as $$ select pg_temp.err(format('update officials set class_ids = %L where org_id = %L and position_code = %L', k, pg_temp.t('contact-d'), c)) $$;
select is(pg_temp.look('measurer', pg_temp.k('WW', 'IOM')), 'ok', 'someone in any position looks after classes the club sails');
select is(pg_temp.look('secretary', pg_temp.k('DF95')), 'Choose from the classes the club sails. Add a class under Details first', 'and not one it does not sail');
select is(pg_temp.err(format('insert into officials (org_id, person_name, title, class_ids) values (%L, ''Ann New'', ''Coach'', %L)', pg_temp.t('contact-c'), pg_temp.k('IOM'))), 'Choose from the classes the club sails. Add a class under Details first', 'nor does someone new');
select pg_temp.as('state');
select is((select string_agg(name || ' ' || coalesce(position_code, '-') || ' ' || array_to_string(classes, '+'), ', ' order by name, position_code) from contact_list(pg_temp.t('nsw')) where org_id = pg_temp.t('contact-d')), 'Dee Double measurer IOM+WW, Dee Double secretary , Zed Other coach ', 'the State sees the classes of each position, in order');
select pg_temp.as('');
delete from org_classes where org_id = pg_temp.t('contact-d') and class_id = any (pg_temp.k('IOM'));
select is((select class_ids from officials where org_id = pg_temp.t('contact-d') and position_code = 'measurer'), pg_temp.k('WW'), 'a class the club no longer sails comes off its people');
select * from finish();
rollback;
