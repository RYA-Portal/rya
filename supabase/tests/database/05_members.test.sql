-- Adding members, matching, the State's decision, and consent. Who can see them is in 01_access_rules.
begin;
create extension if not exists pgtap with schema extensions;
select no_plan();
create temp table t (k text primary key, id uuid default gen_random_uuid());
create temp table kv (k text primary key, v jsonb);
grant select on t to authenticated; grant select, insert on kv to authenticated;
create function pg_temp.t(text) returns uuid language sql as 'select id from pg_temp.t where k = $1';
create function pg_temp.v(text) returns jsonb language sql as 'select v from pg_temp.kv where k = $1';
insert into t (k) values ('secA'),('secB'),('reg'),('regW'),('self'),('season'),('next'),('seasonW');
insert into auth.users (id, instance_id, aud, role, email, email_confirmed_at) select id, '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', lower(k) || '@test.example', now() from t where k not like '%s%eason%' and k <> 'next';
insert into t select slug, id from orgs where type = 'state' and slug in ('nsw','wa');
with x as (insert into orgs (type, name, slug, state_id, status) values ('club','Mem Club A','mem-a',pg_temp.t('nsw'),'active'), ('club','Mem Club B','mem-b',pg_temp.t('nsw'),'active'), ('club','Mem Club W','mem-w',pg_temp.t('wa'),'active') returning id, slug) insert into t select slug, id from x;
insert into seasons (id, org_id, label, start_date, end_date) values (pg_temp.t('season'), pg_temp.t('nsw'), '2090-91', current_date - 30, current_date + 300), (pg_temp.t('next'), pg_temp.t('nsw'), '2091-92', current_date + 301, current_date + 660), (pg_temp.t('seasonW'), pg_temp.t('wa'), '2090-91', current_date - 30, current_date + 300);
insert into user_roles (auth_user_id, org_id, role) values (pg_temp.t('secA'), pg_temp.t('mem-a'), 'membership_secretary'), (pg_temp.t('secB'), pg_temp.t('mem-b'), 'membership_secretary'), (pg_temp.t('reg'), pg_temp.t('nsw'), 'registrar'), (pg_temp.t('regW'), pg_temp.t('wa'), 'registrar');
create function pg_temp.login(k text) returns void language plpgsql as $$
begin
  perform set_config('request.jwt.claims', json_build_object('sub', pg_temp.t(k), 'role', 'authenticated', 'aal', 'aal2')::text, true);
  perform set_config('role', 'authenticated', true);
end $$;
create function pg_temp.logout() returns void language plpgsql as $$
begin perform set_config('role', 'postgres', true); perform set_config('request.jwt.claims', '{}', true); end $$;
-- Adds a member and gives back the answer, or the error message.
create function pg_temp.add(p_club text, p_member jsonb, p_person uuid default null, p_new boolean default false, p_season text default 'season') returns jsonb language plpgsql as $$
begin return add_member(pg_temp.t(p_club), pg_temp.t(p_season), p_member, p_person, p_new);
exception when others then return jsonb_build_object('status', sqlstate, 'message', sqlerrm); end $$;
create function pg_temp.change(p_id jsonb, p_member jsonb) returns text language plpgsql as $$
begin perform update_member((p_id ->> 'membership_id')::uuid, p_member); return 'ok';
exception when others then return sqlstate; end $$;

-- ------------------------------------------------------------ closed until a system admin opens the State
select pg_temp.login('secA');
select is(pg_temp.add('mem-a', '{"given_name":"Ada","family_name":"Able"}') ->> 'message', 'Member records are not open in this State yet', 'no member goes in while the State is closed');
select pg_temp.logout();
update feature_flags set enabled = true where key = 'members' and scope_org_id = pg_temp.t('nsw');

-- ------------------------------------------------------------ adding
select pg_temp.login('secA');
insert into kv values ('ada', pg_temp.add('mem-a', '{"given_name":" Ada ","family_name":"Able","dob":"1970-01-01","email":"Family@Test.example","arya_no":"au123","phone":"0400 000 001","ext_id":"A-1"}'));
select is(pg_temp.v('ada') ->> 'status', 'added', 'membership secretary adds a member');
select is((select given_name || '|' || email || '|' || arya_no from people where family_name = 'Able'), 'Ada|family@test.example|AU123', 'names are trimmed, and email and ARYA number tidied');
select is((select status from memberships where id = (pg_temp.v('ada') ->> 'membership_id')::uuid), 'pending', 'and the membership waits for the State');
select is(pg_temp.add('mem-b', '{"given_name":"Eve","family_name":"Else"}') ->> 'status', '42501', 'not to another club');
select is(pg_temp.add('mem-a', '{"given_name":"Eve","family_name":"Else"}', p_season => 'seasonW') ->> 'status', '22023', 'nor to another State''s season');
select is(pg_temp.add('mem-a', '{"given_name":"Eve"}') ->> 'status', '22023', 'a family name is needed');
select is(pg_temp.add('mem-a', '{"given_name":"Eve","family_name":"Else","email":"not an email"}') ->> 'status', '23514', 'and an email must look like one');
select is(pg_temp.add('mem-a', '{"given_name":"Ada","family_name":"Able","arya_no":"AU123"}') ->> 'message', 'This person is already on the club''s list for the season', 'the same person is not added twice');

-- ------------------------------------------------------------ matching
insert into kv values ('kid', pg_temp.add('mem-a', jsonb_build_object('given_name','Kit','family_name','Able','dob',current_date - 4000,'email','family@test.example')));
select is(pg_temp.v('kid') ->> 'status', 'possible', 'a shared family email is only a suggestion');
select is(pg_temp.v('kid') #>> '{matches,0,name}', 'Ada Able', 'which names the person');
select is((select array_agg(k order by k) from jsonb_object_keys(pg_temp.v('kid') #> '{matches,0}') k), array['arya_no','clubs','name','person_id','why'], 'and shows no contact details or date of birth');
insert into kv values ('kit', pg_temp.add('mem-a', jsonb_build_object('given_name','Kit','family_name','Able','dob',current_date - 4000,'email','family@test.example','type','junior'), null, true));
select is(pg_temp.v('kit') ->> 'status', 'added', 'the club says it is someone new');
select is(pg_temp.add('mem-a', '{"given_name":"Kit","family_name":"Able"}') #>> '{matches,0,why}', 'name, in this club', 'a name alone is suggested inside the club');
select pg_temp.logout();
select is((select count(*)::int from people where family_name = 'Able'), 2, 'so there are two people');
select is((select count(*)::int from sensitive_read_log where user_id = pg_temp.t('secA') and org_id = pg_temp.t('mem-a')), 2, 'each match shown is logged');

select pg_temp.login('secB');
select is(pg_temp.add('mem-b', '{"given_name":"Ada","family_name":"Wrong","arya_no":"AU123"}') ->> 'status', '22023', 'an ARYA number with another family name is stopped');
insert into kv values ('ada2', pg_temp.add('mem-b', '{"given_name":"Ada","family_name":"able","arya_no":"au123","phone":"0499 999 999"}'));
select is(pg_temp.v('ada2') ->> 'status', 'added', 'an ARYA number links by itself');
select is((select details_hidden from club_members(pg_temp.t('mem-b'), pg_temp.t('season')) where name = 'Ada Able'), true, 'the second club sees no contact details yet');
select is(pg_temp.change(pg_temp.v('ada2'), '{"phone":"0499 999 999"}'), '42501', 'the second club cannot change them');
select is(pg_temp.change(pg_temp.v('ada2'), '{"ext_id":"B-7"}'), 'ok', 'but it can change its own membership details');
select is(pg_temp.change(pg_temp.v('ada'), '{"ext_id":"X"}'), '42501', 'and not the first club''s');
select is(pg_temp.add('mem-b', '{"given_name":"Kit","family_name":"Able"}') ->> 'status', 'added', 'a name alone tells a club nothing about another club''s members');
select pg_temp.logout();
select is((select count(*)::int || ' ' || min(phone) from state_members sm join people p on p.id = sm.person_id where p.arya_no = 'AU123'), '1 0400 000 001', 'one record in the State, with the parent club''s phone number');
select throws_ok(format('insert into people (given_name, family_name, arya_no) values (%L, %L, %L)', 'Not', 'Ada', 'AU123'), '23505', null, 'an ARYA number belongs to one person');
select pg_temp.login('secB');
select is(pg_temp.add('mem-b', '{"given_name":"Guess","family_name":"Work"}', (pg_temp.v('kid') #>> '{matches,0,person_id}')::uuid) ->> 'status', '22023', 'a person who does not match the details cannot be linked');
select pg_temp.logout();

-- ------------------------------------------------------------ the State decides
create function pg_temp.decide(p_yes boolean, p_note text, variadic p_k text[]) returns jsonb language plpgsql as $$
begin return decide_members(array(select (pg_temp.v(k) ->> 'membership_id')::uuid from unnest(p_k) k), p_yes, p_note);
exception when others then return to_jsonb(sqlstate); end $$;
select pg_temp.login('secA');
select is(pg_temp.decide(true, null, 'ada'), '"42501"', 'a club cannot approve its own member');
select pg_temp.logout();
select pg_temp.login('regW');
select is(pg_temp.decide(true, null, 'ada'), '"42501"', 'nor can another State');
select pg_temp.logout();
select pg_temp.login('reg');
insert into kv values ('d1', pg_temp.decide(true, null, 'ada', 'ada2', 'kit'));
select is((pg_temp.v('d1') ->> 'decided')::int, 2, 'the registrar approves many at once');
select is(pg_temp.v('d1') #>> '{skipped,0,reason}', 'A junior needs a parent or guardian''s name and email', 'and a junior with no guardian waits');
select is(pg_temp.decide(false, ' ', 'kit'), '"22023"', 'sending one back needs a reason');
select is(pg_temp.decide(false, 'Add a guardian', 'kit') ->> 'decided', '1', 'the registrar sends it back');
select pg_temp.logout();
select isnt((select confirmed_at from people where arya_no = 'AU123'), null, 'approval confirms a person who has an ARYA number');
select pg_temp.login('secB');
select is((select phone from club_members(pg_temp.t('mem-b'), pg_temp.t('season')) where arya_no = 'AU123'), '0400 000 001', 'after approval the second club sees the contact details');
select pg_temp.logout();
select pg_temp.login('secA');
select is((select comment from approvals where entity_id = (pg_temp.v('kit') ->> 'membership_id')::uuid), 'Add a guardian', 'the club reads the reason');
select is(pg_temp.change(pg_temp.v('kit'), '{"guardian_name":"Ada Able","guardian_email":"family@test.example"}'), 'ok', 'fixes it');
select is((select status from memberships where id = (pg_temp.v('kit') ->> 'membership_id')::uuid), 'pending', 'and it goes back to the State');
select is(pg_temp.change(pg_temp.v('ada'), '{"dob":"1971-01-01"}'), '42501', 'the club cannot change who a confirmed person is');
select is(pg_temp.change(pg_temp.v('ada'), '{"phone":"0400 111 111","given_name":"Ada"}'), 'ok', 'but still changes their phone number');
select is(pg_temp.change(pg_temp.v('ada'), '{"phone":""}'), 'ok', 'or clears it');
select pg_temp.logout();
select pg_temp.login('reg');
select is(pg_temp.decide(true, null, 'kit') ->> 'decided', '1', 'the junior is approved');
select is(pg_temp.change(pg_temp.v('kit'), '{"arya_no":"AU123"}'), '22023', 'the State cannot give two people one ARYA number');
select is(pg_temp.change(pg_temp.v('kit'), '{"arya_no":"AU124"}'), 'ok', 'the State types in an ARYA number');
select pg_temp.logout();
select isnt((select confirmed_at from people where arya_no = 'AU124'), null, 'which confirms the person');
select ok((select old ->> 'phone' = '0400 000 001' and state_id = pg_temp.t('nsw') from audit_log where table_name = 'state_members' and action = 'update' and new ->> 'phone' = '0400 111 111'), 'the change log keeps the old phone number, for the State');

-- ------------------------------------------------------------ renewal, and a club whose own system keeps its members
select pg_temp.login('secA');
select is(pg_temp.add('mem-a', '{"given_name":"Ada","family_name":"Able","arya_no":"AU123"}', p_season => 'next') ->> 'status', 'added', 'the same person joins the next season');
select pg_temp.logout();
select is((select count(*)::int from people where arya_no = 'AU123'), 1, 'on the same record');
insert into club_data_config (club_id, area, source) values (pg_temp.t('mem-a'), 'memberships', 'feed');
select pg_temp.login('secA');
select is(pg_temp.add('mem-a', '{"given_name":"New","family_name":"Person"}') ->> 'status', '42501', 'a Feed club does not add members in the Portal');
select is(pg_temp.change(pg_temp.v('ada'), '{"phone":"0400 222 222"}'), '42501', 'or change them');
select pg_temp.logout();
select pg_temp.login('reg');
select is(pg_temp.change(pg_temp.v('kit'), '{"arya_no":"AU125"}'), 'ok', 'the State still sets their ARYA number');
select is(pg_temp.change(pg_temp.v('kit'), '{"phone":"0400 222 222"}'), '42501', 'but not their contact details');
select pg_temp.logout();

-- ------------------------------------------------------------ consent
create function pg_temp.agree(p_k text, p_kind text, p_given boolean, p_by text default 'self') returns text language plpgsql as $$
begin perform record_consent((select state_member_id from memberships where id = (pg_temp.v(p_k) ->> 'membership_id')::uuid), p_kind, p_given, p_by); return 'ok';
exception when others then return sqlstate; end $$;
update privacy_policies set status = 'draft' where org_id = pg_temp.t('nsw');
select pg_temp.login('secA');
select is(pg_temp.agree('ada', 'policy', true), '22023', 'no consent without a published policy');
select pg_temp.logout();
insert into privacy_policies (org_id, version, body_md, status, effective_from) values (pg_temp.t('nsw'), 'm1', 'Members', 'published', current_date);
select pg_temp.login('secA');
select is(pg_temp.agree('ada', 'photos', true), 'ok', 'the parent club records an answer');
select is(pg_temp.agree('kit', 'photos', true), '22023', 'someone under 18 cannot answer for themselves');
select is(pg_temp.agree('kit', 'photos', true, 'guardian'), 'ok', 'a guardian can');
select is(pg_temp.agree('ada', 'medical', true), '23514', 'health details are not collected');
select pg_temp.logout();
select pg_temp.login('secB');
select is(pg_temp.agree('ada2', 'photos', false), '42501', 'another club cannot');
select pg_temp.logout();
update people set auth_user_id = pg_temp.t('self') where arya_no = 'AU123';
select pg_temp.login('self');
select lives_ok(format('select record_consent(%L, %L, false)', (select id from state_members), 'photos'), 'the member changes their own answer');
select is((select string_agg(given::text, ' ' order by id) from consents where kind = 'photos'), 'true false', 'and both answers are kept');
select throws_ok(format('select update_member(%L, %L)', (select id from memberships limit 1), '{"type":"life"}'), '42501', null, 'a member cannot change their own membership');
select pg_temp.logout();

select * from finish();
rollback;
