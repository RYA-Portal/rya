-- Email on or off for each State.
begin;
create extension if not exists pgtap with schema extensions;
select no_plan();
create temp table t (k text primary key, id uuid default gen_random_uuid());
grant select on t to authenticated, anon;
create function pg_temp.t(text) returns uuid language sql as 'select id from pg_temp.t where k = $1';
insert into t (k) values ('sys'),('sadm'),('off');
insert into auth.users (id, instance_id, aud, role, email, email_confirmed_at) select id, '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', lower(k) || '@test.example', now() from t;
insert into t select slug, id from orgs where type in ('state','national') and slug in ('nsw','wa','arya');
with x as (insert into orgs (type, name, slug, state_id, parent_id, status) values ('club','Mail Club N','mail-n',pg_temp.t('nsw'),pg_temp.t('nsw'),'active'), ('club','Mail Club W','mail-w',pg_temp.t('wa'),pg_temp.t('wa'),'active') returning id, slug) insert into t select slug, id from x;
insert into user_roles (auth_user_id, org_id, role) values (pg_temp.t('sys'),pg_temp.t('arya'),'system_admin'), (pg_temp.t('sadm'),pg_temp.t('nsw'),'state_admin');
insert into officials (org_id, person_name, title, email) values (pg_temp.t('mail-n'), 'Olive Ott', 'Secretary', 'off@test.example');
create function pg_temp.login(k text) returns void language plpgsql as $$
begin perform set_config('request.jwt.claims', json_build_object('sub', pg_temp.t(k), 'role', 'authenticated', 'aal', 'aal2')::text, true); perform set_config('role', 'authenticated', true); end $$;
create function pg_temp.logout() returns void language plpgsql as $$ begin perform set_config('role', 'postgres', true); perform set_config('request.jwt.claims', '{}', true); end $$;
create function pg_temp.mail(o text) returns text language plpgsql as $$ declare v text; begin
  perform app.queue_email('ROLE_GRANTED', pg_temp.t(o), 'x@test.example', '{}', 'test', null, clock_timestamp()::text);
  return (select status from email_outbox where org_id = pg_temp.t(o) order by created_at desc, dedupe_key desc limit 1); end $$;

select is((select count(*)::int from feature_flags where key = 'email' and enabled), 0, 'email starts off in every State');
select is((select count(*)::int from orgs o where type = 'state' and not exists (select 1 from feature_flags where key = 'email' and scope_org_id = o.id)), 0, 'and every State has the switch');
update app_settings set value = '"send"' where key = 'email_mode';
select is(pg_temp.mail('mail-n') || ' ' || pg_temp.mail('nsw') || ' ' || pg_temp.mail('arya'), 'logged logged pending', 'nothing goes out for a State or its clubs. ARYA has no State');
select is(svc_help_open(), false, 'the public form is closed while every State is off');

select pg_temp.login('sadm');
update feature_flags set enabled = true where key = 'email' and scope_org_id = pg_temp.t('nsw');
select is((select enabled from feature_flags where key = 'email' and scope_org_id = pg_temp.t('nsw')), false, 'a State admin cannot switch it');
select pg_temp.login('sys');
update feature_flags set enabled = true where key = 'email' and scope_org_id = pg_temp.t('nsw');
select is(sends_email(pg_temp.t('mail-n')) || ' ' || sends_email(pg_temp.t('mail-w')), 'true false', 'a system admin can, one State at a time');
select pg_temp.logout();
select is(pg_temp.mail('mail-n') || ' ' || pg_temp.mail('mail-w'), 'pending logged', 'only that State''s emails go out');
select is((select count(*)::int from email_outbox where org_id = pg_temp.t('mail-n') and status = 'logged'), 1, 'and not the older ones');
select is(svc_help_open()::text || cardinality(svc_help_off()), 'true' || (select count(*) - 1 from orgs where type = 'state'), 'the form opens without the other States');
select is(svc_ticket_request(pg_temp.t('mail-w'), 'v@test.example', 'other', 'Hello', 'Text', 'ip') ->> 'error', 'EMAIL_OFF', 'which take no questions there');

update email_outbox set status = 'failed' where org_id = pg_temp.t('nsw'); insert into t select 'failed', id from email_outbox where org_id = pg_temp.t('nsw');
select pg_temp.login('sys'); update feature_flags set enabled = false where key = 'email' and scope_org_id = pg_temp.t('nsw');
select is((select string_agg(distinct status, ' ') from email_outbox where org_id = pg_temp.t('mail-n')), 'logged', 'switching off holds back what was waiting');
select pg_temp.login('sadm'); select throws_ok(format('select retry_email(%L)', pg_temp.t('failed')), '22023', 'Email is switched off here', 'and nothing is sent again');

-- Nobody was warned by email, so an official does not become the admin by waiting.
select pg_temp.login('off'); select is(request_club_access(pg_temp.t('mail-n')), 'cooling_off', 'a listed official asks for access');
select pg_temp.logout(); update access_requests set cooling_off_until = now() - interval '1 minute' where club_id = pg_temp.t('mail-n'); select app.finish_access_requests();
select is((select status || ' ' || (ticket_id is not null) from access_requests where club_id = pg_temp.t('mail-n')), 'fallback true', 'with email off, the system admin decides');
select is((select count(*)::int from user_roles where org_id = pg_temp.t('mail-n')), 0, 'and nobody got in');

-- Opening a State's member records is a system admin's switch, and the change log says for which State.
select pg_temp.login('sadm'); update feature_flags set enabled = true where key = 'members' and scope_org_id = pg_temp.t('nsw'); select pg_temp.logout();
select is(app.flag('members', pg_temp.t('nsw')), false, 'a State admin cannot open member records');
select pg_temp.login('sys'); update feature_flags set enabled = true where key = 'members' and scope_org_id = pg_temp.t('nsw'); select pg_temp.logout();
select is(app.flag('members', pg_temp.t('nsw')), true, 'a system admin can');
select pg_temp.login('sadm');
select is((select new ->> 'enabled' from audit_log where table_name = 'feature_flags' and state_id = pg_temp.t('nsw') and row_id = 'members' order by id desc limit 1), 'true', 'and the State sees it in its change log');
select pg_temp.logout();
select * from finish();
rollback;
