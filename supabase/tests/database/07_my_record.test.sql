-- My sailing record: who gets in, what they change, requests to a club or the State, and putting changes back.
begin;
create extension if not exists pgtap with schema extensions;
select no_plan();
create temp table t (k text primary key, id uuid default gen_random_uuid());
create temp table kv (k text primary key, v text);
grant select on t to authenticated; grant select, insert on kv to authenticated;
create function pg_temp.t(text) returns uuid language sql as 'select id from pg_temp.t where k = $1';
create function pg_temp.v(text) returns uuid language sql as 'select v::uuid from pg_temp.kv where k = $1';
-- Sign-ins: ann and wes match one record; pair shares an email with two adults; pat is Joe's parent; new has no record; odd is not confirmed.
insert into t (k) values ('secA'),('secF'),('secW'),('reg'),('regW'),('race'),('annU'),('pairU'),('patU'),('newU'),('oddU'),('wesU'),('season'),('seasonW'),('policy'),('ann'),('may'),('max'),('joe'),('odd'),('wes'),('fay'),('fayU');
insert into auth.users (id, instance_id, aud, role, email, email_confirmed_at) select id, '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', lower(k) || '@test.example', case when k <> 'oddU' then now() end
  from t where k in ('secA','secF','secW','reg','regW','race','annU','pairU','patU','newU','oddU','wesU','fayU');
insert into t select slug, id from orgs where type = 'state' and slug in ('nsw','wa');
with x as (insert into orgs (type, name, slug, state_id, status) values ('club','Record Club A','rec-a',pg_temp.t('nsw'),'active'), ('club','Record Club F','rec-f',pg_temp.t('nsw'),'active'), ('club','Record Club W','rec-w',pg_temp.t('wa'),'active') returning id, slug)
insert into t select slug, id from x;
insert into club_data_config (club_id, area, source) values (pg_temp.t('rec-f'), 'memberships', 'feed'), (pg_temp.t('rec-f'), 'boats', 'feed');
insert into seasons (id, org_id, label, start_date, end_date) values (pg_temp.t('season'), pg_temp.t('nsw'), '2090-91', current_date - 30, current_date + 300), (pg_temp.t('seasonW'), pg_temp.t('wa'), '2090-91', current_date - 30, current_date + 300);
insert into user_roles (auth_user_id, org_id, role) values (pg_temp.t('secA'), pg_temp.t('rec-a'), 'membership_secretary'), (pg_temp.t('secF'), pg_temp.t('rec-f'), 'membership_secretary'), (pg_temp.t('secW'), pg_temp.t('rec-w'), 'membership_secretary'),
  (pg_temp.t('reg'), pg_temp.t('nsw'), 'registrar'), (pg_temp.t('regW'), pg_temp.t('wa'), 'registrar'), (pg_temp.t('race'), pg_temp.t('rec-a'), 'race_officer');
insert into people (id, given_name, family_name, dob, email) values (pg_temp.t('ann'),'Ann','Able','1970-01-01','annu@test.example'), (pg_temp.t('may'),'May','Pair','1970-01-02','pairu@test.example'), (pg_temp.t('max'),'Max','Pair','1971-01-02','pairu@test.example'),
  (pg_temp.t('joe'),'Joe','Young',current_date - interval '12 years','patu@test.example'), (pg_temp.t('odd'),'Odd','One',null,'oddu@test.example'), (pg_temp.t('wes'),'Wes','West',null,'wesu@test.example'), (pg_temp.t('fay'),'Fay','Feed',null,'fayu@test.example');
insert into state_members (id, person_id, state_id, parent_club_id, guardian_name, guardian_email) select pg_temp.t(p), pg_temp.t(p), pg_temp.t(s), pg_temp.t(c), g, ge
  from (values ('ann','nsw','rec-a',null,null),('may','nsw','rec-a',null,null),('max','nsw','rec-a',null,null),('joe','nsw','rec-a','Pat Young','patu@test.example'),('odd','nsw','rec-a',null,null),('wes','wa','rec-w',null,null),('fay','nsw','rec-f',null,null)) x(p, s, c, g, ge);
insert into memberships (state_member_id, state_id, club_id, season_id, status, type, ext_id) select pg_temp.t(p), pg_temp.t(s), pg_temp.t(c), pg_temp.t(q), 'active', y, p
  from (values ('ann','nsw','rec-a','season','senior'),('may','nsw','rec-a','season','family'),('max','nsw','rec-a','season','family'),('joe','nsw','rec-a','season','junior'),('odd','nsw','rec-a','season','senior'),('wes','wa','rec-w','seasonW','senior'),('fay','nsw','rec-f','season','senior')) x(p, s, c, q, y);
create function pg_temp.login(k text) returns void language plpgsql as $$
begin
  perform set_config('request.jwt.claims', json_build_object('sub', pg_temp.t(k), 'role', 'authenticated', 'aal', 'aal2')::text, true);
  perform set_config('role', 'authenticated', true); perform set_config('app.source', '', true);
end $$;
create function pg_temp.logout() returns void language plpgsql as $$
begin perform set_config('role', 'postgres', true); perform set_config('request.jwt.claims', '{}', true); perform set_config('app.source', '', true); end $$;
create function pg_temp.try(q text) returns text language plpgsql as $$ declare v text; begin execute q into v; return coalesce(v, 'ok'); exception when others then return sqlerrm; end $$;
create function pg_temp.names() returns text language sql as $$ select coalesce(string_agg(r #>> '{details,given_name}', ' ' order by r #>> '{details,given_name}'), 'none') from jsonb_array_elements(my_record() -> 'records') r $$;
create function pg_temp.mine(p_path text[]) returns text language sql as $$ select my_record() -> 'records' -> 0 #>> p_path $$;
create function pg_temp.details(p text, d jsonb) returns text language sql as $$ select pg_temp.try(format('select save_my_details(%L, %L)', pg_temp.t(p), d)) $$;
create function pg_temp.boat(p text, ref uuid, d jsonb, gone boolean default false) returns text language sql as $$ select pg_temp.try(format('select save_my_boat(%L, %L, %L, %L)', pg_temp.t(p), ref, d, gone)) $$;

-- ------------------------------------------------------------ getting in
select pg_temp.login('annU');
select is(pg_temp.names(), 'none', 'nobody gets in while the State is closed');
select is(pg_temp.try(format('select ask_for_my_record(%L, ''Ann Able'')', pg_temp.t('rec-a'))), 'This club''s member records are not open yet', 'and nobody can ask');
select pg_temp.logout();
select is((select auth_user_id from people where id = pg_temp.t('ann')), null, 'no sign-in is matched either');
update feature_flags set enabled = true where key = 'members';
select pg_temp.login('annU');
select is(pg_temp.names(), 'Ann', 'one adult with the confirmed email gets in at once');
select is((select count(*)::int from people) || ' ' || (select count(*)::int from state_members) || ' ' || (select count(*)::int from memberships), '1 1 1', 'and reads only their own rows');
select is(pg_temp.try(format('select ask_for_my_record(%L, ''Ann Able'')', pg_temp.t('rec-a'))), 'You already see your sailing record', 'with nothing to ask for');
select pg_temp.login('pairU');
select is(pg_temp.names(), 'none', 'an email that two adults share opens nothing');
select pg_temp.login('oddU');
select is(pg_temp.names(), 'none', 'nor does an email that is not confirmed');
select is(pg_temp.try(format('select ask_for_my_record(%L, ''Odd One'')', pg_temp.t('rec-a'))), 'Confirm your email address first', 'which cannot ask either');
select pg_temp.login('patU');
select is(pg_temp.names(), 'Joe', 'a parent sees the junior whose record has their email');
select is(pg_temp.mine('{speaks}') || ' ' || (my_record() ->> 'has_own'), 'guardian false', 'as the parent, and the junior''s own email opens nothing');
select is((select count(*)::int from people), 0, 'a parent reads through my_record only');
select pg_temp.login('newU');
select is(pg_temp.names(), 'none', 'someone unknown sees nothing');
select is(pg_temp.details('ann', '{"phone":"0400 000 000"}'), 'This is not your record', 'and changes nothing');
select is(pg_temp.boat('ann', null, '{"class":"IOM"}'), 'This is not your record', 'nor adds a boat');
select is(pg_temp.try(format('select set_my_name_mode(%L, ''hidden'')', pg_temp.t('ann'))), 'This is not your record', 'nor hides a name');
select is(pg_temp.try(format('select record_consent(%L, ''photos'', true)', pg_temp.t('ann'))), 'You cannot record consent for this person', 'nor answers for someone');
select is((select count(*)::int from record_requests) + (select count(*)::int from change_requests), 0, 'nor sees requests');
select is(pg_temp.try('insert into change_requests (state_member_id, org_id, kind, changes) values (gen_random_uuid(), gen_random_uuid(), ''details'', ''{"a":1}'')'), 'permission denied for table change_requests', 'nobody writes to the tables');

-- ------------------------------------------------------------ asking the club
select pg_temp.login('pairU');
select is(pg_temp.try(format('select ask_for_my_record(%L, ''M'')', pg_temp.t('rec-a'))), 'Enter your full name', 'a name is needed');
select is(pg_temp.try(format('select ask_for_my_record(%L, ''May Pair'', ''Member since 2001'')', pg_temp.t('rec-a'))), '', 'someone with a shared email asks their club');
select is(pg_temp.try(format('select ask_for_my_record(%L, ''May Pair'')', pg_temp.t('rec-a'))), 'Your club has not answered your last request yet', 'once');
insert into kv select 'ask', id from record_requests;
select is(my_record() #>> '{asked,status}', 'waiting', 'and sees that it waits');
select is(pg_temp.try(format('select decide_record_request(%L, %L)', pg_temp.v('ask'), pg_temp.t('may'))), 'You cannot answer this request', 'nobody answers their own request');
select pg_temp.login('secF');
select is((select count(*)::int from record_requests), 0, 'another club does not see it');
select is(pg_temp.try(format('select decide_record_request(%L, %L)', pg_temp.v('ask'), pg_temp.t('may'))), 'You cannot answer this request', 'or answer it');
select pg_temp.login('race');
select is(pg_temp.try(format('select decide_record_request(%L, %L)', pg_temp.v('ask'), pg_temp.t('may'))), 'You cannot answer this request', 'nor does a race officer');
select pg_temp.login('secA');
select is((select name from record_requests), 'May Pair', 'the club sees who asks');
select is(pg_temp.try(format('select decide_record_request(%L, %L)', pg_temp.v('ask'), pg_temp.t('wes'))), 'The member''s parent club or the State answers this', 'and cannot open another club''s member');
select matches(pg_temp.try(format('select decide_record_request(%L, %L)', pg_temp.v('ask'), pg_temp.t('joe'))), 'Someone under 18 has no sign-in', 'or a junior');
select is(pg_temp.try(format('select decide_record_request(%L, %L)', pg_temp.v('ask'), pg_temp.t('ann'))), 'Someone already signs in as this member', 'or somebody who already signs in');
select is(pg_temp.try(format('select decide_record_request(%L, %L)', pg_temp.v('ask'), pg_temp.t('may'))), '', 'it chooses the right one');
select pg_temp.login('pairU');
select is(pg_temp.names(), 'May', 'who sees their own record, and not the partner''s');
select pg_temp.login('secF');
select is(pg_temp.try(format('select disconnect_record(%L)', pg_temp.t('may'))), 'You cannot change this member', 'another club cannot undo it');
select pg_temp.login('secA');
select is(pg_temp.try(format('select disconnect_record(%L)', pg_temp.t('may'))), '', 'the club undoes a wrong match');
select pg_temp.login('pairU');
select is(pg_temp.names(), 'none', 'and the record is closed again');
select pg_temp.logout();
select is((select string_agg(code || ' ' || recipient, ', ' order by code) from email_outbox where code like 'RECORD%' and recipient like '%@test.example'), 'RECORD_ANSWERED pairu@test.example, RECORD_ASKED seca@test.example', 'one email each way');
select is((select count(*)::int from email_outbox where code like 'RECORD%' and body ~ 'May|Pair'), 0, 'with no names in them');

-- ------------------------------------------------------------ a club that keeps its members in the Portal
select pg_temp.login('annU');
select is(pg_temp.details('ann', '{"phone":" 0400 000 000 ","address":"1 Lake St","email":"ANNU@test.example","given_name":"Ann","arya_no":"X1"}'), 'saved', 'a member''s change applies straight away');
select is(pg_temp.mine('{details,phone}') || ' ' || pg_temp.mine('{details,address}') || coalesce(pg_temp.mine('{arya_no}'), ''), '0400 000 000 1 Lake St', 'tidied, and the ARYA number is not theirs to change');
select is(pg_temp.details('ann', '{"phone":"0400 000 000"}'), 'same', 'the same again is nothing');
select is(pg_temp.details('ann', '{"given_name":""}'), 'Enter a given name and a family name', 'a name cannot be emptied');
select is(pg_temp.details('ann', '{"email":"nonsense"}'), 'Check the email address', 'an email is checked');
select is(pg_temp.details('ann', '{"phone":"12"}'), 'One of the details is too long, or a phone number is too short', 'and a phone number');
select is(pg_temp.details('ann', '{"dob":"2999-01-01"}'), 'Check the date of birth', 'and a date of birth');
select is(pg_temp.details('may', '{"phone":"0400 000 001"}'), 'This is not your record', 'nobody else''s record changes');
select is(pg_temp.details('ann', '{"family_name":"Baker"}'), 'saved', 'a name changes directly before the State has confirmed it');
select pg_temp.logout();
update people set confirmed_at = now() where id = pg_temp.t('ann');
select pg_temp.login('annU');
select is(pg_temp.details('ann', '{"family_name":"Carter","phone":"0400 000 009"}'), 'both', 'after that the phone changes and the name waits for the State');
select is(pg_temp.mine('{details,family_name}') || ' ' || pg_temp.mine('{details,phone}') || ' ' || pg_temp.mine('{requests,0,status}'), 'Baker 0400 000 009 waiting', 'as the member sees');
select is(pg_temp.details('ann', '{"dob":"1970-01-05"}'), 'asked', 'a second change joins the same request');
select is((select count(*)::int from change_requests), 1, 'so there is one to answer');
insert into kv select 'chg', id from change_requests;
select pg_temp.login('secA');
select is(pg_temp.try(format('select decide_change(%L, true)', pg_temp.v('chg'))), 'You cannot answer this request', 'the club does not decide who a confirmed person is');
select is((select count(*)::int from change_list(pg_temp.t('nsw'))), 0, 'or see the State''s list');
select pg_temp.login('regW');
select is(pg_temp.try(format('select decide_change(%L, true)', pg_temp.v('chg'))), 'You cannot answer this request', 'nor does another State');
select pg_temp.login('reg');
select is((select member || ' ' || (old ->> 'family_name') || ' ' || (changes ->> 'family_name') || ' ' || (changes ->> 'dob') from change_list(pg_temp.t('nsw'))), 'Ann Baker Baker Carter 1970-01-05', 'the State sees the old and the new');
select is(pg_temp.try(format('select decide_change(%L, false)', pg_temp.v('chg'))), 'Say why, so the member knows', 'a no needs a reason');
select is(pg_temp.try(format('select decide_change(%L, true)', pg_temp.v('chg'))), '', 'a yes');
select is((select family_name || ' ' || dob from people where id = pg_temp.t('ann')), 'Carter 1970-01-05', 'writes the change');

-- ------------------------------------------------------------ history, and putting a change back
select pg_temp.login('secA');
insert into kv select 'mAnn', id from memberships where state_member_id = pg_temp.t('ann');
select is((select string_agg(who, ', ' order by change_id) from member_history(pg_temp.v('mAnn'))), 'The member, The member, The member, The club or the State', 'the club sees who changed what');
insert into kv select 'c' || row_number() over (order by change_id), change_id from member_history(pg_temp.v('mAnn'));
select is(pg_temp.try(format('select restore_change(%L, %s)', pg_temp.v('mAnn'), (select v from kv where k = 'c3'))), '', 'it puts a phone number back');
select is((select phone from state_members where id = pg_temp.t('ann')), '0400 000 000', 'as it was');
select matches(pg_temp.try(format('select restore_change(%L, %s)', pg_temp.v('mAnn'), (select v from kv where k = 'c4'))), 'ask the State registrar', 'but not a name that the State confirmed');
select is((select count(*)::int from audit_log), 0, 'the change log itself stays closed to a club');
select pg_temp.login('secF');
select is((select count(*)::int from member_history(pg_temp.v('mAnn'))), 0, 'another club sees no history');
select is(pg_temp.try(format('select restore_change(%L, %s)', pg_temp.v('mAnn'), (select v from kv where k = 'c3'))), 'You cannot put this change back', 'and restores nothing');
select pg_temp.login('annU');
select is((select count(*)::int from member_history(pg_temp.v('mAnn'))), 0, 'nor does the member');

-- ------------------------------------------------------------ a parent
select pg_temp.login('patU');
select is(pg_temp.details('joe', '{"phone":"0400 111 111"}'), 'saved', 'a parent changes a junior''s details');
select is(pg_temp.details('joe', '{"guardian_email":""}'), 'A junior needs a parent or guardian''s email', 'and cannot leave them with nobody');
select is(pg_temp.boat('joe', null, '{"class":"DF65","sail_no":"77"}'), 'saved', 'and adds a boat for them');
select pg_temp.logout();
select is((select string_agg(who, ', ') from (select case when source = 'member' and by_user = pg_temp.t('patU') then 'parent' else source end as who from audit_log where table_name = 'state_members' and row_id = pg_temp.t('joe')::text and action = 'update' and changed <> array['member_no']) x), 'parent', 'the change log knows it was the parent');
insert into privacy_policies (id, org_id, version, body_md, status, effective_from) values (pg_temp.t('policy'), pg_temp.t('nsw'), 'test-7', 'Test', 'published', current_date);
select pg_temp.login('patU');
select is(pg_temp.try(format('select record_consent(%L, ''photos'', false)', pg_temp.t('joe'))), '', 'a parent answers a consent question');
select is(pg_temp.mine('{consents,photos,given}'), 'false', 'and sees the answer');
select is(pg_temp.try(format('select set_my_name_mode(%L, ''loud'')', pg_temp.t('joe'))), 'Choose how the name shows', 'a name choice is one of three');
select is(pg_temp.try(format('select set_my_name_mode(%L, ''hidden'')', pg_temp.t('joe'))), '', 'and is the family''s own');
select pg_temp.logout();
select is((select given_by from consents where person_id = pg_temp.t('joe')), 'guardian', 'recorded as the parent''s');
update people set dob = current_date - interval '19 years' where id = pg_temp.t('joe');
select pg_temp.login('patU');
select is(pg_temp.names(), 'none', 'at 18 the parent no longer sees it');
select pg_temp.logout();
update people set dob = null where id = pg_temp.t('joe');
select pg_temp.login('patU');
select is(pg_temp.names(), 'Joe', 'with no date of birth, a junior membership counts');

-- ------------------------------------------------------------ boats
select pg_temp.login('annU');
select is(pg_temp.boat('ann', null, '{"hrn":"AUS700"}'), 'Choose a class', 'a boat needs a class');
select is(pg_temp.boat('ann', null, '{"class":"IOM","hrn":"aus-700","sail_no":"07","model":"Britpop"}'), 'saved', 'a member adds a boat');
insert into kv values ('b', pg_temp.mine('{boats,0,club_boat_id}'));
select is(pg_temp.mine('{boats,0,registration}') || ' ' || pg_temp.mine('{boats,0,hrn}') || ' ' || pg_temp.mine('{boats,0,sail_no}'), 'registered AUS700 07', 'and sees that it is registered');
select is(pg_temp.boat('ann', pg_temp.v('b'), '{"class":"IOM","hrn":"AUS 700","sail_no":"07","colour":"Red"}'), 'saved', 'changes it');
select is(pg_temp.boat('ann', pg_temp.v('b'), '{"class":"IOM","colour":"Red"}'), 'same', 'and saving again does nothing');
select matches(pg_temp.try(format('select retire_boat(%L, true)', pg_temp.mine('{boats,0,boat_id}'))), 'You cannot retire', 'members do not retire boats');
select pg_temp.login('patU');
select is(pg_temp.boat('joe', pg_temp.v('b'), '{"colour":"Blue"}'), 'This is not your boat', 'nobody changes someone else''s boat');
select is(pg_temp.boat('joe', null, '{"class":"IOM","hrn":"AUS700"}'), 'Hull number AUS700 is already on the club''s list', 'or takes a boat that is on the club''s list');
select pg_temp.login('wesU');
select is(pg_temp.names(), 'Wes', 'a member in another State');
select is(pg_temp.boat('wes', null, '{"class":"IOM","hrn":"AUS700"}'), 'waiting', 'who names the same hull has to wait');
select pg_temp.login('patU');
insert into kv select 'claim', id from (select null::uuid as id) x where false;
select pg_temp.logout();
insert into kv select 'claim', id from boat_owners where status = 'claimed' and person_id = pg_temp.t('wes');
select is((select recipient from email_outbox where code = 'BOAT_OWNER_ASKED'), 'annu@test.example', 'the owner is asked by email');
select pg_temp.login('wesU');
select is(pg_temp.try(format('select decide_owner(%L, true)', pg_temp.v('claim'))), 'You cannot decide who owns this boat', 'the new owner does not decide');
select pg_temp.login('annU');
select is(pg_temp.mine('{boats,0,claims,0,club}'), 'Record Club W', 'the owner sees who asks');
select is(pg_temp.try(format('select decide_owner(%L, true)', pg_temp.v('claim'))), '', 'and agrees');
select is(my_record() #>> '{records,0,boats}', '[]', 'so the boat has gone');
select pg_temp.login('wesU');
insert into kv values ('bw', pg_temp.mine('{boats,0,club_boat_id}'));
select is(pg_temp.boat('wes', pg_temp.v('bw'), '{}', true), 'saved', 'a boat that was sold is let go');
select is(my_record() #>> '{records,0,boats}', '[]', 'and is no longer theirs');

-- ------------------------------------------------------------ a club with its own system
select pg_temp.login('fayU');
select is(pg_temp.names(), 'Fay', 'a member of a Feed club gets in the same way');
select is(pg_temp.details('fay', '{"phone":"0400 222 222","family_name":"Feeder"}'), 'asked', 'their change goes to the club');
select is(pg_temp.boat('fay', null, '{"class":"IOM","sail_no":"3"}'), 'asked', 'and so does a boat');
select is((pg_temp.mine('{details,phone}') is null) || ' ' || pg_temp.mine('{boats}'), 'true []', 'nothing has changed yet');
select pg_temp.login('secA');
select is((select count(*)::int from change_requests) + (select count(*)::int from change_list(pg_temp.t('rec-f'))), 0, 'another club sees none of it');
select pg_temp.login('secF');
select is((select string_agg(kind || ' ' || member_no || ' ' || coalesce(boat, ''), ', ' order by kind) from change_list(pg_temp.t('rec-f'))), 'boat fay New boat, details fay ', 'the club sees both');
select is(pg_temp.try(format('select merge_people(%L, %L)', pg_temp.t('ann'), pg_temp.t('fay'))), 'You can merge only people in your own State', 'clubs do not merge');
select pg_temp.logout();
select is((svc_feed_memberships(pg_temp.t('rec-f'), '[{"ext_id":"fay","season":"2090-91","type":"senior","given_name":"Fay","family_name":"Feeder","email":"fayu@test.example","phone":"0400 222 222"}]') #>> '{results,0,status}'), 'updated', 'when the club''s system sends the new details');
select is((select status from change_requests where state_member_id = pg_temp.t('fay') and kind = 'details'), 'done', 'the request closes by itself');
select pg_temp.login('reg');
select matches(pg_temp.try(format('select merge_people(%L, %L)', pg_temp.t('max'), pg_temp.t('fay'))), 'waiting for an answer', 'the State does not merge away a waiting request');
select pg_temp.login('secF');
insert into kv select 'fb', request_id from change_list(pg_temp.t('rec-f'));
select is(pg_temp.try(format('select decide_change(%L, false, ''Send the hull number'')', pg_temp.v('fb'))), '', 'the club says no to the boat');
select pg_temp.login('fayU');
select is((select r ->> 'note' from jsonb_array_elements(my_record() #> '{records,0,requests}') r where r ->> 'kind' = 'boat'), 'Send the hull number', 'and the member sees why');
select pg_temp.logout();
select is((select count(*)::int from email_outbox where code in ('CHANGE_ASKED','MEMBER_CHANGED') and entity_id = pg_temp.t('rec-f')), 1, 'the club gets one email a day, not one for each change');
update feature_flags set enabled = false where key = 'members';
select pg_temp.login('annU');
select is(pg_temp.names(), 'none', 'closing the State closes every record');
select is(pg_temp.details('ann', '{"phone":"0400 000 000"}'), 'Member records are not open in this State yet', 'and stops changes');
select pg_temp.logout();
select is(has_function_privilege('anon', 'public.my_record()', 'execute') or has_table_privilege('anon', 'public.change_requests', 'select') or has_table_privilege('anon', 'public.record_requests', 'select'), false, 'visitors have no way in');

select * from finish();
rollback;
