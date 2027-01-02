-- Statements of State fees, and reports: the sums, credits, and who sees what.
begin;
create extension if not exists pgtap with schema extensions;
select no_plan();
create temp table t (k text primary key, id uuid default gen_random_uuid());
grant select on t to authenticated, anon;
create function pg_temp.t(text) returns uuid language sql as 'select id from pg_temp.t where k = $1';
insert into t (k) values ('adm'),('tre'),('race'),('admB'),('sadm'),('sreg'),('sadmW'),('arya');
insert into auth.users (id, instance_id, aud, role, email, email_confirmed_at) select id, '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', lower(k) || '@test.example', now() from t;
insert into t select slug, id from orgs where type = 'state' and slug in ('nsw','wa'); insert into t select 'national', id from orgs where type = 'national';
with x as (insert into orgs (type, name, slug, state_id, parent_id, status) values ('club','Rep Club A','rep-a',pg_temp.t('nsw'),pg_temp.t('nsw'),'active'), ('club','Rep Club B','rep-b',pg_temp.t('nsw'),pg_temp.t('nsw'),'active') returning id, slug) insert into t select slug, id from x;
insert into user_roles (auth_user_id, org_id, role) values (pg_temp.t('adm'),pg_temp.t('rep-a'),'club_admin'), (pg_temp.t('tre'),pg_temp.t('rep-a'),'treasurer'), (pg_temp.t('race'),pg_temp.t('rep-a'),'race_officer'), (pg_temp.t('admB'),pg_temp.t('rep-b'),'club_admin'),
  (pg_temp.t('sadm'),pg_temp.t('nsw'),'state_admin'), (pg_temp.t('sreg'),pg_temp.t('nsw'),'registrar'), (pg_temp.t('sadmW'),pg_temp.t('wa'),'state_admin'), (pg_temp.t('arya'),pg_temp.t('national'),'arya_admin');
update feature_flags set enabled = true where key = 'members' and scope_org_id = pg_temp.t('nsw');
with s as (insert into seasons (org_id, label, start_date, end_date) values (pg_temp.t('nsw'), '2097', current_date - 400, current_date - 31), (pg_temp.t('nsw'), '2098', current_date - 30, current_date + 300) returning id, label) insert into t select label, id from s;
insert into state_fees (org_id, season_id, type, amount, arya_amount) values (pg_temp.t('nsw'), pg_temp.t('2098'), 'senior', 50, 20), (pg_temp.t('nsw'), pg_temp.t('2098'), 'junior', 10, 5);
create function pg_temp.member(k text, c text, y text, ty text, st text) returns void language plpgsql as $$
declare p uuid; sm uuid; begin
  insert into people (given_name, family_name) values (k, 'Rep') returning id into p;
  insert into state_members (person_id, state_id, parent_club_id) values (p, pg_temp.t('nsw'), pg_temp.t(c)) returning id into sm; insert into pg_temp.t values ('sm-' || k, sm);
  insert into memberships (state_member_id, state_id, club_id, season_id, type, status) values (sm, pg_temp.t('nsw'), pg_temp.t(c), pg_temp.t(y), ty, st); end $$;
select pg_temp.member('Ann','rep-a','2098','senior','active'); select pg_temp.member('Bob','rep-a','2098','senior','active'); select pg_temp.member('Kid','rep-a','2098','junior','active'); select pg_temp.member('New','rep-a','2098','senior','returned'); select pg_temp.member('Old','rep-a','2097','senior','active'); select pg_temp.member('Cat','rep-b','2098','senior','active');
insert into events (org_id, state_id, name, start_date, end_date, tier, status) values (pg_temp.t('rep-a'), pg_temp.t('nsw'), 'Rep Regional', current_date + 20, current_date + 20, 'regional', 'provisional'), (pg_temp.t('rep-a'), pg_temp.t('nsw'), 'Rep Club Day', current_date + 10, current_date + 10, 'club', 'sanctioned');
create function pg_temp.login(k text) returns void language plpgsql as $$
begin perform set_config('request.jwt.claims', json_build_object('sub', pg_temp.t(k), 'role', 'authenticated', 'aal', 'aal2')::text, true); perform set_config('role', 'authenticated', true); end $$;
create function pg_temp.logout() returns void language plpgsql as $$ begin perform set_config('role', 'postgres', true); perform set_config('request.jwt.claims', '{}', true); end $$;
create function pg_temp.try(q text) returns text language plpgsql as $$ declare v text; begin execute q into v; return coalesce(v, 'ok'); exception when others then return sqlerrm; end $$;
create function pg_temp.issue(c text, d int default 30) returns text language sql as $$ select case when r ~ '^[0-9a-f-]{36}$' then 'sent' else r end from (select pg_temp.try(format('select issue_statement(%L, %L, %L)', pg_temp.t(c), pg_temp.t('2098'), current_date + d)) as r) x $$;
create function pg_temp.st(o text) returns text language sql as $$ select string_agg((x ->> 'amount') || ' ' || (x ->> 'people') || ' ' || (x ->> 'status'), ', ' order by x ->> 'ref') from jsonb_array_elements(statement_list(pg_temp.t(o), pg_temp.t('2098'))) x $$;
create function pg_temp.sid(n int) returns uuid language sql as $$ select (x ->> 'id')::uuid from jsonb_array_elements(statement_list(pg_temp.t('rep-a'), pg_temp.t('2098'))) x order by x ->> 'ref' offset n - 1 limit 1 $$;

-- ------------------------------------------------------------ statements
select pg_temp.login('sadm');
select is((select string_agg(club || ' ' || people || ' ' || amount, ', ') from statements_due(pg_temp.t('nsw'), pg_temp.t('2098')) where club like 'Rep%'), 'Rep Club A 3 110.00, Rep Club B 1 50.00', 'the State sees what is not on a statement');
select is(pg_temp.issue('rep-a'), 'Enter the State''s bank account first', 'it needs a bank account');
select save_membership_settings(pg_temp.t('nsw'), '{"eft_name":"NSW Test","eft_bsb":"123456","eft_account":"12345678"}');
select is(pg_temp.issue('rep-a', -1), 'Choose a day to pay by, from today on', 'and a day to come');
select is(pg_temp.issue('rep-a'), 'sent', 'then it goes out');
select is(pg_temp.issue('rep-a'), 'This club owes nothing that is not on a statement already', 'once');
select is(pg_temp.st('rep-a'), '110.00 3 issued', 'with the sum');
select is((select string_agg(name || ' ' || amount, ', ') from statement_lines(pg_temp.sid(1))), 'Ann Rep 50.00, Bob Rep 50.00, Kid Rep 10.00', 'and who it covers');
select is((select arya_amount from statements where id = pg_temp.sid(1)), 45.00, 'and ARYA''s part');
select pg_temp.login('sreg'); select is(pg_temp.issue('rep-b'), 'Only a State admin can send a statement', 'a registrar sees them and sends none'); select is(pg_temp.st('rep-a'), '110.00 3 issued', 'a registrar sees them');
select pg_temp.login('tre'); select is(pg_temp.st('rep-a'), '110.00 3 issued', 'the club''s treasurer sees it');
select is(pg_temp.try(format('select mark_statement(%L, current_date)', pg_temp.sid(1))), 'Only a State admin can mark a payment', 'but does not mark it');
select is(pg_temp.try('update statements set amount = 1'), 'permission denied for table statements', 'or change it');
select is((select path from my_inbox() limit 1), '/org/' || pg_temp.t('rep-a') || '/fees', 'and is told');
select pg_temp.login('race'); select is(pg_temp.st('rep-a'), null, 'a race officer does not see it');
select pg_temp.login('admB'); select is(pg_temp.st('rep-a'), null, 'nor another club'); select is((select count(*)::int from statements), 0, 'in any way');
select pg_temp.login('sadmW'); select is(pg_temp.st('rep-a'), null, 'nor another State');

select pg_temp.login('sadm'); select mark_statement(pg_temp.sid(1), current_date); select is(pg_temp.st('rep-a'), '110.00 3 paid', 'the State marks it paid');
select is(pg_temp.try(format('select cancel_statement(%L)', pg_temp.sid(1))), 'Only a statement that is not paid can be cancelled', 'and then cannot cancel it');
-- Kid leaves after it was paid, and New is accepted after all.
select pg_temp.logout(); delete from memberships where state_member_id = pg_temp.t('sm-Kid');
select pg_temp.login('sadm'); select is(pg_temp.issue('rep-a'), 'This club owes nothing that is not on a statement already', 'a credit alone makes no statement');
select pg_temp.logout(); update memberships set status = 'active' where state_member_id = pg_temp.t('sm-New');
select pg_temp.login('sadm'); select is(pg_temp.issue('rep-a'), 'sent', 'with a new fee it does'); select is(pg_temp.st('rep-a'), '110.00 3 paid, 40.00 1 issued', 'less the credit');
select is((select string_agg(coalesce(name, '') || ' ' || amount, ', ') from statement_lines(pg_temp.sid(2))), 'New Rep 50.00, A membership that was removed -10.00', 'which it shows');
select mark_statement(pg_temp.sid(1), null);
select is(pg_temp.try(format('select cancel_statement(%L)', pg_temp.sid(1))), 'A later statement gives credit for fees on this one, so cancel that one first', 'statements are cancelled newest first');
select cancel_statement(pg_temp.sid(2)); select is((select people || ' ' || amount from statements_due(pg_temp.t('nsw'), pg_temp.t('2098')) where club = 'Rep Club A'), '1 40.00', 'and the fees wait for the next one');

-- ------------------------------------------------------------ reports
select pg_temp.login('adm');
create function pg_temp.club() returns jsonb language sql as $$ select club_report(pg_temp.t('rep-a'), pg_temp.t('2098')) $$;
select is((select (x ->> 'active') || ' ' || (x ->> 'unpaid') from jsonb_array_elements(pg_temp.club() -> 'members') x where x ->> 'type' = 'senior'), '3 3', 'a club''s members by kind');
select is((pg_temp.club() ->> 'before') || ' ' || (pg_temp.club() ->> 'not_back') || ' ' || (pg_temp.club() #>> '{gaps,email}'), '1 1 3', 'last season, who is not back, and what is missing');
select is(pg_temp.club() #>> '{no_notice,0,name}' || jsonb_array_length(pg_temp.club() -> 'no_notice'), 'Rep Regional1', 'events with no notice, but not club days');
select is((select string_agg(event || ' ' || notice, ', ') from event_report(pg_temp.t('rep-a'), pg_temp.t('2098'))), 'Rep Club Day None, Rep Regional None', 'the events of the season');
select is(pg_temp.try(format('select state_report(%L, %L)', pg_temp.t('nsw'), pg_temp.t('2098'))), 'Your access does not open this report', 'a club does not see the State''s report');
select pg_temp.login('admB'); select is(pg_temp.try(format('select club_report(%L, %L)', pg_temp.t('rep-a'), pg_temp.t('2098'))), 'Your access does not open this report', 'or another club''s');
select is(pg_temp.try(format('select event from event_report(%L, %L)', pg_temp.t('rep-a'), pg_temp.t('2098'))), 'Your access does not open this report', 'or its events');
select pg_temp.login('sadm');
select is((select (x ->> 'members') || ' ' || (x ->> 'before') || ' ' || (x ->> 'events') || ' ' || (x ->> 'admins') from jsonb_array_elements(state_report(pg_temp.t('nsw'), pg_temp.t('2098')) -> 'clubs') x where x ->> 'name' = 'Rep Club A'), '3 1 2 1', 'a State sees each club');
select pg_temp.login('sadmW'); select is(pg_temp.try(format('select state_report(%L, %L)', pg_temp.t('nsw'), pg_temp.t('2098'))), 'Your access does not open this report', 'its own only');
select is(pg_temp.try('select national_report()'), 'Your access does not open this report', 'and not ARYA''s');
select pg_temp.login('arya'); select is(pg_temp.try(format('select club_report(%L, %L)', pg_temp.t('rep-a'), pg_temp.t('2098'))), 'Your access does not open this report', 'ARYA sees no member numbers');
select ok(national_report()::text not like '%"members"%' and jsonb_array_length(national_report() -> 'states') >= 2, 'only clubs and events');
select * from finish();
rollback;
