-- Joining online: settings and fees, the application, the club's approval, EFT, the State, reminders and what the club owes.
begin;
create extension if not exists pgtap with schema extensions;
select no_plan();
create temp table t (k text primary key, id uuid default gen_random_uuid());
create temp table kv (k text primary key, v text);
grant select on t to authenticated, anon; grant select, insert, update on kv to authenticated;
create function pg_temp.t(text) returns uuid language sql as 'select id from pg_temp.t where k = $1';
create function pg_temp.v(text) returns uuid language sql as 'select v::uuid from pg_temp.kv where k = $1';
insert into t (k) values ('adm'),('sec'),('tre'),('race'),('admB'),('reg'),('sadm'),('regW'),('annU'),('famU'),('kimU'),('oldU'),('odd'),('season'),('seasonW'),('past'),('kim'),('old'),('policy');
insert into auth.users (id, instance_id, aud, role, email, email_confirmed_at) select id, '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', lower(k) || '@test.example', case when k <> 'odd' then now() end
  from t where k in ('adm','sec','tre','race','admB','reg','sadm','regW','annU','famU','kimU','oldU','odd');
insert into t select slug, id from orgs where type = 'state' and slug in ('nsw','wa');
with x as (insert into orgs (type, name, slug, state_id, status) values ('club','Join Club A','join-a',pg_temp.t('nsw'),'active'), ('club','Join Club B','join-b',pg_temp.t('nsw'),'active'), ('club','Join Club F','join-f',pg_temp.t('nsw'),'active') returning id, slug) insert into t select slug, id from x;
insert into club_data_config (club_id, area, source) values (pg_temp.t('join-f'), 'memberships', 'feed');
insert into seasons (id, org_id, label, start_date, end_date) values (pg_temp.t('season'), pg_temp.t('nsw'), '2090-91', current_date - 100, current_date + 200), (pg_temp.t('seasonW'), pg_temp.t('wa'), '2090-91', current_date - 100, current_date + 200), (pg_temp.t('past'), pg_temp.t('nsw'), '2089-90', current_date - 500, current_date - 101);
insert into user_roles (auth_user_id, org_id, role) values (pg_temp.t('adm'),pg_temp.t('join-a'),'club_admin'), (pg_temp.t('sec'),pg_temp.t('join-a'),'membership_secretary'), (pg_temp.t('tre'),pg_temp.t('join-a'),'treasurer'), (pg_temp.t('race'),pg_temp.t('join-a'),'race_officer'),
  (pg_temp.t('admB'),pg_temp.t('join-b'),'club_admin'), (pg_temp.t('reg'),pg_temp.t('nsw'),'registrar'), (pg_temp.t('sadm'),pg_temp.t('nsw'),'state_admin'), (pg_temp.t('regW'),pg_temp.t('wa'),'registrar');
create function pg_temp.login(k text) returns void language plpgsql as $$
begin perform set_config('request.jwt.claims', json_build_object('sub', pg_temp.t(k), 'role', 'authenticated', 'aal', 'aal2')::text, true); perform set_config('role', 'authenticated', true); perform set_config('app.source', '', true); end $$;
create function pg_temp.logout() returns void language plpgsql as $$
begin perform set_config('role', 'postgres', true); perform set_config('request.jwt.claims', '{}', true); perform set_config('app.source', '', true); end $$;
create function pg_temp.try(q text) returns text language plpgsql as $$ declare v text; begin execute q into v; return coalesce(v, 'ok'); exception when others then return sqlerrm; end $$;
create function pg_temp.run(q text) returns text language plpgsql as $$ begin execute q; return 'ok'; exception when others then return sqlerrm; end $$;
create function pg_temp.settings(o text, s jsonb) returns text language sql as $$ select pg_temp.try(format('select save_membership_settings(%L, %L)', pg_temp.t(o), s)) $$;
create function pg_temp.who(given text, family text, dob text, more jsonb default '{}') returns jsonb language sql as $$ select jsonb_build_object('given_name', given, 'family_name', family, 'dob', dob, 'phone', '0400 000 000', 'address', '1 Lake Rd') || more $$;
create function pg_temp.app(tier text, people jsonb, more jsonb default '{}') returns jsonb language sql as $$
  select jsonb_build_object('tier_id', pg_temp.v(tier), 'people', people, 'answers', '{"policy":true,"club_rules":true,"member_protection":true,"photos":true}'::jsonb) || more $$;
-- Saves or sends, and keeps the id under a name. Answers ok, or what went wrong.
create function pg_temp.send(nm text, club text, a jsonb, submit boolean default true) returns text language plpgsql as $$ declare v uuid; begin
  v := save_application(pg_temp.v(nm), pg_temp.t(club), a, submit); insert into kv values (nm, v) on conflict (k) do nothing; return 'ok'; exception when others then return sqlerrm; end $$;
create function pg_temp.answer(nm text, act text, note text default null, m jsonb default '{}') returns text language sql as $$ select pg_temp.try(format('select answer_application(%L, %L, %L, %L)', pg_temp.v(nm), act, note, m)) $$;
create function pg_temp.paid(nm text, d date default current_date) returns text language sql as $$ select pg_temp.try(format('select mark_application_paid(%L, %L)', pg_temp.v(nm), d)) $$;
create function pg_temp.mine(nm text, p text[]) returns text language sql as $$ select x #>> p from jsonb_array_elements(my_applications()) x where x ->> 'id' = pg_temp.v(nm)::text $$;
create function pg_temp.seen(o text) returns int language sql as $$ select jsonb_array_length(application_list(pg_temp.t(o))) $$;
create function pg_temp.row(o text, nm text) returns jsonb language sql as $$ select x from jsonb_array_elements(application_list(pg_temp.t(o))) x where x ->> 'id' = pg_temp.v(nm)::text $$;
create function pg_temp.status(nm text) returns text language sql as $$ select status from applications where id = pg_temp.v(nm) $$;
create function pg_temp.mails(c text, nm text) returns text language sql as $$ select coalesce(string_agg(recipient, ' ' order by recipient), '') from email_outbox where code = c and entity_id = pg_temp.v(nm) $$;

-- ------------------------------------------------------------ fees
select pg_temp.login('sadm');
select is(pg_temp.run(format('insert into state_fees (org_id, season_id, type, amount, arya_amount, part_amount, part_from) values (%L, %L, ''senior'', 60, 35, 30, current_date + 10), (%1$L, %2$L, ''family'', 50, 35, null, null), (%1$L, %2$L, ''junior'', 0, 0, null, null)', pg_temp.t('nsw'), pg_temp.t('season'))), 'ok', 'a State admin sets the State''s fees');
select is(pg_temp.run(format('insert into state_fees (org_id, season_id, type, amount) values (%L, %L, ''life'', 0)', pg_temp.t('nsw'), pg_temp.t('seasonW'))), 'Choose a season of this State', 'for the State''s own season');
select matches(pg_temp.run(format('insert into state_fees (org_id, season_id, type, amount, arya_amount) values (%L, %L, ''life'', 10, 20)', pg_temp.t('nsw'), pg_temp.t('season'))), 'check constraint', 'ARYA''s part is inside the fee');
select pg_temp.login('reg');
select matches(pg_temp.run(format('insert into state_fees (org_id, season_id, type, amount) values (%L, %L, ''life'', 0)', pg_temp.t('nsw'), pg_temp.t('season'))), 'row-level security', 'a registrar does not set fees');
select pg_temp.login('tre');
select is(pg_temp.run(format('insert into membership_tiers (club_id, season_id, name, type, club_fee, joining_fee, sort) values (%L, %L, ''Full'', ''senior'', 85, 20, 1), (%1$L, %2$L, ''Family'', ''family'', 120, 0, 2), (%1$L, %2$L, ''Junior'', ''junior'', 0, 0, 3), (%1$L, %2$L, ''Life'', ''life'', 0, 0, 4), (%1$L, %3$L, ''Full'', ''senior'', 80, 20, 1)', pg_temp.t('join-a'), pg_temp.t('season'), pg_temp.t('past'))), 'ok', 'a treasurer sets the club''s memberships');
select is(pg_temp.run(format('insert into membership_tiers (club_id, season_id, name, part_fee, part_from) values (%L, %L, ''Late'', 10, current_date + 900)', pg_temp.t('join-a'), pg_temp.t('season'))), 'The part-season date must be inside the season', 'with a part-season date inside the season');
select matches(pg_temp.run(format('insert into membership_tiers (club_id, season_id, name) values (%L, %L, ''X'')', pg_temp.t('join-b'), pg_temp.t('season'))), 'row-level security', 'and not another club''s');
insert into kv select lower(name), id from membership_tiers where club_id = pg_temp.t('join-a') and season_id = pg_temp.t('season');
select pg_temp.login('race');
select matches(pg_temp.run(format('insert into membership_tiers (club_id, season_id, name) values (%L, %L, ''X'')', pg_temp.t('join-a'), pg_temp.t('season'))), 'row-level security', 'nor does a race officer');
select pg_temp.login('adm');
select is(copy_fees(pg_temp.t('join-a'), pg_temp.t('past'), pg_temp.t('season')), 0, 'copying a season leaves the memberships that are there');

-- ------------------------------------------------------------ the State's dates
select pg_temp.login('sadm');
select is((select concat_ws(' ', to_char(d.opens_on, 'MM-DD'), to_char(d.lapses_on, 'MM-DD'), pay_days, is_set) from seasons s, season_dates(s.id) d where s.org_id = pg_temp.t('nsw') and s.label = '2026-27'), '06-01 07-31 30 f', 'a season opens on 1 June and lapses after 31 July unless the State says otherwise');
select is(pg_temp.run(format('insert into membership_dates (season_id, org_id, opens_on, lapses_on, pay_days) select id, org_id, ''2026-05-15'', ''2026-08-31'', 21 from seasons where org_id = %L and label = ''2026-27''', pg_temp.t('nsw'))), 'ok', 'a State sets its own dates');
select matches(pg_temp.run(format('insert into membership_dates (season_id, org_id, opens_on, lapses_on) select id, org_id, start_date - 400, start_date from seasons where id = %L', pg_temp.t('season'))), '^Renewals open in the 6 months', 'near the start of the season');
select matches(pg_temp.run(format('insert into membership_dates (season_id, org_id, opens_on, lapses_on) select id, org_id, start_date, start_date from seasons where id = %L', pg_temp.t('seasonW'))), 'row-level security', 'and not another State''s');
select pg_temp.logout();
with x as (insert into seasons (org_id, label, start_date, end_date) values (pg_temp.t('nsw'), '2028-29', '2028-07-01', '2029-06-30') returning id) insert into t select 'later', id from x;
select is((select concat_ws(' ', opens_on, lapses_on, pay_days) from app.season_dates(pg_temp.t('later'))) || ' ' || (select opens_on from app.membership_open where season_id = pg_temp.t('later')), '2028-05-15 2028-08-31 21 2028-05-15', 'and later seasons follow them');
delete from membership_dates;
select pg_temp.login('adm');

-- ------------------------------------------------------------ opening
select is(pg_temp.settings('join-a', '{"is_open":true}'), 'Enter the bank account that new members pay into first', 'a club needs a bank account first');
select matches(pg_temp.settings('join-a', '{"eft_name":"Join Club A","eft_bsb":"12-34","eft_account":"123456"}'), '^Enter the account name', 'and a real BSB');
select is(pg_temp.settings('join-a', '{"eft_name":"Join Club A","eft_bsb":"123456","eft_account":"12 3456"}'), '', 'spaces are tidied');
select is((select eft_bsb || ' ' || eft_account from membership_settings where org_id = pg_temp.t('join-a')), '123-456 123456', 'and the BSB gets its dash');
select is(pg_temp.settings('join-a', '{"is_open":true}'), '', 'then it opens');
select is(pg_temp.settings('join-b', '{"is_open":true}'), 'Your role cannot change these settings', 'but not another club');
select pg_temp.login('sec');
select is(pg_temp.settings('join-a', '{"eft_name":"Me","eft_bsb":"999999","eft_account":"999999"}'), 'Your role cannot change these settings', 'a membership secretary cannot change the bank account');
select pg_temp.login('tre');
select is(pg_temp.settings('join-a', '{"eft_name":"Join Club A","eft_bsb":"123456","eft_account":"654321"}'), '', 'a treasurer can');
select pg_temp.login('race');
select is((select count(*)::int from membership_settings), 0, 'and a race officer does not see it');
select pg_temp.logout();
select is((select count(*)::int from email_outbox where code = 'EFT_CHANGED' and entity_id = pg_temp.t('join-a') and recipient in ('adm@test.example','tre@test.example')), 2, 'admins and treasurers hear about a changed bank account');

-- ------------------------------------------------------------ applying
select pg_temp.login('annU');
select is(pg_temp.send('ann', 'join-a', pg_temp.app('full', jsonb_build_array(pg_temp.who('Ann','Able','1980-01-01')))), 'Member records are not open in this State yet', 'nobody applies while the State is closed');
select pg_temp.logout();
update feature_flags set enabled = true where key = 'members';
update privacy_policies set status = 'draft', effective_from = null where org_id = pg_temp.t('nsw');
select is((select count(*)::int from join_public where club_id = pg_temp.t('join-a')), 0, 'the public page shows nothing without a privacy policy');
select pg_temp.login('annU');
select is(pg_temp.send('ann', 'join-a', pg_temp.app('full', jsonb_build_array(pg_temp.who('Ann','Able','1980-01-01')))), 'The State has not published a privacy policy yet', 'nor without a privacy policy');
select pg_temp.logout();
insert into privacy_policies (id, org_id, version, body_md, status, effective_from) values (pg_temp.t('policy'), pg_temp.t('nsw'), 'join-test', 'Policy', 'published', current_date);
select set_config('role', 'anon', true);
select is((select string_agg(name || ' ' || state_fee, ', ' order by sort) from join_public where club_id = pg_temp.t('join-a')), 'Full 60.00, Family 50.00, Junior 0.00', 'visitors see the prices, and no membership without a State fee');
select is(pg_temp.try('select 1 from membership_settings'), 'permission denied for table membership_settings', 'but no bank account');
select pg_temp.login('annU');
select is((select string_agg(name, ' ') from clubs_to_join() where name like 'Join Club%'), 'Join Club A', 'only an open Portal club takes applications');
select is(join_info(pg_temp.t('join-f')) ->> 'closed', 'This club takes applications in its own system', 'a Feed club keeps its own form');
select is(pg_temp.send('ann', 'join-a', '{"people":[{"given_name":"Ann"}]}', false), 'Choose a membership', 'a draft needs a membership');
select is(pg_temp.send('ann', 'join-a', pg_temp.app('full', '[{"given_name":"Ann"}]'), false), 'ok', 'and nothing else');
select is(pg_temp.send('ann', 'join-a', pg_temp.app('full', '[{"given_name":"Ann"}]')), 'Enter a given name, family name and date of birth for each person', 'sending needs the details');
select is(pg_temp.send('ann', 'join-a', pg_temp.app('full', jsonb_build_array(pg_temp.who('Ann','Able','1980-01-01')), '{"answers":{"policy":true}}')), 'Agree to the privacy policy, the club''s rules and the member protection policy to send your application', 'and the declarations');
select is(pg_temp.send('ann', 'join-a', pg_temp.app('junior', jsonb_build_array(pg_temp.who('Ann','Able','1980-01-01')))), 'A junior is under 18 on the first day of the season', 'and the right membership');
select is(pg_temp.send('ann', 'join-a', pg_temp.app('life', jsonb_build_array(pg_temp.who('Ann','Able','1980-01-01')))), 'The State has not set its fee for this membership yet', 'with a State fee');
select is(pg_temp.send('ann', 'join-a', pg_temp.app('full', jsonb_build_array(pg_temp.who('Ann','Able','1980-01-01'), pg_temp.who('Bo','Able','1981-01-01')))), 'Only a family membership has more than one person', 'for one person');
select pg_temp.login('sec');
select is(pg_temp.seen('join-a'), 0, 'the club does not see a draft');
select pg_temp.login('annU');
select is(pg_temp.send('ann', 'join-a', pg_temp.app('full', jsonb_build_array(pg_temp.who('Ann','Able','1980-01-01')))), 'ok', 'Ann applies');
select is(pg_temp.mine('ann', '{total}') || ' ' || pg_temp.mine('ann', '{status}') || ' ' || coalesce(pg_temp.mine('ann', '{pay}'), 'none'), '165.00 submitted none', 'sees the total, and no bank account yet');
select is(pg_temp.send('ann2', 'join-a', pg_temp.app('full', jsonb_build_array(pg_temp.who('ann','ABLE','1980-01-01')))), 'You already have an application for ann at this club', 'and cannot apply twice');
select is(pg_temp.try(x), 'permission denied for table ' || split_part(x, ' ', 4), 'nobody reads ' || split_part(x, ' ', 4) || ' directly') from unnest(array['select 1 from applications','select 1 from application_people','select 1 from application_events','select 1 from fees']) x;
select pg_temp.login('odd');
select is(pg_temp.send('odd', 'join-a', pg_temp.app('full', '[{}]'), false), 'Confirm your email address first', 'an email that is not confirmed cannot apply');
select pg_temp.login('famU');
select is(jsonb_array_length(my_applications()), 0, 'nobody sees another person''s application');
select is(pg_temp.try(format('select withdraw_application(%L)', pg_temp.v('ann'))), 'This is not your application', 'nor withdraws it');
select is(pg_temp.send('ann', 'join-a', pg_temp.app('full', '[{}]')), 'This is not your application', 'nor changes it');
select pg_temp.logout();
select is(pg_temp.mails('APP_SUBMITTED', 'ann') || ' ' || pg_temp.mails('APP_RECEIVED', 'ann'), 'annu@test.example adm@test.example sec@test.example', 'the applicant, the admin and the secretary get an email');

-- ------------------------------------------------------------ the club answers
select pg_temp.login('admB'); select is(pg_temp.seen('join-a'), 0, 'another club sees nothing'); select is(pg_temp.answer('ann', 'approve'), 'You cannot answer this application', 'and decides nothing');
select pg_temp.login('regW'); select is(pg_temp.seen('join-a') + pg_temp.seen('nsw'), 0, 'nor does another State');
select pg_temp.login('race'); select is(pg_temp.seen('join-a'), 0, 'nor a race officer');
select pg_temp.login('tre'); select is(pg_temp.seen('join-a'), 0, 'nor a treasurer before there is something to pay'); select is(pg_temp.answer('ann', 'approve'), 'You cannot answer this application', 'who does not approve');
select pg_temp.login('reg'); select is(pg_temp.seen('nsw'), 1, 'the State registrar sees it'); select is(pg_temp.answer('ann', 'approve'), 'You cannot answer this application', 'and leaves the answer to the club');
select pg_temp.login('sec');
select is(pg_temp.answer('ann', 'ask'), 'Say why, so the applicant knows', 'a question needs words');
select is(pg_temp.answer('ann', 'ask', 'Which class?'), 'told', 'the club asks');
select is(pg_temp.answer('ann', 'approve'), 'This application is not waiting for the club', 'and waits');
select pg_temp.login('annU');
select is(pg_temp.mine('ann', '{note}'), 'Which class?', 'the applicant sees the question');
select is(pg_temp.send('ann', 'join-a', pg_temp.app('full', jsonb_build_array(pg_temp.who('Ann','Able','1980-01-01')), '{"message":"IOM"}')), 'ok', 'and answers it');
select pg_temp.login('adm');
select is(pg_temp.settings('join-a', '{"approvals_needed":2}'), '', 'the club wants two approvals');
select is(pg_temp.answer('ann', 'approve'), 'counted', 'one is not enough'); select is(pg_temp.answer('ann', 'approve'), 'counted', 'and the same person counts once');
select is((select to_answer from application_counts() where org_id = pg_temp.t('join-a')), 0, 'nothing more waits for them');
select pg_temp.login('sec'); select is(pg_temp.row('join-a', 'ann') ->> 'yes', '1', 'the next one sees one yes'); select is((select to_answer from application_counts()), 1, 'and that it waits');
select is(pg_temp.answer('ann', 'approve'), 'accepted', 'the second is');
select pg_temp.login('annU');
select is(pg_temp.mine('ann', '{status}') || ' ' || pg_temp.mine('ann', '{pay,bsb}') || ' ' || pg_temp.mine('ann', '{pay,account}') || ' ' || pg_temp.mine('ann', '{total}'), 'awaiting_payment 123-456 654321 165.00', 'now the applicant sees where to pay');
select is(pg_temp.send('ann', 'join-a', pg_temp.app('full', '[{}]')), 'This application can no longer be changed', 'and changes nothing');
select pg_temp.logout();
select matches((select body from email_outbox where code = 'APP_APPROVED_PAY' and entity_id = pg_temp.v('ann')), 'pay \$165\.00 by EFT by .*BSB: 123-456\. Account number: 654321\. Reference: RYA-', 'the email says how to pay');
select is((select count(*)::int from people where family_name = 'Able' and given_name = 'Ann'), 0, 'no member record exists before the payment');

-- ------------------------------------------------------------ paid, then the State
select pg_temp.login('tre');
select is(pg_temp.row('join-a', 'ann') ->> 'total' || coalesce(pg_temp.row('join-a', 'ann') ->> 'email', ' no email') || coalesce(pg_temp.row('join-a', 'ann') ->> 'people', ''), '165.00 no email', 'a treasurer sees the name and the amount, and no details');
select is(pg_temp.paid('ann', current_date + 9), 'Check the date of the payment', 'the date has to make sense');
select is(pg_temp.paid('ann'), '', 'the treasurer marks the payment');
select is(pg_temp.paid('ann'), 'This application is not waiting for a payment', 'once');
select pg_temp.logout();
select is(pg_temp.status('ann'), 'state_review', 'the State is next');
select is((select concat_ws(' ', p.email, u.email, sm.phone, m.status, m.paid, m.type) from people p join auth.users u on u.id = p.auth_user_id join state_members sm on sm.person_id = p.id join memberships m on m.state_member_id = sm.id where p.family_name = 'Able' and p.given_name = 'Ann'), 'annu@test.example annu@test.example 0400 000 000 pending t senior', 'Ann has a record she can open, and a membership that waits');
select is((select string_agg(kind || ':' || given, ' ' order by kind) from consents c join people p on p.id = c.person_id where p.family_name = 'Able' and kind in ('policy','photos','marketing','club_rules')), 'club_rules:true marketing:false photos:true policy:true', 'with her answers');
select is((select count(*)::int from fees where line <> 'member_club' and club_id = pg_temp.t('join-a')), 0, 'the club owes the State nothing yet');
select pg_temp.login('annU'); select is(pg_temp.try(format('select withdraw_application(%L)', pg_temp.v('ann'))), 'This application can no longer be withdrawn. Contact the club', 'too late to withdraw');
insert into kv select 'annM', id from memberships;
select pg_temp.login('reg');
select decide_members(array[pg_temp.v('annM')], false, 'Check the address');
select pg_temp.login('annU'); select is(pg_temp.mine('ann', '{status}') || pg_temp.mine('ann', '{returned}'), 'state_reviewtrue', 'sent back to the club, and still with the State''s process');
select pg_temp.login('sec'); select update_member(pg_temp.v('annM'), '{"address":"2 Lake Rd"}');
select pg_temp.login('reg'); select decide_members(array[pg_temp.v('annM')], true);
select is((select concat_ws(' ', members, member_paid, owed_to_state, owed_to_arya) from fee_totals(pg_temp.t('nsw'), pg_temp.t('season')) where club = 'Join Club A'), '1 165.00 60.00 35.00', 'the club owes the State 60, of which 35 is for ARYA');
select pg_temp.login('admB'); select is((select count(*)::int from fee_totals(pg_temp.t('join-a'), pg_temp.t('season'))), 0, 'another club does not see that');
select pg_temp.logout();
select is(pg_temp.status('ann') || ' ' || pg_temp.mails('APP_APPROVED', 'ann'), 'approved annu@test.example', 'Ann is a member, and hears it');

-- ------------------------------------------------------------ someone who is already recorded, in a second club
insert into membership_settings (org_id, is_open, eft_name, eft_bsb, eft_account) values (pg_temp.t('join-b'), true, 'Join Club B', '111-111', '11111');
with x as (insert into membership_tiers (club_id, season_id, name, club_fee) values (pg_temp.t('join-b'), pg_temp.t('season'), 'Full', 40) returning id) insert into kv select 'fullB', id from x;
insert into people (id, given_name, family_name, dob, email, arya_no) values (pg_temp.t('kim'), 'Kim', 'Known', '1975-05-05', 'other@test.example', 'K1');
insert into state_members (person_id, state_id, parent_club_id, phone) values (pg_temp.t('kim'), pg_temp.t('nsw'), pg_temp.t('join-a'), '0499 999 999');
insert into memberships (state_member_id, state_id, club_id, season_id, status) select id, state_id, parent_club_id, pg_temp.t('season'), 'active' from state_members where person_id = pg_temp.t('kim');
select pg_temp.login('annU');
select is((join_info(pg_temp.t('join-b')) #>> '{mine,0,given_name}') || jsonb_array_length(join_info(pg_temp.t('join-b')) -> 'mine'), 'Ann1', 'a member''s own details are filled in');
select is(pg_temp.send('annB', 'join-b', pg_temp.app('fullB', jsonb_build_array('{"given_name":"Zed","family_name":"Zed"}'::jsonb || jsonb_build_object('person_id', join_info(pg_temp.t('join-b')) #>> '{mine,0,person_id}', 'phone', '0400 000 000', 'address', '1 Lake Rd')))), 'ok', 'and used, whatever is typed');
select is(pg_temp.mine('annB', '{people,0,given_name}') || ' ' || pg_temp.mine('annB', '{total}'), 'Ann 40.00', 'the State''s fee is not charged twice');
select is(pg_temp.send('steal', 'join-b', pg_temp.app('fullB', jsonb_build_array(jsonb_build_object('person_id', pg_temp.t('kim'))))), 'This is not your record', 'nobody applies with someone else''s record');
select pg_temp.login('kimU');
select is(pg_temp.send('kim', 'join-b', pg_temp.app('fullB', jsonb_build_array(pg_temp.who('Kim','Known','1975-05-05')))), 'ok', 'someone the Portal does not know by email applies');
select is(pg_temp.mine('kim', '{total}'), '100.00', 'and learns nothing about a record that may be theirs');
select pg_temp.login('admB');
select is(pg_temp.answer('annB', 'approve'), 'accepted', 'a member''s own record needs no matching');
select is(pg_temp.answer('kim', 'approve'), 'Say first whether Kim Known is already recorded', 'but the club has to settle a possible match');
select is(application_matches(pg_temp.v('kim')) -> (pg_temp.row('join-b', 'kim') #>> '{people,0,id}') -> 0, jsonb_build_object('person_id', pg_temp.t('kim'), 'name', 'Kim Known', 'arya_no', 'K1', 'why', 'name and date of birth', 'clubs', '["Join Club A"]'::jsonb), 'it sees the name, number and club only');
select is(pg_temp.answer('kim', 'approve', null, jsonb_build_object(pg_temp.row('join-b', 'kim') #>> '{people,0,id}', pg_temp.t('old'))), 'That person does not match these details', 'and cannot choose just anyone');
select is(pg_temp.answer('kim', 'approve', null, jsonb_build_object(pg_temp.row('join-b', 'kim') #>> '{people,0,id}', pg_temp.t('kim'))), 'accepted', 'it chooses the person');
select is(pg_temp.row('join-b', 'kim') ->> 'total', '40.00', 'and the State''s fee comes off');
select is(pg_temp.paid('kim'), '', 'paid');
select pg_temp.logout();
select is((select string_agg(p.given_name || sm.phone || o.slug || coalesce(p.auth_user_id::text, '-no sign-in'), ',') from people p join state_members sm on sm.person_id = p.id join orgs o on o.id = sm.parent_club_id where p.family_name = 'Known'), 'Kim0499 999 999join-a-no sign-in', 'one record, with its parent club and details as they were, and no sign-in attached');
select pg_temp.login('kimU'); select is(jsonb_array_length(my_record() -> 'records'), 0, 'so a wrong guess by the club opens nothing');

-- ------------------------------------------------------------ a family
select pg_temp.login('famU');
select is(pg_temp.send('fam', 'join-a', pg_temp.app('family', jsonb_build_array(pg_temp.who('Fi','Fam','1980-02-02')))), 'Add the other members of the family', 'a family has more than one person');
select is(pg_temp.send('fam', 'join-a', pg_temp.app('family', jsonb_build_array(pg_temp.who('Fi','Fam','1980-02-02'), pg_temp.who('Fi','Fam','1980-02-02')))), 'Fi is on the application twice', 'each once');
select is(pg_temp.send('fam', 'join-a', pg_temp.app('family', jsonb_build_array(pg_temp.who('Fi','Fam','1980-02-02'), '{"given_name":"Jo","family_name":"Fam","dob":"1981-02-02","email":"jo@test.example"}'::jsonb, jsonb_build_object('given_name','Lil','family_name','Fam','dob',current_date - 3000,'email','lil@test.example'), jsonb_build_object('given_name','Max','family_name','Fam','dob',current_date - 2000)))), 'ok', 'a family of four applies');
select is(pg_temp.mine('fam', '{total}'), '320.00', 'one club fee and four State fees');
select is(pg_temp.mine('fam', '{people,2,guardian_name}') || coalesce(pg_temp.mine('fam', '{people,2,email}'), ' none'), 'Fi Fam none', 'the first adult is the children''s parent, and a child has no email');
select pg_temp.login('adm');
select is(pg_temp.settings('join-a', '{"approvals_needed":1}'), '', 'back to one approval');
select is(pg_temp.try(format('select remove_applicant(%L, ''Not at this address'')', pg_temp.row('join-a', 'fam') #>> '{people,3,id}')), '', 'the club takes one person off');
select is(pg_temp.answer('fam', 'approve'), 'accepted', 'and approves the rest');
select is(pg_temp.row('join-a', 'fam') ->> 'total', '270.00', 'for a lower total');
select is(pg_temp.paid('fam'), '', 'one payment covers the family');
select pg_temp.logout();
select is((select string_agg(p.given_name || ':' || coalesce(sm.guardian_email, '-') || ':' || coalesce(p.email, '-') || ':' || (p.auth_user_id is not null), ' ' order by p.given_name) from people p join state_members sm on sm.person_id = p.id where p.family_name = 'Fam'), 'Fi:-:famu@test.example:true Jo:-:jo@test.example:false Lil:famu@test.example:-:false', 'each has a record, and the parent speaks for the child');
select is((select string_agg(p.given_name || ':' || c.given_by, ' ' order by p.given_name) from consents c join people p on p.id = c.person_id where p.family_name = 'Fam' and c.kind = 'photos'), 'Fi:self Lil:guardian', 'one adult does not choose photos for another');
select pg_temp.login('reg');
select is(decide_members(array(select m.id from memberships m join state_members sm on sm.id = m.state_member_id join people p on p.id = sm.person_id where p.family_name = 'Fam' and p.given_name <> 'Jo'), true) ->> 'decided', '2', 'the State approves two');
select pg_temp.logout(); select is(pg_temp.status('fam'), 'state_review', 'and the application waits for the third');
select pg_temp.login('sec'); select end_membership((select m.id from memberships m join state_members sm on sm.id = m.state_member_id join people p on p.id = sm.person_id where p.given_name = 'Jo' and p.family_name = 'Fam'), true);
select pg_temp.logout(); select is(pg_temp.status('fam'), 'approved', 'or for the club to end it');

-- ------------------------------------------------------------ two records of one person
insert into people (id, given_name, family_name) values (pg_temp.t('old'), 'Kim', 'Known');
insert into state_members (person_id, state_id, parent_club_id) values (pg_temp.t('old'), pg_temp.t('nsw'), pg_temp.t('join-b'));
update memberships set status = 'lapsed' where club_id = pg_temp.t('join-b') and state_member_id = (select id from state_members where person_id = pg_temp.t('kim'));
insert into orgs (type, name, slug, state_id, status) values ('club','Join Club C','join-c',pg_temp.t('nsw'),'active');
insert into memberships (state_member_id, state_id, club_id, season_id, status) select id, state_id, (select id from orgs where slug = 'join-c'), pg_temp.t('season'), 'active' from state_members where person_id = pg_temp.t('old');
create function pg_temp.kims() returns int language sql as $$ select count(*)::int from fees f join memberships m on m.id = f.membership_id join state_members sm on sm.id = m.state_member_id join people p on p.id = sm.person_id where p.family_name = 'Known' and f.line = 'club_state' and f.cancelled_at is null $$;
select is(pg_temp.kims(), 2, 'two records are charged twice');
select pg_temp.login('reg'); select merge_people(pg_temp.t('kim'), pg_temp.t('old')); select pg_temp.logout();
select is(pg_temp.kims(), 1, 'and once after the State merges them');

-- ------------------------------------------------------------ declined, withdrawn, and unpaid
select pg_temp.login('oldU');
select is(pg_temp.send('old', 'join-a', pg_temp.app('full', jsonb_build_array(pg_temp.who('Old','Mate','1950-01-01')))), 'ok', 'an applicant');
select pg_temp.login('sec'); select is(pg_temp.answer('old', 'decline', 'Not this year'), 'told', 'is declined');
select pg_temp.login('oldU');
select is(pg_temp.send('old2', 'join-a', pg_temp.app('full', jsonb_build_array(pg_temp.who('Old','Mate','1950-01-01')))), 'ok', 'and applies again');
select pg_temp.login('sec');
select is(pg_temp.row('join-a', 'old2') #>> '{before,0,note}', 'Not this year', 'the club sees the earlier answer');
select is(pg_temp.answer('old2', 'approve'), 'accepted', 'and says yes');
select pg_temp.logout();
update applications set due_on = current_date + 16, approved_at = now() - interval '14 days' where id = pg_temp.v('old2'); select app.run_application_jobs(); select app.run_application_jobs();
select is(pg_temp.mails('APP_PAYMENT_REMINDER', 'old2'), 'oldu@test.example', 'one reminder after 14 days');
update applications set due_on = current_date where id = pg_temp.v('old2'); select app.run_application_jobs();
select is(pg_temp.mails('APP_PAYMENT_REMINDER', 'old2') || ' ' || pg_temp.status('old2'), 'oldu@test.example oldu@test.example awaiting_payment', 'another after 25, and the last day still counts');
update applications set due_on = current_date - 1 where id = pg_temp.v('old2'); select app.run_application_jobs();
select is(pg_temp.status('old2') || ' ' || pg_temp.mails('APP_EXPIRED', 'old2') || ' ' || (select count(*) from fees where application_id = pg_temp.v('old2') and cancelled_at is null), 'expired oldu@test.example 0', 'then it ends, with nothing owed');
select pg_temp.login('oldU');
select is(pg_temp.send('old3', 'join-a', pg_temp.app('full', jsonb_build_array(pg_temp.who('Old','Mate','1950-01-01')))), 'ok', 'they try once more');
select is(pg_temp.try(format('select withdraw_application(%L)', pg_temp.v('old3'))), '', 'and withdraw');
select is(pg_temp.send('old4', 'join-a', pg_temp.app('full', '[{}]'), false), 'ok', 'a draft');
select is(pg_temp.try(format('select withdraw_application(%L)', pg_temp.v('old4'))), '', 'goes');
select pg_temp.logout();
select is(pg_temp.status('old3') || coalesce(pg_temp.status('old4'), ' gone'), 'withdrawn gone', 'a draft is deleted, and the rest is kept');
update applications set closed_at = now() - interval '8 years' where id = pg_temp.v('old'); select app.run_application_jobs();
select is(pg_temp.status('old'), null, 'for 7 years');

-- ------------------------------------------------------------ part of the season, and who approves
update state_fees set part_from = current_date where org_id = pg_temp.t('nsw') and season_id = pg_temp.t('season') and type = 'senior';
update membership_tiers set part_fee = 45, part_from = current_date where id = pg_temp.v('full');
select is((app.quote(pg_temp.v('full'), current_date, true) - 'part')::text || (app.quote(pg_temp.v('full'), current_date - 1, true) ->> 'club') || (app.quote(pg_temp.v('full'), current_date, false) ->> 'club'), '{"club": 45.00, "state": 30.00, "joining": 20.00}85.0085.00', 'a late joiner pays the part-season fees, and a renewal never does');
select pg_temp.login('adm');
select is((select string_agg(label || inform || approve, ' ') from application_roles(pg_temp.t('join-a'))), 'Club admintruetrue Membership secretarytruetrue Treasurerfalsefalse Race officerfalsefalse', 'who is told and who approves');
select set_application_role(role_id, true, true) from application_roles(pg_temp.t('join-a')) where label = 'Race officer';
select pg_temp.login('race'); select isnt(pg_temp.seen('join-a'), 0, 'a race officer who approves sees applications');
select pg_temp.login('sec'); select is(pg_temp.try(format('select set_application_role(%L, true, true)', gen_random_uuid())), 'A club admin chooses who approves', 'only an admin chooses');
select * from finish();
rollback;
