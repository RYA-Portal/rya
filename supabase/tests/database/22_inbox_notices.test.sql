-- The inbox and notices: who sees which message, who may write to whom, and the limits.
begin;
create extension if not exists pgtap with schema extensions;
select no_plan();
create temp table t (k text primary key, id uuid default gen_random_uuid());
grant select on t to authenticated, anon;
create function pg_temp.t(text) returns uuid language sql as 'select id from pg_temp.t where k = $1';
insert into t (k) values ('adm'),('adm2'),('sec'),('admB'),('sadm'),('reg'),('mem'),('sys'),('sadmW');
insert into auth.users (id, instance_id, aud, role, email, email_confirmed_at) select id, '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', lower(k) || '@test.example', now() from t;
insert into t select slug, id from orgs where type in ('state','national') and slug in ('nsw','wa','arya');
delete from memberships; delete from email_outbox;
with x as (insert into orgs (type, name, slug, state_id, parent_id, status) values ('club','Note Club A','note-a',pg_temp.t('nsw'),pg_temp.t('nsw'),'active'), ('club','Note Club B','note-b',pg_temp.t('nsw'),pg_temp.t('nsw'),'active'),
  ('club','Note Club W','note-w',pg_temp.t('wa'),pg_temp.t('wa'),'active'), ('class','Note Class','note-class',null,pg_temp.t('arya'),'active') returning id, slug) insert into t select slug, id from x;
insert into user_roles (auth_user_id, org_id, role) values (pg_temp.t('adm'),pg_temp.t('note-a'),'club_admin'), (pg_temp.t('sec'),pg_temp.t('note-a'),'membership_secretary'), (pg_temp.t('admB'),pg_temp.t('note-b'),'club_admin'),
  (pg_temp.t('sadm'),pg_temp.t('nsw'),'state_admin'), (pg_temp.t('sadmW'),pg_temp.t('wa'),'state_admin'), (pg_temp.t('reg'),pg_temp.t('note-class'),'class_registrar'), (pg_temp.t('sys'),pg_temp.t('arya'),'system_admin');
update classes set org_id = pg_temp.t('note-class') where code = 'IOM';
delete from feature_flags where key = 'members'; insert into feature_flags (key, scope_org_id, enabled) values ('members', pg_temp.t('nsw'), true), ('members', pg_temp.t('wa'), true);
insert into seasons (org_id, label, start_date, end_date) select id, '2098', current_date - 30, current_date + 300 from t where k in ('nsw','wa');
-- person, club, State, kind, status, email, guardian
create function pg_temp.member(k text, c text, s text, ty text, st text, mail text, dob date default '1970-01-01', guardian text default null) returns void language plpgsql as $$
declare p uuid; sm uuid; begin
  insert into people (given_name, family_name, dob, email) values (k, 'Note', dob, mail) returning id into p; insert into pg_temp.t values ('p-' || k, p);
  insert into state_members (person_id, state_id, parent_club_id, guardian_email) values (p, pg_temp.t(s), pg_temp.t(c), guardian) returning id into sm;
  insert into memberships (state_member_id, state_id, club_id, season_id, type, status) values (sm, pg_temp.t(s), pg_temp.t(c), (select id from seasons where org_id = pg_temp.t(s) and label = '2098'), ty, st); end $$;
select pg_temp.member('ann','note-a','nsw','senior','active','ann@test.example'); select pg_temp.member('bob','note-a','nsw','social','active','bob@test.example');
select pg_temp.member('kid','note-a','nsw','junior','active','kid@test.example', current_date - 4000, 'mum@test.example'); select pg_temp.member('late','note-a','nsw','senior','lapsed','late@test.example');
select pg_temp.member('new','note-a','nsw','senior','pending','new@test.example'); select pg_temp.member('cat','note-b','nsw','senior','active','cat@test.example'); select pg_temp.member('wes','note-w','wa','senior','active','wes@test.example');
select pg_temp.member('fam','note-a','nsw','family','active','ann@test.example');
insert into boats (class_id, hrn) select id, 'NOTE1' from classes where code = 'IOM'; insert into boats (class_id, hrn) select id, 'NOTE2' from classes where code = 'IOM';
insert into boat_owners (boat_id, person_id, club_id, status) select b.id, pg_temp.t('p-ann'), pg_temp.t('note-a'), 'current' from boats b where hrn = 'NOTE1';
insert into boat_owners (boat_id, person_id, club_id, status) select b.id, pg_temp.t('p-wes'), pg_temp.t('note-w'), 'current' from boats b where hrn = 'NOTE2';
create function pg_temp.login(k text) returns void language plpgsql as $$
begin perform set_config('request.jwt.claims', json_build_object('sub', pg_temp.t(k), 'role', 'authenticated', 'aal', 'aal2')::text, true); perform set_config('role', 'authenticated', true); end $$;
create function pg_temp.logout() returns void language plpgsql as $$ begin perform set_config('role', 'postgres', true); perform set_config('request.jwt.claims', '{}', true); end $$;
create function pg_temp.try(q text) returns text language plpgsql as $$ declare v text; begin execute q into v; return coalesce(v, 'ok'); exception when others then return sqlerrm; end $$;
create function pg_temp.n(o text, a text, ty text[] default '{}', c text default null) returns text language sql as $$ select pg_temp.try(format('select notice_count(%L, %L, %L, %L)', pg_temp.t(o), a, ty, (select id from classes where code = c))) $$;
create function pg_temp.send(o text, a text, s text default 'Hi', b text default 'Text') returns text language sql as $$ select pg_temp.try(format('select send_notice(%L, %L, ''{}'', null, %L, %L)', pg_temp.t(o), a, s, b)) $$;
create function pg_temp.got(s text) returns text language sql as $$ select string_agg(recipient, ' ' order by recipient) from email_outbox where code = 'NOTICE' and subject = s $$;

-- ------------------------------------------------------------ who may write to whom
select pg_temp.login('adm');
select is(pg_temp.n('note-a', 'members'), '3', 'a club writes to its approved members, a junior through a parent, and one address once');
select is(pg_temp.n('note-a', 'members', '{social}'), '1', 'or to one kind of membership');
select is(pg_temp.n('note-a', 'members', '{}', 'IOM'), '1', 'or to the owners of a class');
select is(pg_temp.n('note-a', 'clubs'), 'Choose who gets the notice', 'a club does not write to other clubs');
select is(pg_temp.n('note-b', 'members'), 'Only an admin can send a notice', 'nor for another club');
select is(pg_temp.n('nsw', 'members'), 'Only an admin can send a notice', 'nor for the State');
select pg_temp.login('sec'); select is(pg_temp.send('note-a', 'members'), 'Only an admin can send a notice', 'a membership secretary does not send notices');
select pg_temp.login('sys'); select is(pg_temp.send('note-a', 'members'), 'Only an admin can send a notice', 'nor does a system admin, for a club');
select pg_temp.login('sadm'); select is(pg_temp.n('nsw', 'members'), '4', 'a State writes to the members of its clubs, not another State''s');
select is(pg_temp.n('note-a', 'members'), 'Only an admin can send a notice', 'but not in the name of a club');
select isnt(pg_temp.n('nsw', 'clubs'), '0', 'and to its clubs');
select pg_temp.login('reg'); select is(pg_temp.n('note-class', 'owners'), '2', 'a class association writes to the owners of its boats in every State');
select pg_temp.logout(); update feature_flags set enabled = false where key = 'members' and scope_org_id = pg_temp.t('wa');
select pg_temp.login('reg'); select is(pg_temp.n('note-class', 'owners'), '1', 'only where member records are open');
select is(pg_temp.try('select 1 from notices'), 'permission denied for table notices', 'nobody reads the table directly');
select is(pg_temp.try('select * from app.notice_people(null, null, null, null)'), 'permission denied for function notice_people', 'or the addresses');

-- ------------------------------------------------------------ sending
select pg_temp.login('adm');
select is(pg_temp.send('note-a', 'members', ' '), 'Enter a subject and a text', 'a notice needs words');
select is(pg_temp.send('note-a', 'members', 'First', 'Race on {{subject}}'), '{"count": 3, "status": "sent"}', 'it goes out at once');
select is(pg_temp.try('select count(*) from email_outbox where code = ''NOTICE'''), '0', 'the club does not see the addresses in its Email log');
select is((select x ->> 'gone' || ' ' || (x ->> 'recipients') || ' ' || (x ->> 'mine') from jsonb_array_elements(notice_list(pg_temp.t('note-a'))) x), '3 3 true', 'only how many');
select pg_temp.logout(); select is(pg_temp.got('First'), 'ann@test.example bob@test.example mum@test.example', 'to the right people');
insert into email_suppressions (email, reason, org_id) values ('bob@test.example', 'unsubscribed', pg_temp.t('note-a'));
select pg_temp.login('adm'); select is(pg_temp.send('note-a', 'members', 'Second'), '{"count": 2, "status": "sent"}', 'someone who stopped notices gets none');
select is(pg_temp.send('note-a', 'members', 'Third'), 'You can send two notices in 7 days. Wait, or put it all in the next one', 'two in 7 days');
select pg_temp.login('admB'); select is(notice_list(pg_temp.t('note-a')), '[]', 'another club does not see them');

-- ------------------------------------------------------------ a large one
select pg_temp.logout(); update notices set created_at = now() - interval '8 days';
do $$ begin for i in 1..501 loop perform pg_temp.member('x' || i, 'note-b', 'nsw', 'senior', 'active', 'x' || i || '@test.example'); end loop; end $$;
select pg_temp.login('admB'); select is(pg_temp.send('note-b', 'members', 'Big'), 'A notice to more than 500 people needs a second admin to agree. Add one in Access first', 'a large one needs a second admin');
select pg_temp.logout(); insert into user_roles (auth_user_id, org_id, role) values (pg_temp.t('adm2'),pg_temp.t('note-b'),'club_admin');
select pg_temp.login('admB'); select is(pg_temp.send('note-b', 'members', 'Big'), '{"count": 502, "status": "waiting"}', 'who is asked');
select is((select count(*)::int from notices_to_decide()), 0, 'the writer has nothing to decide');
select is(pg_temp.try(format('select decide_notice(%L, true)', (select x ->> 'id' from jsonb_array_elements(notice_list(pg_temp.t('note-b'))) x))), 'Someone else has to agree to your notice', 'and cannot agree to it');
select pg_temp.login('adm2'); select is((select org_id from notices_to_decide()), pg_temp.t('note-b'), 'the second admin sees it');
select is((select path from my_inbox()), '/org/' || pg_temp.t('note-b') || '/notices', 'also in the inbox');
select is(pg_temp.try(format('select decide_notice(%L, true)', (select x ->> 'id' from jsonb_array_elements(notice_list(pg_temp.t('note-b'))) x))), '502', 'agrees, and it goes out');
select is(pg_temp.try(format('select decide_notice(%L, false)', (select x ->> 'id' from jsonb_array_elements(notice_list(pg_temp.t('note-b'))) x))), 'This notice is already decided', 'once');
select pg_temp.login('adm'); select is(pg_temp.try(format('select decide_notice(%L, true)', gen_random_uuid())), 'Only an admin can decide this', 'nobody decides another club''s');

-- ------------------------------------------------------------ the daily limit
select pg_temp.logout(); delete from email_outbox where code <> 'NOTICE';
update app_settings set value = '"send"' where key = 'email_mode'; update feature_flags set enabled = true where key = 'email'; update app_settings set value = '"p@test.example"' where key = 'email_from'; update app_settings set value = '"https://x.example/"' where key = 'site_url'; update app_settings set value = '2' where key = 'notices_a_day';
update email_outbox set status = 'pending'; update email_outbox set status = 'sent', sent_at = now() where id in (select id from email_outbox limit 2);
select app.queue_email('ROLE_GRANTED', pg_temp.t('note-a'), 'adm@test.example', '{}', 'test', null);
select is((select string_agg(x ->> 'to', ' ') from jsonb_array_elements(svc_email_claim(5)) x), 'adm@test.example', 'past the daily number, notices wait and other emails go');
select is((select count(*)::int from email_outbox where code = 'NOTICE' and status = 'pending' and next_attempt_at <= now()), 0, 'for an hour');

-- ------------------------------------------------------------ the inbox
delete from email_outbox;
select app.queue_email('ROLE_GRANTED', pg_temp.t('note-a'), 'MEM@test.example', '{}', 'test', null, 'one'); select app.queue_email('NOTICE', pg_temp.t('note-a'), 'mem@test.example', '{"subject":"Race","body":"Sat"}', 'notice', null, 'two');
select app.queue_email('ROLE_GRANTED', pg_temp.t('note-a'), 'adm@test.example', '{}', 'test', null, 'three');
select pg_temp.login('mem');
select is((select count(*)::int || ' ' || my_unread() from my_inbox()), '2 2', 'a person sees the emails to their address');
select mark_inbox((select array_agg(id) from my_inbox() where subject = 'Race'), 'read'); select is(my_unread(), 1, 'reads one');
select mark_inbox((select array_agg(id) from my_inbox() where subject = 'Race'), 'archive'); select is((select count(*)::int from my_inbox()) || ' ' || (select subject from my_inbox(true)), '1 Race', 'puts it away');
select mark_inbox((select array_agg(id) from my_inbox(true)), 'restore'); select is((select count(*)::int from my_inbox()), 2, 'and takes it back');
select mark_inbox(null, 'read'); select is(my_unread(), 0, 'and marks all as read');
select pg_temp.logout(); insert into t select 'other', id from email_outbox where recipient = 'adm@test.example';
select pg_temp.login('mem'); select mark_inbox(array[pg_temp.t('other')], 'read');
select is(pg_temp.try('select 1 from inbox_state'), 'permission denied for table inbox_state', 'nobody reads the table directly');
select pg_temp.logout(); select is((select count(*)::int from inbox_state where email_id = pg_temp.t('other')), 0, 'and nobody marks someone else''s message');
insert into email_suppressions (email, reason, org_id, created_at) values ('mem@test.example', 'unsubscribed', pg_temp.t('note-a'), now() - interval '1 hour');
select pg_temp.login('mem'); select is((select count(*)::int from my_inbox()), 1, 'a notice someone stopped is not in the inbox');
select pg_temp.logout(); update auth.users set email_confirmed_at = null where id = pg_temp.t('mem');
select pg_temp.login('mem'); select is((select count(*)::int from my_inbox()), 0, 'an address that is not confirmed shows nothing');
select * from finish();
rollback;
