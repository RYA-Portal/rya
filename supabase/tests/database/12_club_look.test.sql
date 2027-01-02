-- Club themes and page settings: who can change them, what is allowed, and what visitors see before and after publishing.
begin;
create extension if not exists pgtap with schema extensions;
select no_plan();

create temp table t (k text primary key, id uuid default gen_random_uuid());
grant select on t to authenticated, anon;
insert into t (k) values ('admin'),('race'),('other');
insert into auth.users (id, instance_id, aud, role, email, email_confirmed_at)
  select id, '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', k || '@look.example', now() from t;
with x as (insert into orgs (type, name, slug, state_id, parent_id, status)
  select 'club', n, n, id, id, 'active' from orgs, unnest(array['look-a','look-b']) n where type = 'state' and slug = 'nsw' returning id, slug)
insert into t select slug, id from x;
create function pg_temp.t(text) returns uuid language sql as 'select id from pg_temp.t where k = $1';
insert into user_roles (auth_user_id, org_id, role) values (pg_temp.t('admin'), pg_temp.t('look-a'), 'club_admin'), (pg_temp.t('race'), pg_temp.t('look-a'), 'race_officer'), (pg_temp.t('other'), pg_temp.t('look-b'), 'club_admin');
create function pg_temp.login(k text) returns void language plpgsql as $$
begin perform set_config('request.jwt.claims', json_build_object('sub', pg_temp.t(k), 'role', 'authenticated', 'aal', 'aal1')::text, true); perform set_config('role', 'authenticated', true); end $$;
create function pg_temp.logout() returns void language plpgsql as $$
begin perform set_config('role', 'postgres', true); perform set_config('request.jwt.claims', '{}', true); end $$;
-- Changes one setting and says how many rows that touched, or the error code.
create function pg_temp.put(q text) returns text language plpgsql as $$
declare n int;
begin execute format('update public.club_site set %s where club_id = %L', q, pg_temp.t('look-a')); get diagnostics n = row_count; return n::text;
exception when others then return sqlstate; end $$;

select pg_temp.login('admin');
insert into club_site (club_id) values (pg_temp.t('look-a'));
select is((select theme || ' ' || appearance || ' ' || font || ' ' || spacing || ' ' || icons || ' ' || home_sections::text || ' ' || pages::text from club_site where club_id = pg_temp.t('look-a')), 'harbour dark kedebideri compact filled {events,results,membership} {events,join,about}', 'a new club has the standard look');
select is(pg_temp.put($$theme = 'regatta', appearance = 'light', font = 'serif', spacing = 'roomy', icons = 'outline', home_layout = 'c', home_sections = '{venue,events}', pages = '{}'$$), '1', 'a club admin changes it');
select is(pg_temp.put($$state_colours = false, brand_colour = '#800000'$$), '1', 'and picks its own colours in place of the State''s');
select is(pg_temp.put($$theme = 'red;background:url(x)'$$), '23514', 'only a theme on the list');
select is(pg_temp.put($$font = 'Comic Sans'$$), '23514', 'only a font on the list');
select is(pg_temp.put($$font = 'saira'$$), '1', 'the old standard lettering is still a choice');
select is(pg_temp.put($$spacing = 'tiny'$$), '23514', 'only a spacing on the list');
select is(pg_temp.put($$icons = 'emoji'$$), '23514', 'only an icon style on the list');
select is(pg_temp.put($$home_sections = '{weather,venue,events}'$$), '1', 'wind and weather is a section');
select is(pg_temp.put($$home_sections = '{venue,events}'$$), '1', 'and a club can take it off again');
select is(pg_temp.put($$home_sections = '{events,events}'$$), '23514', 'a section appears once');
select is(pg_temp.put($$home_sections = '{events,secrets}'$$), '23514', 'only a section on the list');
select is(pg_temp.put($$home_sections = array['events', null]$$), '23514', 'no blank section');
select is(pg_temp.put($$pages = '{admin}'$$), '23514', 'only a page on the list');
select is((select count(*)::int from club_sites_public where club_id = pg_temp.t('look-a')), 0, 'a draft is private');
select isnt(publish_club_site(pg_temp.t('look-a')), null, 'the club publishes');
select pg_temp.login('race');
select is(pg_temp.put($$theme = 'harbour'$$), '0', 'a race officer cannot change it');
select pg_temp.login('other');
select is(pg_temp.put($$theme = 'harbour'$$), '0', 'nor can another club');
select throws_ok(format('select publish_club_site(%L)', pg_temp.t('look-a')), '42501', null, 'or publish it');
select set_config('role', 'anon', true);
select is((select (published ->> 'theme') || ' ' || (published ->> 'spacing') || ' ' || (published ->> 'icons') || ' ' || (published ->> 'state_colours') || (published ->> 'home_sections') from club_sites_public where club_id = pg_temp.t('look-a')), 'regatta roomy outline false["venue", "events"]', 'visitors see the published look, in the club''s order');
select pg_temp.logout();
-- Publishing, or changing a venue, asks for a site build. Saving a draft does not.
select pg_temp.logout();
delete from app.site_build;
select pg_temp.login('admin');
select is(pg_temp.put($$headline = 'Draft words'$$), '1', 'a draft is saved');
select pg_temp.logout();
select is((select count(*)::int from app.site_build), 0, 'a draft asks for no build');
select pg_temp.login('admin');
select ok(publish_club_site(pg_temp.t('look-a')) is not null, 'the club publishes');
select throws_ok('select app.site_build_due()', '42501', null, 'a club cannot look at the builds');
select pg_temp.logout();
select ok(app.site_build_due(), 'a build is due');
update app.site_build set asked_at = clock_timestamp();
select ok(not app.site_build_due(), 'not once it was asked for');
select pg_temp.login('admin');
insert into venues (org_id, name) values (pg_temp.t('look-a'), 'Test Lake');
select pg_temp.logout();
select ok((select wanted_at > asked_at from app.site_build), 'a new venue asks again');
select ok(not app.site_build_due(), 'but two builds are two minutes apart');
update app.site_build set asked_at = now() - interval '3 minutes';
select ok(app.site_build_due(), 'and then it is due');

select * from finish();
rollback;
