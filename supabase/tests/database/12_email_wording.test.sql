-- Email wording: who may write it, what has to stay in it, and whose wording an email gets.
begin;
create extension if not exists pgtap with schema extensions;
select no_plan();
create temp table t (k text primary key, id uuid default gen_random_uuid());
grant select on t to authenticated, anon;
create function pg_temp.t(text) returns uuid language sql as 'select id from pg_temp.t where k = $1';
insert into t (k) values ('adm'),('sec'),('admB'),('sadm'),('sadmW');
insert into auth.users (id, instance_id, aud, role, email, email_confirmed_at) select id, '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', lower(k) || '@test.example', now() from t;
insert into t select slug, id from orgs where type = 'state' and slug in ('nsw','wa');
with x as (insert into orgs (type, name, slug, state_id, status) values ('club','Word Club A','word-a',pg_temp.t('nsw'),'active'), ('club','Word Club B','word-b',pg_temp.t('nsw'),'active'), ('club','Word Club W','word-w',pg_temp.t('wa'),'active') returning id, slug) insert into t select slug, id from x;
insert into user_roles (auth_user_id, org_id, role) values (pg_temp.t('adm'),pg_temp.t('word-a'),'club_admin'), (pg_temp.t('sec'),pg_temp.t('word-a'),'membership_secretary'), (pg_temp.t('admB'),pg_temp.t('word-b'),'club_admin'), (pg_temp.t('sadm'),pg_temp.t('nsw'),'state_admin'), (pg_temp.t('sadmW'),pg_temp.t('wa'),'state_admin');
create function pg_temp.login(k text) returns void language plpgsql as $$
begin perform set_config('request.jwt.claims', json_build_object('sub', pg_temp.t(k), 'role', 'authenticated', 'aal', 'aal2')::text, true); perform set_config('role', 'authenticated', true); end $$;
create function pg_temp.logout() returns void language plpgsql as $$ begin perform set_config('role', 'postgres', true); perform set_config('request.jwt.claims', '{}', true); end $$;
create function pg_temp.try(q text) returns text language plpgsql as $$ declare v text; begin execute q into v; return coalesce(v, 'ok'); exception when others then return sqlerrm; end $$;
create function pg_temp.save(o text, c text, s text, b text) returns text language sql as $$ select pg_temp.try(format('select save_email_wording(%L, %L, %L, %L)', pg_temp.t(o), c, s, b)) $$;
create function pg_temp.one(o text, c text) returns jsonb language sql as $$ select x from jsonb_array_elements(email_wording_list(pg_temp.t(o)) -> 'emails') x where x ->> 'code' = c $$;
create function pg_temp.sent(o text, c text) returns text language plpgsql as $$ declare v text; begin
  perform app.queue_email(c, pg_temp.t(o), 'x@test.example', jsonb_build_object('club', 'the ' || o, 'record', 'LINK', 'state', 'S', 'event', 'Cup', 'dates', 'D', 'host', 'H'), 'test', null, clock_timestamp()::text);
  select subject || '|' || body into v from email_outbox where code = c and org_id = pg_temp.t(o) order by created_at desc, id limit 1; delete from email_outbox where code = c and org_id = pg_temp.t(o); return v; end $$;

select pg_temp.login('adm');
select is(jsonb_array_length(email_wording_list(pg_temp.t('word-a')) -> 'emails'), 15, 'a club admin sees the emails to members');
select is((select string_agg(distinct x ->> 'source', ' ') from jsonb_array_elements(email_wording_list(pg_temp.t('word-a')) -> 'emails') x), 'standard', 'all with the standard wording at first');
select is(email_wording_list(pg_temp.t('word-b')), null, 'and not another club''s');
select is(email_wording_list(pg_temp.t('nsw')), null, 'nor the State''s');
select is(pg_temp.save('word-b', 'APP_APPROVED', 'Hi', 'Hi'), 'You cannot change the wording of this email', 'which it cannot change');
select is(pg_temp.save('word-a', 'EVENT_CHANGED', 'Hi', '{{event}} {{dates}}'), 'You cannot change the wording of this email', 'the calendar emails are the State''s');
select is(pg_temp.save('word-a', 'TICKET_NEW', 'Hi', 'Hi'), 'You cannot change the wording of this email', 'and some emails nobody rewrites');
select is(pg_temp.save('word-a', 'APP_APPROVED', '', 'Hi'), 'Enter a subject and a text', 'a subject and a text are needed');
select is(pg_temp.save('word-a', 'APP_APPROVED', 'Hi {{name}}', 'Hi'), 'The Portal cannot fill in {{name}} in this email. Use the words listed under the text', 'words the Portal does not know are refused');
select is(pg_temp.save('word-a', 'APP_APPROVED', 'Hi', 'Hi {{club}'), 'The Portal cannot fill in {{club} in this email. Use the words listed under the text', 'also with a bracket missing');
select is(pg_temp.save('word-a', 'APP_APPROVED_PAY', 'Pay {{amount}}', 'Pay by {{due}} with {{ref}}'), 'Keep {{amount}}, {{eft_name}}, {{eft_bsb}}, {{eft_account}} in the text, because the person needs it', 'how to pay has to stay');
select is(pg_temp.save('word-a', 'APP_APPROVED', E'  G''day from\n {{club}} ', E'Welcome!\r\n\r\nSee {{record}}\n'), '', 'a club writes its own welcome');
select is(pg_temp.one('word-a', 'APP_APPROVED') ->> 'subject' || '|' || (pg_temp.one('word-a', 'APP_APPROVED') ->> 'body') || '|' || (pg_temp.one('word-a', 'APP_APPROVED') ->> 'own') || '|' || (pg_temp.one('word-a', 'APP_APPROVED') #>> '{back,subject}'), E'G''day from {{club}}|Welcome!\n\nSee {{record}}|true|Welcome to {{club}}', 'tidied, and next to what it replaces');
select pg_temp.login('sec'); select is(email_wording_list(pg_temp.t('word-a')), null, 'a membership secretary does not write emails'); select is(pg_temp.save('word-a', 'APP_APPROVED', 'Hi', 'Hi'), 'You cannot change the wording of this email', 'or change them');
select pg_temp.login('sadmW'); select is(pg_temp.save('nsw', 'APP_APPROVED', 'Hi', 'Hi'), 'You cannot change the wording of this email', 'nor does another State');

select pg_temp.login('sadm');
select is(jsonb_array_length(email_wording_list(pg_temp.t('nsw')) -> 'emails'), 28, 'a State admin sees the calendar emails too');
select is(pg_temp.one('nsw', 'APP_APPROVED') ->> 'clubs', '["Word Club A"]', 'and which clubs have their own wording');
select is(pg_temp.save('nsw', 'APP_APPROVED', 'State welcome', 'Welcome to {{club}}'), '', 'and writes for the whole State');
select is(pg_temp.save('nsw', 'EVENT_CHANGED', 'State change', '{{event}} {{dates}}'), '', 'also the calendar emails');

select pg_temp.logout();
select is(pg_temp.sent('word-a', 'APP_APPROVED'), E'G''day from the word-a|Welcome!\n\nSee LINK', 'an email uses the club''s wording');
select is(pg_temp.sent('word-b', 'APP_APPROVED'), 'State welcome|Welcome to the word-b', 'or its State''s');
select is(pg_temp.sent('word-w', 'APP_APPROVED'), 'Welcome to the word-w|S has approved your membership of the word-w. To see your details, add your boats and set your privacy choices, open LINK.', 'or the standard one, in another State');
select is(pg_temp.sent('nsw', 'EVENT_CHANGED'), 'State change|Cup D', 'and a State its own');

select pg_temp.login('admB');
select is(pg_temp.one('word-b', 'APP_APPROVED') ->> 'source' || (pg_temp.one('word-b', 'APP_APPROVED') ->> 'subject'), 'stateState welcome', 'a club sees the State''s wording');
select pg_temp.login('adm');
select is(pg_temp.save('word-a', 'APP_APPROVED', null, null), '', 'a club drops its own wording');
select pg_temp.logout();
select is(pg_temp.sent('word-a', 'APP_APPROVED'), 'State welcome|Welcome to the word-a', 'and gets the State''s');
select is((select string_agg(action, ' ' order by id) from audit_log where table_name = 'email_wording' and org_id = pg_temp.t('word-a')), 'insert delete', 'the change log keeps the old words');

select pg_temp.login('adm');
select is(pg_temp.try(format('select test_email_wording(%L, ''APP_APPROVED'', ''Hi'', ''Hi {{bad}}'')', pg_temp.t('word-a'))), 'The Portal cannot fill in {{bad}} in this email. Use the words listed under the text', 'a test is checked first');
select is(pg_temp.try(format('select test_email_wording(%L, ''APP_APPROVED'', ''Hi {{club}}'', ''From {{state}}'')', pg_temp.t('word-a'))), 'ok', 'a test goes out');
select is(pg_temp.try(format('select test_email_wording(%L, ''APP_APPROVED'', ''Hi'', ''Hi'')', pg_temp.t('word-b'))), 'You cannot change the wording of this email', 'not for another club');
select is(pg_temp.try('select 1 from email_wording'), 'permission denied for table email_wording', 'nobody reads the table directly');
select pg_temp.logout();
select is((select string_agg(recipient || '|' || subject || '|' || status, ',') from email_outbox where entity_type = 'test' and org_id = pg_temp.t('word-a')), 'adm@test.example|Test: Hi Word Club A|logged', 'only to the person who wrote it, with made-up details');
insert into club_data_config (club_id, area, source) values (pg_temp.t('word-a'), 'memberships', 'feed');
select pg_temp.login('adm'); select is(email_wording_list(pg_temp.t('word-a')) ->> 'feed', 'true', 'a club with its own system is told that these emails do not go out');
select * from finish();
rollback;
