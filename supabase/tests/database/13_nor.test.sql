-- The Notice of Race: from the host's draft to the public page.
begin;
create extension if not exists pgtap with schema extensions;
select no_plan();
create temp table t (k text primary key, id uuid default gen_random_uuid());
create function pg_temp.t(text) returns uuid language sql as 'select id from pg_temp.t where k = $1';
grant select on t to authenticated, anon;
insert into t (k) values ('nswU'),('clubU'),('aryaU');
insert into auth.users (id, instance_id, aud, role, email, email_confirmed_at) select id, '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', lower(k) || '@test.example', now() from t;
insert into t select 'nsw', id from orgs where type = 'state' and slug = 'nsw';
insert into t select 'IOM', id from classes where code = 'IOM';
insert into t select 'A', id from classes where code = 'A';
with x as (insert into orgs (type, name, slug, state_id, status) values ('club','Nor Club','nor-club',pg_temp.t('nsw'),'active') returning id) insert into t select 'club', id from x;
insert into user_roles (auth_user_id, org_id, role) values (pg_temp.t('nswU'), pg_temp.t('nsw'), 'regatta_officer'), (pg_temp.t('clubU'), pg_temp.t('club'), 'club_admin');
update orgs set contact_email = null where type = 'national';
delete from user_roles where org_id = (select id from orgs where type = 'national');
create function pg_temp.login(k text) returns void language plpgsql as $$
begin
  perform set_config('request.jwt.claims', json_build_object('sub', pg_temp.t(k), 'role', 'authenticated', 'aal', 'aal2')::text, true);
  perform set_config('role', 'authenticated', true);
end $$;
create function pg_temp.logout() returns void language plpgsql as $$
begin perform set_config('role', 'postgres', true); perform set_config('request.jwt.claims', '{}', true); end $$;
create function pg_temp.e(n text) returns uuid language sql security definer as $$ select id from public.events where name = n $$;
create function pg_temp.open(n text) returns uuid language sql security definer as $$ select id from public.nors where event_id = pg_temp.e(n) and status in ('draft','submitted','returned') $$;
create function pg_temp.full() returns jsonb language sql as $$ select '{"ranking":"yes","contact_name":"Pat Example","contact_email":"pat@test.example","contact_phone":"0400 000 000","entry_method":"online","entry_site":"https://enter.example","entry_closes":"2029-03-02","entry_closes_time":"17:00",
  "entry_final":"2029-03-03","entry_final_time":"09:00","late_entry":"paid","late_fee":"5","fee":"20","other_fees":"none","payment":"Cash on the day","presentation":"After the last race","catering":"drinks","venue_detail":"Test Lake","launching":"wet","arbitration":"yes","scoring":"hms","prizes":"First three",
  "days":[{"reg_from":"08:30","reg_to":"09:30","measure_from":"08:30","measure_to":"09:30","briefing":"09:45","first":"10:00","last":"16:00"},{"briefing":"09:45","first":"10:00","last":"15:00"}]}'::jsonb $$;
grant execute on all functions in schema pg_temp to authenticated;

-- ------------------------------------------------------------ the State names the host
select pg_temp.login('nswU');
insert into events (org_id, name, start_date, end_date, tier, class_ids, venue_text) values (pg_temp.t('nsw'), 'Nor Champs', '2029-03-03', '2029-03-04', 'state', array[pg_temp.t('IOM')], 'Test Lake');
select pg_temp.logout();
select pg_temp.login('clubU');
select throws_ok($$ select save_nor(pg_temp.e('Nor Champs'), '{}') $$, '42501', null, 'a club cannot write an NoR for an event it does not host');
select throws_ok($$ select nor_facts(pg_temp.e('Nor Champs')) $$, '42501', null, 'or read what goes in it');
select pg_temp.logout();
select pg_temp.login('nswU');
update events set org_id = pg_temp.t('club') where name = 'Nor Champs';
select is((select state_id from events where name = 'Nor Champs'), pg_temp.t('nsw'), 'the event stays in its State');
select pg_temp.logout();

-- ------------------------------------------------------------ draft, send, send back, approve
select pg_temp.login('clubU');
select is((select nor_facts(pg_temp.e('Nor Champs')) -> 'approver' ->> 'name'), 'New South Wales', 'a club sees who approves it');
select lives_ok($$ select save_nor(pg_temp.e('Nor Champs'), '{"fee":" 20 ","secret":"x","days":[{"first":"10:00","x":"y"}]}') $$, 'the host saves a draft with gaps');
select is((select details from nors where event_id = pg_temp.e('Nor Champs')), '{"fee":"20","days":[{"first":"10:00"}]}'::jsonb, 'only known fields are kept');
select throws_like($$ select submit_nor(pg_temp.open('Nor Champs')) $$, 'Still needed: the event organiser''s name; %the registration and measurement times on day 1; %the briefing, first race and last heat times on day 2', 'it says what is missing');
select throws_ok(format('select save_nor(pg_temp.e(''Nor Champs''), %L)', x.d), '22023', null, 'refused: ' || x.d) from (values ('{"days":[{"first":"25:99"}]}'), ('{"entry_closes":"2029-02-31"}'), ('{"fee":"-1"}'), ('{"fee":"ten"}'), ('{"launching":"boat ramp"}'), (jsonb_build_object('payment', repeat('x', 1001))::text)) x(d);
create function pg_temp.short(p jsonb) returns text language plpgsql as $$ begin perform save_nor(pg_temp.e('Nor Champs'), pg_temp.full() || p); perform submit_nor(pg_temp.open('Nor Champs')); return 'sent'; exception when others then return sqlerrm; end $$;
select is(pg_temp.short(x.d::jsonb), 'Still needed: ' || x.w, 'needs ' || x.w) from (values ('{"entry_final":"2029-04-01"}', 'closing days for entries that are not after the event'), ('{"entry_final":"2029-03-02","entry_final_time":"16:00"}', 'a last time for entries that is not before they close'),
  ('{"contact_email":"pat"}', 'a full email address for the event organiser'), ('{"entry_site":""}', 'the website to enter at'), ('{"late_fee":""}', 'the late fee, which can be 0'), ('{"other_fees":"notes"}', 'the other fees, in the notes'),
  ('{"days":[{"reg_from":"08:30","reg_to":"09:30","measure_from":"08:30","measure_to":"09:30","briefing":"09:45","first":"10:00","last":"09:00"},{"briefing":"09:45","first":"10:00","last":"15:00"}]}', 'a last heat time after the first race on day 1')) x(d, w);
select save_nor(pg_temp.e('Nor Champs'), pg_temp.full());
select is((select count(*)::int from nors where event_id = pg_temp.e('Nor Champs')), 1, 'saving again changes the same version');
select is(submit_nor(pg_temp.open('Nor Champs')), 'submitted', 'a State event waits for the State');
select throws_ok($$ select save_nor(pg_temp.e('Nor Champs'), '{}') $$, '22023', null, 'it cannot change while it is being checked');
select throws_ok($$ select decide_nor(pg_temp.open('Nor Champs'), true) $$, '42501', null, 'the host cannot approve its own');
select lives_ok($$ select take_back_nor(pg_temp.open('Nor Champs')) $$, 'the host takes it back');
select submit_nor(pg_temp.open('Nor Champs'));
select pg_temp.logout();
select isnt((select count(*)::int from email_outbox where code = 'NOR_SUBMITTED' and recipient = 'nswu@test.example'), 0, 'the State is told');
select is((select count(*)::int from nor_public where event_id = pg_temp.e('Nor Champs')), 0, 'it is not public yet');
select is((select status from events where name = 'Nor Champs'), 'provisional', 'the event is still provisional');
select pg_temp.login('nswU');
select throws_ok($$ select decide_nor(pg_temp.open('Nor Champs'), false) $$, '22023', null, 'sending back needs a comment');
select decide_nor(pg_temp.open('Nor Champs'), false, 'Name the lake');
select pg_temp.logout();
select is((select body like '%Name the lake%' from email_outbox where code = 'NOR_RETURNED' and recipient = 'clubu@test.example'), true, 'the host gets the comment');
select is((select status || comment from nors where event_id = pg_temp.e('Nor Champs')), 'returnedName the lake', 'and sees it in the Portal');
select pg_temp.login('clubU');
select submit_nor(pg_temp.open('Nor Champs'));
select pg_temp.logout();
select pg_temp.login('nswU');
select propose_reschedule(pg_temp.e('Nor Champs'), '2029-03-10', '2029-03-11');
select throws_ok($$ select decide_nor(pg_temp.open('Nor Champs'), true) $$, '22023', null, 'no approval while a new date waits');
select decide_reschedule((select id from event_reschedules where event_id = pg_temp.e('Nor Champs')), false);
select decide_nor(pg_temp.open('Nor Champs'), true);
select throws_ok(format('select decide_nor(%L, false, ''Late'')', (select id from nors where event_id = pg_temp.e('Nor Champs'))), '22023', null, 'a decision is made once');
select pg_temp.logout();
select is((select status from events where name = 'Nor Champs'), 'sanctioned', 'the event is confirmed');
select is((select array_agg(decision order by created_at, decision desc) from approvals where process_code = 'NOR' and from_org_id = pg_temp.t('club')), array['returned','approved'], 'both decisions are kept');
select is((select array_agg(distinct action order by action) from event_audit where event_id = pg_temp.e('Nor Champs') and action like 'nor%'), array['nor_published','nor_sent_back','nor_submitted'], 'the event''s history has each step');

-- ------------------------------------------------------------ on to ARYA
select is((select to_arya_at from nors where event_id = pg_temp.e('Nor Champs')), null, 'with nobody at ARYA to send it to, it says it was not sent');
select pg_temp.login('clubU');
select throws_ok(format('select send_nor_to_arya(%L)', (select id from nors where event_id = pg_temp.e('Nor Champs'))), '42501', null, 'the host does not send it to ARYA');
select pg_temp.logout();
select pg_temp.login('nswU');
select throws_ok(format('select send_nor_to_arya(%L)', (select id from nors where event_id = pg_temp.e('Nor Champs'))), '22023', null, 'the State is told that ARYA has no address');
select pg_temp.logout();
insert into user_roles (auth_user_id, org_id, role) select pg_temp.t('aryaU'), id, 'arya_events' from orgs where type = 'national';
select pg_temp.login('nswU');
select lives_ok(format('select send_nor_to_arya(%L)', (select id from nors where event_id = pg_temp.e('Nor Champs'))), 'the State sends it once ARYA has someone');
select pg_temp.logout();
select isnt((select to_arya_at from nors where event_id = pg_temp.e('Nor Champs')), null, 'the date is kept');
select is((select body like '%/events/' || pg_temp.e('Nor Champs') || '/nor/%' from email_outbox where code = 'NOR_TO_ARYA' and recipient = 'aryau@test.example'), true, 'ARYA gets the address of the page');

-- ------------------------------------------------------------ the public page
set local role anon;
select is((select details ->> 'fee' from nor_public where facts ->> 'name' = 'Nor Champs'), '20', 'visitors read it');
select is((select facts ->> 'state' || (facts ->> 'template') from nor_public where facts ->> 'name' = 'Nor Champs'), 'New South Wales Radio Yachting Association Inc1.4', 'with the State''s full name and the template it uses');
select is((select details ->> 'contact_name' from nor_public where facts ->> 'name' = 'Nor Champs'), 'Pat Example', 'the organiser''s name is public');
select is((select count(*)::int from nor_public n where n::text ~* '@test.example|0400 000 000'), 0, 'and not their email address or phone number');
reset role;
select is((select count(*)::int from audit_log where table_name = 'nors' and (old is not null or new is not null)), 0, 'the change log holds no contact details');
select is((select outdated from nor_public where event_id = pg_temp.e('Nor Champs')), false, 'it matches the calendar');
select pg_temp.login('nswU');
update events set class_ids = array[pg_temp.t('IOM'), pg_temp.t('A')] where name = 'Nor Champs';
select pg_temp.logout();
select is((select outdated from nor_public where event_id = pg_temp.e('Nor Champs')), true, 'a change in the calendar shows');

-- ------------------------------------------------------------ the next version
select pg_temp.login('clubU');
select save_nor(pg_temp.e('Nor Champs'), pg_temp.full() || '{"fee":"25","contact_public":"yes"}');
select throws_ok($$ select submit_nor(pg_temp.open('Nor Champs')) $$, '22023', 'Still needed: what has changed since the last version', 'a new version says what changed');
select save_nor(pg_temp.e('Nor Champs'), pg_temp.full() || '{"fee":"25","contact_public":"yes"}', 'New class and fee');
select submit_nor(pg_temp.open('Nor Champs'));
select pg_temp.logout();
select is((select version || (details ->> 'fee') from nor_public where event_id = pg_temp.e('Nor Champs')), '120', 'the old version stays public meanwhile');
select pg_temp.login('nswU');
select decide_nor(pg_temp.open('Nor Champs'), true);
select pg_temp.logout();
select isnt((select to_arya_at from nors where event_id = pg_temp.e('Nor Champs') and version = 2), null, 'approving a new version sends it to ARYA');
select is((select version || (details ->> 'fee') || outdated from nor_public where event_id = pg_temp.e('Nor Champs')), '225false', 'then the new one replaces it');
select is((select details ->> 'contact_email' from nor_public where event_id = pg_temp.e('Nor Champs')), 'pat@test.example', 'with the organiser''s address, because they agreed');
select is((select array_agg(status order by version) from nors where event_id = pg_temp.e('Nor Champs')), array['replaced','published'], 'both versions are kept');
select pg_temp.login('clubU');
select save_nor(pg_temp.e('Nor Champs'), pg_temp.full(), 'x');
select lives_ok($$ select delete_nor(pg_temp.open('Nor Champs')) $$, 'a draft can be deleted');
select throws_ok(format('select delete_nor(%L)', (select id from nors where event_id = pg_temp.e('Nor Champs') and status = 'published')), '22023', null, 'a published version cannot');
select pg_temp.logout();

-- ------------------------------------------------------------ no approval needed
select pg_temp.login('clubU');
insert into events (org_id, name, start_date, end_date, tier, class_ids, venue_text) values (pg_temp.t('club'), 'Nor Open Day', '2029-03-10', '2029-03-10', 'club', array[pg_temp.t('IOM')], 'Test Lake');
select save_nor(pg_temp.e('Nor Open Day'), pg_temp.full() || '{"entry_closes":"2029-03-09","entry_final":"2029-03-10"}');
select is(submit_nor(pg_temp.open('Nor Open Day')), 'published', 'a club publishes the NoR of its own event');
select pg_temp.logout();
select is((select to_arya_at from nors where event_id = pg_temp.e('Nor Open Day')), null, 'and it does not go to ARYA');
select pg_temp.login('nswU');
insert into events (org_id, name, start_date, end_date, tier, class_ids, venue_text) values (pg_temp.t('nsw'), 'Nor State Run', '2029-03-17', '2029-03-17', 'state', array[pg_temp.t('IOM')], 'Test Lake');
select save_nor(pg_temp.e('Nor State Run'), pg_temp.full());
select is(submit_nor(pg_temp.open('Nor State Run')), 'published', 'the State publishes the NoR of an event it runs itself');
update events set status = 'withdrawn' where name = 'Nor State Run';
select throws_ok($$ select save_nor(pg_temp.e('Nor State Run'), '{}') $$, '22023', null, 'a cancelled event takes no new version');
select pg_temp.logout();

-- ------------------------------------------------------------ emails open the right screen
update app_settings set value = '"send"' where key = 'email_mode';
update app_settings set value = '"rya@test.example"' where key = 'email_from';
update app_settings set value = '"https://x.example"' where key = 'site_url';
update email_outbox set status = case when code in ('NOR_SUBMITTED','NOR_RETURNED','NOR_TO_ARYA') and recipient like '%@test.example' then 'pending' else 'logged' end;
select is((select array_agg(distinct m ->> 'path') from jsonb_array_elements(svc_email_claim(50)) m), (select array_agg(x order by x) from unnest(array['/org/' || pg_temp.t('nsw') || '/approvals', '/org/' || pg_temp.t('club') || '/nor/' || pg_temp.e('Nor Champs'), '/org/' || (select id from orgs where type = 'national') || '/nor/' || pg_temp.e('Nor Champs'), '/org/' || (select id from orgs where type = 'national') || '/nor/' || pg_temp.e('Nor State Run')]) x), 'the State lands on Approvals, the host and ARYA on the NoR');

select * from finish();
rollback;
