-- Phase 4: Regional, State and National events from mySailingResults, beside the calendar kept here (agreed 22 Dec, Q3).
-- Its public list is read once a day for each State. An event that is on the calendar already is matched to it, so nothing shows twice.
-- One that is not is offered to the State to add. For a State that keeps its calendar there, it is added at once. Results come the same
-- way, and always go through the State's approval before they are final or count in a ranking.
-- Design: mysailingresults-integration.md, class-rankings.md.

-- How a State, or ARYA for National events, uses the list. off: not read. match: read and offered. add: missing events are added too.
create table public.msr_calendars (
  org_id uuid primary key references public.orgs(id) on delete cascade,
  mode text not null default 'match' check (mode in ('off','match','add')),
  results boolean not null default true,
  last_read_at timestamptz,
  updated_at timestamptz not null default now()
);
create trigger touch before update on public.msr_calendars for each row execute function app.touch();
insert into public.msr_calendars (org_id) select id from public.orgs where type in ('national','state') on conflict do nothing;

-- What the list last said. The service keeps no contact names, phones, emails or bank details from it.
create table public.msr_found (
  msr_event_id bigint primary key,
  org_id uuid not null references public.orgs(id) on delete cascade,     -- whose calendar it belongs on: the State, or ARYA
  state_id uuid references public.orgs(id) on delete cascade,            -- where it is held
  region text not null,
  tier text not null check (tier in ('regional','state','national')),
  title text not null,
  class_id uuid references public.classes(id),
  start_date date not null,
  end_date date not null check (end_date >= start_date),
  msr_club_id int,
  club_name text,
  venue text,
  status text not null default 'on' check (status in ('on','postponed','cancelled','gone')),
  has_results boolean not null default false,
  entries int, races int,
  event_id uuid unique references public.events(id) on delete set null,
  left_out boolean not null default false,
  seen_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create index msr_found_org on public.msr_found (org_id, start_date);
create trigger touch before update on public.msr_found for each row execute function app.touch();

alter table public.msr_calendars enable row level security;
alter table public.msr_found enable row level security;
create policy read on public.msr_calendars for select to authenticated using (app.can_read_org(org_id));
create policy read on public.msr_found for select to authenticated using (app.can_read_org(org_id));
revoke all on public.msr_calendars, public.msr_found from anon, authenticated;
grant select on public.msr_calendars, public.msr_found to authenticated;
grant all on public.msr_calendars, public.msr_found to service_role;

-- ---------------------------------------------------------------- matching and adding
-- The event on the calendar that is the same one: the same name in the same year, or else the only one of that class on those days.
create function app.msr_same_event(f public.msr_found) returns uuid
language sql stable security definer set search_path = '' as $$
  with e as (
    select v.id, app.plain_name(v.name) = app.plain_name(f.title) and extract(year from v.start_date) = extract(year from f.start_date) as named,
      v.start_date <= f.end_date and v.end_date >= f.start_date and f.class_id = any (v.class_ids) as dated
    from public.events v
    where v.status <> 'withdrawn' and case when f.tier = 'national' then v.tier = 'national' else v.tier in ('state','regional') and v.state_id = f.state_id end
      and v.start_date between f.start_date - 366 and f.start_date + 366 and not exists (select 1 from public.msr_found o where o.event_id = v.id and o.msr_event_id <> f.msr_event_id))
  select coalesce((select min(id::text)::uuid from e where named having count(*) = 1), (select min(id::text)::uuid from e where dated having count(*) = 1))
$$;

-- The host is the club if it is known here by its number or name, and otherwise the State or ARYA.
create function app.msr_host(f public.msr_found) returns uuid
language sql stable security definer set search_path = '' as $$
  select case when f.tier = 'national' then f.org_id else coalesce(
    (select c.club_id from public.club_msr_config c join public.orgs o on o.id = c.club_id where c.msr_club_id = f.msr_club_id and o.state_id = f.state_id and o.status in ('active','lapsed')),
    (select min(o.id::text)::uuid from public.orgs o where o.type = 'club' and o.state_id = f.state_id and o.status in ('active','lapsed') and lower(o.name) = lower(f.club_name) having count(*) = 1), f.org_id) end
$$;

create function app.msr_add_event(p_id bigint) returns uuid
language plpgsql security definer set search_path = '' as $$
declare f public.msr_found; v_id uuid; v_host uuid; v_venue uuid;
begin
  select * into f from public.msr_found where msr_event_id = p_id for update;
  if f.event_id is not null then return f.event_id; end if;
  v_host := app.msr_host(f);
  select v.id into v_venue from public.venues v where v.org_id in (v_host, f.state_id) and v.active and starts_with(lower(f.venue), lower(v.name)) order by length(v.name) desc limit 1;
  perform app.allow_guarded(true);
  insert into public.events (org_id, state_id, ext_id, name, start_date, end_date, venue_id, venue_text, class_ids, tier, status, source_url, results_url, source)
  values (v_host, f.state_id, 'msr:' || p_id, f.title, f.start_date, f.end_date, v_venue, case when v_venue is null then nullif(left(f.venue, 200), '') end, case when f.class_id is null then '{}' else array[f.class_id] end, f.tier,
    case when f.status = 'postponed' then 'postponed' when f.end_date < current_date then 'completed' else 'sanctioned' end, 'https://mysailingresults.com/event/' || p_id, case when f.has_results then 'https://mysailingresults.com/results/' || p_id end, 'msr')
  returning id into v_id;
  perform app.allow_guarded(false);
  update public.msr_found set event_id = v_id, left_out = false where msr_event_id = p_id;
  return v_id;
end $$;

-- ---------------------------------------------------------------- the service
-- Which regions to read now. National events are in the lists of every region, so ARYA's turn reads them all.
create function public.svc_msr_regions() returns jsonb
language sql stable security definer set search_path = '' as $$
  with due as (select o.type, o.region_code from public.msr_calendars c join public.orgs o on o.id = c.org_id where c.mode <> 'off' and o.status <> 'suspended' and (c.last_read_at is null or c.last_read_at < now() - interval '20 hours'))
  select coalesce(jsonb_agg(r order by r), '[]') from (select region_code as r from due where type = 'state'
    union select unnest(array['NSW','VIC','QLD','WA','SA','TAS','ACT','NT']) where exists (select 1 from due where type = 'national')) x
$$;

-- p_rows: id, title, start_date, end_date, class_id, type_id, club_id, club, venue, cancelled, postponed, results, entries, races. The whole list of
-- coming events is in it, so one that is missing has been removed.
create function public.svc_msr_region(p_region text, p_rows jsonb) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare r jsonb; f public.msr_found; w public.msr_found; e public.events; v_arya uuid := (select id from public.orgs where type = 'national'); v_state uuid := (select id from public.orgs where type = 'state' and region_code = p_region);
  v_mode text; v_seen bigint[] := '{}'; v_add int := 0; v_match int := 0; v_change int := 0; v_n int := 0; v_bad int := 0; v_status text;
begin
  perform set_config('app.source', 'msr', true);
  for r in select * from jsonb_array_elements(p_rows) loop
    begin
      f := null; f.msr_event_id := (r ->> 'id')::bigint; f.region := p_region; f.state_id := v_state; f.title := left(btrim(regexp_replace(r ->> 'title', '\s+', ' ', 'g')), 160);
      f.tier := case (r ->> 'type_id')::int when 2 then 'regional' when 13 then 'state' when 3 then 'national' when 4 then 'national' end;
      if f.tier is null then continue; end if;
      f.org_id := case when f.tier = 'national' then v_arya else v_state end;
      select mode into v_mode from public.msr_calendars where org_id = f.org_id;
      if v_mode is null or v_mode = 'off' then continue; end if;
      f.start_date := (r ->> 'start_date')::date; f.end_date := greatest(coalesce((r ->> 'end_date')::date, f.start_date), f.start_date);
      f.status := case when (r ->> 'cancelled')::boolean then 'cancelled' when (r ->> 'postponed')::boolean then 'postponed' else 'on' end;
      v_seen := v_seen || f.msr_event_id; v_n := v_n + 1;
      w := null; select * into w from public.msr_found where msr_event_id = f.msr_event_id;
      insert into public.msr_found as x (msr_event_id, org_id, state_id, region, tier, title, class_id, start_date, end_date, msr_club_id, club_name, venue, status, has_results, entries, races)
      values (f.msr_event_id, f.org_id, f.state_id, f.region, f.tier, f.title, (select class_id from public.msr_class_map where msr_class_id = (r ->> 'class_id')::int), f.start_date, f.end_date, (r ->> 'club_id')::int, left(r ->> 'club', 120), left(r ->> 'venue', 200), f.status,
        coalesce((r ->> 'results')::boolean, false), (r ->> 'entries')::int, (r ->> 'races')::int)
      on conflict (msr_event_id) do update set org_id = excluded.org_id, state_id = excluded.state_id, region = excluded.region, tier = excluded.tier, title = excluded.title, class_id = excluded.class_id, start_date = excluded.start_date, end_date = excluded.end_date,
        msr_club_id = excluded.msr_club_id, club_name = excluded.club_name, venue = excluded.venue, status = excluded.status, has_results = excluded.has_results, entries = excluded.entries, races = excluded.races, seen_at = now() returning * into f;
      if f.event_id is null and not f.left_out then
        update public.msr_found set event_id = app.msr_same_event(f) where msr_event_id = f.msr_event_id returning event_id into f.event_id;
        if f.event_id is not null then v_match := v_match + 1;
        elsif v_mode = 'add' and f.status in ('on','postponed') then f.event_id := app.msr_add_event(f.msr_event_id); v_add := v_add + 1; end if;
      end if;
      if f.event_id is null then continue; end if;
      select * into e from public.events where id = f.event_id;
      if f.has_results and e.results_url is null then update public.events set results_url = 'https://mysailingresults.com/results/' || f.msr_event_id where id = e.id; end if;
      -- An event that came from there follows it, until someone changes it here.
      if e.source = 'msr' and w.event_id = e.id then
        v_status := case when f.status = 'cancelled' and e.status in ('provisional','sanctioned','postponed') then 'withdrawn' when f.status = 'postponed' and e.status in ('provisional','sanctioned') then 'postponed'
          when f.status = 'on' and ((w.status = 'postponed' and e.status = 'postponed') or (w.status in ('cancelled','gone') and e.status = 'withdrawn')) then 'sanctioned' else e.status end;
        if (e.name, e.start_date, e.end_date) = (w.title, w.start_date, w.end_date) and (e.name, e.start_date, e.end_date, e.status) is distinct from (f.title, f.start_date, f.end_date, v_status) then
          update public.events set name = f.title, start_date = f.start_date, end_date = f.end_date, status = v_status where id = e.id; v_change := v_change + 1;
        end if;
      end if;
    exception when others then v_bad := v_bad + 1;   -- one bad row does not hold up the others
    end;
  end loop;
  if v_n > 0 then   -- an empty list is not taken to mean that every event has gone
    for f in select * from public.msr_found where region = p_region and start_date > current_date and status <> 'gone' and not (msr_event_id = any (v_seen)) and org_id in (select org_id from public.msr_calendars where mode <> 'off') for update loop
      update public.msr_found set status = 'gone' where msr_event_id = f.msr_event_id;
      update public.events set status = 'withdrawn' where id = f.event_id and source = 'msr' and status in ('provisional','sanctioned','postponed') and (name, start_date, end_date) = (f.title, f.start_date, f.end_date);
    end loop;
  end if;
  update public.msr_calendars set last_read_at = now() where org_id = v_state;
  return jsonb_build_object('region', p_region, 'found', v_n, 'matched', v_match, 'added', v_add, 'changed', v_change, 'rejected', v_bad);
end $$;
-- ARYA's turn is over when every region has been read, so one that failed is tried again within the hour.
create function public.svc_msr_regions_done() returns void
language sql security definer set search_path = '' as $$ update public.msr_calendars set last_read_at = now() where org_id = (select id from public.orgs where type = 'national') $$;

-- ---------------------------------------------------------------- the State's screen
create function app.keeps_calendar(p_org uuid) returns boolean
language sql stable security definer set search_path = '' as $$
  select app.is_system_admin() or exists (select 1 from public.orgs o where o.id = p_org and case o.type when 'state' then app.has_state_role(o.id, array['state_admin','regatta_officer']) when 'national' then app.is_national(array['arya_admin','arya_events']) else false end)
$$;
create function public.set_msr_calendar(p_org_id uuid, p_mode text, p_results boolean) returns void
language plpgsql security definer set search_path = '' as $$
begin
  if not app.keeps_calendar(p_org_id) then raise exception 'You cannot change this calendar' using errcode = '42501'; end if;
  if p_mode not in ('off','match','add') then raise exception 'Choose how the list is used' using errcode = '22023'; end if;
  insert into public.msr_calendars as c (org_id, mode, results) values (p_org_id, p_mode, coalesce(p_results, true))
  on conflict (org_id) do update set mode = excluded.mode, results = excluded.results, last_read_at = case when c.mode = 'off' and excluded.mode <> 'off' then null else c.last_read_at end;
  if p_mode = 'add' then perform app.msr_add_event(f.msr_event_id) from public.msr_found f where f.org_id = p_org_id and f.event_id is null and not f.left_out and f.status in ('on','postponed'); end if;
end $$;
create function public.read_msr_calendar(p_org_id uuid) returns void
language plpgsql security definer set search_path = '' as $$
begin
  if not app.keeps_calendar(p_org_id) then raise exception 'You cannot change this calendar' using errcode = '42501'; end if;
  update public.msr_calendars set last_read_at = null where org_id = p_org_id and mode <> 'off';
end $$;
-- add: put it on the calendar. same: it is this event here. out: not ours to show. back: undo that, or undo a match.
create function public.decide_msr_event(p_id bigint, p_do text, p_event_id uuid default null) returns uuid
language plpgsql security definer set search_path = '' as $$
declare f public.msr_found; e public.events;
begin
  select * into f from public.msr_found where msr_event_id = p_id for update;
  if f.msr_event_id is null or not app.keeps_calendar(f.org_id) then raise exception 'You cannot change this calendar' using errcode = '42501'; end if;
  if p_do = 'add' then
    if f.status not in ('on','postponed') then raise exception 'mySailingResults no longer lists this event' using errcode = '22023'; end if;
    return app.msr_add_event(p_id);
  elsif p_do = 'same' then
    select * into e from public.events where id = p_event_id;
    if e.id is null or not (case when f.tier = 'national' then e.tier = 'national' else e.tier in ('state','regional') and e.state_id = f.state_id end) then raise exception 'Choose an event on this calendar' using errcode = '22023'; end if;
    if exists (select 1 from public.msr_found where event_id = e.id and msr_event_id <> p_id) then raise exception 'That event is matched to another one there already' using errcode = '22023'; end if;
    update public.msr_found set event_id = e.id, left_out = false where msr_event_id = p_id;
    if f.has_results and e.results_url is null then update public.events set results_url = 'https://mysailingresults.com/results/' || p_id where id = e.id; end if;
    return e.id;
  elsif p_do = 'out' then update public.msr_found set left_out = true where msr_event_id = p_id and event_id is null;
  elsif p_do = 'back' then
    if exists (select 1 from public.events where id = f.event_id and source = 'msr') then raise exception 'This event came from mySailingResults. Cancel it here instead' using errcode = '22023'; end if;
    update public.msr_found set left_out = f.event_id is not null, event_id = null where msr_event_id = p_id;
  else raise exception 'Unknown choice' using errcode = '22023'; end if;
  return null;
end $$;
create function public.msr_calendar(p_org_id uuid) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
begin
  if not app.can_read_org(p_org_id) then raise exception 'Your role does not open this calendar' using errcode = '42501'; end if;
  return jsonb_build_object('settings', (select to_jsonb(c) from public.msr_calendars c where c.org_id = p_org_id), 'may', app.keeps_calendar(p_org_id),
    'rows', (select coalesce(jsonb_agg(jsonb_build_object('id', f.msr_event_id, 'title', f.title, 'tier', f.tier, 'class', k.code, 'start_date', f.start_date, 'end_date', f.end_date, 'club', f.club_name, 'region', f.region, 'status', f.status, 'results', f.has_results, 'entries', f.entries, 'races', f.races, 'left_out', f.left_out,
        'event', case when e.id is not null then jsonb_build_object('id', e.id, 'name', e.name, 'start_date', e.start_date, 'end_date', e.end_date, 'status', e.status, 'source', e.source) end) order by f.start_date, f.title), '[]')
      from public.msr_found f left join public.classes k on k.id = f.class_id left join public.events e on e.id = f.event_id where f.org_id = p_org_id));
end $$;

-- ---------------------------------------------------------------- results
-- The same as before, and events of a State or ARYA that are matched, unless the host's results are here already.
create function app.msr_reads_results(p_event uuid) returns bigint
language sql stable security definer set search_path = '' as $$
  select f.msr_event_id from public.msr_found f join public.msr_calendars c on c.org_id = f.org_id join public.events e on e.id = f.event_id
  where f.event_id = p_event and f.has_results and c.mode <> 'off' and c.results and e.tier <> 'club' and e.status <> 'withdrawn' and app.flag('results', coalesce(e.state_id, e.org_id))
    and not exists (select 1 from public.result_sets s where s.event_id = e.id and s.source is distinct from 'msr' and s.status <> 'replaced')
$$;
create or replace function public.svc_msr_results_due(p_limit int default 25) returns jsonb
language sql stable security definer set search_path = '' as $$
  select coalesce(jsonb_agg(jsonb_build_object('event', id, 'msr_event_id', msr) order by at nulls first, end_date desc), '[]') from (
    select x.id, x.end_date, x.msr, d.read_at as at from (
      select e.id, e.end_date, substring(e.results_url from '^https://mysailingresults\.com/results/([0-9]+)$')::bigint as msr
      from public.events e join public.orgs o on o.id = e.org_id
      where e.tier = 'club' and e.status <> 'withdrawn' and e.end_date between current_date - 365 and current_date + 1 and e.results_url ~ '^https://mysailingresults\.com/results/[0-9]+$'
        and o.status = 'active' and app.area_source(e.org_id, 'results') = 'msr' and app.results_open(e.org_id)
      union all
      select e.id, e.end_date, app.msr_reads_results(e.id) from public.events e join public.msr_found f on f.event_id = e.id where f.has_results and e.tier <> 'club' and e.end_date between current_date - 365 and current_date + 1) x
    left join public.msr_result_reads d on d.event_id = x.id
    where x.msr is not null and (d.read_at is null or d.read_at < now() - case when x.end_date > current_date - 14 then interval '50 minutes' else interval '7 days' end)
    order by d.read_at nulls first, x.end_date desc limit p_limit) y
$$;

-- Results read from there wait for a person in the State or ARYA, even when it is the host as well.
create or replace function app.results_approver(p_event uuid) returns uuid
language sql stable security definer set search_path = '' as $$
  select case when exists (select 1 from public.result_sets s where s.event_id = e.id and s.source = 'msr' and s.status in ('draft','provisional','submitted')) then app.nor_approver(e.id) else nullif(app.nor_approver(e.id), e.org_id) end from public.events e where e.id = p_event
$$;

create or replace function public.svc_msr_results(p_event uuid, p jsonb) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare e public.events; v_out jsonb; v_format uuid; v_msr bigint;
begin
  select * into e from public.events where id = p_event;
  v_msr := app.msr_reads_results(p_event);
  if e.id is null or (v_msr is null and (e.tier <> 'club' or app.area_source(e.org_id, 'results') <> 'msr' or not app.results_open(e.org_id))) then return jsonb_build_object('status', 'rejected'); end if;
  insert into public.msr_result_reads values (e.id, clock_timestamp()) on conflict (event_id) do update set read_at = excluded.read_at;
  if p is null then return jsonb_build_object('status', 'rejected'); end if;
  perform set_config('app.source', 'msr', true);
  -- They do not say how the day was sailed. The series says it, or else the event's name.
  if not exists (select 1 from app.handicap_rules(e.id) h where h.series_id is not null) then
    select id into v_format from public.racing_formats where org_id is null and name = case when e.name ~* 'handicap' then 'Handicap' when e.name ~* 'hybrid' then 'Hybrid 2-5' when e.name ~* 'pursuit' then 'Pursuit' else 'Scratch' end;
  end if;
  begin
    v_out := app.take_results(e.id, p || jsonb_strip_nulls(jsonb_build_object('format_id', v_format, 'external_ref', coalesce(v_msr::text, substring(e.results_url from '[0-9]+$')), 'reason', 'Corrected on mySailingResults')), 'msr', e.end_date <= current_date - 3);
  exception when sqlstate '22023' then v_out := app.reject(coalesce(e.ext_id, e.id::text), 'INVALID_FIELD', e.name || ': ' || sqlerrm);
  end;
  if v_out ->> 'status' <> 'unchanged' then
    insert into public.sync_log (club_id, area, source, created, updated, unchanged, rejected, reasons) values (e.org_id, 'results', 'msr', (v_out ->> 'status' = 'created')::int, (v_out ->> 'status' = 'updated')::int, 0, (v_out ->> 'status' = 'rejected')::int, case when v_out ->> 'status' = 'rejected' then jsonb_build_array(v_out - 'status' - 'help') else '[]' end);
  end if;
  return v_out;
end $$;
create or replace function app.run_msr_read() returns void
language plpgsql security definer set search_path = '' as $$
begin
  if jsonb_array_length(public.svc_msr_read_clubs()) > 0 or jsonb_array_length(public.svc_msr_results_due(1)) > 0 or jsonb_array_length(public.svc_msr_regions()) > 0 then perform app.call_function('msr-read'); end if;
end $$;

revoke execute on function app.msr_same_event(public.msr_found), app.msr_host(public.msr_found), app.msr_add_event(bigint), app.msr_reads_results(uuid), app.keeps_calendar(uuid), app.run_msr_read(), public.svc_msr_regions(), public.svc_msr_region(text, jsonb), public.svc_msr_regions_done(), public.svc_msr_results_due(int), public.svc_msr_results(uuid, jsonb),
  public.set_msr_calendar(uuid, text, boolean), public.read_msr_calendar(uuid), public.decide_msr_event(bigint, text, uuid), public.msr_calendar(uuid) from public, anon, authenticated;
grant execute on function public.svc_msr_regions(), public.svc_msr_region(text, jsonb), public.svc_msr_regions_done(), public.svc_msr_results_due(int), public.svc_msr_results(uuid, jsonb) to service_role;
grant execute on function public.set_msr_calendar(uuid, text, boolean), public.read_msr_calendar(uuid), public.decide_msr_event(bigint, text, uuid), public.msr_calendar(uuid) to authenticated;
