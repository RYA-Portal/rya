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
select is((select status from memberships where id = (pg_temp.v('ada') ->> 'membership_id')::uuid), 'active', 'and the membership is active at once');
select is(pg_temp.add('mem-b', '{"given_name":"Eve","family_name":"Else"}') ->> 'status', '42501', 'not to another club');
select is(pg_temp.add('mem-a', '{"given_name":"Eve","family_name":"Else"}', p_season => 'seasonW') ->> 'status', '22023', 'nor to another State''s season');
select is(pg_temp.add('mem-a', '{"given_name":"Eve"}') ->> 'status', '22023', 'a family name is needed');
select is(pg_temp.add('mem-a', '{"given_name":"Eve","family_name":"Else","email":"not an email"}') ->> 'status', '23514', 'and an email must look like one');
select is(pg_temp.add('mem-a', '{"given_name":"Ada","family_name":"Able","arya_no":"AU123"}') ->> 'message', 'This person is already on the club''s list for the season', 'the same person is not added twice');

-- ------------------------------------------------------------ matching
insert into kv values ('kid', pg_temp.add('mem-a', jsonb_build_object('given_name','Kit','family_name','Able','dob',current_date - 4000,'email','family@test.example')));
select is(pg_temp.v('kid') ->> 'status', 'possible', 'a shared family email is only a suggestion');
select is(pg_temp.v('kid') #>> '{matches,0,name}', 'Ada Able', 'which names the person');
select is((select array_agg(k order by k) from jsonb_object_keys(pg_temp.v('kid') #> '{matches,0}') k), array['arya_no','clubs','dob','email','name','person_id','phone','state_no','why'], 'with the details the State has, so the club can tell');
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
select is((select details_hidden from club_members(pg_temp.t('mem-b'), pg_temp.t('season')) where name = 'Ada Able'), false, 'the second club sees the contact details at once');
select is(pg_temp.change(pg_temp.v('ada2'), '{"phone":"0499 999 999"}'), '42501', 'the second club cannot change them');
select is(pg_temp.change(pg_temp.v('ada2'), '{"ext_id":"B-7"}'), 'ok', 'but it can change its own membership details');
select is(pg_temp.change(pg_temp.v('ada'), '{"ext_id":"X"}'), '42501', 'and not the first club''s');
insert into kv values ('same', pg_temp.add('mem-b', '{"given_name":"Kit","family_name":"Able"}'));
select is((pg_temp.v('same') ->> 'status') || ' ' || (select string_agg(k, ' ' order by k) from jsonb_object_keys(pg_temp.v('same') #> '{matches,0}') k), 'possible arya_no clubs name person_id state_no why', 'the same name in another club is a question, without contact details');
select is(pg_temp.add('mem-b', '{"given_name":"Kit","family_name":"Able"}', null, true) ->> 'status', 'added', 'and the club says it is someone else');
select pg_temp.logout();
select is((select count(*)::int || ' ' || min(phone) from state_members sm join people p on p.id = sm.person_id where p.arya_no = 'AU123'), '1 0400 000 001', 'one record in the State, with the parent club''s phone number');
select throws_ok(format('insert into people (given_name, family_name, arya_no) values (%L, %L, %L)', 'Not', 'Ada', 'AU123'), '23505', null, 'an ARYA number belongs to one person');
select pg_temp.login('secB');
select is(pg_temp.add('mem-b', '{"given_name":"Guess","family_name":"Work"}', (pg_temp.v('kid') #>> '{matches,0,person_id}')::uuid) ->> 'status', '22023', 'a person who does not match the details cannot be linked');
select pg_temp.logout();

-- ------------------------------------------------------------ good standing: the one reason to reject
create function pg_temp.sm(k text) returns uuid language sql security definer as $$ select state_member_id from public.memberships where id = (pg_temp.v(k) ->> 'membership_id')::uuid $$;
create function pg_temp.st(k text) returns text language sql security definer as $$ select status from public.memberships where id = (pg_temp.v(k) ->> 'membership_id')::uuid $$;
create function pg_temp.mark(k text, p_with text default 'state', p_note text default 'Fees unpaid') returns text language plpgsql as $$
begin perform set_standing(pg_temp.sm(k), p_with, p_note); return 'ok'; exception when others then return sqlerrm; end $$;
create function pg_temp.clear(k text) returns text language plpgsql as $$ begin perform end_standing(pg_temp.sm(k)); return 'ok'; exception when others then return sqlerrm; end $$;
select is(pg_temp.st('kit'), 'active', 'a junior with no guardian on record is accepted too. The list shows what is missing');
select pg_temp.login('secA');
select is(pg_temp.mark('ada'), 'Only the State can say this', 'a club cannot reject a member');
select pg_temp.logout();
select pg_temp.login('regW');
select is(pg_temp.mark('ada'), 'Only the State can say this', 'nor can another State');
select pg_temp.logout();
select pg_temp.login('reg');
select is(pg_temp.mark('ada', 'state', ' '), 'Say why, so the club knows', 'the State says why');
select is(pg_temp.mark('ada', 'club'), 'Choose who the person is not in good standing with', 'and with whom');
select is(pg_temp.mark('ada'), 'ok', 'the registrar marks a person');
select is(pg_temp.mark('ada', 'arya'), 'This person is already marked', 'once');
select pg_temp.logout();
select is(pg_temp.st('ada') || ' ' || pg_temp.st('ada2') || ' ' || pg_temp.st('kit'), 'returned returned active', 'their memberships in every club are rejected, and nobody else''s');
select pg_temp.login('secA');
select is((select comment from approvals where entity_id = (pg_temp.v('ada') ->> 'membership_id')::uuid), 'Not in good standing with New South Wales: Fees unpaid', 'the club reads the reason');
select is((select phone from club_members(pg_temp.t('mem-a'), pg_temp.t('season')) where arya_no = 'AU123'), '0400 000 001', 'and the parent club keeps seeing its member');
select is(pg_temp.change(pg_temp.v('ada'), '{"phone":"0400 111 111"}') || ' ' || pg_temp.st('ada'), 'ok returned', 'a change by the club does not bring the membership back');
select end_membership((pg_temp.v('ada') ->> 'membership_id')::uuid, true); select end_membership((pg_temp.v('ada') ->> 'membership_id')::uuid, false);
select is(pg_temp.st('ada'), 'returned', 'nor does ending it and taking it back');
insert into kv values ('ada3', pg_temp.add('mem-a', '{"given_name":"Ada","family_name":"Able","arya_no":"AU123"}', p_season => 'next'));
select is(pg_temp.st('ada3'), 'returned', 'nor another season');
select is((select count(*)::int from member_standing), 0, 'a club does not read the State''s notes');
select pg_temp.logout();
select pg_temp.login('reg');
select is((select count(*)::int from member_standing), 1, 'the State does');
select is((select x ->> 'standing_ours' from jsonb_array_elements(state_member_list(pg_temp.t('nsw'), pg_temp.t('season'))) x where x ->> 'arya_no' = 'AU123'), 'true', 'and sees it in its list');
select pg_temp.logout();
-- The same person joins a club in another State.
update feature_flags set enabled = true where key = 'members' and scope_org_id = pg_temp.t('wa');
insert into kv values ('wst', svc_feed_memberships(pg_temp.t('mem-w'), '[{"ext_id":"W9","season":"2090-91","given_name":"Ada","family_name":"Able","arya_no":"AU123"}]'));
select is((select m.status || ' ' || a.comment from memberships m join approvals a on a.entity_id = m.id where m.ext_id = 'W9'), 'returned Not in good standing with New South Wales', 'a club in another State cannot take them either, and does not read why');
select pg_temp.login('regW');
select is((select count(*)::int from member_standing), 0, 'the other State does not read the note');
select pg_temp.logout();
delete from approvals where entity_id = (select id from memberships where ext_id = 'W9'); delete from memberships where ext_id = 'W9'; delete from state_members where state_id = pg_temp.t('wa');
update feature_flags set enabled = false where key = 'members' and scope_org_id = pg_temp.t('wa');
select pg_temp.login('reg');
select is(pg_temp.clear('ada'), 'ok', 'the State puts it right');
select pg_temp.logout();
select is(pg_temp.st('ada') || ' ' || pg_temp.st('ada2') || ' ' || pg_temp.st('ada3'), 'active active active', 'and every membership is back');
select is((select count(*)::int from member_standing where ended_at is not null and ended_by = pg_temp.t('reg')), 1, 'the history stays');
delete from approvals where entity_id = (pg_temp.v('ada3') ->> 'membership_id')::uuid; delete from memberships where id = (pg_temp.v('ada3') ->> 'membership_id')::uuid;
update people set confirmed_at = now() where arya_no = 'AU123';
select pg_temp.login('secA');
select is(pg_temp.change(pg_temp.v('kit'), '{"guardian_name":"Ada Able","guardian_email":"family@test.example"}'), 'ok', 'the club adds a junior''s guardian');
select is(pg_temp.change(pg_temp.v('ada'), '{"dob":"1971-01-01"}'), '42501', 'the club cannot change who a confirmed person is');
select is(pg_temp.change(pg_temp.v('ada'), '{"phone":""}'), 'ok', 'but still clears their phone number');
select pg_temp.logout();
select pg_temp.login('reg');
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

-- ------------------------------------------------------------ Feed
create function pg_temp.feed(variadic p_rows jsonb[]) returns jsonb language sql as $$ select svc_feed_memberships(pg_temp.t('mem-b'), to_jsonb(p_rows)) $$;
create function pg_temp.first(jsonb, text) returns text language sql as $$ select $1 #>> array['results','0',$2] $$;
select is(svc_feed_memberships(pg_temp.t('mem-w'), '[]') ->> 'error', 'MEMBERS_CLOSED', 'the Feed is refused while a State is closed');
insert into kv values ('f1', pg_temp.feed('{"ext_id":"1","season":"2090-91","given_name":"Fay","family_name":"Feed","email":"Fay@Test.example","phone":"0400 000 009","paid":true}',
  '{"given_name":"No","family_name":"Number"}', '{"ext_id":"2","given_name":"One"}', '{"ext_id":"3","season":"1999-00","given_name":"Old","family_name":"Season"}',
  '{"ext_id":"4","season":"2090-91","given_name":"Bad","family_name":"Email","email":"nope"}', '{"ext_id":"5","season":"2090-91","given_name":"Bad","family_name":"Date","dob":"31/12/1970x"}',
  '{"ext_id":"6","season":"2090-91","given_name":"Wrong","family_name":"Name","arya_no":"AU123"}', '{"ext_id":"7","season":"2090-91","given_name":"Bad","family_name":"Type","type":"king"}'));
select is(pg_temp.v('f1') -> 'summary', '{"created":1,"updated":0,"unchanged":0,"rejected":7}'::jsonb, 'a good row goes in and bad rows come back');
select is((select jsonb_agg(x -> 'code') from jsonb_array_elements(pg_temp.v('f1') -> 'results') x where x ->> 'status' = 'rejected'), '["EXT_ID_MISSING","MISSING_FIELD","UNKNOWN_SEASON","INVALID_FIELD","INVALID_FORMAT","ARYA_NO_MISMATCH","INVALID_FIELD"]'::jsonb, 'each with its own code');
select is((select count(*)::int from people where family_name in ('Email','Type','Date')), 0, 'a rejected row leaves nothing behind');
select is(pg_temp.first(pg_temp.v('f1'), 'membership_status'), 'active', 'the new member is active');
select is(pg_temp.first(pg_temp.feed('{"ext_id":"1","season":"2090-91","given_name":"Fay","family_name":"Feed","email":"fay@test.example","phone":"0400 000 009","paid":true}'), 'status'), 'unchanged', 'the same row again changes nothing');
select is(pg_temp.first(pg_temp.feed('{"ext_id":"1","season":"2090-91","given_name":"Fay","family_name":"Fixed","paid":true}'), 'status'), 'updated', 'a changed row updates');
select is((select family_name || ' ' || email || ' ' || phone from people p join state_members sm on sm.person_id = p.id where given_name = 'Fay'), 'Fixed fay@test.example 0400 000 009', 'and a field that is left out stays');
select is(pg_temp.first(pg_temp.feed('{"ext_id":"1","season":"2091-92","given_name":"Fay","family_name":"Fixed"}'), 'status'), 'created', 'the same club number next season');
select is((select count(*)::int from people where given_name = 'Fay'), 1, 'is the same person');
-- Linking to another club's member must not show or change their details before the State has checked.
update memberships set status = 'lapsed' where ext_id = 'B-7';
delete from memberships where ext_id = 'B-7';
insert into kv values ('f2', pg_temp.feed('{"ext_id":"8","season":"2090-91","given_name":"Ada","family_name":"Able","arya_no":"AU123","phone":"0499 000 000","email":"evil@test.example"}'));
select is(pg_temp.first(pg_temp.v('f2'), 'status'), 'created', 'the Feed links an ARYA number');
select is((select phone from state_members sm join people p on p.id = sm.person_id where arya_no = 'AU123'), null, 'and does not change the parent club''s phone number');
select is((select email from people where arya_no = 'AU123'), 'family@test.example', 'or email');
select pg_temp.feed('{"ext_id":"8","season":"2090-91","deleted":true}');
select pg_temp.login('secB');
select is((select concat(email, dob, details_hidden) from club_members(pg_temp.t('mem-b'), pg_temp.t('season')) where arya_no = 'AU123'), 't', 'an ended membership shows no details of another club''s member');
select pg_temp.logout();
-- Another State's member.
update feature_flags set enabled = true where key = 'members' and scope_org_id = pg_temp.t('wa');
insert into kv values ('w', svc_feed_memberships(pg_temp.t('mem-w'), '[{"ext_id":"W1","season":"2090-91","given_name":"Ada","family_name":"Able","arya_no":"AU123","phone":"0411 000 000","email":"evil@test.example"}]'));
select is((select count(*)::int || ' ' || min(p.email) from people p join state_members sm on sm.person_id = p.id where arya_no = 'AU123'), '2 family@test.example', 'a second State gets its own record, and the email stays');
select is((select phone from state_members where state_id = pg_temp.t('wa')), '0411 000 000', 'with its own phone number');
-- Rejected, and the State's changes hold.
select pg_temp.login('reg');
select set_standing((select state_member_id from memberships where ext_id = '1' and season_id = pg_temp.t('season')), 'arya', 'See ARYA');
select pg_temp.logout();
select is((select x ->> 'membership_status' || ': ' || (x ->> 'note') from jsonb_array_elements(svc_feed_status(pg_temp.t('mem-b'), '2020-01-01', true) -> 'memberships') x where x ->> 'ext_id' = '1' and x ->> 'season' = '2090-91'), 'returned: Not in good standing with ARYA: See ARYA', 'status tells the club''s system why');
select is(svc_feed_status(pg_temp.t('mem-b'), '2020-01-01') ? 'memberships', false, 'but only for a key that may send members');
select is(pg_temp.first(pg_temp.feed('{"ext_id":"1","season":"2090-91","given_name":"Fay","family_name":"Fixed","paid":true,"dob":"1980-02-03"}'), 'membership_status'), 'returned', 'sending it again does not bring it back');
insert into club_data_config (club_id, area, source) values (pg_temp.t('mem-b'), 'memberships', 'feed');
select pg_temp.login('reg');
select update_member((select id from memberships where ext_id = '1' and season_id = pg_temp.t('season')), '{"family_name":"Corrected"}');
select pg_temp.logout();
select is(pg_temp.first(pg_temp.feed('{"ext_id":"1","season":"2090-91","given_name":"Fay","family_name":"Fixed","paid":true,"dob":"1980-02-03"}'), 'status'), 'unchanged', 'the club''s system cannot undo a name the State corrected');
select is((select count(*)::int from people where family_name = 'Corrected'), 1, 'so the correction stays');
insert into kv values ('aff', pg_temp.feed('{"ext_id":"20","season":"2090-91","given_name":"Al","family_name":"Affil","type":"affiliate","home_club":"mem club a","phone":"0400 000 020"}', '{"ext_id":"21","season":"2090-91","given_name":"Bo","family_name":"Affil","type":"affiliate","home_club":"Nowhere"}'));
select is((select o.slug from state_members sm join people p on p.id = sm.person_id join orgs o on o.id = sm.parent_club_id where p.given_name = 'Al'), 'mem-a', 'an affiliate''s parent club is their home club');
select isnt(pg_temp.v('aff') #>> '{results,1,warning}', null, 'an unknown home club is reported');
select is(pg_temp.first(pg_temp.feed('{"ext_id":"20","season":"2090-91","given_name":"Al","family_name":"Affil","type":"affiliate","phone":"0400 000 021"}'), 'status'), 'updated', 'and the club that sent them keeps the details until the home club has them');
select is((select count(*)::int from email_outbox where code = 'MEMBERS_WAITING'), 0, 'the State gets no email about new members');
select is((select count(*)::int from email_outbox where code = 'MEMBERS_RETURNED' and org_id = pg_temp.t('mem-b') and recipient = 'secb@test.example'), 2, 'the club hears that each membership is rejected');
select is((select count(*)::int from email_outbox where code like 'MEMBERS%' and body ~ 'Fay|Ada|Kit'), 0, 'with no member''s name in an email');

-- ------------------------------------------------------------ ending a membership in the Portal
create function pg_temp.finish(p_id jsonb, p_ended boolean) returns text language plpgsql as $$
begin perform end_membership((p_id ->> 'membership_id')::uuid, p_ended); return (select status from public.memberships where id = (p_id ->> 'membership_id')::uuid);
exception when others then return sqlstate; end $$;
update club_data_config set source = 'portal' where club_id = pg_temp.t('mem-a') and area = 'memberships';
select pg_temp.login('secA');
insert into kv values ('zed', pg_temp.add('mem-a', '{"given_name":"Zed","family_name":"Leaver"}'));
select is(pg_temp.finish(pg_temp.v('zed'), true), 'lapsed', 'a club ends a membership it keeps in the Portal');
select is(pg_temp.finish(pg_temp.v('zed'), false), 'active', 'and takes them back');
select pg_temp.logout();
select pg_temp.login('secB');
select is(pg_temp.finish(pg_temp.v('zed'), true), '42501', 'another club cannot end it');
select is(pg_temp.finish((select jsonb_build_object('membership_id', id) from memberships where ext_id = '1' and club_id = pg_temp.t('mem-b') limit 1), true), '42501', 'nor can a club whose own system keeps its members');
select pg_temp.logout();

-- ------------------------------------------------------------ duplicates
select is(pg_temp.first(pg_temp.feed('{"ext_id":"30","season":"2090-91","given_name":"kit","family_name":"ABLE","email":"kit@test.example"}'), 'possible_match'), 'true', 'the Feed flags a name that is already on the club''s own list');
select is(svc_feed_memberships(pg_temp.t('mem-w'), '[{"ext_id":"W2","season":"2090-91","given_name":"Al","family_name":"Affil"}]') #>> '{results,0,possible_match}', null, 'but says nothing about a name in another club');
select pg_temp.login('regW');
select is((select count(*)::int from possible_duplicates(pg_temp.t('nsw'))), 0, 'another State sees no duplicates here');
select pg_temp.logout();
select pg_temp.login('secA');
select is((select count(*)::int from possible_duplicates(pg_temp.t('nsw'))), 0, 'nor does a club');
select throws_ok(format('select merge_people(%L, %L)', (select id from people limit 1), (select id from people offset 1 limit 1)), '42501', null, 'and a club cannot merge people');
select pg_temp.logout();
select pg_temp.login('reg');
insert into kv select 'dup', to_jsonb(d) from possible_duplicates(pg_temp.t('nsw')) d where d.b ->> 'email' = 'kit@test.example' and d.a ->> 'arya_no' = 'AU125';
select is(pg_temp.v('dup') #>> '{b,email}', 'kit@test.example', 'the State sees the pair, with the ARYA number first');
select throws_ok(format('select merge_people(%L, (select id from people where given_name = %L))', pg_temp.v('dup') ->> 'person_a', 'Fay'), '22023', null, 'different dates of birth cannot be merged');
select throws_ok(format('select merge_people((select id from people where given_name = %L), (select id from people where arya_no = %L))', 'Al', 'AU123'), '42501', null, 'someone who is also in another State cannot be merged away');
select lives_ok(format('select merge_people(%L, %L)', pg_temp.v('dup') ->> 'person_a', pg_temp.v('dup') ->> 'person_b'), 'the State merges them');
select pg_temp.logout();
select is((select string_agg(o.slug, ' ' order by o.slug) from memberships m join state_members sm on sm.id = m.state_member_id join orgs o on o.id = m.club_id where sm.person_id = (pg_temp.v('dup') ->> 'person_a')::uuid and m.season_id = pg_temp.t('season')), 'mem-a mem-b', 'one person now has both clubs');
select is((select count(*)::int from people where id = (pg_temp.v('dup') ->> 'person_b')::uuid), 0, 'and the other record is gone');
select is(pg_temp.first(pg_temp.feed('{"ext_id":"30","season":"2090-91","given_name":"kit","family_name":"ABLE","email":"kit@test.example"}'), 'status'), 'unchanged', 'the club''s system still finds them by its own number');

select * from finish();
rollback;
