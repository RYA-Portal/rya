-- A Feed club that already sends to mySailingResults, such as SMMC, does not send to us as well. The Portal reads its
-- events and the links to its results from the mySailingResults public list (John, 23 Dec). Results themselves are Phase 3.

alter table public.club_data_config drop constraint club_data_config_source_check;
alter table public.club_data_config add constraint club_data_config_source_check check (source in ('portal','feed') or (source = 'msr' and area = 'events'));
alter table public.sync_log drop constraint sync_log_source_check;
alter table public.sync_log add constraint sync_log_source_check check (source in ('feed','csv','msr'));
alter table public.club_msr_config add column last_read_at timestamptz;
alter table public.events add column results_url text check (results_url ~ '^https://');

create or replace view public.calendar_public with (security_barrier) as
  select e.id, e.name, e.start_date, e.end_date, e.start_time, e.end_time, e.time_zone, e.tier, e.status,
    e.show_on_state, e.description, e.entry_url, e.source_url, e.sequence, e.updated_at,
    h.id as host_id, h.name as host_name, h.short_name as host_short_name, h.slug as host_slug, h.type as host_type,
    s.slug as state_slug, s.region_code as state_code,
    v.name as venue_name, v.address as venue_address, v.lat as venue_lat, v.lng as venue_lng,
    coalesce(v.name, e.venue_text) as venue_label,
    coalesce((select array_agg(k.code order by k.sort) from public.classes k where k.id = any (e.class_ids)), '{}') as classes,
    -- The old date stays visible for 14 days after a move.
    case when e.moved_at > now() - interval '14 days' then lower(e.replaced_dates) end as moved_from_start,
    case when e.moved_at > now() - interval '14 days' then upper(e.replaced_dates) - 1 end as moved_from_end,
    r.to_start as proposed_start, r.to_end as proposed_end,
    e.results_url
  from public.events e
  join public.orgs h on h.id = e.org_id
  left join public.orgs s on s.id = e.state_id
  left join public.venues v on v.id = e.venue_id
  left join public.schedules sc on sc.id = e.schedule_id
  left join public.event_reschedules r on r.event_id = e.id and r.status = 'pending'
  where h.status in ('active','lapsed') and (sc.id is null or sc.status = 'published');

-- The Portal sends to mySailingResults only for clubs that keep their events here. Migration 0500 named Feed alone.
create or replace function public.set_msr_config(p_club_id uuid, p_enabled boolean, p_msr_club_id int, p_api_key_ref text, p_draft boolean) returns void
language plpgsql security definer set search_path = '' as $$
declare v_ref text;
begin
  if not app.can_edit_org(p_club_id) then raise exception 'You cannot do this for this club' using errcode = '42501'; end if;
  if p_enabled and app.area_source(p_club_id, 'events') <> 'portal' then raise exception 'Your club''s events are not kept in the Portal, so the Portal does not send them to mySailingResults' using errcode = '22023'; end if;
  insert into public.club_msr_config as c (club_id, enabled, msr_club_id, api_key_ref, push_provisional_as_draft)
  values (p_club_id, p_enabled, p_msr_club_id, coalesce(nullif(p_api_key_ref, ''), 'MSR_API_KEY_PORTAL'), p_draft)
  on conflict (club_id) do update set enabled = excluded.enabled, msr_club_id = coalesce(excluded.msr_club_id, c.msr_club_id),
    api_key_ref = coalesce(nullif(p_api_key_ref, ''), c.api_key_ref, 'MSR_API_KEY_PORTAL'), push_provisional_as_draft = excluded.push_provisional_as_draft,
    -- Saving again is how an admin says "the key has been replaced".
    key_status = case when c.key_status = 'rejected' then 'missing' else c.key_status end
  returning c.api_key_ref into v_ref;
  -- The shared key works again for everyone, not only for the club that was saved.
  if v_ref = 'MSR_API_KEY_PORTAL' then update public.club_msr_config set key_status = 'missing' where api_key_ref = v_ref and key_status = 'rejected'; end if;
exception when unique_violation then raise exception 'Another club already uses that mySailingResults club number' using errcode = '22023';
end $$;

create or replace function app.msr_enqueue() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  if new.tier <> 'club' then return null; end if;             -- MSR has not supplied type ids for other tiers
  if app.area_source(new.org_id, 'events') <> 'portal' then return null; end if;   -- they come from the club's own system or from mySailingResults
  if tg_op = 'UPDATE' and new.sequence = old.sequence then return null; end if;
  insert into public.msr_sync_queue (event_id, class_id, club_id)
  select new.id, m.class_id, new.org_id
  from public.club_msr_config c join public.msr_class_map m on m.enabled and m.class_id = any (new.class_ids)
  where c.club_id = new.org_id and c.enabled
    -- Past sessions are not back-filled.
    and new.end_date >= current_date
  on conflict (event_id, class_id) where status = 'pending' do nothing;
  return null;
end $$;

create or replace function public.msr_push_season(p_club_id uuid) returns int
language plpgsql security definer set search_path = '' as $$
declare n int;
begin
  if not app.can_edit_org(p_club_id) then raise exception 'You cannot do this for this club' using errcode = '42501'; end if;
  if app.area_source(p_club_id, 'events') <> 'portal' then raise exception 'Your club''s events are not kept in the Portal, so the Portal does not send them to mySailingResults' using errcode = '22023'; end if;
  if not exists (select 1 from public.club_msr_config where club_id = p_club_id and enabled) then raise exception 'Switch on mySailingResults first' using errcode = '22023'; end if;
  insert into public.msr_sync_queue (event_id, class_id, club_id)
  select e.id, m.class_id, e.org_id from public.events e join public.msr_class_map m on m.enabled and m.class_id = any (e.class_ids)
  where e.org_id = p_club_id and e.tier = 'club' and e.end_date >= current_date
  order by e.start_date
  on conflict (event_id, class_id) where status = 'pending' do nothing;
  get diagnostics n = row_count;
  return n;
end $$;

-- Which clubs to read, and the number mySailingResults knows them by.
create function public.svc_msr_read_clubs() returns jsonb
language sql stable security definer set search_path = '' as $$
  select coalesce(jsonb_agg(jsonb_build_object('club', c.club_id, 'msr_club_id', c.msr_club_id) order by c.msr_club_id), '[]')
  from public.club_msr_config c join public.orgs o on o.id = c.club_id
  where c.msr_club_id is not null and o.status = 'active' and app.area_source(c.club_id, 'events') = 'msr'
$$;

-- p_rows: id, title, start_date, end_date, start_time, end_time, class_id, type_id, cancelled, postponed, venue, results.
-- p_complete: the list of coming events is whole, so one that is missing from it has been removed.
create function public.svc_msr_read(p_club uuid, p_rows jsonb, p_complete boolean) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare r jsonb; v_old public.events; v_id bigint; v_class uuid; v_venue uuid; v_start time; v_end time; v_name text; v_status text; v_url text;
  v_from date; v_to date; v_today date; v_seen bigint[] := '{}'; v_n int; c int := 0; u int := 0; s int := 0; x jsonb := '[]';
begin
  if app.area_source(p_club, 'events') <> 'msr' then return jsonb_build_object('error', 'NOT_READ_FROM_MSR'); end if;
  perform set_config('app.source', 'msr', true);
  select (now() at time zone time_zone)::date into v_today from public.orgs where id = p_club;
  for r in select * from jsonb_array_elements(p_rows) loop
    begin
      v_id := (r ->> 'id')::bigint;
      v_seen := v_seen || v_id;
      -- Regional, State and National events are on the State's calendar already.
      if not exists (select 1 from public.msr_event_type_map t where t.msr_event_type_id = (r ->> 'type_id')::int) then continue; end if;
      v_from := (r ->> 'start_date')::date; v_to := greatest(coalesce((r ->> 'end_date')::date, v_from), v_from);
      v_old := null; v_class := null; v_venue := null;
      select e.* into v_old from public.events e where e.org_id = p_club and (e.ext_id = 'msr:' || v_id
        or exists (select 1 from public.msr_event_links l where l.event_id = e.id and l.msr_event_id = v_id)) order by e.created_at limit 1;
      select m.class_id into v_class from public.msr_class_map m where m.msr_class_id = (r ->> 'class_id')::int;
      select v.id into v_venue from public.venues v where v.org_id = p_club and v.active and starts_with(lower(r ->> 'venue'), lower(v.name)) order by length(v.name) desc limit 1;
      -- Midnight to midnight is how they write "no time given".
      v_start := (r ->> 'start_time')::time; v_end := (r ->> 'end_time')::time;
      if v_start = '00:00' and coalesce(v_end, '00:00') = '00:00' then v_start := v_old.start_time; v_end := v_old.end_time; end if;
      if v_end = '00:00' or (v_from = v_to and v_end <= v_start) then v_end := null; end if;
      -- They have no race day in the name. Keep ours while the rest of the name is the same.
      v_name := btrim(r ->> 'title');
      if starts_with(v_old.name, v_name || ', Race day ') then v_name := v_old.name; end if;
      v_url := case when (r ->> 'results')::boolean then 'https://mysailingresults.com/results/' || v_id else v_old.results_url end;
      v_status := case when (r ->> 'cancelled')::boolean then 'withdrawn' when (r ->> 'postponed')::boolean then 'postponed'
        when v_to < v_today then 'completed' else 'sanctioned' end;
      if v_old.id is null then
        insert into public.events (org_id, ext_id, name, start_date, end_date, start_time, end_time, venue_id, venue_text, class_ids, tier, status, results_url, source)
        values (p_club, 'msr:' || v_id, v_name, v_from, v_to, v_start, v_end, v_venue, case when v_venue is null then nullif(r ->> 'venue', '') end,
          case when v_class is null then '{}' else array[v_class] end, 'club', v_status, v_url, 'msr');
        c := c + 1;
      else
        update public.events e set name = v_name, start_date = v_from, end_date = v_to, start_time = v_start, end_time = v_end, venue_id = v_venue,
          venue_text = case when v_venue is null then nullif(r ->> 'venue', '') end, class_ids = case when v_class is null then e.class_ids else array[v_class] end,
          status = v_status, results_url = v_url, source = 'msr'
        where e.id = v_old.id and (e.name, e.start_date, e.end_date, e.start_time, e.end_time, e.venue_id, e.venue_text, e.class_ids, e.status, e.results_url, e.source)
          is distinct from (v_name, v_from, v_to, v_start, v_end, v_venue, case when v_venue is null then nullif(r ->> 'venue', '') end,
            case when v_class is null then e.class_ids else array[v_class] end, v_status, v_url, 'msr');
        if found then u := u + 1; else s := s + 1; end if;
      end if;
    exception when others then
      x := x || jsonb_build_object('ext_id', r ->> 'id', 'code', sqlstate, 'reason', 'mySailingResults event ' || coalesce(r ->> 'id', '?') || ' could not be read');
    end;
  end loop;
  -- An empty list is more likely a fault at their end than a cleared season, so nothing is taken off then.
  if p_complete and cardinality(v_seen) > 0 then
    update public.events e set status = 'withdrawn'
    where e.org_id = p_club and e.tier = 'club' and e.start_date > v_today and e.status in ('sanctioned','postponed')
      and coalesce(substring(e.ext_id from '^msr:([0-9]+)$')::bigint, (select min(l.msr_event_id) from public.msr_event_links l where l.event_id = e.id)) <> all (v_seen);
    get diagnostics v_n = row_count; u := u + v_n;
  end if;
  update public.club_msr_config set last_read_at = now() where club_id = p_club;
  if c + u + jsonb_array_length(x) > 0 then
    insert into public.sync_log (club_id, area, source, created, updated, unchanged, rejected, reasons) values (p_club, 'events', 'msr', c, u, s, jsonb_array_length(x), x);
  end if;
  return jsonb_build_object('created', c, 'updated', u, 'unchanged', s, 'rejected', jsonb_array_length(x));
end $$;
revoke execute on function public.svc_msr_read_clubs(), public.svc_msr_read(uuid, jsonb, boolean) from public, anon, authenticated;
grant execute on function public.svc_msr_read_clubs(), public.svc_msr_read(uuid, jsonb, boolean) to service_role;

create function app.run_msr_read() returns void
language plpgsql security definer set search_path = '' as $$
begin
  if jsonb_array_length(public.svc_msr_read_clubs()) > 0 then perform app.call_function('msr-read'); end if;
end $$;
revoke execute on function app.run_msr_read() from public, anon, authenticated;
-- Before the hourly site build at 17 minutes past.
select cron.schedule('rya-msr-read', '7 * * * *', 'select app.run_msr_read()');
