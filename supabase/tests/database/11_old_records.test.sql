-- The email about a boat without a hull number, and the removal of old records.
begin;
create extension if not exists pgtap with schema extensions;
select no_plan();
create temp table t (k text primary key, id uuid default gen_random_uuid());
create function pg_temp.t(text) returns uuid language sql as 'select id from pg_temp.t where k = $1';
insert into t (k) values ('bea'),('kid'),('feeder'),('ex'),('old'),('recent'),('import'),('never'),('now'),('long'),('b1'),('b2'),('b3'),('b4'),('b5'),('b6'),('exU'),('tOld'),('tNew'),('tOpen');
insert into t select slug, id from orgs where type = 'state' and slug = 'nsw';
with x as (insert into orgs (type, name, slug, state_id, status) values ('club','Old Club A','old-a',pg_temp.t('nsw'),'active'), ('club','Old Club F','old-f',pg_temp.t('nsw'),'active') returning id, slug) insert into t select slug, id from x;
insert into club_data_config (club_id, area, source) values (pg_temp.t('old-f'), 'boats', 'feed'), (pg_temp.t('old-f'), 'memberships', 'feed');
update t set id = (select id from seasons where org_id = pg_temp.t('nsw') and current_date between start_date and end_date) where k = 'now';
insert into seasons (id, org_id, label, start_date, end_date) values (pg_temp.t('long'), pg_temp.t('nsw'), '1990-91', current_date - 3000, current_date - 2700), (gen_random_uuid(), pg_temp.t('nsw'), '1991-92', current_date - 2500, current_date - 2200);

-- ------------------------------------------------------------ boats
insert into people (id, given_name, family_name, dob, email) values (pg_temp.t('bea'),'Bea','Boat','1980-01-01','bea@test.example'), (pg_temp.t('kid'),'Kit','Boat',current_date - 3000,null), (pg_temp.t('feeder'),'Fee','Der','1980-01-01','fee@test.example'), (pg_temp.t('ex'),'Ex','Boat','1980-01-01','ex@test.example');
insert into state_members (person_id, state_id, parent_club_id, guardian_email) select id, pg_temp.t('nsw'), pg_temp.t(case k when 'feeder' then 'old-f' else 'old-a' end), case k when 'kid' then 'mum@test.example' end from t where k in ('bea','kid','feeder','ex');
insert into memberships (state_member_id, state_id, club_id, season_id, status) select sm.id, state_id, parent_club_id, pg_temp.t('now'), case when t.k = 'ex' then 'lapsed' else 'active' end from state_members sm join t on t.id = sm.person_id where t.k in ('bea','kid','feeder','ex');
insert into boats (id, class_id, hrn, name) select t.id, c.id, case k when 'b2' then 'OLDTEST2' end, case k when 'b1' then 'Swift' end from t, classes c where c.code = 'IOM' and k in ('b1','b2','b3','b4','b5','b6');
insert into boat_owners (boat_id, person_id, club_id, status) select pg_temp.t(b), pg_temp.t(p), pg_temp.t(c), 'current' from (values ('b1','bea','old-a'),('b2','bea','old-a'),('b3','bea','old-a'),('b4','kid','old-a'),('b5','feeder','old-f'),('b6','ex','old-a')) v(b, p, c);
insert into club_boats (club_id, state_id, boat_id, created_at) select pg_temp.t(c), pg_temp.t('nsw'), pg_temp.t(b), now() - d from (values ('b1','old-a', interval '9 days'),('b2','old-a', interval '9 days'),('b3','old-a', interval '2 days'),('b4','old-a', interval '9 days'),('b5','old-f', interval '9 days'),('b6','old-a', interval '9 days')) v(b, c, d);
select app.run_boat_emails();
select is((select count(*)::int from email_outbox where code = 'BOAT_UNREGISTERED'), 0, 'nothing goes out while the State is closed');
update feature_flags set enabled = true where key = 'members';
select app.run_boat_emails(); select app.run_boat_emails();
select is((select string_agg(recipient, ' ' order by recipient) from email_outbox where code = 'BOAT_UNREGISTERED' and org_id in (pg_temp.t('old-a'), pg_temp.t('old-f'))), 'bea@test.example mum@test.example', 'each owner, or a junior''s parent, hears once a season, and only from a club that keeps its boats in the Portal');
select matches((select body from email_outbox where code = 'BOAT_UNREGISTERED' and recipient = 'bea@test.example'), 'have none: [^,]+ \(Swift\)\. Open ', 'about boats without a number that the club added a week ago');

-- ------------------------------------------------------------ people
insert into auth.users (id, instance_id, aud, role, email, email_confirmed_at) values (pg_temp.t('exU'), '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'exu@test.example', now());
insert into people (id, given_name, family_name, dob, email, arya_no, auth_user_id, created_at) values (pg_temp.t('old'),'Olga','Ancient','1940-01-01','olga@test.example','OLG1',pg_temp.t('exU'),now() - interval '9 years'), (pg_temp.t('recent'),'Rex','Recent','1940-01-01','rex@test.example',null,null,now() - interval '9 years'),
  (pg_temp.t('import'),'Ima','Port','1940-01-01','ima@test.example',null,null,now()), (pg_temp.t('never'),'Neve','Never','1940-01-01','neve@test.example',null,null,now() - interval '8 years');
insert into state_members (person_id, state_id, parent_club_id, phone, address, guardian_name) select id, pg_temp.t('nsw'), pg_temp.t('old-a'), '0400 000 000', '1 Lake Rd', 'Someone' from t where k in ('old','recent','import');
insert into memberships (state_member_id, state_id, club_id, season_id, status, ext_id) select sm.id, state_id, parent_club_id, pg_temp.t('long'), 'active', t.k from state_members sm join t on t.id = sm.person_id where t.k in ('old','recent','import');
insert into memberships (state_member_id, state_id, club_id, season_id, status) select sm.id, sm.state_id, sm.parent_club_id, s.id, 'lapsed' from state_members sm, seasons s where sm.person_id = pg_temp.t('recent') and s.org_id = sm.state_id and s.label = '1991-92';
update people set email = 'olga2@test.example' where id = pg_temp.t('old');
insert into change_requests (state_member_id, org_id, kind, changes, status) select id, parent_club_id, 'details', '{"phone":"0411 111 111"}', 'refused' from state_members where person_id = pg_temp.t('old');
insert into audit_log (table_name, row_id, action, at) values ('orgs', 'old-test', 'update', now() - interval '8 years'), ('orgs', 'new-test', 'update', now() - interval '6 years');
insert into tickets (id, ref, org_id, raised_by_email, category, subject, status, assigned_org_id, created_at, updated_at) select pg_temp.t(k), k, pg_temp.t('old-a'), 'x@test.example', 'other', 'Help', st, pg_temp.t('nsw'), now() - interval '5 years', now() - ago from (values ('tOld','closed',interval '4 years'),('tNew','closed',interval '2 years'),('tOpen','open',interval '4 years')) v(k, st, ago);
insert into ticket_messages (ticket_id, author_label, body) values (pg_temp.t('tOld'), 'x', 'Help');
create temp table done as select app.remove_old_records() as v;
select is((select string_agg(given_name, ' ' order by given_name) from people where family_name in ('Ancient','Recent','Port','Never','Boat','Der')), 'Bea Ex Fee Ima Kit Rex', 'someone goes 7 years after their last membership, or after they were recorded, and an old list that was just added stays');
select is((select concat_ws('|', given_name, family_name, dob, email, arya_no, auth_user_id) from people where id = pg_temp.t('old')), 'Former|member ' || left(pg_temp.t('old')::text, 8), 'nothing says who they were');
select is((select concat_ws('|', sm.phone, sm.address, sm.guardian_name, m.ext_id, m.status) from state_members sm join memberships m on m.state_member_id = sm.id where sm.person_id = pg_temp.t('old')), 'active', 'their membership still counts');
select is((select count(*)::int from audit_log where old::text || coalesce(new::text, '') ~ 'olga|Olga' or new::text ~ 'olga|Olga|Lake Rd.*Someone' and row_id in (select id::text from state_members where person_id = pg_temp.t('old'))), 0, 'the change log does not remember them');
select isnt((select count(*)::int from audit_log where row_id = pg_temp.t('old')::text), 0, 'only that something changed');
select is((select count(*)::int from change_requests r join state_members sm on sm.id = r.state_member_id where sm.person_id = pg_temp.t('old')), 0, 'nor do their change requests');
select is((select string_agg(row_id, ' ') from audit_log where row_id in ('old-test','new-test')), 'new-test', 'the change log is kept for 7 years');
select is((select string_agg(ref, ' ' order by ref) from tickets where org_id = pg_temp.t('old-a')), 'tNew tOpen', 'a closed request for help for 3, and an open one stays');
select is((select concat_ws(' ', v ->> 'people', v ->> 'tickets') from done), '2 1', 'the job says what it did');
select is((select message from fault_log where code = 'OLD_RECORDS_REMOVED' order by last_seen desc limit 1), 'Old records removed: 1 audit log, 2 people, 1 tickets', 'in the fault log');
select is(app.remove_old_records(), '{}', 'and has nothing left to do');
select set_config('role', 'authenticated', true);
select throws_ok('select app.remove_old_records()', '42501', null, 'nobody runs it by hand');
select * from finish();
rollback;
