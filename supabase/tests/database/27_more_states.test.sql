-- The other States: loaded with their clubs, worked in by their people, and on the public site only once ARYA says so.
begin;
create extension if not exists pgtap with schema extensions;
select no_plan();
create temp table t (k text primary key, id uuid default gen_random_uuid());
grant select on t to authenticated, anon;
create function pg_temp.t(text) returns uuid language sql as 'select id from pg_temp.t where k = $1';
insert into t (k) values ('arya'),('sadmW'),('sadm');
insert into auth.users (id, instance_id, aud, role, email, email_confirmed_at) select id, '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', lower(k) || '@test.example', now() from t;
insert into t select slug, id from orgs where type = 'state'; insert into t select 'national', id from orgs where type = 'national';
insert into user_roles (auth_user_id, org_id, role) values (pg_temp.t('arya'),pg_temp.t('national'),'arya_admin'), (pg_temp.t('sadm'),pg_temp.t('nsw'),'state_admin');
create function pg_temp.login(k text, a text default 'aal2') returns void language plpgsql as $$
begin perform set_config('request.jwt.claims', json_build_object('sub', pg_temp.t(k), 'role', 'authenticated', 'aal', a)::text, true); perform set_config('role', 'authenticated', true); end $$;
create function pg_temp.logout() returns void language plpgsql as $$ begin perform set_config('role', 'postgres', true); perform set_config('request.jwt.claims', '{}', true); end $$;
create function pg_temp.try(q text) returns text language plpgsql as $$ declare v text; begin execute q into v; return coalesce(v, 'ok'); exception when others then return sqlerrm; end $$;

select is((select string_agg(region_code || ' ' || (select count(*) from orgs c where c.type = 'club' and c.state_id = s.id and c.source = 'import'), ', ' order by region_code) from orgs s where type = 'state' and region_code <> 'NSW'), 'QLD 22, SA 7, TAS 5, VIC 5, WA 11', 'Five States with their clubs');
select is((select count(*)::int from orgs s where type = 'state' and region_code <> 'NSW' and legal_name is not null and exists (select 1 from seasons n where n.org_id = s.id) and exists (select 1 from state_calendar_settings c where c.org_id = s.id)
  and (select count(*) from feature_flags f where f.scope_org_id = s.id and f.key in ('members','results','email') and not f.enabled) = 3 and exists (select 1 from msr_calendars m where m.org_id = s.id and m.mode = 'add')), 5, 'each set up, with everything switched off');
select is((select count(*)::int from orgs c where c.type = 'club' and c.state_id <> pg_temp.t('nsw') and c.contact_email is not null and c.source = 'import'), 0, 'No contact details came with them');

-- A State with one of everything.
insert into events (org_id, state_id, name, start_date, end_date, tier, status, show_on_state) select c.id, c.state_id, 'West ' || x, current_date + 5, current_date + 5, x, 'sanctioned', true from orgs c, unnest(array['club','state','national']) x where c.slug = 'prsc' and c.state_id = pg_temp.t('wa');
insert into venues (org_id, name) select id, 'West Lake' from orgs where slug = 'prsc' and state_id = pg_temp.t('wa');
insert into officials (org_id, person_name, title, show_public) values (pg_temp.t('wa'), 'West Person', 'President', true);
insert into state_key_dates (org_id, label, start_date, end_date) values (pg_temp.t('wa'), 'West Day', current_date, current_date);
insert into privacy_policies (org_id, version, body_md, status, effective_from) values (pg_temp.t('wa'), 't1', 'West', 'published', current_date);
update feature_flags set enabled = true where key = 'results' and scope_org_id = pg_temp.t('wa');
insert into result_sets (event_id, version, status, source, format, published_at) select id, 1, 'published', 'typed', '{"name":"Scratch","system":"low"}', now() from events where name in ('West club','West state');
create temp table w as select id from events where name like 'West %'; grant select on w to anon, authenticated;
create function pg_temp.seen() returns text language sql as $$
  select concat_ws(' ', (select count(*) from states_public where slug = 'wa'), (select count(*) from clubs_public where state_slug = 'wa'), (select string_agg(right(name, -5), ',' order by name) from calendar_public where name like 'West %'), (select count(*) from venues_public where name = 'West Lake'),
    (select count(*) from officials_public where person_name = 'West Person'), (select count(*) from key_dates_public where label = 'West Day'), (select count(*) from privacy_public where org_slug = 'wa'), (select count(*) from results_public r where r.format = 'Scratch' and exists (select 1 from pg_temp.w where id = r.event_id))) $$;

set local role anon;
select is(pg_temp.seen(), '0 0 national 0 0 0 0 0', 'Visitors see only a National event that is held there');
select is((select state_slug from calendar_public where name = 'West national'), null, 'and not that the State is here');
select is((select count(*)::int from states_public), 1, 'NSW is the only State on the site');
select throws_ok('select * from app.off_site', '42501', null, 'The list of the others is private');
select pg_temp.logout();

-- ---------------------------------------------------------------- working in it before then
select pg_temp.login('arya');
select lives_ok(format('select grant_role(p_org_id := %L, p_email := ''sadmw@test.example'', p_role := ''state_admin'')', pg_temp.t('wa')), 'ARYA gives a State admin access');
select is((select concat_ws(' ', on_site, sends, admins, clubs, clubs_run) from state_overview() where region_code = 'WA'), 'f f 1 11 0', 'and sees how far the State is');
select pg_temp.login('sadmW');
select is((select count(*)::int from orgs where type = 'club'), 11, 'The State admin works with the clubs');
select is(pg_temp.try(format('select show_state(%L, true)', pg_temp.t('wa'))), 'ARYA puts a State on the public site', 'but does not switch the State on');
select throws_ok(format('update orgs set on_site = true where id = %L', pg_temp.t('wa')), '42501', null, 'not by hand either');
select is((select count(*)::int from state_overview()), 0, 'The overview is ARYA''s');

-- ---------------------------------------------------------------- on the site
select pg_temp.login('arya', 'aal1'); select is(pg_temp.try(format('select show_state(%L, true)', pg_temp.t('wa'))), 'ARYA puts a State on the public site', 'ARYA needs the second step');
select pg_temp.login('arya'); select is(pg_temp.try(format('select show_state(%L, true)', pg_temp.t('wa'))), '', 'ARYA switches it on'); select pg_temp.logout();
set local role anon; select is(pg_temp.seen(), '1 11 club,national,state 1 1 1 1 2', 'and everything shows'); select pg_temp.logout();
select pg_temp.login('arya'); select show_state(pg_temp.t('wa'), false); select pg_temp.logout(); set local role anon; select is(pg_temp.seen(), '0 0 national 0 0 0 0 0', 'and goes again'); select pg_temp.logout();

-- ---------------------------------------------------------------- reading
create function pg_temp.reads() returns int language sql as $$ select count(*)::int from jsonb_array_elements(svc_msr_read_clubs()) x join orgs o on o.id = (x ->> 'club')::uuid where o.state_id = pg_temp.t('wa') $$;
update club_msr_config set last_read_at = null; select is(pg_temp.reads(), 7, 'Seven WA clubs keep their club days at mySailingResults');
update club_msr_config set last_read_at = now(); select is(pg_temp.reads(), 0, 'They are read once a day');
update orgs set on_site = true where id = pg_temp.t('wa'); select is(pg_temp.reads(), 7, 'and every hour once the State is on the site');
select app.set_up_state('Western Australia', 'WA', 'Australia/Perth', 'Other'), app.load_club('WA', 'Perth RSC', 'PRSC', null, null, 3, true);
select is((select count(*) || ' ' || (select legal_name from orgs where id = pg_temp.t('wa')) from orgs where type = 'club' and state_id = pg_temp.t('wa')), '11 Radio Sailing Association Western Australia', 'Loading twice changes nothing');
select * from finish();
rollback;
