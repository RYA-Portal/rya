-- Phase 3, steps 4 and 5: results go in, are checked, and come out.
-- Design: approval-results-publish.md, race-result-capture.md, security-privacy.md.
-- Typed in, from a file, from a club's own system or from the race day page, results all come in through save_results and follow the same path:
-- draft, provisional (public, marked as such), then final by the club, and for a State, Regional or National event approved by the State or ARYA.
insert into public.feature_flags (key, scope_org_id, enabled) select 'results', id, false from public.orgs where type in ('state','national');

-- ---------------------------------------------------------------- who
-- Results hold people's names, so each State opens them when it is ready. ARYA's own events follow ARYA's switch.
create function app.results_open(p_org uuid) returns boolean
language sql stable security definer set search_path = '' as $$
  select app.flag('results', coalesce(o.state_id, o.id)) from public.orgs o where o.id = p_org
$$;
create function app.can_write_results(p_event uuid) returns boolean
language sql stable security definer set search_path = '' as $$
  select exists (select 1 from public.events e where e.id = p_event and (app.is_system_admin()
    or app.has_role(e.org_id, array['club_admin','race_officer','results_officer','class_registrar','state_admin','state_results_officer'])
    or (e.tier = 'national' and app.is_national(array['arya_admin','arya_events']))
    or (e.tier in ('state','regional') and app.has_state_role(e.state_id, array['state_admin','state_results_officer']))))
$$;
-- The same body that approves the Notice of Race. Nobody approves a club's own event, or an event the approver runs itself.
create function app.results_approver(p_event uuid) returns uuid
language sql stable security definer set search_path = '' as $$
  select nullif(app.nor_approver(e.id), e.org_id) from public.events e where e.id = p_event
$$;
create function app.can_decide_results(p_event uuid) returns boolean
language sql stable security definer set search_path = '' as $$
  select exists (select 1 from public.events e where e.id = p_event and e.tier <> 'club' and (app.is_system_admin()
    or (e.tier = 'national' and app.is_national(array['arya_admin','arya_events']))
    or (e.tier <> 'national' and app.has_state_role(e.state_id, array['state_admin','results_approver']))))
$$;
create function app.can_read_results(p_event uuid) returns boolean
language sql stable security definer set search_path = '' as $$ select app.can_write_results(p_event) or app.can_read_event(p_event) $$;
-- Series and formats.
create function app.can_run_series(p_org uuid) returns boolean
language sql stable security definer set search_path = '' as $$
  select app.is_system_admin() or app.has_role(p_org, array['club_admin','race_officer','results_officer','class_registrar','state_admin','state_results_officer','arya_admin','arya_events'])
    or app.has_state_role((select state_id from public.orgs where id = p_org and type = 'club'), array['state_admin'])
$$;
create function app.results_ready(p_event uuid) returns public.events
language plpgsql security definer set search_path = '' as $$
declare e public.events;
begin
  if not app.can_write_results(p_event) then raise exception 'You cannot change the results of this event' using errcode = '42501'; end if;
  select * into e from public.events where id = p_event for update;
  if not app.results_open(e.org_id) then raise exception 'Results are not open in this State yet' using errcode = '22023'; end if;
  if e.status = 'withdrawn' then raise exception 'This event is cancelled' using errcode = '22023'; end if;
  return e;
end $$;
create function app.results_note(p_set uuid, p_action text, p_note text default null) returns void
language sql security definer set search_path = '' as $$
  insert into public.event_audit (event_id, action, changed_fields, by_user, source)
  select event_id, p_action, jsonb_strip_nulls(jsonb_build_object('results_version', jsonb_build_array(null, version), 'note', case when p_note is not null then jsonb_build_array(null, p_note) end)), auth.uid(), case when auth.uid() is null then source else 'portal' end from public.result_sets where id = p_set
$$;

-- ---------------------------------------------------------------- who sailed
create function app.plain_name(p text) returns text
language sql immutable set search_path = '' as $$ select lower(regexp_replace(btrim(p), '\s+', ' ', 'g')) $$;
-- The one person a helm can be: by ARYA number and family name, or by full name with their boat, the host club, the club they are entered from, or, for a State, Regional or National event, the only member there with that name. Two that fit is nobody.
create function app.match_helm(p_event uuid, p_helm text, p_arya text, p_sail text, p_class uuid, p_club text) returns uuid
language sql stable security definer set search_path = '' as $$
  with n as (select p.id from public.people p where p.anonymised_at is null and app.plain_name(p.given_name || ' ' || p.family_name) = app.plain_name(p_helm)),
  a as (select p.id, 1 as try from public.people p where p.arya_no = upper(p_arya) and app.plain_name(p_helm) like '%' || app.plain_name(p.family_name)
    union select n.id, 2 from n join public.boat_owners o on o.person_id = n.id and o.status = 'current' join public.boats b on b.id = o.boat_id and b.class_id = p_class where upper(app.sail_no(b.id)) = upper(p_sail)
    union select n.id, 3 from n join public.state_members sm on sm.person_id = n.id join public.memberships m on m.state_member_id = sm.id and m.status = 'active' join public.events e on e.id = p_event and e.org_id = m.club_id
    union select n.id, 4 from n join public.state_members sm on sm.person_id = n.id join public.memberships m on m.state_member_id = sm.id and m.status = 'active' join public.orgs c on c.id = m.club_id and lower(btrim(p_club)) in (lower(c.name), lower(c.short_name))
    union select n.id, 5 from n join public.state_members sm on sm.person_id = n.id join public.memberships m on m.state_member_id = sm.id and m.status = 'active' join public.events e on e.id = p_event and (e.tier = 'national' or (e.tier <> 'club' and e.state_id = m.state_id))),
  t as (select try, min(id::text)::uuid as id, count(distinct id) as n from a group by try)
  select id from t where n = 1 order by try limit 1
$$;
create function app.match_boat(p_person uuid, p_class uuid, p_sail text, p_org uuid) returns uuid
language sql stable security definer set search_path = '' as $$
  select min(b.id::text)::uuid from public.boats b where b.class_id = p_class and b.retired_at is null and upper(app.sail_no(b.id)) = upper(p_sail)
    and case when p_person is null then exists (select 1 from public.club_boats c where c.boat_id = b.id and c.club_id = p_org and c.ended_at is null) else app.boat_owner(b.id) = p_person end having count(*) = 1
$$;

-- ---------------------------------------------------------------- saving
-- p: {format_id, report, protest_until, hearing_open, reason_code, reason, external_ref,
--     entries: [{fleet, sail_no, helm, crew, club, class, arya_no, is_guest, ext_ref}],
--     races: [{no, fleet, type, weight, status, results: [{e, place, code, points, pct, adjust}]}]}. e is the entry's place in the list, from 0.
create function app.write_set(p_set uuid, p jsonb) returns void
language plpgsql security definer set search_path = '' as $$
declare s public.result_sets; e public.events; f jsonb; r record; x record; v_ids uuid[] := '{}'; v_id uuid; v_person uuid; v_class uuid; v_only uuid; v_key text; v_race uuid; v_spec jsonb; v_old uuid;
begin
  select * into s from public.result_sets where id = p_set; select * into e from public.events where id = s.event_id; f := s.format;
  v_old := (select id from public.result_sets where event_id = e.id and id <> s.id order by version desc limit 1);
  if jsonb_typeof(p -> 'entries') is distinct from 'array' or jsonb_typeof(p -> 'races') is distinct from 'array' then raise exception 'These results cannot be read' using errcode = '22023'; end if;
  if jsonb_array_length(p -> 'entries') > 300 or jsonb_array_length(p -> 'races') > 200 then raise exception 'Too many boats or races for one event' using errcode = '22023'; end if;
  delete from public.races where set_id = s.id; delete from public.result_entries where set_id = s.id;
  -- An event for one class needs no class on each line.
  v_only := case when cardinality(e.class_ids) = 1 then e.class_ids[1] end;
  for r in select v, i from jsonb_array_elements(p -> 'entries') with ordinality u(v, i) order by i loop
    if app.clean(r.v, 'helm') is null then raise exception 'Line %: the helm''s name is missing', r.i using errcode = '22023'; end if;
    if app.clean(r.v, 'sail_no') is null then raise exception 'Line %, %: the sail number is missing', r.i, app.clean(r.v, 'helm') using errcode = '22023'; end if;
    v_class := coalesce((select id from public.classes where upper(code) = upper(app.clean(r.v, 'class')) or lower(name) = lower(app.clean(r.v, 'class')) limit 1), v_only);
    v_person := coalesce((select o.person_id from public.result_entries o where o.set_id = v_old and app.plain_name(o.helm) = app.plain_name(r.v ->> 'helm') and o.sail_no = app.clean(r.v, 'sail_no') and o.person_id is not null limit 1),
      app.match_helm(e.id, app.clean(r.v, 'helm'), app.clean(r.v, 'arya_no'), app.clean(r.v, 'sail_no'), v_class, app.clean(r.v, 'club')));
    v_key := coalesce(v_person::text, 'n:' || app.plain_name(r.v ->> 'helm'));
    if exists (select 1 from public.result_entries where set_id = s.id and fleet = coalesce(app.clean(r.v, 'fleet'), '') and helm_key = v_key) then raise exception '% is in the list twice. Each helm has one line', app.clean(r.v, 'helm') using errcode = '22023'; end if;
    insert into public.result_entries (set_id, fleet, sail_no, helm, crew, club, class_id, person_id, boat_id, is_guest, ext_ref, start_offset)
    values (s.id, coalesce(app.clean(r.v, 'fleet'), ''), upper(left(app.clean(r.v, 'sail_no'), 20)), left(regexp_replace(app.clean(r.v, 'helm'), '\s+', ' ', 'g'), 160), left(app.clean(r.v, 'crew'), 200), left(app.clean(r.v, 'club'), 120), v_class, v_person,
      app.match_boat(v_person, v_class, app.clean(r.v, 'sail_no'), e.org_id), v_person is null and coalesce(r.v ->> 'is_guest' = 'true', false), left(app.clean(r.v, 'ext_ref'), 60),
      coalesce((select o.start_offset from public.result_entries o where o.set_id = v_old and o.helm_key = v_key and o.class_id is not distinct from v_class limit 1), app.start_offset(e.id, v_key, v_class))) returning id into v_id;
    v_ids := v_ids || v_id;
  end loop;
  for r in select v from jsonb_array_elements(p -> 'races') u(v) loop
    v_spec := app.race_spec(f -> 'specs', (r.v ->> 'no')::int);
    insert into public.races (set_id, race_no, fleet, type, weight, status, updated_by) values (s.id, (r.v ->> 'no')::int, coalesce(app.clean(r.v, 'fleet'), ''), coalesce(app.clean(r.v, 'type'), v_spec ->> 'type', 'scratch'),
      coalesce((r.v ->> 'weight')::numeric, (v_spec ->> 'weight')::numeric, 1), coalesce(app.clean(r.v, 'status'), 'sailed'), auth.uid()) returning id into v_race;
    for x in select v from jsonb_array_elements(coalesce(r.v -> 'results', '[]')) u(v) loop
      v_id := v_ids[(x.v ->> 'e')::int + 1];
      if v_id is null or (select fleet from public.result_entries where id = v_id) <> coalesce(app.clean(r.v, 'fleet'), '') then raise exception 'Race %: a boat that is not in the list, or not in this fleet', r.v ->> 'no' using errcode = '22023'; end if;
      if app.clean(x.v, 'code') is not null and not exists (select 1 from public.scoring_codes where code = upper(app.clean(x.v, 'code'))) then raise exception 'Race %: the code % is not known', r.v ->> 'no', x.v ->> 'code' using errcode = '22023'; end if;
      insert into public.results (race_id, entry_id, place, code, given_points, penalty_pct, start_adjust)
      values (v_race, v_id, (x.v ->> 'place')::int, upper(app.clean(x.v, 'code')), (x.v ->> 'points')::numeric, (x.v ->> 'pct')::numeric, coalesce((x.v ->> 'adjust')::numeric, 0));
    end loop;
  end loop;
  perform app.score_set(s.id);
exception
  when unique_violation then raise exception 'A race number, or a boat in a race, is there twice' using errcode = '22023';
  when check_violation or invalid_text_representation or numeric_value_out_of_range or not_null_violation then raise exception 'One of the places or numbers cannot be right: %', sqlerrm using errcode = '22023';
end $$;

-- Makes or replaces the event's draft. What the public sees stays as it is.
create function app.save_results(p_event uuid, p jsonb, p_source text) returns uuid
language plpgsql security definer set search_path = '' as $$
declare s public.result_sets; v_format uuid; v_org uuid := (select org_id from public.events where id = p_event);
begin
  v_format := coalesce(nullif(p ->> 'format_id', '')::uuid, (select x.format_id from app.handicap_rules(p_event) h join public.series x on x.id = h.series_id), (select id from public.racing_formats where org_id is null and name = 'Scratch'));
  if not exists (select 1 from public.racing_formats where id = v_format and (org_id is null or org_id = v_org)) then raise exception 'Choose one of your club''s formats, or a standard one' using errcode = '22023'; end if;
  if exists (select 1 from public.result_sets where event_id = p_event and status = 'submitted') then raise exception 'These results are being checked. Take them back to change them' using errcode = '22023'; end if;
  select * into s from public.result_sets where event_id = p_event and status = 'draft';
  if s.id is null then
    insert into public.result_sets (event_id, version, source, format) values (p_event, 1 + coalesce((select max(version) from public.result_sets where event_id = p_event), 0), p_source, '{}') returning * into s;
  end if;
  update public.result_sets set source = p_source, format_id = v_format, format = app.format_json(v_format), report = left(nullif(btrim(p ->> 'report'), ''), 4000), protest_until = nullif(p ->> 'protest_until', '')::timestamptz,
    hearing_open = coalesce(p ->> 'hearing_open' = 'true', false), reason_code = nullif(p ->> 'reason_code', ''), reason = left(nullif(btrim(p ->> 'reason'), ''), 500), external_ref = left(nullif(btrim(p ->> 'external_ref'), ''), 120) where id = s.id;
  perform app.write_set(s.id, p);
  return s.id;
end $$;
create function public.save_results(p_event_id uuid, p_results jsonb, p_source text default 'typed') returns uuid
language plpgsql security definer set search_path = '' as $$
declare e public.events := app.results_ready(p_event_id);
begin
  if p_source not in ('typed','file') then raise exception 'Say if these were typed or came from a file' using errcode = '22023'; end if;
  if e.tier = 'club' and app.area_source(e.org_id, 'results') <> 'portal' then raise exception 'This club''s results come from its own system. Change them there' using errcode = '22023'; end if;
  return app.save_results(e.id, p_results, p_source);
end $$;

create function public.delete_results(p_set_id uuid) returns void
language plpgsql security definer set search_path = '' as $$
declare v_event uuid := (select event_id from public.result_sets where id = p_set_id);
begin
  if v_event is null or not app.can_write_results(v_event) then raise exception 'You cannot change the results of this event' using errcode = '42501'; end if;
  delete from public.result_sets where id = p_set_id and status = 'draft';
  if not found then raise exception 'Only a draft can be deleted' using errcode = '22023'; end if;
end $$;

-- ---------------------------------------------------------------- checks
-- stop: has to be put right before the results are final. The others are for the person who checks them.
create function app.results_problems(p_set uuid) returns table (stop boolean, problem text)
language sql stable security definer set search_path = '' as $$
  with s as (select r.*, e.start_date, e.end_date, e.tier, e.state_id, e.class_ids, e.org_id, e.nor_url, (r.format ->> 'min_boats')::int as least from public.result_sets r join public.events e on e.id = r.event_id where r.id = p_set),
  e as (select n.* from public.result_entries n where n.set_id = p_set)
  select true, 'The event has not started' from s where s.start_date > (now() at time zone 'Australia/Sydney')::date
  union all select true, 'No race has a result yet. A race needs ' || s.least || ' boats' from s where not exists (select 1 from public.races c where c.set_id = p_set and c.counted)
  union all select true, 'Protests can still be lodged until ' || to_char(s.protest_until at time zone 'Australia/Sydney', 'FMDD Mon, HH24:MI') from s where s.protest_until > now()
  union all select true, 'A hearing is still open' from s where s.hearing_open
  union all select true, count(*) || case when count(*) = 1 then ' helm is' else ' helms are' end || ' not matched to a member: ' || string_agg(e.helm, ', ' order by e.helm) || '. Check the names, or mark them as guests' from e where e.person_id is null and not e.is_guest having count(*) > 0
  union all select true, 'Say what has changed since the published results, and why' from s where (s.reason is null or s.reason_code is null) and exists (select 1 from public.result_sets o where o.event_id = s.event_id and o.status = 'published')
  union all select false, 'Race ' || string_agg(distinct c.race_no::text, ', ') || ' had too few boats and does not count' from public.races c where c.set_id = p_set and c.status = 'sailed' and not c.counted having count(*) > 0
  union all select false, e.helm || ' has no result in any race' from e where coalesce(e.sailed, 0) = 0 and not exists (select 1 from public.results t where t.entry_id = e.id)
  union all select false, e.helm || ' sailed ' || coalesce(k.code, 'a class nobody named') || ', which is not a class of this event' from e cross join s left join public.classes k on k.id = e.class_id where cardinality(s.class_ids) > 0 and not (coalesce(e.class_id = any (s.class_ids), false))
  union all select false, 'The event has no Notice of Race' from s where s.tier <> 'club' and s.nor_url is null and not exists (select 1 from public.nors n where n.event_id = s.event_id and n.status = 'published')
  union all select false, e.helm || ' is a guest' from e cross join s where e.is_guest and s.tier <> 'club'
  union all select false, e.helm || ' was not an approved member on the day' from e cross join s where s.tier <> 'club' and e.person_id is not null
    and not exists (select 1 from public.state_members sm join public.memberships m on m.state_member_id = sm.id join public.seasons n on n.id = m.season_id where sm.person_id = e.person_id and m.status = 'active' and s.start_date between n.start_date and n.end_date)
  union all select false, e.helm || ': boat ' || e.sail_no || ' is not registered' from e cross join s left join public.boats b on b.id = e.boat_id where s.tier <> 'club' and e.person_id is not null and b.hrn is null
$$;

-- ---------------------------------------------------------------- the path to published
create function app.tell_results(p_code text, p_set uuid, p_note text, p_also uuid default null) returns void
language plpgsql security definer set search_path = '' as $$
declare e public.events; v_mail text; v_version int; v_host text;
begin
  select v.* into e from public.result_sets r join public.events v on v.id = r.event_id where r.id = p_set;
  select version into v_version from public.result_sets where id = p_set; v_host := (select name from public.orgs where id = e.org_id);
  for v_mail in
    select * from app.org_recipients(e.org_id, array['club_admin','race_officer','results_officer','class_registrar','state_results_officer']) where p_also is null
    union select * from app.org_recipients(p_also, array['state_admin','results_approver','arya_admin','arya_events']) where p_also is not null
    union select lower(u.email) from public.result_sets r join auth.users u on u.id = r.submitted_by where r.id = p_set and p_also is null
  loop
    perform app.queue_email(p_code, case when p_also is not null then p_also else coalesce(e.state_id, e.org_id) end, v_mail, jsonb_build_object('event', e.name, 'host', v_host, 'dates', app.event_dates(e.id), 'version', v_version, 'note', coalesce(p_note, '')), 'event', e.id, p_set || p_code || clock_timestamp()::text);
  end loop;
end $$;

create function app.publish_results(p_set uuid) returns void
language plpgsql security definer set search_path = '' as $$
declare s public.result_sets;
begin
  select * into s from public.result_sets where id = p_set for update;
  update public.result_sets set status = 'replaced' where event_id = s.event_id and id <> s.id and status in ('provisional','published');
  update public.result_sets set status = 'published', published_at = clock_timestamp(), posted_at = coalesce(posted_at, clock_timestamp()), comment = null where id = s.id;
  perform app.results_note(s.id, 'results_published', s.reason);
  perform app.score_series_of(s.event_id);
end $$;

-- Provisional: public, and marked as not final.
create function app.post_results(p_set uuid) returns void
language plpgsql security definer set search_path = '' as $$
declare s public.result_sets;
begin
  select * into s from public.result_sets where id = p_set;
  if s.status <> 'draft' then raise exception 'Only a draft can be posted' using errcode = '22023'; end if;
  if exists (select 1 from public.result_sets where event_id = s.event_id and status = 'published') then raise exception 'This event has published results. Finish this version to replace them' using errcode = '22023'; end if;
  if not exists (select 1 from public.races where set_id = s.id and status = 'sailed') then raise exception 'Add at least one race first' using errcode = '22023'; end if;
  update public.result_sets set status = 'replaced' where event_id = s.event_id and status = 'provisional';
  update public.result_sets set status = 'provisional', posted_at = clock_timestamp() where id = s.id;
  perform app.results_note(s.id, 'results_provisional');
  perform app.score_series_of(s.event_id);
end $$;
create function public.post_results(p_set_id uuid) returns void
language plpgsql security definer set search_path = '' as $$
begin
  perform app.results_ready((select event_id from public.result_sets where id = p_set_id)); perform app.post_results(p_set_id);
end $$;

-- The host says they are final. A club's own event is published. The State or ARYA checks the others first.
create function app.finish_results(p_set uuid) returns text
language plpgsql security definer set search_path = '' as $$
declare s public.result_sets; v_stop text; v_to uuid;
begin
  select * into s from public.result_sets where id = p_set for update;
  if s.status not in ('draft','provisional') then raise exception 'These results have been sent already' using errcode = '22023'; end if;
  if s.status = 'provisional' and exists (select 1 from public.result_sets where event_id = s.event_id and status = 'draft') then raise exception 'There is a newer draft. Finish that one, or delete it' using errcode = '22023'; end if;
  perform app.score_set(s.id);
  select string_agg(problem, '; ') into v_stop from app.results_problems(s.id) where stop;
  if v_stop is not null then raise exception 'Not ready yet: %', v_stop using errcode = '22023'; end if;
  update public.result_sets set submitted_by = auth.uid(), submitted_at = clock_timestamp(), decided_by = null, decided_at = null, comment = null where id = s.id;
  v_to := app.results_approver(s.event_id);
  if v_to is null then perform app.publish_results(s.id); return 'published'; end if;
  update public.result_sets set status = 'replaced' where event_id = s.event_id and status = 'provisional' and id <> s.id;
  update public.result_sets set status = 'submitted', posted_at = coalesce(posted_at, clock_timestamp()) where id = s.id;
  perform app.results_note(s.id, 'results_submitted'); perform app.tell_results('RESULTS_SUBMITTED', s.id, null, v_to); perform app.score_series_of(s.event_id);
  return 'submitted';
end $$;
create function public.finish_results(p_set_id uuid) returns text
language plpgsql security definer set search_path = '' as $$
begin
  perform app.results_ready((select event_id from public.result_sets where id = p_set_id)); return app.finish_results(p_set_id);
end $$;

-- Back to the host: still public as provisional, unless published results are there already.
create function app.back_to_host(p_set uuid, p_comment text) returns void
language sql security definer set search_path = '' as $$
  update public.result_sets s set comment = p_comment, status = case when exists (select 1 from public.result_sets o where o.event_id = s.event_id and o.status = 'published') then 'draft' else 'provisional' end where s.id = p_set
$$;
create function public.take_back_results(p_set_id uuid) returns void
language plpgsql security definer set search_path = '' as $$
declare s public.result_sets;
begin
  perform app.results_ready((select event_id from public.result_sets where id = p_set_id));
  select * into s from public.result_sets where id = p_set_id for update;
  if s.status <> 'submitted' then raise exception 'These results are not waiting for a decision' using errcode = '22023'; end if;
  perform app.back_to_host(s.id, null); perform app.results_note(s.id, 'results_taken_back');
end $$;

insert into public.approval_processes values ('RESULTS_PUBLISH', 'Results', 'club');
insert into public.approval_steps values ('RESULTS_PUBLISH', 1, 'state', 'results_approver');
create function public.decide_results(p_set_id uuid, p_approve boolean, p_comment text default null) returns void
language plpgsql security definer set search_path = '' as $$
declare s public.result_sets; e public.events; v_stop text; v_comment text := left(nullif(btrim(p_comment), ''), 1000);
begin
  select * into s from public.result_sets where id = p_set_id;
  if s.id is null or not app.can_decide_results(s.event_id) then raise exception 'You cannot decide these results' using errcode = '42501'; end if;
  select * into e from public.events where id = s.event_id for update; select * into s from public.result_sets where id = p_set_id for update;
  if s.status <> 'submitted' then raise exception 'These results are no longer waiting for a decision' using errcode = '22023'; end if;
  if not p_approve and v_comment is null then raise exception 'Say what the host needs to fix' using errcode = '22023'; end if;
  if p_approve then
    select string_agg(problem, '; ') into v_stop from app.results_problems(s.id) where stop;
    if v_stop is not null then raise exception 'Not ready yet: %', v_stop using errcode = '22023'; end if;
  end if;
  insert into public.approvals (process_code, entity, entity_id, from_org_id, to_org_id, decision, comment, submitted_by, decided_by, decided_at)
  values ('RESULTS_PUBLISH', 'result_set', s.id, e.org_id, app.results_approver(e.id), case when p_approve then 'approved' else 'returned' end, v_comment, s.submitted_by, auth.uid(), now());
  update public.result_sets set decided_by = auth.uid(), decided_at = now() where id = s.id;
  if p_approve then perform app.publish_results(s.id); perform app.tell_results('RESULTS_PUBLISHED', s.id, s.reason);
  else perform app.back_to_host(s.id, v_comment); perform app.results_note(s.id, 'results_sent_back', v_comment); perform app.tell_results('RESULTS_RETURNED', s.id, v_comment); end if;
end $$;

-- Takes results off the site. A club's own, by the club. Others, by the State or ARYA.
create function public.withdraw_results(p_set_id uuid, p_reason text) returns void
language plpgsql security definer set search_path = '' as $$
declare s public.result_sets; e public.events; v_reason text := left(nullif(btrim(p_reason), ''), 500);
begin
  select * into s from public.result_sets where id = p_set_id for update; select * into e from public.events where id = s.event_id;
  if s.id is null or not (case when e.tier = 'club' or s.status = 'provisional' then app.can_write_results(e.id) else false end or app.can_decide_results(e.id)) then raise exception 'You cannot take down these results' using errcode = '42501'; end if;
  if s.status not in ('provisional','published') then raise exception 'These results are not public' using errcode = '22023'; end if;
  if v_reason is null then raise exception 'Say why. The reason is public' using errcode = '22023'; end if;
  update public.result_sets set status = 'withdrawn', reason = v_reason, decided_by = auth.uid(), decided_at = now() where id = s.id;
  perform app.results_note(s.id, 'results_withdrawn', v_reason); perform app.score_series_of(e.id);
  if s.status = 'published' and e.tier <> 'club' then perform app.tell_results('RESULTS_RETURNED', s.id, 'The results were taken down: ' || v_reason); end if;
end $$;
-- They keep counting until the appeal is decided. The decision is a new version.
create function public.set_results_appeal(p_set_id uuid, p_on boolean) returns void
language plpgsql security definer set search_path = '' as $$
declare v_event uuid := (select event_id from public.result_sets where id = p_set_id and status = 'published');
begin
  if v_event is null or not (app.can_write_results(v_event) or app.can_decide_results(v_event)) then raise exception 'You cannot change these results' using errcode = '42501'; end if;
  update public.result_sets set under_appeal = p_on where id = p_set_id; perform app.results_note(p_set_id, case when p_on then 'results_appeal' else 'results_appeal_over' end);
end $$;

-- Who a helm is, without a new version: no place changes. p: {person_id} or {is_guest} or {helm} or {club}. Only someone the club or State may see can be chosen.
create function public.fix_result_entry(p_entry_id uuid, p jsonb) returns void
language plpgsql security definer set search_path = '' as $$
declare n public.result_entries; s public.result_sets; v_person uuid := nullif(p ->> 'person_id', '')::uuid;
begin
  select * into n from public.result_entries where id = p_entry_id; select * into s from public.result_sets where id = n.set_id for update;
  if s.id is null or not (app.can_write_results(s.event_id) or app.can_decide_results(s.event_id)) then raise exception 'You cannot change these results' using errcode = '42501'; end if;
  if s.status not in ('draft','provisional','submitted','published') then raise exception 'These results have been replaced' using errcode = '22023'; end if;
  if v_person is not null and v_person not in (select app.visible_people()) then raise exception 'Choose one of your own members' using errcode = '42501'; end if;
  begin
    update public.result_entries set person_id = case when p ? 'person_id' then v_person else person_id end, is_guest = case when v_person is not null then false when p ? 'is_guest' then p ->> 'is_guest' = 'true' else is_guest end,
      helm = coalesce(left(app.clean(p, 'helm'), 160), helm), club = case when p ? 'club' then left(app.clean(p, 'club'), 120) else club end where id = n.id;
  exception when unique_violation then raise exception 'That person is already in these results' using errcode = '22023'; end;
  if v_person is not null then update public.result_entries set boat_id = app.match_boat(v_person, class_id, sail_no, (select org_id from public.events where id = s.event_id)) where id = n.id; end if;
  if s.status <> 'draft' then perform app.results_note(s.id, 'results_name_fixed'); perform app.score_series_of(s.event_id); end if;
end $$;
create function public.guests_in_results(p_set_id uuid) returns void
language plpgsql security definer set search_path = '' as $$
declare v_event uuid := (select event_id from public.result_sets where id = p_set_id and status in ('draft','provisional'));
begin
  if v_event is null or not app.can_write_results(v_event) then raise exception 'You cannot change these results' using errcode = '42501'; end if;
  update public.result_entries set is_guest = true where set_id = p_set_id and person_id is null;
end $$;

-- Everything the Portal's results screen shows.
create function public.results_sheet(p_event_id uuid) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
begin
  if not app.can_read_results(p_event_id) then raise exception 'You cannot open these results' using errcode = '42501'; end if;
  return (select jsonb_build_object('open', app.results_open(e.org_id), 'write', app.can_write_results(e.id), 'decide', app.can_decide_results(e.id), 'approver', (select name from public.orgs where id = app.results_approver(e.id)),
    'source', case when e.tier = 'club' then app.area_source(e.org_id, 'results') else 'portal' end, 'series', (select x.format_id from app.handicap_rules(e.id) h join public.series x on x.id = h.series_id),
    'sets', (select coalesce(jsonb_agg(to_jsonb(r) - array['format','created_by','submitted_by','decided_by'] || jsonb_build_object('format_name', r.format ->> 'name', 'system', r.format ->> 'system', 'problems', case when r.status in ('draft','provisional','submitted') then (select coalesce(jsonb_agg(jsonb_build_object('stop', p.stop, 'text', p.problem) order by p.stop desc), '[]') from app.results_problems(r.id) p) end) order by r.version desc), '[]') from public.result_sets r where r.event_id = e.id)) from public.events e where e.id = p_event_id);
end $$;
create function public.result_lines(p_set_id uuid) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
begin
  if not app.can_read_results((select event_id from public.result_sets where id = p_set_id)) then raise exception 'You cannot open these results' using errcode = '42501'; end if;
  return jsonb_build_object(
    'races', (select coalesce(jsonb_agg(jsonb_build_object('no', c.race_no, 'fleet', c.fleet, 'type', c.type, 'weight', c.weight, 'status', c.status, 'counted', c.counted) order by c.fleet, c.race_no), '[]') from public.races c where c.set_id = p_set_id),
    'entries', (select coalesce(jsonb_agg(jsonb_build_object('id', n.id, 'fleet', n.fleet, 'sail_no', n.sail_no, 'helm', n.helm, 'crew', n.crew, 'club', n.club, 'class', k.code, 'person_id', n.person_id, 'is_guest', n.is_guest, 'ext_ref', n.ext_ref, 'gross', n.gross, 'nett', n.nett, 'rank', n.rank,
      'scores', (select coalesce(jsonb_object_agg(c.race_no, jsonb_strip_nulls(jsonb_build_object('place', t.place, 'code', t.code, 'points', t.points, 'given', t.given_points, 'pct', t.penalty_pct, 'adjust', nullif(t.start_adjust, 0), 'dropped', nullif(t.dropped, false), 'before', t.offset_before, 'after', t.offset_after))), '{}') from public.results t join public.races c on c.id = t.race_id where t.entry_id = n.id))
      order by n.fleet, n.rank, n.sail_no), '[]') from public.result_entries n left join public.classes k on k.id = n.class_id where n.set_id = p_set_id));
end $$;

-- Helms to choose from: the club's members with their boats, and whoever sailed in its results in the last 2 years. For a State event, in that State's results.
create function public.results_helms(p_event_id uuid) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare e public.events;
begin
  if not app.can_write_results(p_event_id) then raise exception 'You cannot change the results of this event' using errcode = '42501'; end if;
  select * into e from public.events where id = p_event_id;
  return (select coalesce(jsonb_agg(jsonb_build_object('helm', helm, 'sail_no', sail_no, 'class', class, 'club', club) order by helm), '[]') from (
    select distinct on (app.plain_name(helm), class) helm, sail_no, class, club from (
      select n.helm, n.sail_no, k.code as class, n.club, v.start_date as at from public.result_entries n join public.result_sets r on r.id = n.set_id and r.status in ('provisional','submitted','published') join public.events v on v.id = r.event_id left join public.classes k on k.id = n.class_id
      where v.start_date > current_date - 730 and v.id <> e.id and n.helm <> 'Name withheld' and (v.org_id = e.org_id or (e.tier <> 'club' and v.tier <> 'club' and v.state_id = e.state_id)) and (cardinality(e.class_ids) = 0 or n.class_id = any (e.class_ids))
      union all select p.given_name || ' ' || p.family_name, app.sail_no(b.id), k.code, null, '1900-01-01' from public.club_boats c join public.boats b on b.id = c.boat_id and b.retired_at is null join public.classes k on k.id = b.class_id join public.people p on p.id = app.boat_owner(b.id)
      where c.club_id = e.org_id and c.ended_at is null and app.club_has(e.org_id, p.id) and app.sail_no(b.id) is not null and (cardinality(e.class_ids) = 0 or b.class_id = any (e.class_ids))) x
    order by app.plain_name(helm), class, at desc) y);
end $$;

-- ---------------------------------------------------------------- formats and series
create function public.save_format(p_org_id uuid, p_id uuid, p jsonb) returns uuid
language plpgsql security definer set search_path = '' as $$
declare v_id uuid;
begin
  if not app.can_run_series(p_org_id) then raise exception 'You cannot change these formats' using errcode = '42501'; end if;
  if not app.valid_drops(coalesce(p ->> 'drop_after', '')) then raise exception 'Write the drops like 4,8,16 or 4,8,+8' using errcode = '22023'; end if;
  if not app.valid_specs(p -> 'specs') then raise exception 'Check the races: each needs a type, a count and a weight, and a handicap race needs its start times' using errcode = '22023'; end if;
  if p_id is null then insert into public.racing_formats (org_id, name, specs) values (p_org_id, btrim(p ->> 'name'), p -> 'specs') returning id into v_id;
  else v_id := (select id from public.racing_formats where id = p_id and org_id = p_org_id); if v_id is null then raise exception 'A standard format cannot be changed. Make a copy' using errcode = '42501'; end if; end if;
  update public.racing_formats set name = btrim(p ->> 'name'), description = nullif(btrim(p ->> 'description'), ''), system = coalesce(p ->> 'system', 'low'), drop_after = coalesce(p ->> 'drop_after', ''), turnout = coalesce(p ->> 'turnout' = 'true', false) and p ->> 'system' = 'high',
    duty_average = coalesce(p ->> 'duty_average' = 'true', false), min_boats = coalesce((p ->> 'min_boats')::int, 4), specs = p -> 'specs', ext_ref = nullif(btrim(p ->> 'ext_ref'), ''), active = coalesce(p ->> 'active' = 'true', true) where id = v_id;
  perform app.score_series(id) from public.series where format_id = v_id and status = 'active';
  return v_id;
end $$;

create function public.save_series(p_org_id uuid, p_id uuid, p jsonb) returns uuid
language plpgsql security definer set search_path = '' as $$
declare v_id uuid := p_id; v_slug text; v_season uuid := nullif(p ->> 'season_id', '')::uuid; v_format uuid := nullif(p ->> 'format_id', '')::uuid; v_slot uuid := nullif(p ->> 'club_series_id', '')::uuid; v_base text; v_n int := 1;
begin
  if not app.can_run_series(p_org_id) then raise exception 'You cannot change these series' using errcode = '42501'; end if;
  if p_id is not null and not exists (select 1 from public.series where id = p_id and org_id = p_org_id) then raise exception 'This series was not found' using errcode = '42501'; end if;
  if not exists (select 1 from public.racing_formats where id = v_format and (org_id is null or org_id = p_org_id)) then raise exception 'Choose a format' using errcode = '22023'; end if;
  if not exists (select 1 from public.seasons s join public.orgs o on o.id = p_org_id where s.id = v_season and s.org_id in (o.id, o.state_id)) then raise exception 'Choose a season' using errcode = '22023'; end if;
  if v_slot is not null and not exists (select 1 from public.club_series where id = v_slot and club_id = p_org_id) then raise exception 'Choose one of your own series in the calendar' using errcode = '22023'; end if;
  if not app.valid_drops(coalesce(p ->> 'drop_after', '')) then raise exception 'Write the drops like 4,8,16 or 4,8,+8' using errcode = '22023'; end if;
  if v_id is null then
    v_base := app.slugify(p ->> 'name'); v_slug := v_base;
    while exists (select 1 from public.series where org_id = p_org_id and season_id = v_season and slug = v_slug) loop v_n := v_n + 1; v_slug := v_base || '-' || v_n; end loop;
    insert into public.series (org_id, season_id, name, slug, format_id) values (p_org_id, v_season, btrim(p ->> 'name'), v_slug, v_format) returning id into v_id;
  end if;
  begin
    update public.series set name = btrim(p ->> 'name'), club_series_id = v_slot, format_id = v_format, drop_after = coalesce(p ->> 'drop_after', ''), min_races = coalesce((p ->> 'min_races')::int, 4), eligible_starters = (p ->> 'eligible_starters')::int,
      restrictions = app.clean_restrictions(coalesce(p -> 'restrictions', '{}')), recalc = nullif(p ->> 'recalc', ''), carry = nullif(p ->> 'carry', ''), medal_round = coalesce(p ->> 'medal_round' = 'true', false) where id = v_id;
  exception when unique_violation then raise exception 'That calendar series already has its results here for this season' using errcode = '22023'; end;
  if p ? 'events' then
    delete from public.series_events where series_id = v_id;
    insert into public.series_events (series_id, event_id, races) select v_id, e.id, coalesce(x ->> 'races', 'all') from jsonb_array_elements(p -> 'events') x join public.events e on e.id = (x ->> 'id')::uuid and (e.org_id = p_org_id or e.state_id = p_org_id or e.state_id = (select state_id from public.orgs where id = p_org_id)) on conflict do nothing;
  end if;
  perform app.score_series(v_id);
  return v_id;
end $$;
create function public.finish_series(p_id uuid, p_done boolean) returns void
language plpgsql security definer set search_path = '' as $$
declare s public.series;
begin
  select * into s from public.series where id = p_id for update;
  if s.id is null or not app.can_run_series(s.org_id) then raise exception 'You cannot change this series' using errcode = '42501'; end if;
  if p_done and exists (select 1 from app.series_days(s.id) d join public.result_sets r on r.id = d.set_id where r.status <> 'published') then raise exception 'Some race days in this series are still provisional. Finish their results first' using errcode = '22023'; end if;
  update public.series set status = case when p_done then 'completed' else 'active' end, completed_at = case when p_done then now() end where id = s.id;
  perform app.score_series(s.id);
end $$;
create function public.delete_series(p_id uuid) returns void
language plpgsql security definer set search_path = '' as $$
begin
  if not exists (select 1 from public.series where id = p_id and app.can_run_series(org_id)) then raise exception 'You cannot change this series' using errcode = '42501'; end if;
  delete from public.series where id = p_id;   -- the results of its race days stay
end $$;
create function public.series_table(p_id uuid) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare s public.series := (select x from public.series x where x.id = p_id);
begin
  if s.id is null or not (app.can_run_series(s.org_id) or app.can_read_org(s.org_id)) then raise exception 'You cannot open this series' using errcode = '42501'; end if;
  return jsonb_build_object('days', (select coalesce(jsonb_agg(jsonb_build_object('id', e.id, 'name', e.name, 'date', e.start_date, 'status', r.status, 'picked', exists (select 1 from public.series_events p where p.series_id = s.id and p.event_id = e.id), 'races', d.races) order by d.n), '[]') from app.series_days(s.id) d join public.events e on e.id = d.event_id left join public.result_sets r on r.id = d.set_id),
    'lines', (select coalesce(jsonb_agg(jsonb_build_object('rank', t.rank, 'helm', n.helm, 'sail_no', n.sail_no, 'club', n.club, 'gross', t.gross, 'nett', t.nett, 'sailed', t.sailed, 'qualified', t.qualified, 'days', t.days) order by t.rank nulls last, t.nett, n.helm), '[]') from public.series_standings t join public.result_entries n on n.id = t.entry_id where t.series_id = s.id),
    'left_out', (select coalesce(jsonb_agg(distinct jsonb_build_object('helm', n.helm, 'why', app.not_eligible(s.id, n.id))), '[]') from app.series_days(s.id) d join public.result_entries n on n.set_id = d.set_id where app.not_eligible(s.id, n.id) is not null));
end $$;
create function public.set_handicap_rules(p_club_id uuid, p_recalc text, p_carry text) returns void
language plpgsql security definer set search_path = '' as $$
begin
  if not app.can_run_series(p_club_id) then raise exception 'You cannot change this club''s handicap rules' using errcode = '42501'; end if;
  insert into public.club_handicap_settings (club_id, recalc, carry) values (p_club_id, p_recalc, p_carry) on conflict (club_id) do update set recalc = excluded.recalc, carry = excluded.carry;
end $$;

-- ---------------------------------------------------------------- when people change
-- Someone whose record is removed after 7 years keeps their places, without their name.
create function app.withhold_old_names() returns trigger
language plpgsql security definer set search_path = '' as $$
begin update public.result_entries set helm = 'Name withheld', crew = null where person_id = new.id; return null; end $$;
create trigger withhold_old_names after update of anonymised_at on public.people for each row when (new.anonymised_at is not null and old.anonymised_at is null) execute function app.withhold_old_names();
-- The same as before, and results move to the record that stays.
create or replace function public.merge_people(p_keep uuid, p_drop uuid) returns void
language plpgsql security definer set search_path = '' as $$
declare k public.people; d public.people; s record; c record; v_sm uuid;
begin
  if p_keep = p_drop then raise exception 'Choose two different people' using errcode = '22023'; end if;
  perform 1 from public.people where id in (p_keep, p_drop) order by id for update;
  select * into k from public.people where id = p_keep; select * into d from public.people where id = p_drop;
  if k.id is null or d.id is null
     or not exists (select 1 from public.state_members where person_id = p_keep and state_id in (select app.member_states()))
     or not exists (select 1 from public.state_members where person_id = p_drop and state_id in (select app.member_states()))
     or exists (select 1 from public.state_members where person_id = p_drop and state_id not in (select app.member_states())) then
    raise exception 'You can merge only people in your own State' using errcode = '42501';
  end if;
  if k.arya_no is not null and d.arya_no is not null then raise exception 'These people have different ARYA numbers' using errcode = '22023'; end if;
  if k.dob <> d.dob then raise exception 'These people have different dates of birth' using errcode = '22023'; end if;
  if k.auth_user_id is not null and d.auth_user_id is not null then raise exception 'Both people sign in to the Portal. Ask the system admin' using errcode = '22023'; end if;

  for s in select * from public.state_members where person_id = p_drop loop
    select id into v_sm from public.state_members where person_id = p_keep and state_id = s.state_id;
    if v_sm is null then update public.state_members set person_id = p_keep where id = s.id; continue; end if;
    -- Both records may be on one club's list for one season. The kept record's row stays.
    for c in select x.id as gone, x.ext_id, y.id as stays from public.memberships x join public.memberships y on y.club_id = x.club_id and y.season_id = x.season_id
             where x.state_member_id = s.id and y.state_member_id = v_sm loop
      delete from public.memberships where id = c.gone;
      update public.memberships set ext_id = coalesce(ext_id, c.ext_id) where id = c.stays;
    end loop;
    update public.memberships set state_member_id = v_sm where state_member_id = s.id;
    update public.state_members t set phone = coalesce(t.phone, o.phone), address = coalesce(t.address, o.address), guardian_name = coalesce(t.guardian_name, o.guardian_name),
      guardian_email = coalesce(t.guardian_email, o.guardian_email), guardian_phone = coalesce(t.guardian_phone, o.guardian_phone) from public.state_members o where t.id = v_sm and o.id = s.id;
    delete from public.state_members where id = s.id;
  end loop;
  -- Boats: one claim for each boat, and one current personal sail number.
  delete from public.boat_owners g where g.person_id = p_drop and g.status in ('claimed','refused')
    and exists (select 1 from public.boat_owners z where z.boat_id = g.boat_id and z.person_id = p_keep and z.status in ('current','claimed','refused'));
  delete from public.boat_owners g where g.person_id = p_keep and g.status in ('claimed','refused')
    and exists (select 1 from public.boat_owners z where z.boat_id = g.boat_id and z.person_id = p_drop and z.status = 'current');
  update public.boat_owners set person_id = p_keep where person_id = p_drop;
  update public.sail_numbers set to_date = current_date where person_id = p_drop and to_date is null
    and exists (select 1 from public.sail_numbers z where z.person_id = p_keep and z.to_date is null);
  update public.sail_numbers set person_id = p_keep where person_id = p_drop;
  update public.consents set person_id = p_keep where person_id = p_drop;
  update public.sensitive_read_log set person_id = p_keep where person_id = p_drop;
  -- Results: both in one event stays as it was entered, because a helm has one line.
  update public.result_entries r set person_id = p_keep where person_id = p_drop and not exists (select 1 from public.result_entries o where o.set_id = r.set_id and o.fleet = r.fleet and o.person_id = p_keep);
  delete from public.people where id = p_drop;
  update public.people set arya_no = coalesce(arya_no, d.arya_no), dob = coalesce(dob, d.dob), email = coalesce(email, d.email), auth_user_id = coalesce(auth_user_id, d.auth_user_id),
    public_name_mode = coalesce(public_name_mode, d.public_name_mode), confirmed_at = coalesce(confirmed_at, d.confirmed_at) where id = p_keep;
end $$;

-- ---------------------------------------------------------------- reminders and emails
alter table public.event_trigger_rules drop constraint event_trigger_rules_trigger_code_check;
alter table public.event_trigger_rules add constraint event_trigger_rules_trigger_code_check check (trigger_code in ('NOR_EARLY','NOR_REQUEST','NOR_WARNING','NOR_OVERDUE','SI_DUE','RESULTS_DUE'));
comment on column public.event_trigger_rules.days is 'Before the event starts. RESULTS_DUE: after it ends.';
insert into public.event_trigger_rules (org_id, trigger_code, days) select id, 'RESULTS_DUE', 3 from public.orgs where type = 'national';

-- Behind the same switch as the other event reminders. Results that wait for a State: after 5 days, and after 10 to its admins.
create function app.remind_results() returns int
language plpgsql security definer set search_path = '' as $$
declare e record; v_n int := 0; v_mail text; v_days int; v_to uuid; v_code text;
begin
  if app.setting('event_reminders') is distinct from 'true' then return 0; end if;
  for e in select v.*, (now() at time zone v.time_zone)::date - v.end_date as since from public.events v join public.orgs h on h.id = v.org_id
    where v.tier <> 'club' and v.status in ('sanctioned','completed') and v.results_url is null and v.end_date between current_date - 60 and current_date and app.results_open(v.org_id) and not exists (select 1 from public.result_sets r where r.event_id = v.id and r.status <> 'draft') loop
    if e.since >= app.trigger_days(e.state_id, 'RESULTS_DUE') then
      insert into public.event_reminders (event_id, trigger_code, start_date) values (e.id, 'RESULTS_DUE', e.start_date) on conflict do nothing;
      if found then v_n := v_n + 1;
        for v_mail in select * from app.org_recipients(e.org_id, array['club_admin','race_officer','results_officer','class_registrar','state_results_officer']) loop
          perform app.queue_email('RESULTS_DUE', coalesce(e.state_id, e.org_id), v_mail, jsonb_build_object('event', e.name, 'host', (select name from public.orgs where id = e.org_id), 'dates', app.event_dates(e.id), 'days', e.since || ' days'), 'event', e.id, 'RESULTS_DUE' || e.start_date);
        end loop;
      end if;
    end if;
  end loop;
  for e in select r.id as set_id, r.submitted_at, r.version, v.* from public.result_sets r join public.events v on v.id = r.event_id where r.status = 'submitted' and r.submitted_at < now() - interval '5 days' loop
    v_days := extract(day from now() - e.submitted_at); v_to := app.results_approver(e.id); v_code := case when v_days >= 10 then 'RESULTS_LATE_' else 'RESULTS_WAIT_' end || e.version;
    insert into public.event_reminders (event_id, trigger_code, start_date) values (e.id, v_code, e.start_date) on conflict do nothing;
    if found then v_n := v_n + 1;
      for v_mail in select * from app.org_recipients(v_to, case when v_days >= 10 then array['state_admin','arya_admin'] else array['state_admin','results_approver','arya_admin','arya_events'] end) loop
        perform app.queue_email('RESULTS_WAITING', v_to, v_mail, jsonb_build_object('event', e.name, 'host', (select name from public.orgs where id = e.org_id), 'dates', app.event_dates(e.id), 'days', v_days || ' days'), 'event', e.id, v_code || e.submitted_at);
      end loop;
    end if;
  end loop;
  return v_n;
end $$;
select cron.schedule('rya-results', '25 16 * * *', 'select app.remind_results()');

insert into public.email_templates (code, subject, body, kind, name, about, area, level, fields, needs) values
  ('RESULTS_SUBMITTED', 'Results to check: {{event}}', '{{host}} has sent the final results of {{event}}, {{dates}}. Open Portal > Approvals to approve them or send them back.', 'transactional', null, null, null, null, '{}', '{}'),
  ('RESULTS_RETURNED', 'Results sent back: {{event}}', E'The results of {{event}}, {{dates}}, need a change before they are final:\n\n{{note}}\n\nChange them in the Portal, then send them again.', 'transactional', 'Results sent back', 'The host, when its results need a change.', 'Results', 'state', '{event,host,dates,note}', '{event,note}'),
  ('RESULTS_PUBLISHED', 'Results published: {{event}}', 'The results of {{event}} ({{host}}), {{dates}}, are approved and published. {{note}}', 'notice', 'Results published', 'The host, when its results are approved.', 'Results', 'state', '{event,host,dates,note}', '{event}'),
  ('RESULTS_DUE', 'Results needed: {{event}}', E'{{event}} ended {{days}} ago, on {{dates}}, and has no results in the Portal yet.\n\nOpen the event''s results in the Portal to add them.', 'notice', 'Results reminder', 'The host, after an event. The State chooses the day in Key dates.', 'Results', 'state', '{event,host,dates,days}', '{event}'),
  ('RESULTS_WAITING', 'Results have waited {{days}}: {{event}}', 'The results of {{event}}, run by {{host}}, {{dates}}, have waited {{days}} for a decision. Open Portal > Approvals.', 'transactional', null, null, null, null, '{}', '{}');
create or replace function app.email_path(p_code text, p_org uuid, p_type text, p_entity uuid) returns text
language sql stable security definer set search_path = '' as $$
  select coalesce(case
    when p_type = 'ticket' then '/support/' || p_entity
    when p_code in ('NEW_CLUB_SUBMITTED','NOR_SUBMITTED','RESULTS_SUBMITTED','RESULTS_WAITING') then '/org/' || p_org || '/approvals'
    when p_code = 'NOR_TO_ARYA' then '/org/' || p_org || '/nor/' || p_entity
    when p_code in ('NOR_RETURNED','NOR_REMINDER','SI_REMINDER') then (select '/org/' || e.org_id || '/nor/' || e.id from public.events e where e.id = p_entity)
    when p_code in ('RESULTS_RETURNED','RESULTS_PUBLISHED','RESULTS_DUE') then (select '/org/' || e.org_id || '/results/' || e.id from public.events e where e.id = p_entity)
    when p_type = 'season_nor' then (select '/org/' || n.club_id || '/season-nor/' || n.season_id from public.season_nors n where n.id = p_entity) end, '/')
$$;

-- ---------------------------------------------------------------- what the public sees
-- Someone's name as they want it. Nobody has chosen: adults in full, and anyone under 18, or whose age or record we do not have, by initial.
-- A view and not a function, because visitors can call no functions.
create view app.shown_names as
  select n.id as entry_id, case when p.anonymised_at is not null or p.public_name_mode = 'hidden' or n.helm = 'Name withheld' then 'Name withheld'
    when p.id is null then left(btrim(n.helm), 1) || '.' || coalesce(' ' || substring(btrim(n.helm) from '\s+(.*)$'), '')
    when p.public_name_mode = 'full' or (p.public_name_mode is null and p.dob <= e.start_date - interval '18 years') then p.given_name || ' ' || p.family_name
    else left(p.given_name, 1) || '. ' || p.family_name end as name
  from public.result_entries n join public.result_sets r on r.id = n.set_id join public.events e on e.id = r.event_id left join public.people p on p.id = n.person_id;
revoke all on app.shown_names from public, anon, authenticated;
create view public.results_public with (security_barrier) as
  select r.id, r.event_id, r.version, r.status, r.posted_at, r.published_at, r.report, r.protest_until, r.under_appeal, r.reason, r.reason_code, r.format ->> 'name' as format, r.format ->> 'system' as system, r.format ->> 'drop_after' as drop_after,
    case when r.status <> 'withdrawn' then (select jsonb_agg(jsonb_build_object('no', c.race_no, 'fleet', c.fleet, 'type', c.type, 'status', c.status, 'counted', c.counted) order by c.fleet, c.race_no) from public.races c where c.set_id = r.id) end as races
  from public.result_sets r join public.events e on e.id = r.event_id join public.orgs h on h.id = e.org_id
  where h.status in ('active','lapsed') and exists (select 1 from public.feature_flags f where f.key = 'results' and f.enabled and f.scope_org_id = coalesce(h.state_id, h.id)) and (
    r.status = 'published' or (r.status in ('provisional','submitted') and not exists (select 1 from public.result_sets o where o.event_id = r.event_id and o.status = 'published'))
    or (r.status = 'withdrawn' and not exists (select 1 from public.result_sets o where o.event_id = r.event_id and (o.status in ('provisional','submitted','published') or (o.status = 'withdrawn' and o.version > r.version)))));
create view public.result_lines_public with (security_barrier) as
  select n.id, n.set_id, n.fleet, n.rank, n.sail_no, w.name, k.code as class, n.club, n.gross, n.nett,
    (select jsonb_object_agg(c.race_no, jsonb_strip_nulls(jsonb_build_object('points', t.points, 'code', t.code, 'dropped', nullif(t.dropped, false)))) from public.results t join public.races c on c.id = t.race_id where t.entry_id = n.id and c.counted) as scores
  from public.result_entries n join public.results_public r on r.id = n.set_id and r.status <> 'withdrawn' join app.shown_names w on w.entry_id = n.id left join public.classes k on k.id = n.class_id;
create view public.series_public with (security_barrier) as
  select s.id, s.org_id, s.name, s.slug, n.label as season, f.name as format, f.system, s.drop_after, s.min_races, s.status, s.scored_at from public.series s join public.seasons n on n.id = s.season_id join public.racing_formats f on f.id = s.format_id join public.orgs h on h.id = s.org_id
  where h.status in ('active','lapsed') and exists (select 1 from public.feature_flags g where g.key = 'results' and g.enabled and g.scope_org_id = coalesce(h.state_id, h.id)) and exists (select 1 from public.series_standings t where t.series_id = s.id);
create view public.series_lines_public with (security_barrier) as
  select t.series_id, t.rank, n.sail_no, w.name, k.code as class, n.club, t.gross, t.nett, t.sailed, t.qualified, t.days
  from public.series_standings t join public.series_public s on s.id = t.series_id join public.result_entries n on n.id = t.entry_id join app.shown_names w on w.entry_id = n.id left join public.classes k on k.id = n.class_id;

-- ---------------------------------------------------------------- access
do $$
declare t text;
begin
  foreach t in array array['scoring_codes','racing_formats','club_handicap_settings','series','series_events','result_sets','result_entries','races','results','series_standings'] loop
    execute format('alter table public.%I enable row level security', t);
    execute format('revoke all on public.%I from anon, authenticated', t);
    execute format('grant select on public.%I to authenticated', t);
    execute format('grant all on public.%I to service_role', t);
  end loop;
end $$;
-- Read only. Every change goes through the functions above.
create policy read on public.scoring_codes for select to authenticated using (true);
create policy read on public.racing_formats for select to authenticated using (org_id is null or app.can_read_org(org_id) or app.can_run_series(org_id));
create policy read on public.club_handicap_settings for select to authenticated using (app.can_read_org(club_id));
create policy read on public.series for select to authenticated using (app.can_read_org(org_id));
create policy read on public.series_events for select to authenticated using (exists (select 1 from public.series s where s.id = series_id));
create policy read on public.series_standings for select to authenticated using (exists (select 1 from public.series s where s.id = series_id));
create policy read on public.result_sets for select to authenticated using (app.can_read_results(event_id));
create policy read on public.result_entries for select to authenticated using (exists (select 1 from public.result_sets s where s.id = set_id));
create policy read on public.races for select to authenticated using (exists (select 1 from public.result_sets s where s.id = set_id));
create policy read on public.results for select to authenticated using (exists (select 1 from public.races c where c.id = race_id));
select app.audit(t) from unnest(array['racing_formats','series','club_handicap_settings']) t;
revoke all on public.results_public, public.result_lines_public, public.series_public, public.series_lines_public from anon, authenticated;
grant select on public.results_public, public.result_lines_public, public.series_public, public.series_lines_public to anon, authenticated, service_role;

do $$
declare r record; v_public text[] := array['save_results','delete_results','post_results','finish_results','take_back_results','decide_results','withdraw_results','set_results_appeal','fix_result_entry','guests_in_results','results_sheet','result_lines','results_helms','save_format','save_series','finish_series','delete_series','series_table','set_handicap_rules'];
  v_app text[] := array['valid_drops','drops','valid_specs','race_spec','offset_step','score_races','handicap_rules','start_offset','score_set','public_set','series_days','clean_restrictions','not_eligible','format_json','score_series','score_series_of',
    'results_open','can_write_results','results_approver','can_decide_results','can_read_results','can_run_series','results_ready','results_note','plain_name','match_helm','match_boat','write_set','save_results','results_problems','tell_results','publish_results','post_results','finish_results','back_to_host','withhold_old_names','remind_results'];
begin
  for r in select p.oid::regprocedure as f, n.nspname, p.proname from pg_proc p join pg_namespace n on n.oid = p.pronamespace where (n.nspname = 'public' and p.proname = any (v_public)) or (n.nspname = 'app' and p.proname = any (v_app)) loop
    execute format('revoke execute on function %s from public, anon, authenticated', r.f);
    if r.nspname = 'public' or r.proname in ('can_read_results','can_run_series') then execute format('grant execute on function %s to authenticated', r.f); end if;
  end loop;
end $$;

-- ---------------------------------------------------------------- help
insert into public.help_articles (org_id, slug, audience, category, title, body_md, status, sort)
select id, v.slug, 'public', 'Results', v.title, v.body, 'published', v.sort
from public.orgs, (values
('race-results', 'Put race results on the site', 90, $md$Race officers and results officers do this in the Portal, under **Results**.

1. Open the event. Type each boat's place in each race, or a code such as DNF. You can also choose **Read a file** for a CSV from Sailwave, TopYacht or a spreadsheet.
2. Choose **Save draft**. Nobody outside your club or State sees a draft.
3. Look at the list of things to do. **Not matched** means the Portal does not know who a helm is. Choose it to find the member, or say they are a guest.
4. Choose **Show as provisional** to put them on the event's page while protests are open.
5. Choose **Finish**. A club day is published. For a State or Regional event the State checks the results first.

**To correct published results**, choose **Correct these results** and say what changed. The old version stays public until the new one is published.

**Names:** each member chooses in My sailing record how their name shows. Guests and people under 18 show as an initial and a family name.$md$),
('race-series', 'Score a series', 91, $md$In the Portal, open **Results** and choose **Add a series**.

A series has race days, a format and rules about who can be in it.

- **Race days:** all the days of a series from your Season screen, or days you choose one by one.
- **Format:** Scratch, Handicap, Hybrid 2-5, Pursuit, or a copy that you change to suit your club. It says how races are scored and how many are dropped in a day.
- **Who can be in it:** classes, members, under 18, registered boats, sail numbers or named helms.

The table works itself out each time a race day's results change. It says **Provisional** until every day is published. Each helm has one line, whichever boat they sail.

**Codes:** a boat that does not finish or start scores the number of boats that sailed that day, plus one. DUTY gives a race officer the average of their other races that day.$md$)) as v (slug, title, sort, body)
where type = 'national';
