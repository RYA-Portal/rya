-- Boats: owners, sail numbers, registration, the Feed, the class registrar and merging.
begin;
create extension if not exists pgtap with schema extensions;
select no_plan();
create temp table t (k text primary key, id uuid default gen_random_uuid());
create temp table kv (k text primary key, v text);
grant select on t to authenticated; grant select, insert on kv to authenticated;
create function pg_temp.t(text) returns uuid language sql as 'select id from pg_temp.t where k = $1';
create function pg_temp.v(text) returns uuid language sql as 'select v::uuid from pg_temp.kv where k = $1';
insert into t (k) values ('secA'),('secB'),('secW'),('reg'),('regW'),('cls'),('race'),('season'),('seasonW'),('ann'),('bob'),('wes'),('annT');
insert into auth.users (id, instance_id, aud, role, email, email_confirmed_at) select id, '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', lower(k) || '@test.example', now() from t where k in ('secA','secB','secW','reg','regW','cls','race');
insert into t select slug, id from orgs where type = 'state' and slug in ('nsw','wa');
with x as (insert into orgs (type, name, slug, state_id, status) values ('club','Boat Club A','boat-a',pg_temp.t('nsw'),'active'), ('club','Boat Club B','boat-b',pg_temp.t('nsw'),'active'), ('club','Boat Club W','boat-w',pg_temp.t('wa'),'active'), ('class','IOM Test Assoc','iom-test',null,'active') returning id, slug)
insert into t select slug, id from x;
update classes set org_id = pg_temp.t('iom-test') where code = 'IOM';
insert into seasons (id, org_id, label, start_date, end_date) values (pg_temp.t('season'), pg_temp.t('nsw'), '2090-91', current_date - 30, current_date + 300), (pg_temp.t('seasonW'), pg_temp.t('wa'), '2090-91', current_date - 30, current_date + 300);
insert into user_roles (auth_user_id, org_id, role) values (pg_temp.t('secA'), pg_temp.t('boat-a'), 'membership_secretary'), (pg_temp.t('secB'), pg_temp.t('boat-b'), 'membership_secretary'), (pg_temp.t('secW'), pg_temp.t('boat-w'), 'membership_secretary'),
  (pg_temp.t('reg'), pg_temp.t('nsw'), 'registrar'), (pg_temp.t('regW'), pg_temp.t('wa'), 'registrar'), (pg_temp.t('cls'), pg_temp.t('iom-test'), 'class_registrar'), (pg_temp.t('race'), pg_temp.t('boat-a'), 'race_officer');
-- Each person's record in their State has the same id as the person.
insert into people (id, given_name, family_name, email) values (pg_temp.t('ann'),'Ann','Owner','ann@test.example'), (pg_temp.t('bob'),'Bob','Buyer','bob@test.example'), (pg_temp.t('wes'),'Wes','West','wes@test.example'), (pg_temp.t('annT'),'Ann','Owner',null);
insert into state_members (id, person_id, state_id, parent_club_id) select pg_temp.t(p), pg_temp.t(p), pg_temp.t(s), pg_temp.t(c) from (values ('ann','nsw','boat-a'),('bob','nsw','boat-b'),('wes','wa','boat-w'),('annT','nsw','boat-a')) x(p, s, c);
insert into memberships (state_member_id, state_id, club_id, season_id, status, ext_id) select pg_temp.t(p), pg_temp.t(s), pg_temp.t(c), pg_temp.t(q), st, p from (values ('ann','nsw','boat-a','season','active'),('bob','nsw','boat-b','season','returned'),('wes','wa','boat-w','seasonW','active'),('annT','nsw','boat-a','season','returned')) x(p, s, c, q, st);
create function pg_temp.login(k text) returns void language plpgsql as $$
begin
  perform set_config('request.jwt.claims', json_build_object('sub', pg_temp.t(k), 'role', 'authenticated', 'aal', 'aal2')::text, true);
  perform set_config('role', 'authenticated', true);
end $$;
create function pg_temp.logout() returns void language plpgsql as $$
begin perform set_config('role', 'postgres', true); perform set_config('request.jwt.claims', '{}', true); end $$;
-- Saves a boat and gives back the club's row, or the error message.
create function pg_temp.save(p_club text, p_ref text, p_boat jsonb, p_owner text default null, p_none boolean default false) returns text language plpgsql as $$
begin return save_boat(pg_temp.t(p_club), pg_temp.v(p_ref), p_boat, pg_temp.t(p_owner), p_none);
exception when others then return sqlerrm; end $$;
create function pg_temp.try(q text) returns text language plpgsql as $$ begin execute q; return 'ok'; exception when others then return sqlstate; end $$;
create function pg_temp.see(p_org text, p_hrn text, p_col text) returns text language sql as $$ select to_jsonb(l) ->> p_col from boat_list(pg_temp.t(p_org)) l where l.hrn = p_hrn $$;

-- ------------------------------------------------------------ adding
select pg_temp.login('secA');
select is(pg_temp.save('boat-a', null, '{"class":"IOM","hrn":"AUS 100"}'), 'Member records are not open in this State yet', 'no boat goes in while the State is closed');
select pg_temp.logout();
update feature_flags set enabled = true where key = 'members';
select pg_temp.login('secA');
insert into kv values ('b1', pg_temp.save('boat-a', null, '{"class":"iom","hrn":" aus-100 ","sail_no":"07","model":"Britpop","ext_id":"1"}', 'ann'));
select is(pg_temp.see('boat-a','AUS100','sail_no') || ' ' || pg_temp.see('boat-a','AUS100','sail_no_type') || ' ' || pg_temp.see('boat-a','AUS100','owner'), '07 class Ann Owner', 'a club adds a boat, and the numbers are tidied');
select is(pg_temp.see('boat-a','AUS100','registration'), 'registered', 'it is registered in the State at once, because its owner is approved');
select is(pg_temp.save('boat-a', null, '{"class":"IOM","hrn":"AUS100"}'), 'Hull number AUS100 is already on the club''s list', 'not twice');
select is(pg_temp.save('boat-a', null, '{"hrn":"AUS101"}'), 'Choose a class', 'a class is needed');
select matches(pg_temp.save('boat-a', null, '{"class":"IOM","hrn":"n/a"}'), 'at least one digit', 'a hull number has a digit');
select is(pg_temp.save('boat-a', null, '{"class":"Tugboat"}'), 'That class is not in the Portal', 'and one the Portal knows');
select is(pg_temp.save('boat-a', null, '{"class":"IOM"}', 'bob'), 'Choose an owner from the club''s members', 'the owner is one of the club''s members');
select is(pg_temp.save('boat-b', null, '{"class":"IOM"}'), 'Your role cannot change boats here', 'a club cannot add to another club');
insert into kv values ('b2', pg_temp.save('boat-a', null, '{"class":"IOM","sail_no":"5"}', 'annT'));
select is((select registration || ' ' || sail_no_type from boat_list(pg_temp.t('boat-a')) where hrn is null), 'no_hull_number club', 'a boat with no hull number is unregistered, and gets a club number');
select is(length(pg_temp.save('boat-a', 'b2', '{"hrn":"AUS200","sail_no":"55"}')), 36, 'the hull number arrives later');
select is(pg_temp.see('boat-a','AUS200','registration') || ' ' || pg_temp.see('boat-a','AUS200','sail_no_type'), 'owner_not_approved class', 'then the owner''s approval is what is missing');
select is((select count(*)::int from sail_numbers where source = 'club' and to_date is null), 0, 'and the club number has lapsed');
select is(pg_temp.save('boat-a', 'b2', '{"sail_no":"9","sail_no_type":"club"}'), 'This boat has a class number, so it does not need a club number', 'and does not come back');
select is(length(pg_temp.save('boat-a', 'b1', '{"sail_no":"1234","sail_no_type":"personal"}')), 36, 'a personal number is typed in');
select is(pg_temp.see('boat-a','AUS100','sail_no'), '1234', 'and wins over the class number');
select is(pg_temp.save('boat-a', 'b2', '{"sail_no":"1234","sail_no_type":"personal"}'), 'Personal sail number 1234 belongs to someone else', 'it belongs to one person');
select pg_temp.logout();
select isnt(pg_temp.try('insert into boats (class_id, hrn) select id, ''AUS100'' from classes where code = ''IOM'''), 'ok', 'a hull number is used once in a class');
select is(pg_temp.try('insert into boats (class_id, hrn) select id, ''AUS100'' from classes where code = ''DF95'''), 'ok', 'but another class may use it');

-- ------------------------------------------------------------ who sees what
select pg_temp.login('secB');
select is((select count(*)::int from boats) + (select count(*)::int from boat_owners) + (select count(*)::int from sail_numbers) + (select count(*)::int from club_boats), 0, 'another club sees no boats, owners or numbers');
select is((select count(*)::int from boat_list(pg_temp.t('boat-a'))), 0, 'nor another club''s list');
select is(pg_temp.try(q), '42501', 'nobody writes the tables directly: ' || q) from unnest(array['update boats set hrn = null','delete from boat_owners','insert into club_boats (club_id) values (null)','update sail_numbers set number = ''1''']) q;
select is(pg_temp.try(format('select retire_boat(%L, true)', (select boat_id from club_boats limit 1))), '42501', 'nor retires a boat it does not have');
select pg_temp.logout();
select pg_temp.login('race');
select is((select count(*)::int from boat_list(pg_temp.t('boat-a'))) + (select count(*)::int from boats), 0, 'a race officer sees no boats yet');
select pg_temp.logout();
select pg_temp.login('regW');
select is((select count(*)::int from boats) + (select count(*)::int from boat_list(pg_temp.t('nsw'))), 0, 'another State sees none');
select pg_temp.logout();
select pg_temp.login('reg');
select is((select count(*)::int from boat_list(pg_temp.t('nsw'))) || ' ' || pg_temp.see('nsw','AUS100','owner'), '2 Ann Owner', 'the State sees its boats and their owners');
select pg_temp.logout();
select set_config('role', 'anon', true);
select is(pg_temp.try('select 1 from ' || x), '42501', 'visitors cannot read ' || x) from unnest(array['public.boats','public.boat_owners','public.club_boats','public.sail_numbers','public.boat_list(null)']) x;
select pg_temp.logout();

-- ------------------------------------------------------------ a new owner in another club
select pg_temp.login('secB');
insert into kv values ('b1b', pg_temp.save('boat-b', null, '{"class":"IOM","hrn":"AUS100","model":"Changed","sail_no":"99"}', 'bob'));
select is(pg_temp.see('boat-b','AUS100','owner_status') || ' ' || coalesce(pg_temp.see('boat-b','AUS100','owner'), 'hidden') || ' ' || pg_temp.see('boat-b','AUS100','model'), 'waiting hidden Britpop', 'the club''s member waits, and it neither sees the owner nor changes the boat');
select is((select count(*)::int from boat_claims(pg_temp.t('boat-b'))), 0, 'it cannot answer its own claim');
select pg_temp.logout();
insert into kv select 'claim', id::text from boat_owners where status = 'claimed';
select pg_temp.login('secB');
select is(pg_temp.try(format('select decide_owner(%L, true)', pg_temp.v('claim'))), '42501', 'even by asking directly');
select pg_temp.logout();
select is((select string_agg(recipient, ' ' order by recipient) from email_outbox where code = 'BOAT_OWNER_CLAIM'), 'cls@test.example seca@test.example', 'the owner''s club and the class registrar are told');
select is((select count(*)::int from email_outbox where code like 'BOAT%' and body ~ 'Ann|Bob'), 0, 'with no names in the email');
select pg_temp.login('regW');
select is(pg_temp.try(format('select decide_owner(%L, true)', pg_temp.v('claim'))), '42501', 'another State cannot decide');
select pg_temp.logout();
select pg_temp.login('secA');
select is((select owner || ' > ' || new_owner || ', ' || new_club from boat_claims(pg_temp.t('boat-a'))), 'Ann Owner > Bob Buyer, Boat Club B', 'the owner''s club sees who asks');
select lives_ok(format('select decide_owner(%L, false)', pg_temp.v('claim')), 'and refuses');
select pg_temp.logout();
select pg_temp.login('secB');
select is(pg_temp.see('boat-b','AUS100','owner_status'), 'refused', 'the other club is told');
select is(length(pg_temp.save('boat-b', 'b1b', '{}', 'bob')), 36, 'saving again');
select is(pg_temp.see('boat-b','AUS100','owner_status'), 'refused', 'does not ask again');
select pg_temp.logout();
select pg_temp.login('cls');
select lives_ok(format('select decide_owner(%L, true)', pg_temp.v('claim')), 'the class registrar can overrule');
select is(pg_temp.see('iom-test','AUS100','owner'), 'Bob Buyer', 'so the boat changes hands');
select is((select count(*)::int from people) + (select count(*)::int from state_members), 0, 'the class registrar sees a name in the list, and no member details');
select pg_temp.logout();
select pg_temp.login('secB');
select is(pg_temp.see('boat-b','AUS100','sail_no') || ' ' || pg_temp.see('boat-b','AUS100','registration'), '07 owner_not_approved', 'the first owner''s personal number stays with them, and registration follows the new owner');
select pg_temp.logout();
select is((select status || ' ' || (to_date is not null) from boat_owners where person_id = pg_temp.t('ann') and club_id = pg_temp.t('boat-a') and status = 'past'), 'past true', 'the first owner is kept as history');
select pg_temp.login('secA');
select is(pg_temp.see('boat-a','AUS100','owner_status') || ' ' || coalesce(pg_temp.see('boat-a','AUS100','owner'),'hidden') || ' ' || pg_temp.see('boat-a','AUS100','may_change'), 'other hidden false', 'and the first club no longer sees the owner or changes the boat');
select lives_ok(format('select end_club_boat(%L)', pg_temp.v('b1')), 'it takes the boat off its list');
select pg_temp.logout();

-- ------------------------------------------------------------ the class registrar
select pg_temp.login('cls');
insert into kv select 'boat2', boat_id::text from boat_list(pg_temp.t('iom-test')) where hrn = 'AUS200';
select is((select count(*)::int from boat_list(pg_temp.t('iom-test'))), 2, 'the registrar sees the boats of the class, and no others');
select is(pg_temp.try(format('select check_boat(%L, false)', pg_temp.v('boat2'))), '22023', 'sending back needs a reason');
select lives_ok(format('select check_boat(%L, false, %L)', pg_temp.v('boat2'), 'No certificate'), 'and then works');
select pg_temp.logout();
select pg_temp.login('secA');
select is(pg_temp.see('boat-a','AUS200','registration') || ': ' || pg_temp.see('boat-a','AUS200','note'), 'sent_back: No certificate', 'the club sees why');
select is(pg_temp.try(format('select check_boat(%L, true)', pg_temp.v('boat2'))), '42501', 'only the registrar checks');
select pg_temp.logout();
select pg_temp.login('cls');
select lives_ok(format('select check_boat(%L, true, null, %L, %L)', pg_temp.v('boat2'), 'AUS201', '61'), 'the registrar checks it, and corrects its numbers');
select pg_temp.logout();
select pg_temp.login('secA');
select is(pg_temp.see('boat-a','AUS201','checked') || ' ' || pg_temp.see('boat-a','AUS201','sail_no'), 'true 61', 'the club sees them');
select matches(pg_temp.save('boat-a', 'b2', '{"hrn":"AUS299"}'), 'The class association has checked this boat', 'and cannot change them');
select is(length(pg_temp.save('boat-a', 'b2', '{"hrn":"AUS201","sail_no":"61","sail_no_type":"class","colour":"Red"}')), 36, 'but changes the rest');
select lives_ok(format('select retire_boat(%L, true)', pg_temp.v('boat2')), 'the club retires the boat');
select is(pg_temp.see('boat-a','AUS201','registration'), 'retired', 'it shows as retired');
select is(pg_temp.save('boat-a', null, '{"class":"IOM","hrn":"AUS201"}'), 'Hull number AUS201 belongs to a retired boat', 'and its number stays taken');
select lives_ok(format('select retire_boat(%L, false)', pg_temp.v('boat2')), 'until it comes back');
select pg_temp.logout();

-- ------------------------------------------------------------ Feed
insert into club_data_config (club_id, area, source) values (pg_temp.t('boat-a'), 'boats', 'feed');
create function pg_temp.feed(variadic p_rows jsonb[]) returns jsonb language sql as $$ select svc_feed_boats(pg_temp.t('boat-a'), to_jsonb(p_rows)) $$;
create function pg_temp.first(p jsonb, k text) returns text language sql as $$ select p -> 'results' -> 0 ->> k $$;
select pg_temp.login('secA');
select is(pg_temp.save('boat-a', 'b2', '{"colour":"Blue"}'), 'This club''s own system keeps its boats, so change them there', 'a Feed club changes boats in its own system');
select pg_temp.logout();
select is((svc_feed_boats(pg_temp.t('boat-a'), '[{"ext_id":"10","class":"DF65","sail_no":"12","owner_ext_id":"ann","colour":"White"},{"class":"IOM"},{"ext_id":"11"},{"ext_id":"12","class":"XX"},{"ext_id":"13","class":"DF65","hrn":"13","colour":"xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx"},{"ext_id":"14","class":"DF65","active":"perhaps"},{"ext_id":"15","class":"DF65","owner_ext_id":"zzz"}]') -> 'summary')::text, '{"created": 2, "updated": 0, "rejected": 5, "unchanged": 0}', 'the Feed adds boats and refuses what it cannot use');
insert into kv select 'reasons', (select string_agg(r ->> 'code', ' ' order by r ->> 'code') from sync_log l, jsonb_array_elements(l.reasons) r where l.club_id = pg_temp.t('boat-a'));
select is((select v from kv where k = 'reasons'), 'BOAT_REFUSED EXT_ID_MISSING INVALID_FIELD INVALID_FORMAT MISSING_FIELD', 'with a code for each');
select is(pg_temp.first(pg_temp.feed('{"ext_id":"15","class":"DF65","owner_ext_id":"zzz"}'), 'warning'), 'owner_ext_id is not a member you have sent, so the owner is not set', 'an unknown owner is a warning');
select is(pg_temp.first(pg_temp.feed('{"ext_id":"10","class":"DF65","sail_no":"12","owner_ext_id":"ann","colour":"White"}'), 'status'), 'unchanged', 'the same row again changes nothing');
select is(pg_temp.first(pg_temp.feed('{"ext_id":"10","class":"DF65","hrn":"777","sail_no":"12","owner_ext_id":"ann","colour":"White"}'), 'registration'), 'registered', 'a hull number completes it');
select is((svc_feed_boats(pg_temp.t('boat-w'), '[{"ext_id":"w1","class":"DF65","hrn":"777","owner_ext_id":"wes"}]') #>> '{results,0,owner_status}'), 'waiting', 'a club in another State finds the same boat, and its owner waits');
select is((select count(*)::int from boats where hrn = '777'), 1, 'so there is one record');
update boats set class_checked_at = now(), hrn = '778' where hrn = '777';
select is(pg_temp.first(pg_temp.feed('{"ext_id":"10","class":"DF65","hrn":"777","sail_no":"13","owner_ext_id":"ann","colour":"Green"}'), 'status'), 'updated', 'after the class registrar has corrected a boat');
select is((select hrn || ' ' || colour || ' ' || (select number from sail_numbers n where n.boat_id = boats.id and to_date is null) from boats where hrn = '778'), '778 Green 12', 'the club''s system changes the rest and not the numbers');
select is(pg_temp.first(pg_temp.feed('{"ext_id":"10","deleted":true}'), 'status'), 'updated', 'a boat that left is ended');
select is(jsonb_array_length(svc_feed_status(pg_temp.t('boat-a'), '2020-01-01', false, true) -> 'boats'), 2, 'status lists the club''s boats');
select is(svc_feed_status(pg_temp.t('boat-a'), '2020-01-01', true) ? 'boats', false, 'only for a key that may send them');
update feature_flags set enabled = false where key = 'members' and scope_org_id = pg_temp.t('nsw');
select is(pg_temp.feed('{"ext_id":"10","class":"DF65"}') ->> 'error', 'MEMBERS_CLOSED', 'nothing while the State is closed');

-- ------------------------------------------------------------ merging two records of one person
select pg_temp.login('reg');
select lives_ok(format('select merge_people(%L, %L)', pg_temp.t('ann'), pg_temp.t('annT')), 'the State merges two records of a boat owner');
select pg_temp.logout();
select is((select o.person_id from boat_owners o where o.boat_id = pg_temp.v('boat2') and status = 'current'), pg_temp.t('ann'), 'and the boat moves to the one that stays');

select * from finish();
rollback;
