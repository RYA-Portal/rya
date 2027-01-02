-- State colours: where each State starts, what is allowed, what visitors see before and after publishing, and which clubs follow.
begin;
create extension if not exists pgtap with schema extensions;
select no_plan();

create temp table t (k text primary key, id uuid default gen_random_uuid());
grant select on t to authenticated, anon;
insert into t (k) values ('admin');
insert into auth.users (id, instance_id, aud, role, email, email_confirmed_at) select id, '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'admin@statelook.example', now() from t;
insert into t select slug, id from orgs where type in ('state','national');
create function pg_temp.t(text) returns uuid language sql as 'select id from pg_temp.t where k = $1';
insert into user_roles (auth_user_id, org_id, role) values (pg_temp.t('admin'), pg_temp.t('nsw'), 'state_admin'), (pg_temp.t('admin'), pg_temp.t('wa'), 'state_admin');
create function pg_temp.login() returns void language plpgsql as $$
begin perform set_config('request.jwt.claims', json_build_object('sub', pg_temp.t('admin'), 'role', 'authenticated', 'aal', 'aal2')::text, true); perform set_config('role', 'authenticated', true); end $$;
create function pg_temp.logout() returns void language plpgsql as $$
begin perform set_config('role', 'postgres', true); perform set_config('request.jwt.claims', '{}', true); end $$;
create function pg_temp.put(q text) returns text language plpgsql as $$
declare n int;
begin execute format('update public.org_look set %s where org_id = %L', q, pg_temp.t('nsw')); get diagnostics n = row_count; return n::text;
exception when others then return sqlstate; end $$;
create function pg_temp.seen(k text) returns text language sql as $$ select (published ->> 'brand_colour') || ' ' || (published ->> 'accent_colour') || ' ' || (published ->> 'font') from public.org_looks_public where org_id = pg_temp.t(k) $$;

select is((select count(*)::int from orgs o where o.type = 'state' and not exists (select 1 from org_look w where w.org_id = o.id and w.published is not null)), 0, 'every State starts with published colours');
select is((select count(distinct brand_colour)::int from org_look), (select count(*)::int from orgs where type in ('state','national')), 'so does ARYA, and no two have the same');
select set_config('role', 'anon', true);
select is(pg_temp.seen('nsw'), '#7cc4ec #14275a saira', 'visitors see the colours of NSW');
select is(pg_temp.seen('arya'), '#00843d #ffcd00 saira', 'and the green and gold of ARYA');
select is(pg_temp.seen('wa'), null, 'but not those of a State that is not on the public site');
select pg_temp.logout();
select pg_temp.login();
select throws_ok(format('select publish_org_look(%L)', pg_temp.t('arya')), '42501', null, 'a State admin cannot publish ARYA''s');
select is(pg_temp.put($$brand_colour = '#123456', appearance = 'light', font = 'serif'$$), '1', 'a State admin saves a draft');
select is(pg_temp.put($$brand_colour = 'red;background:url(x)'$$), '23514', 'only a colour');
select is(pg_temp.put($$font = 'Comic Sans'$$), '23514', 'only a font on the list');
select is(pg_temp.put($$appearance = 'pink'$$), '23514', 'only a background on the list');
select is(pg_temp.put($$published = '{"brand_colour":"#000000"}'$$), '1', 'a save with a published copy in it');
select is(pg_temp.seen('nsw'), '#7cc4ec #14275a saira', 'publishes nothing');
select pg_temp.logout(); delete from app.site_build; select pg_temp.login();
select isnt(publish_org_look(pg_temp.t('nsw')), null, 'the State publishes');
select is(pg_temp.seen('nsw'), '#123456 #14275a serif', 'and visitors see it');
select is((select published ->> 'brand_colour' from org_look where org_id = pg_temp.t('wa')), '#1c1c1c', 'a State that is not on the public site reads its own');
select pg_temp.logout();
select is((select count(*)::int from app.site_build), 1, 'publishing asks for a site build');
select is((select count(*)::int from audit_log where table_name = 'org_look' and org_id = pg_temp.t('nsw') and by_user = pg_temp.t('admin')), 2, 'the change log has the draft and the publishing');

with x as (insert into orgs (type, name, slug, state_id, parent_id, status) select 'club', 'follows', 'look-follows', pg_temp.t('nsw'), pg_temp.t('nsw'), 'active' returning id) insert into t select 'club', id from x;
insert into club_site (club_id) values (pg_temp.t('club'));
select ok((select state_colours from club_site where club_id = pg_temp.t('club')), 'a new club has its State''s colours');

select * from finish();
rollback;
