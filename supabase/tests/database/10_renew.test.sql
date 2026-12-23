-- Renewing: who can, what it costs, what the club and the State still check, the emails, and what happens after the last day.
begin;
create extension if not exists pgtap with schema extensions;
select no_plan();
create temp table t (k text primary key, id uuid default gen_random_uuid());
grant select on t to authenticated, anon;
create function pg_temp.t(text) returns uuid language sql as 'select id from pg_temp.t where k = $1';
insert into t (k) values ('sec'),('tre'),('race'),('secB'),('reg'),('annU'),('mumU'),('famU'),('strangerU'),('last'),('next'),('policy'),('full'),('conc'),('junior'),('family'),('life'),('fullB'),
  ('ann'),('bob'),('cy'),('kid'),('teen'),('fi'),('jo'),('lil'),('liv'),('paper'),('gone'),('wait');
insert into auth.users (id, instance_id, aud, role, email, email_confirmed_at) select id, '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', lower(k) || '@test.example', now() from t where k in ('sec','tre','race','secB','reg','annU','mumU','famU','strangerU');
insert into t select slug, id from orgs where type = 'state' and slug = 'nsw';
with x as (insert into orgs (type, name, slug, state_id, status) values ('club','Renew Club A','renew-a',pg_temp.t('nsw'),'active'), ('club','Renew Club B','renew-b',pg_temp.t('nsw'),'active'), ('club','Renew Club F','renew-f',pg_temp.t('nsw'),'active') returning id, slug) insert into t select slug, id from x;
insert into club_data_config (club_id, area, source) values (pg_temp.t('renew-f'), 'memberships', 'feed');
-- The new season starts in 10 days. Renewals opened 20 days ago and close 30 days into the season.
insert into seasons (id, org_id, label, start_date, end_date) values (pg_temp.t('last'), pg_temp.t('nsw'), '2090-91', current_date - 355, current_date + 9), (pg_temp.t('next'), pg_temp.t('nsw'), '2091-92', current_date + 10, current_date + 375);
insert into membership_dates (season_id, org_id, opens_on, lapses_on, pay_days) values (pg_temp.t('next'), pg_temp.t('nsw'), current_date - 20, current_date + 40, 21);
insert into seasons (org_id, label, start_date, end_date) values (pg_temp.t('nsw'), '1989-90', current_date - 1200, current_date - 900);
insert into user_roles (auth_user_id, org_id, role) values (pg_temp.t('sec'),pg_temp.t('renew-a'),'membership_secretary'), (pg_temp.t('tre'),pg_temp.t('renew-a'),'treasurer'), (pg_temp.t('race'),pg_temp.t('renew-a'),'race_officer'), (pg_temp.t('secB'),pg_temp.t('renew-b'),'membership_secretary'), (pg_temp.t('reg'),pg_temp.t('nsw'),'registrar');
insert into membership_settings (org_id, is_open, eft_name, eft_bsb, eft_account) values (pg_temp.t('renew-a'), false, 'Renew Club A', '123-456', '654321'), (pg_temp.t('renew-b'), false, 'Renew Club B', '111-111', '11111');
insert into state_fees (org_id, season_id, type, amount, arya_amount) values (pg_temp.t('nsw'), pg_temp.t('next'), 'senior', 60, 35), (pg_temp.t('nsw'), pg_temp.t('next'), 'social', 60, 35), (pg_temp.t('nsw'), pg_temp.t('next'), 'family', 50, 35), (pg_temp.t('nsw'), pg_temp.t('next'), 'junior', 0, 0), (pg_temp.t('nsw'), pg_temp.t('next'), 'life', 0, 0);
insert into membership_tiers (id, club_id, season_id, name, type, club_fee, joining_fee, sort) values (pg_temp.t('full'), pg_temp.t('renew-a'), pg_temp.t('next'), 'Full', 'senior', 85, 20, 1), (pg_temp.t('conc'), pg_temp.t('renew-a'), pg_temp.t('next'), 'Social', 'social', 60, 20, 2), (pg_temp.t('junior'), pg_temp.t('renew-a'), pg_temp.t('next'), 'Junior', 'junior', 10, 0, 3),
  (pg_temp.t('family'), pg_temp.t('renew-a'), pg_temp.t('next'), 'Family', 'family', 120, 0, 4), (pg_temp.t('life'), pg_temp.t('renew-a'), pg_temp.t('next'), 'Life', 'life', 0, 0, 5), (pg_temp.t('fullB'), pg_temp.t('renew-b'), pg_temp.t('next'), 'Full', 'senior', 40, 0, 1);
insert into people (id, given_name, family_name, dob, email, auth_user_id) values (pg_temp.t('ann'),'Ann','Renew','1980-01-01','annu@test.example',pg_temp.t('annU')), (pg_temp.t('bob'),'Bob','Renew','1950-01-01','bob@test.example',null), (pg_temp.t('cy'),'Cy','Renew','1951-01-01','cy@test.example',null),
  (pg_temp.t('kid'),'Kid','Renew',current_date - 3000,null,null), (pg_temp.t('teen'),'Teen','Renew',(current_date - interval '18 years')::date + 1,null,null), (pg_temp.t('fi'),'Fi','Fam','1980-02-02','famu@test.example',pg_temp.t('famU')), (pg_temp.t('jo'),'Jo','Fam','1981-02-02','jo@test.example',null), (pg_temp.t('lil'),'Lil','Fam',current_date - 3000,null,null),
  (pg_temp.t('liv'),'Liv','Life','1940-01-01','liv@test.example',null), (pg_temp.t('paper'),'Pat','Paper','1945-01-01',null,null), (pg_temp.t('gone'),'Gus','Gone','1945-01-01','gone@test.example',null), (pg_temp.t('wait'),'Wes','Wait','1945-01-01','wait@test.example',null);
insert into state_members (person_id, state_id, parent_club_id, guardian_email) select id, pg_temp.t('nsw'), pg_temp.t('renew-a'), case k when 'kid' then 'mumu@test.example' when 'teen' then 'mumu@test.example' when 'lil' then 'famu@test.example' end from t where k in ('ann','bob','cy','kid','teen','fi','jo','lil','liv','paper','gone','wait');
insert into memberships (state_member_id, state_id, club_id, season_id, type, status, ext_id) select sm.id, sm.state_id, sm.parent_club_id, pg_temp.t('last'), case when t.k in ('kid','teen') then 'junior' when t.k in ('fi','jo','lil') then 'family' when t.k = 'liv' then 'life' else 'senior' end, case t.k when 'gone' then 'lapsed' when 'wait' then 'pending' else 'active' end, case t.k when 'ann' then 'A-7' end from state_members sm join t on t.id = sm.person_id where sm.parent_club_id = pg_temp.t('renew-a');
insert into memberships (state_member_id, state_id, club_id, season_id, type, status) select id, state_id, pg_temp.t(c), pg_temp.t('last'), 'senior', 'active' from state_members, unnest(array['renew-b','renew-f']) c where person_id = pg_temp.t('ann');
-- Last season's family applied together, so Fi speaks for Jo about it.
with x as (insert into membership_tiers (club_id, season_id, name, type, club_fee) values (pg_temp.t('renew-a'), pg_temp.t('last'), 'Family', 'family', 100) returning id), a as (insert into applications (club_id, state_id, season_id, tier_id, auth_user_id, email, status, closed_at) select pg_temp.t('renew-a'), pg_temp.t('nsw'), pg_temp.t('last'), id, pg_temp.t('famU'), 'famu@test.example', 'approved', now() from x returning id)
insert into application_people (application_id, position, given_name, family_name, person_id) select a.id, n, k, 'Fam', pg_temp.t(k) from a, unnest(array['fi','jo','lil']) with ordinality u(k, n);
create function pg_temp.login(k text) returns void language plpgsql as $$
begin perform set_config('request.jwt.claims', json_build_object('sub', pg_temp.t(k), 'role', 'authenticated', 'aal', 'aal2')::text, true); perform set_config('role', 'authenticated', true); perform set_config('app.source', '', true); end $$;
create function pg_temp.logout() returns void language plpgsql as $$
begin perform set_config('role', 'postgres', true); perform set_config('request.jwt.claims', '{}', true); perform set_config('app.source', '', true); end $$;
create function pg_temp.try(q text) returns text language plpgsql as $$ declare v text; begin execute q into v; return coalesce(v, 'ok'); exception when others then return sqlerrm; end $$;
create function pg_temp.run(q text) returns text language plpgsql as $$ begin execute q; return 'ok'; exception when others then return sqlerrm; end $$;
create function pg_temp.renew(club text, tier text, who text[], a jsonb default '{"policy":true,"club_rules":true,"member_protection":true,"photos":true}') returns text language sql as $$ select pg_temp.try(format('select renew_membership(%L, %L, %L, %L)', pg_temp.t(club), pg_temp.t(tier), array(select pg_temp.t(x) from unnest(who) x), a)) $$;
create function pg_temp.club_renews(tier text, who text[], d date default current_date) returns text language sql as $$ select pg_temp.try(format('select renew_for_members(%L, %L, %L, %L)', pg_temp.t('renew-a'), pg_temp.t(tier), array(select pg_temp.t(x) from unnest(who) x), d)) $$;
create function pg_temp.offered() returns text language sql as $$ select string_agg((c ->> 'club') || ': ' || (select string_agg(p ->> 'name', ', ') from jsonb_array_elements(c -> 'people') p), '; ' order by c ->> 'club') from jsonb_array_elements(my_renewals()) c $$;
create function pg_temp.now(who text, club text default 'renew-a') returns text language sql as $$ select concat_ws(' ', m.type, m.status, m.paid, m.ext_id) from memberships m join state_members sm on sm.id = m.state_member_id where sm.person_id = pg_temp.t(who) and m.club_id = pg_temp.t(club) and m.season_id = pg_temp.t('next') $$;
create function pg_temp.app(who text, club text default 'renew-a') returns uuid language sql as $$ select a.id from applications a join application_people p on p.application_id = a.id where a.kind = 'renewal' and p.person_id = pg_temp.t(who) and a.club_id = pg_temp.t(club) order by a.created_at desc limit 1 $$;
create function pg_temp.mails(c text) returns text language sql as $$ select coalesce(string_agg(split_part(recipient, '@', 1), ' ' order by recipient), '') from email_outbox where code = c and org_id in (pg_temp.t('renew-a'), pg_temp.t('renew-b'), pg_temp.t('renew-f'), pg_temp.t('nsw')) $$;

-- ------------------------------------------------------------ who can renew
select pg_temp.login('annU');
select is(pg_temp.offered(), null, 'nothing to renew while member records are closed');
select pg_temp.logout();
update feature_flags set enabled = true where key = 'members';
update privacy_policies set status = 'draft', effective_from = null where org_id = pg_temp.t('nsw');
select is(app.renewal_season(pg_temp.t('renew-a')), null, 'nor without a privacy policy');
insert into privacy_policies (id, org_id, version, body_md, status, effective_from) values (pg_temp.t('policy'), pg_temp.t('nsw'), 'renew-test', 'Policy', 'published', current_date);
update membership_dates set opens_on = current_date + 1 where season_id = pg_temp.t('next');
select is(app.renewal_season(pg_temp.t('renew-a')), null, 'nor before the State''s opening date');
update membership_dates set opens_on = current_date - 20 where season_id = pg_temp.t('next');
select pg_temp.login('annU');
select is(pg_temp.offered(), 'Renew Club A: Ann Renew; Renew Club B: Ann Renew', 'a member can renew in each Portal club, though the club takes no new members');
select pg_temp.login('mumU'); select is(pg_temp.offered(), 'Renew Club A: Teen Renew, Kid Renew', 'a parent can renew their children');
select pg_temp.login('famU'); select is(pg_temp.offered(), 'Renew Club A: Fi Fam, Jo Fam, Lil Fam', 'and the family they applied with');
select pg_temp.logout(); update applications set season_id = (select id from seasons where org_id = pg_temp.t('nsw') and end_date < current_date - interval '6 months' order by end_date desc limit 1) where auth_user_id = pg_temp.t('famU');
select pg_temp.login('famU'); select is(pg_temp.offered(), 'Renew Club A: Fi Fam, Lil Fam', 'but not an adult from a family of seasons ago');
select pg_temp.logout(); update applications set season_id = pg_temp.t('last') where auth_user_id = pg_temp.t('famU');
select pg_temp.login('strangerU'); select is(pg_temp.offered(), null, 'someone else sees nothing'); select is(pg_temp.renew('renew-a', 'full', array['ann']), 'This is not your record', 'and renews nobody');
select is(pg_temp.try('select 1 from app.renewable(null, null)'), 'permission denied for function renewable', 'and has no way round it');

-- ------------------------------------------------------------ the same membership again
select pg_temp.login('annU');
select is(pg_temp.renew('renew-a', 'full', array['ann'], '{"policy":true}'), 'Agree to the privacy policy, the club''s rules and the member protection policy to renew', 'the declarations are agreed again each season');
select is(pg_temp.renew('renew-a', 'fullB', array['ann']), 'Choose a membership', 'with one of the club''s own memberships');
select is(pg_temp.renew('renew-a', 'full', array['ann','bob']), 'This is not your record', 'for one''s own people');
select is(pg_temp.renew('renew-a', 'junior', array['ann']), 'Ann is 18 before the season starts, so choose another membership', 'of the right age');
select is(pg_temp.renew('renew-f', 'full', array['ann']), 'Renewals are not open at this club', 'and not at a Feed club');
select is(pg_temp.renew('renew-a', 'full', array['ann']), 'awaiting_payment', 'the same membership needs nobody''s approval');
select is(pg_temp.renew('renew-a', 'full', array['ann']), 'Someone here was not a member last season, or has renewed already', 'once');
select is((select concat_ws(' ', x ->> 'kind', x ->> 'total', x #>> '{pay,account}', (x ->> 'due_on')::date - current_date) from jsonb_array_elements(my_applications()) x), 'renewal 145.00 654321 40', 'no joining fee, and until the last day to pay');
select is(pg_temp.try(format('select save_application(%L, %L, ''{}'', true)', (my_applications() -> 0 ->> 'id'), pg_temp.t('renew-a'))), 'This application can no longer be changed', 'the application form cannot change it');
select is(pg_temp.offered(), 'Renew Club B: Ann Renew', 'and it is no longer on offer');
select pg_temp.login('tre');
select is((select pg_temp.try(format('select mark_application_paid(%L, current_date)', x ->> 'id')) from jsonb_array_elements(application_list(pg_temp.t('renew-a'))) x where x ->> 'name' = 'Ann Renew'), '', 'the treasurer marks the payment');
select pg_temp.logout();
select is(pg_temp.now('ann'), 'senior active t A-7', 'and the membership is active, with the club''s number for them');
select is((select concat_ws(' ', status, closed_at is not null) from applications where id = pg_temp.app('ann')), 'approved t', 'nothing is left to do');
select is((select string_agg(line || ':' || amount, ' ' order by line) from fees where line <> 'member_club' and club_id = pg_temp.t('renew-a') and cancelled_at is null), 'club_state:60.00 state_arya:35.00', 'the club now owes the State');
select is(pg_temp.mails('RENEWAL_PAY') || '/' || pg_temp.mails('RENEWED') || '/' || pg_temp.mails('APP_PAID') || pg_temp.mails('APP_APPROVED'), 'annu/annu/', 'they hear how to pay, and that it is done');
select is((select string_agg(kind || ':' || given, ' ' order by kind) from consents where person_id = pg_temp.t('ann')), 'club_rules:true member_protection:true policy:true', 'the choices about photos and news stay as they were');
select pg_temp.login('annU');
select is(pg_temp.renew('renew-b', 'fullB', array['ann']), 'awaiting_payment', 'the second club');
select is((select x ->> 'total' from jsonb_array_elements(my_applications()) x where x ->> 'club' = 'Renew Club B'), '40.00', 'does not charge the State''s fee again');

-- ------------------------------------------------------------ a different membership
select pg_temp.login('mumU');
select is(pg_temp.renew('renew-a', 'junior', array['teen']), 'Teen is 18 before the season starts, so choose another membership', 'a junior who turns 18 needs another membership');
select is(pg_temp.renew('renew-a', 'full', array['teen']), 'submitted', 'which the club checks');
select is(pg_temp.renew('renew-a', 'junior', array['kid']), 'awaiting_payment', 'and the younger one renews as before');
select pg_temp.login('sec');
create temp table l as select application_list(pg_temp.t('renew-a')) as j;
select is((select pg_temp.try(format('select answer_application(%L, ''ask'', ''Why?'')', x ->> 'id')) from l, jsonb_array_elements(j) x where x ->> 'name' = 'Teen Renew'), 'A renewal has no form to change. Contact the member, then approve or decline', 'a renewal has no form to send back');
select is((select pg_temp.try(format('select answer_application(%L, ''approve'')', x ->> 'id')) from l, jsonb_array_elements(j) x where x ->> 'name' = 'Teen Renew'), 'accepted', 'the club approves');
select is((select pg_temp.try(format('select mark_application_paid(%L, current_date)', x ->> 'id')) from l, jsonb_array_elements(j) x where x ->> 'name' = 'Teen Renew'), '', 'marks the payment');
select pg_temp.logout();
select is(pg_temp.now('teen'), 'senior pending t', 'and the State approves');

-- ------------------------------------------------------------ a family
select pg_temp.login('famU');
select is(pg_temp.renew('renew-a', 'family', array['fi']), 'A family membership is for 2 to 8 people', 'a family is two or more');
select is(pg_temp.renew('renew-a', 'full', array['fi','jo']), 'Only a family membership has more than one person', 'and one membership');
select is(pg_temp.renew('renew-a', 'family', array['fi','jo','lil']), 'awaiting_payment', 'they renew together');
select is((select x ->> 'total' from jsonb_array_elements(my_applications()) x where x ->> 'kind' = 'renewal'), '270.00', 'for one club fee and a State fee each');
select is(pg_temp.try(format('select withdraw_application(%L)', (select x ->> 'id' from jsonb_array_elements(my_applications()) x where x ->> 'kind' = 'renewal'))), '', 'change their mind');
select is(pg_temp.offered(), 'Renew Club A: Fi Fam, Jo Fam, Lil Fam', 'and can start again');

-- ------------------------------------------------------------ the club renews for its members
select pg_temp.login('race'); select is(renewal_list(pg_temp.t('renew-a')), null, 'a race officer does not see the list'); select is(pg_temp.club_renews('full', array['paper']), 'Your role cannot renew members', 'and renews nobody');
select pg_temp.login('secB'); select is(renewal_list(pg_temp.t('renew-a')), null, 'nor does another club'); select is(pg_temp.club_renews('full', array['paper']), 'Your role cannot renew members', 'which renews nobody here');
select pg_temp.login('sec');
select is((select concat_ws(' ', j ->> 'season', j ->> 'renewed', (select string_agg(x ->> 'name', ', ') from jsonb_array_elements(j -> 'left') x)) from (select renewal_list(pg_temp.t('renew-a')) j) z), '2091-92 2 Fi Fam, Jo Fam, Lil Fam, Liv Life, Pat Paper, Bob Renew, Cy Renew', 'the secretary sees who has not renewed');
select is((select string_agg(x ->> 'name', ', ') from jsonb_array_elements(renewal_list(pg_temp.t('renew-a')) -> 'left') x where not (x ->> 'told')::boolean), 'Pat Paper', 'and who gets no email');
select is(pg_temp.club_renews('full', array['paper'], current_date - 400), 'Check the date of the payment', 'the payment needs a date');
select is(pg_temp.club_renews('full', array['paper']), 'approved', 'a member who paid without signing in is renewed');
select is(pg_temp.club_renews('conc', array['cy']), 'state_review', 'a different membership still goes to the State');
select is(pg_temp.club_renews('full', array['gone']), 'Someone here was not a member last season, or has renewed already', 'someone who left is not renewed');
select pg_temp.logout();
select is(pg_temp.now('paper') || ', ' || pg_temp.now('cy'), 'senior active t, social pending t', 'as recorded');
select is((select count(*)::int from consents where person_id = pg_temp.t('paper')), 0, 'and the club does not agree to anything for them');

-- ------------------------------------------------------------ emails
delete from email_outbox where code like 'RENEWAL%';
select app.run_renewal_jobs(); select app.run_renewal_jobs();
select is(pg_temp.mails('RENEWAL_OPEN'), 'bob famu jo', 'everyone who has not renewed is told once, one email for each address');
select is(pg_temp.now('liv') || ' ' || pg_temp.mails('RENEWED'), 'life active t annu liv', 'a life member with nothing to pay is renewed');
update seasons set end_date = current_date + 6 where id = pg_temp.t('last'); update seasons set start_date = current_date + 7 where id = pg_temp.t('next'); update membership_dates set lapses_on = current_date + 7 where season_id = pg_temp.t('next');
select app.run_renewal_jobs(); select app.run_renewal_jobs();
select is(pg_temp.mails('RENEWAL_REMINDER'), 'bob famu jo', 'a reminder in the last week');
update membership_dates set lapses_on = current_date + 40 where season_id = pg_temp.t('next');
update applications set due_on = current_date + 5, approved_at = now() - interval '30 days' where id = pg_temp.app('kid'); select app.run_application_jobs();
select is(pg_temp.mails('RENEWAL_PAY_REMINDER') || pg_temp.mails('APP_PAYMENT_REMINDER'), 'mumu', 'and one to the parent who has not paid yet');
select is(pg_temp.mails('RENEWAL_SETUP'), '', 'a club that is ready hears nothing');
update membership_tiers set active = false where id = pg_temp.t('fullB'); select app.run_renewal_jobs(); select app.run_renewal_jobs();
select is(pg_temp.mails('RENEWAL_SETUP'), 'secb', 'a club without prices is told once');
update membership_tiers set active = true where id = pg_temp.t('fullB');

-- ------------------------------------------------------------ after the last day: the new season has begun
update seasons set start_date = current_date - 400, end_date = current_date - 36 where id = pg_temp.t('last'); update seasons set start_date = current_date - 35 where id = pg_temp.t('next');
update membership_dates set opens_on = current_date - 60, lapses_on = current_date where season_id = pg_temp.t('next');
select is(app.covered_until(pg_temp.t('last')), current_date, 'last season''s membership counts until the last day to renew');
select app.run_renewal_jobs(); select is(pg_temp.now('bob'), null, 'nobody lapses on the last day');
update membership_dates set lapses_on = current_date - 1 where season_id = pg_temp.t('next'); update applications set due_on = current_date - 1 where id = pg_temp.app('kid'); update membership_tiers set created_at = now() - interval '50 days' where club_id = pg_temp.t('renew-a');
select app.run_application_jobs(); select app.run_renewal_jobs(); select app.run_renewal_jobs();
select is(pg_temp.now('bob') || ', ' || pg_temp.now('kid') || ', ' || pg_temp.now('fi'), 'senior lapsed f, junior lapsed f, family lapsed f', 'the day after, everyone who has not paid lapses');
select is(pg_temp.now('teen') || ', ' || pg_temp.now('ann'), 'senior pending t, senior active t A-7', 'and nobody who has paid');
select is(pg_temp.mails('RENEWAL_LAPSED') || pg_temp.mails('APP_EXPIRED'), 'bob famu jo mumu', 'each address hears it once');
select is((select string_agg(m.status, ' ') from memberships m join state_members sm on sm.id = m.state_member_id where sm.person_id = pg_temp.t('bob') and m.season_id = pg_temp.t('last')), 'active', 'last season''s record stays as it was');
select is(pg_temp.now('ann', 'renew-b'), null, 'a club that set up its prices late has nobody lapse');
select is((select sum(amount)::int from fees where club_id = pg_temp.t('renew-a') and line = 'club_state' and cancelled_at is null), 120, 'the club owes the State for those it renewed');
select pg_temp.login('annU'); select is(pg_temp.offered(), null, 'and renewals are closed');
select * from finish();
rollback;
