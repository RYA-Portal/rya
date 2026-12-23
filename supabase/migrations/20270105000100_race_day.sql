-- Race day: results recorded race by race at the water's edge. They are the event's draft until someone posts them.

-- Who has the page open, and the race they are recording. A note for the others, not a lock.
create table public.race_day_people (
  set_id uuid not null references public.result_sets(id) on delete cascade, user_id uuid not null references auth.users(id) on delete cascade,
  race_no int not null, seen_at timestamptz not null default now(), primary key (set_id, user_id)
);
alter table public.race_day_people enable row level security;
revoke all on public.race_day_people from anon, authenticated;
grant all on public.race_day_people to service_role;

create function app.race_day_draft(p_event uuid) returns uuid
language sql stable security definer set search_path = '' as $$ select id from public.result_sets where event_id = p_event and status = 'draft' $$;
-- Someone who sails today and is in the entries can record races when no race officer is there. Nothing else.
create function app.sails_today(p_event uuid) returns boolean
language sql stable security definer set search_path = '' as $$
  select exists (select 1 from public.events e join public.result_sets s on s.event_id = e.id and s.status = 'draft' join public.result_entries n on n.set_id = s.id join public.people p on p.id = n.person_id
    where e.id = p_event and p.auth_user_id = auth.uid() and (now() at time zone e.time_zone)::date between e.start_date and e.end_date)
$$;
-- Everything that has to be true before anything is written. p_officer: only the host's race people.
create function app.race_day_ready(p_event uuid, p_officer boolean) returns public.events
language plpgsql security definer set search_path = '' as $$
declare e public.events; v_officer boolean := app.can_write_results(p_event);
begin
  if not v_officer and (p_officer or not app.sails_today(p_event)) then raise exception 'You cannot change the results of this event' using errcode = '42501'; end if;
  select * into e from public.events where id = p_event for update;
  if not app.results_open(e.org_id) then raise exception 'Results are not open in this State yet' using errcode = '22023'; end if;
  if e.status = 'withdrawn' then raise exception 'This event is cancelled' using errcode = '22023'; end if;
  if e.start_date > (now() at time zone e.time_zone)::date + 7 then raise exception 'This event is more than a week away' using errcode = '22023'; end if;
  if e.tier = 'club' and app.area_source(e.org_id, 'results') <> 'portal' then raise exception 'This club''s results come from its own system. Record them there' using errcode = '22023'; end if;
  return e;
end $$;

-- The race days this person can open: three days back, to finish one, and a week ahead.
create function public.race_days() returns jsonb
language sql stable security definer set search_path = '' as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', e.id, 'name', e.name, 'start_date', e.start_date, 'end_date', e.end_date, 'start_time', e.start_time, 'venue', coalesce((select name from public.venues where id = e.venue_id), e.venue_text), 'host', o.name, 'officer', w.officer,
      'classes', (select coalesce(jsonb_agg(k.code order by k.sort), '[]') from public.classes k where k.id = any (e.class_ids)),
      'status', (select s.status from public.result_sets s where s.event_id = e.id and s.status <> 'replaced' order by s.version desc limit 1), 'races', (select count(distinct c.race_no) from public.races c where c.set_id = app.race_day_draft(e.id)),
      'entries', (select count(*) from public.result_entries n where n.set_id = app.race_day_draft(e.id))) order by e.start_date, e.start_time nulls first, e.name), '[]')
  from public.events e join public.orgs o on o.id = e.org_id cross join lateral (select app.can_write_results(e.id) as officer) w
  where e.end_date >= current_date - 3 and e.start_date <= current_date + 8 and e.status <> 'withdrawn' and app.results_open(e.org_id) and (e.tier <> 'club' or app.area_source(e.org_id, 'results') = 'portal') and (w.officer or app.sails_today(e.id))
$$;

-- Everything the page shows. p_race: the race this person is recording, told to the others.
create function app.race_day(p_event uuid) returns jsonb
language sql stable security definer set search_path = '' as $$
  select jsonb_build_object('event', jsonb_build_object('id', e.id, 'name', e.name, 'org_id', e.org_id, 'start_date', e.start_date, 'end_date', e.end_date, 'classes', (select coalesce(jsonb_agg(k.code order by k.sort), '[]') from public.classes k where k.id = any (e.class_ids))),
    'officer', app.can_write_results(e.id), 'recalc', (select h.recalc from app.handicap_rules(e.id) h), 'final', exists (select 1 from public.result_sets x where x.event_id = e.id and x.status in ('submitted','published')),
    'set', (select to_jsonb(x) from (select r.id, r.version, r.status, r.format, r.report from public.result_sets r where r.id = s.id) x),
    'live', (select jsonb_build_object('version', r.version, 'status', r.status) from public.result_sets r where r.event_id = e.id and r.status in ('provisional','submitted','published') order by r.version desc limit 1),
    'entries', (select coalesce(jsonb_agg(jsonb_build_object('id', n.id, 'fleet', n.fleet, 'sail_no', n.sail_no, 'helm', n.helm, 'club', n.club, 'class', k.code, 'offset', n.start_offset, 'nett', n.nett, 'gross', n.gross, 'rank', n.rank) order by n.fleet, n.rank nulls last, n.sail_no), '[]') from public.result_entries n left join public.classes k on k.id = n.class_id where n.set_id = s.id),
    'races', (select coalesce(jsonb_agg(jsonb_build_object('no', c.race_no, 'fleet', c.fleet, 'type', c.type, 'status', c.status, 'counted', c.counted, 'version', c.version,
        'results', (select coalesce(jsonb_agg(jsonb_strip_nulls(jsonb_build_object('entry', t.entry_id, 'place', t.place, 'code', t.code, 'points', t.points, 'given', t.given_points, 'pct', t.penalty_pct, 'dropped', nullif(t.dropped, false), 'adjust', nullif(t.start_adjust, 0), 'before', t.offset_before, 'after', t.offset_after)) order by t.place, t.code, t.entry_id), '[]') from public.results t where t.race_id = c.id)) order by c.fleet, c.race_no), '[]') from public.races c where c.set_id = s.id),
    'others', (select coalesce(jsonb_agg(jsonb_build_object('name', coalesce((select p.given_name from public.people p where p.auth_user_id = d.user_id limit 1), 'Someone'), 'race', d.race_no)), '[]') from public.race_day_people d where d.set_id = s.id and d.user_id <> auth.uid() and d.seen_at > now() - interval '30 seconds'))
  from public.events e left join lateral (select app.race_day_draft(e.id) as id) s on true where e.id = p_event
$$;
create function public.race_day(p_event_id uuid, p_race int default null) returns jsonb
language plpgsql security definer set search_path = '' as $$
begin
  if not (app.can_write_results(p_event_id) or app.sails_today(p_event_id)) then raise exception 'You cannot open this race day' using errcode = '42501'; end if;
  if p_race is not null and app.race_day_draft(p_event_id) is not null then
    insert into public.race_day_people values (app.race_day_draft(p_event_id), auth.uid(), p_race, now()) on conflict (set_id, user_id) do update set race_no = excluded.race_no, seen_at = excluded.seen_at;
  end if;
  return app.race_day(p_event_id);
end $$;

-- The boats of the day. Each line: {id, sail_no, helm, class, club, fleet}. A line with no id is new. One that is missing is taken out.
create function public.race_day_entries(p_event_id uuid, p_entries jsonb, p_format_id uuid default null) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare e public.events := app.race_day_ready(p_event_id, true); v_set uuid := app.race_day_draft(p_event_id); r jsonb; v_id uuid; v_keep uuid[] := '{}'; v_class uuid; v_person uuid; v_helm text; v_late text; v_format uuid;
begin
  if jsonb_typeof(p_entries) is distinct from 'array' or jsonb_array_length(p_entries) > 300 then raise exception 'These entries cannot be read' using errcode = '22023'; end if;
  if v_set is null then
    if exists (select 1 from public.result_sets where event_id = e.id and status in ('provisional','submitted','published')) then raise exception 'These results are posted. Open them again to go on' using errcode = '22023'; end if;
    v_set := app.save_results(e.id, jsonb_build_object('format_id', p_format_id, 'entries', '[]'::jsonb, 'races', '[]'::jsonb), 'capture');
  elsif p_format_id is not null and p_format_id is distinct from (select format_id from public.result_sets where id = v_set) then
    if not exists (select 1 from public.racing_formats where id = p_format_id and (org_id is null or org_id = e.org_id)) then raise exception 'Choose one of your club''s formats, or a standard one' using errcode = '22023'; end if;
    update public.result_sets set format_id = p_format_id, format = app.format_json(p_format_id) where id = v_set;
  end if;
  for r in select * from jsonb_array_elements(p_entries) loop
    v_helm := left(regexp_replace(app.clean(r, 'helm'), '\s+', ' ', 'g'), 160);
    if v_helm is null or app.clean(r, 'sail_no') is null then raise exception 'Each boat needs a helm and a sail number' using errcode = '22023'; end if;
    v_class := coalesce((select id from public.classes where upper(code) = upper(app.clean(r, 'class'))), case when cardinality(e.class_ids) = 1 then e.class_ids[1] end);
    v_id := nullif(r ->> 'id', '')::uuid;
    if v_id is not null then
      update public.result_entries n set sail_no = upper(left(app.clean(r, 'sail_no'), 20)), helm = v_helm, class_id = v_class, club = left(app.clean(r, 'club'), 120), boat_id = app.match_boat(n.person_id, v_class, app.clean(r, 'sail_no'), e.org_id)
      where n.id = v_id and n.set_id = v_set and (n.sail_no, n.helm, n.class_id, n.club) is distinct from (upper(left(app.clean(r, 'sail_no'), 20)), v_helm, v_class, left(app.clean(r, 'club'), 120));
      if not exists (select 1 from public.result_entries where id = v_id and set_id = v_set) then continue; end if;   -- someone else took it out
    else
      -- Late boats score as absent for the races they missed, three at most.
      if exists (select 1 from public.races where set_id = v_set and fleet = coalesce(app.clean(r, 'fleet'), '') and race_no >= 4) then v_late := concat_ws(', ', v_late, v_helm); continue; end if;
      v_person := app.match_helm(e.id, v_helm, app.clean(r, 'arya_no'), app.clean(r, 'sail_no'), v_class, app.clean(r, 'club'));
      -- Two scorers can add the same helm.
      select id into v_id from public.result_entries where set_id = v_set and fleet = coalesce(app.clean(r, 'fleet'), '') and helm_key = coalesce(v_person::text, 'n:' || app.plain_name(v_helm));
      if v_id is null then
        insert into public.result_entries (set_id, fleet, sail_no, helm, club, class_id, person_id, boat_id, start_offset) values (v_set, coalesce(app.clean(r, 'fleet'), ''), upper(left(app.clean(r, 'sail_no'), 20)), v_helm, left(app.clean(r, 'club'), 120), v_class, v_person, app.match_boat(v_person, v_class, app.clean(r, 'sail_no'), e.org_id),
          app.start_offset(e.id, coalesce(v_person::text, 'n:' || app.plain_name(v_helm)), v_class)) returning id into v_id;
      end if;
    end if;
    v_keep := v_keep || v_id;
  end loop;
  if v_late is not null then raise exception 'Entries close when race 4 starts. Not added: %', v_late using errcode = '22023'; end if;
  if exists (select 1 from public.result_entries n join public.results t on t.entry_id = n.id where n.set_id = v_set and n.id <> all (v_keep)) then
    raise exception '% has a result today, so stays in the list. Give the boat a code in the other races', (select n.helm from public.result_entries n join public.results t on t.entry_id = n.id where n.set_id = v_set and n.id <> all (v_keep) limit 1) using errcode = '22023';
  end if;
  delete from public.result_entries where set_id = v_set and id <> all (v_keep);
  perform app.score_set(v_set);
  return app.race_day(e.id);
exception
  when unique_violation then raise exception 'Two lines are for the same helm' using errcode = '22023';
  when check_violation or invalid_text_representation then raise exception 'One of the boats cannot be saved. Check the name and sail number' using errcode = '22023';
end $$;

-- One race. p: {fleet, type, status, insert, results: [{entry, place, code, points, adjust}]}. p_version: the one this change was made from, 0 for a new race.
-- Someone else saved it first: nothing is written, and stale says so. The same change sent twice counts once.
create function public.race_day_save(p_event_id uuid, p_no int, p_version int, p jsonb) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare e public.events := app.race_day_ready(p_event_id, false); v_set uuid := app.race_day_draft(p_event_id); c public.races; f jsonb; v_spec jsonb; v_fleet text := coalesce(app.clean(p, 'fleet'), ''); v_officer boolean := app.can_write_results(p_event_id); r record; v_bad text; v_same boolean;
begin
  if v_set is null then raise exception 'Choose the boats first' using errcode = '22023'; end if;
  if jsonb_typeof(p -> 'results') is distinct from 'array' or p_no not between 1 and 99 then raise exception 'This race cannot be read' using errcode = '22023'; end if;
  select * into c from public.races where set_id = v_set and fleet = v_fleet and race_no = p_no;
  v_same := c.id is not null and c.status = coalesce(app.clean(p, 'status'), 'sailed') and not exists (
        (select entry_id, place, code from public.results where race_id = c.id except select (x ->> 'entry')::uuid, (x ->> 'place')::int, upper(app.clean(x, 'code')) from jsonb_array_elements(p -> 'results') x)
        union all (select (x ->> 'entry')::uuid, (x ->> 'place')::int, upper(app.clean(x, 'code')) from jsonb_array_elements(p -> 'results') x except select entry_id, place, code from public.results where race_id = c.id));
  if v_same and c.version <> p_version then return app.race_day(e.id); end if;   -- it arrived the first time, and the answer was lost
  if coalesce(p ->> 'insert' = 'true', false) and p_version = 0 then
    if not v_officer then raise exception 'Ask the race officer to add a race in between' using errcode = '42501'; end if;
    for r in select id from public.races where set_id = v_set and fleet = v_fleet and race_no >= p_no order by race_no desc loop update public.races set race_no = race_no + 1, version = version + 1 where id = r.id; end loop;
    c := null;
  elsif coalesce(c.version, 0) <> p_version then
    return app.race_day(e.id) || jsonb_build_object('stale', true);
  elsif c.id is null and p_no > 1 + coalesce((select max(race_no) from public.races where set_id = v_set and fleet = v_fleet), 0) then
    return app.race_day(e.id) || jsonb_build_object('stale', true);
  end if;
  select x ->> 'code' into v_bad from jsonb_array_elements(p -> 'results') x where app.clean(x, 'code') is not null and not exists (select 1 from public.scoring_codes k where k.code = upper(app.clean(x, 'code')) and (v_officer or k.code in ('DNS','DNF','RET','DSQ','DUTY'))) limit 1;
  if v_bad is not null then raise exception 'The code % is not one you can give here', v_bad using errcode = '22023'; end if;
  if (select count(*) from jsonb_array_elements(p -> 'results') x where upper(x ->> 'code') = 'DUTY') > 1 then raise exception 'A race has one race officer' using errcode = '22023'; end if;
  f := (select format from public.result_sets where id = v_set); v_spec := app.race_spec(f -> 'specs', p_no);
  if c.id is null then
    insert into public.races (set_id, race_no, fleet, type, weight, status, updated_by) values (v_set, p_no, v_fleet, coalesce(app.clean(p, 'type'), v_spec ->> 'type', 'scratch'), coalesce((v_spec ->> 'weight')::numeric, 1), coalesce(app.clean(p, 'status'), 'sailed'), auth.uid()) returning * into c;
  else
    update public.races set type = coalesce(app.clean(p, 'type'), type), status = coalesce(app.clean(p, 'status'), 'sailed'), version = version + 1, updated_by = auth.uid(), updated_at = now() where id = c.id returning * into c;
    delete from public.results where race_id = c.id;
  end if;
  if c.status <> 'abandoned' then
    insert into public.results (race_id, entry_id, place, code, given_points, penalty_pct, start_adjust)
    select c.id, n.id, (x ->> 'place')::int, upper(app.clean(x, 'code')), case when v_officer then (x ->> 'points')::numeric end, case when v_officer then (x ->> 'pct')::numeric end, coalesce((x ->> 'adjust')::numeric, 0) from jsonb_array_elements(p -> 'results') x join public.result_entries n on n.id = (x ->> 'entry')::uuid and n.set_id = v_set and n.fleet = v_fleet;
    if (select count(*) from public.results where race_id = c.id) < jsonb_array_length(p -> 'results') then raise exception 'A boat in this race is no longer in the entries' using errcode = '22023'; end if;
  end if;
  update public.result_sets set source = 'capture', updated_at = now() where id = v_set;
  perform app.score_set(v_set);
  return app.race_day(e.id);
exception
  when unique_violation then raise exception 'A boat is in this race twice' using errcode = '22023';
  when check_violation or invalid_text_representation or numeric_value_out_of_range or not_null_violation then raise exception 'One of the places cannot be right' using errcode = '22023';
end $$;
-- Takes a race out. The ones after it move down a number.
create function public.race_day_delete(p_event_id uuid, p_no int, p_version int, p_fleet text default '') returns jsonb
language plpgsql security definer set search_path = '' as $$
declare e public.events := app.race_day_ready(p_event_id, true); v_set uuid := app.race_day_draft(p_event_id); r record;
begin
  delete from public.races where set_id = v_set and fleet = p_fleet and race_no = p_no and version = p_version;
  if not found then return app.race_day(e.id) || jsonb_build_object('stale', true); end if;
  for r in select id from public.races where set_id = v_set and fleet = p_fleet and race_no > p_no order by race_no loop update public.races set race_no = race_no - 1, version = version + 1 where id = r.id; end loop;
  perform app.score_set(v_set);
  return app.race_day(e.id);
end $$;

-- Provisional, on the event's page. The Results screen finishes them, after the protest time.
create function public.race_day_post(p_event_id uuid, p_report text default null) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare e public.events := app.race_day_ready(p_event_id, true); v_set uuid := app.race_day_draft(p_event_id);
begin
  if v_set is null then raise exception 'There is nothing to post yet' using errcode = '22023'; end if;
  update public.result_sets set report = left(nullif(btrim(p_report), ''), 4000) where id = v_set;
  perform app.post_results(v_set);
  return app.race_day(e.id);
end $$;
-- To go on after posting: a new draft with everything in it. What is public stays until the draft is posted.
create function public.race_day_reopen(p_event_id uuid) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare e public.events := app.race_day_ready(p_event_id, true); s public.result_sets; v_new uuid;
begin
  if app.race_day_draft(e.id) is not null then return app.race_day(e.id); end if;
  select * into s from public.result_sets where event_id = e.id and status in ('provisional','submitted','published') order by version desc limit 1;
  if s.id is null then raise exception 'There is nothing to open' using errcode = '22023'; end if;
  if s.status <> 'provisional' then raise exception 'These results are final. Correct them in the Portal, under Results' using errcode = '22023'; end if;
  insert into public.result_sets (event_id, version, source, format_id, format, report, protest_until, hearing_open) values (e.id, 1 + (select max(version) from public.result_sets where event_id = e.id), 'capture', s.format_id, s.format, s.report, s.protest_until, s.hearing_open) returning id into v_new;
  insert into public.result_entries (set_id, fleet, sail_no, helm, crew, club, class_id, person_id, boat_id, is_guest, ext_ref, start_offset) select v_new, fleet, sail_no, helm, crew, club, class_id, person_id, boat_id, is_guest, ext_ref, start_offset from public.result_entries where set_id = s.id;
  insert into public.races (set_id, race_no, fleet, type, weight, status, updated_by) select v_new, race_no, fleet, type, weight, status, updated_by from public.races where set_id = s.id;
  insert into public.results (race_id, entry_id, place, code, given_points, penalty_pct, start_adjust)
  select c.id, n.id, t.place, t.code, t.given_points, t.penalty_pct, t.start_adjust from public.results t join public.races oc on oc.id = t.race_id join public.result_entries o on o.id = t.entry_id join public.races c on c.set_id = v_new and c.fleet = oc.fleet and c.race_no = oc.race_no join public.result_entries n on n.set_id = v_new and n.fleet = o.fleet and n.helm_key = o.helm_key where oc.set_id = s.id;
  perform app.score_set(v_new);
  return app.race_day(e.id);
end $$;

revoke execute on function app.race_day_draft(uuid), app.sails_today(uuid), app.race_day_ready(uuid, boolean), app.race_day(uuid), public.race_days(), public.race_day(uuid, int), public.race_day_entries(uuid, jsonb, uuid), public.race_day_save(uuid, int, int, jsonb), public.race_day_delete(uuid, int, int, text), public.race_day_post(uuid, text), public.race_day_reopen(uuid) from public, anon, authenticated;
grant execute on function public.race_days(), public.race_day(uuid, int), public.race_day_entries(uuid, jsonb, uuid), public.race_day_save(uuid, int, int, jsonb), public.race_day_delete(uuid, int, int, text), public.race_day_post(uuid, text), public.race_day_reopen(uuid) to authenticated;

insert into public.help_articles (org_id, slug, audience, category, title, body_md, status, sort)
select id, 'race-day', 'public', 'Results', 'Record races at the lake', $md$Open the event in the Portal and choose **Race day**, on a phone, tablet or computer. Open it before you leave home, so the page is on your phone.

1. **Entries:** tick who is sailing, or add a guest. Boats can be added until race 4 starts.
2. **Race:** tap the boats as they finish. Tap a boat again to undo it. For a boat that did not finish, choose a code first, or hold the boat down.
3. **Handicap races** show how long each boat waits at the start.
4. **Results** shows the scores so far. **Show as provisional** puts them on the event's page.

**No signal?** Keep going. Races are kept on your phone and sent when the signal is back. Scores show then too. Keep the page open until it says everything is sent.

**More than one scorer** can record at once. If two people save the same race, the page asks which one is right. Someone who is sailing that day, and has a Portal sign-in linked to their record, can also record races.

**Practice** lets you try it with made-up boats. Nothing is saved.$md$, 'published', 89 from public.orgs where type = 'national';
