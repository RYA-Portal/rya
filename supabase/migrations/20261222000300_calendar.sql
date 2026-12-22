-- Phase 1: schedules, events, club season NoR, reschedules and clash checks.
-- Design: state-calendar.md; data-model.md s5.

create table public.club_data_config (
  club_id uuid not null references public.orgs(id) on delete cascade,
  area text not null check (area in ('club','officials','events','people','memberships','boats','entries','results')),
  source text not null default 'portal' check (source in ('portal','feed')),
  csv_mapping jsonb not null default '{}',
  effective_from date not null default current_date,
  updated_at timestamptz not null default now(),
  primary key (club_id, area)
);
create trigger touch before update on public.club_data_config for each row execute function app.touch();

-- No row means Portal.
create function app.area_source(p_club uuid, p_area text) returns text
language sql stable security definer set search_path = '' as $$
  select coalesce((select source from public.club_data_config where club_id = p_club and area = p_area), 'portal')
$$;

create table public.schedules (
  id uuid primary key default gen_random_uuid(),
  org_id uuid not null references public.orgs(id),
  season_id uuid not null references public.seasons(id),
  name text not null,
  status text not null default 'draft' check (status in ('draft','published')),
  published_at timestamptz,
  sent_to_arya_at timestamptz,                               -- set once ARYA-02 is agreed
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  created_by uuid default auth.uid(),
  unique (org_id, season_id, name)
);
create trigger touch before update on public.schedules for each row execute function app.touch();

create function app.valid_slots(p jsonb) returns boolean
language plpgsql immutable set search_path = '' as $$
declare s jsonb;
begin
  if jsonb_typeof(p) <> 'array' or jsonb_array_length(p) = 0 then return false; end if;
  for s in select * from jsonb_array_elements(p) loop
    if (s ->> 'start')::time >= (s ->> 'end')::time then return false; end if;
    if s ->> 'start' is null or s ->> 'end' is null then return false; end if;
  end loop;
  return true;
exception when others then return false;
end $$;

-- The recurring pattern behind a club's season NoR, for example
-- "every 1st to 5th Saturday, Jul to Nov and Feb to May, 11:00-13:00 and 14:00-16:00".
create table public.club_schedules (
  id uuid primary key default gen_random_uuid(),
  club_id uuid not null references public.orgs(id),
  name text not null,
  weekday int not null check (weekday between 0 and 6),       -- 0 = Sunday
  week_of_month int[] not null check (week_of_month <@ array[1,2,3,4,5] and cardinality(week_of_month) > 0),
  months int[] not null check (months <@ array[1,2,3,4,5,6,7,8,9,10,11,12] and cardinality(months) > 0),
  time_slots jsonb not null check (app.valid_slots(time_slots)),
  venue_id uuid references public.venues(id),
  show_on_state boolean not null default false,
  active boolean not null default true,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  created_by uuid default auth.uid(),
  unique (club_id, name)
);
create trigger touch before update on public.club_schedules for each row execute function app.touch();

create table public.club_series (
  id uuid primary key default gen_random_uuid(),
  club_id uuid not null references public.orgs(id),
  schedule_id uuid not null references public.club_schedules(id) on delete cascade,
  name text not null,
  class_id uuid not null references public.classes(id),
  scoring text not null check (scoring in ('scratch','handicap')),
  is_championship boolean not null default false,
  week_of_month int[] not null check (week_of_month <@ array[1,2,3,4,5] and cardinality(week_of_month) > 0),
  months int[] check (months <@ array[1,2,3,4,5,6,7,8,9,10,11,12]),   -- null = the pattern's months
  slot_start time not null,
  counts_for_club_ranking boolean not null default true,
  active boolean not null default true,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  created_by uuid default auth.uid(),
  unique (schedule_id, name)
);
create trigger touch before update on public.club_series for each row execute function app.touch();

create table public.club_schedule_seasons (
  id uuid primary key default gen_random_uuid(),
  club_id uuid not null references public.orgs(id),
  schedule_id uuid not null references public.club_schedules(id),
  season_id uuid not null references public.seasons(id),
  exceptions date[] not null default '{}',
  status text not null default 'rolled_forward' check (status in ('rolled_forward','submitted','acknowledged')),
  arya_ref text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  created_by uuid default auth.uid(),
  unique (schedule_id, season_id)
);
create trigger touch before update on public.club_schedule_seasons for each row execute function app.touch();

create table public.events (
  id uuid primary key default gen_random_uuid(),
  org_id uuid not null references public.orgs(id),            -- the host
  state_id uuid references public.orgs(id),                   -- the state it is held in
  schedule_id uuid references public.schedules(id),           -- National or State yearly schedule
  club_schedule_season_id uuid references public.club_schedule_seasons(id),
  series_id uuid references public.club_series(id),
  name text not null check (length(name) between 3 and 160),
  start_date date not null,
  end_date date not null,
  start_time time,
  end_time time,
  time_zone text not null default 'Australia/Sydney',
  venue_id uuid references public.venues(id),
  venue_text text,                                            -- used when the venue is not in the list
  class_ids uuid[] not null default '{}',
  tier text not null check (tier in ('national','state','regional','club')),
  status text not null default 'provisional'
    check (status in ('provisional','sanctioned','reschedule_pending','postponed','withdrawn','completed')),
  status_before_reschedule text,
  held_from timestamptz not null default now(),
  show_on_state boolean not null default false,
  description text check (length(description) <= 4000),
  entry_url text check (entry_url ~ '^https?://'),
  source_url text check (source_url ~ '^https?://'),
  arya_sanctioned_at timestamptz,
  arya_ref text,
  tidyhq_event_id text,
  replaced_dates daterange,
  moved_at timestamptz,
  sequence int not null default 0,                            -- iCal SEQUENCE
  ext_id text,
  source text not null default 'portal' check (source in ('portal','feed','csv','msr','import')),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  created_by uuid default auth.uid(),
  check (end_date >= start_date and end_date - start_date <= 31),
  check (end_time is null or start_time is not null),
  check (start_date <> end_date or end_time is null or end_time > start_time),
  unique (org_id, ext_id)
);
create index events_dates on public.events (state_id, start_date);
create index events_classes on public.events using gin (class_ids);
create index events_host on public.events (org_id, start_date);
create trigger touch before update on public.events for each row execute function app.touch();

create function app.events_before() returns trigger
language plpgsql security definer set search_path = '' as $$
declare v_host record; v_user boolean := auth.uid() is not null and not app.guarded();
begin
  select o.type, o.state_id, o.time_zone into v_host from public.orgs o where o.id = new.org_id;
  if v_host.type in ('club','state') then new.state_id := v_host.state_id; end if;
  if new.state_id is not null and not exists (select 1 from public.orgs o where o.id = new.state_id and o.type = 'state') then
    raise exception 'state_id must be a state' using errcode = '22023';
  end if;
  new.time_zone := coalesce(
    (select v.time_zone from public.venues v where v.id = new.venue_id),
    (select o.time_zone from public.orgs o where o.id = new.state_id), v_host.time_zone);
  if exists (select 1 from unnest(new.class_ids) c where not exists (select 1 from public.classes k where k.id = c)) then
    raise exception 'Unknown class' using errcode = '22023';
  end if;
  if new.schedule_id is not null and new.tier = 'club' then
    raise exception 'Club events do not go in a National or State schedule' using errcode = '22023';
  end if;

  if tg_op = 'INSERT' then
    if new.tier = 'club' then
      -- Club level is sanctioned automatically (state-calendar.md, Sanctioning).
      if new.status = 'provisional' then new.status := 'sanctioned'; end if;
      new.arya_sanctioned_at := coalesce(new.arya_sanctioned_at, now());
    elsif v_user then
      new.status := 'provisional';
      new.arya_sanctioned_at := null;
    end if;
    if v_user then new.held_from := clock_timestamp(); new.sequence := 0; end if;
    return new;
  end if;

  if v_user then
    new.held_from := old.held_from;
    new.arya_sanctioned_at := old.arya_sanctioned_at;
    new.replaced_dates := old.replaced_dates;
    new.moved_at := old.moved_at;
    new.source := old.source;
    if new.status is distinct from old.status and not (
         (old.status in ('provisional','sanctioned','reschedule_pending') and new.status in ('postponed','withdrawn'))
      or (old.status = 'postponed' and new.status = 'withdrawn')) then
      raise exception 'An event cannot go from % to % by hand', old.status, new.status using errcode = '22023';
    end if;
    if (new.start_date, new.end_date) is distinct from (old.start_date, old.end_date) and new.tier <> 'club'
       and (old.schedule_id is null or exists (select 1 from public.schedules s where s.id = old.schedule_id and s.status = 'published')) then
      raise exception 'Dates of a published % event change through a reschedule request', new.tier using errcode = '22023', hint = 'use_reschedule';
    end if;
    if new.status = 'postponed' and new.tier = 'club' and (new.start_date, new.end_date) is distinct from (old.start_date, old.end_date) then
      raise exception 'Choose either a new date or postponed' using errcode = '22023';
    end if;
  end if;

  if new.tier = 'club' and old.status = 'postponed' and new.status = 'postponed'
     and (new.start_date, new.end_date) is distinct from (old.start_date, old.end_date) then
    new.status := 'sanctioned';                               -- a club event gets its new date
  end if;
  if new.status in ('postponed','withdrawn') then new.status_before_reschedule := null; end if;
  if (new.start_date, new.end_date) is distinct from (old.start_date, old.end_date) then
    new.replaced_dates := daterange(old.start_date, old.end_date, '[]');
    new.moved_at := now();
  end if;
  if (new.name, new.start_date, new.end_date, new.start_time, new.end_time, new.venue_id, new.venue_text, new.status, new.class_ids, new.entry_url, new.description)
     is distinct from
     (old.name, old.start_date, old.end_date, old.start_time, old.end_time, old.venue_id, old.venue_text, old.status, old.class_ids, old.entry_url, old.description) then
    new.sequence := old.sequence + 1;
  end if;
  return new;
end $$;
create trigger rules before insert or update on public.events for each row execute function app.events_before();

create table public.event_reschedules (
  id uuid primary key default gen_random_uuid(),
  event_id uuid not null references public.events(id) on delete cascade,
  from_start date not null, from_end date not null,
  to_start date not null, to_end date not null,
  reason text,
  clashes jsonb not null default '[]',
  status text not null default 'pending' check (status in ('pending','accepted','rejected','cancelled')),
  decided_by uuid, decided_at timestamptz, decision_note text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  created_by uuid default auth.uid(),
  check (to_end >= to_start and to_end - to_start <= 31)
);
create unique index event_reschedules_open on public.event_reschedules (event_id) where status = 'pending';
create trigger touch before update on public.event_reschedules for each row execute function app.touch();

create table public.event_audit (
  id bigint generated always as identity primary key,
  event_id uuid not null references public.events(id) on delete cascade,
  action text not null,
  changed_fields jsonb not null default '{}',
  by_user uuid,
  source text not null,
  at timestamptz not null default now()
);
create index event_audit_event on public.event_audit (event_id, at desc);

create table public.state_key_dates (
  id uuid primary key default gen_random_uuid(),
  org_id uuid not null references public.orgs(id),            -- the state
  label text not null,
  start_date date not null,
  end_date date not null,
  kind text not null default 'info' check (kind in ('info','closed')),
  class_ids uuid[] not null default '{}',                     -- empty = every class
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  created_by uuid default auth.uid(),
  check (end_date >= start_date)
);
create trigger touch before update on public.state_key_dates for each row execute function app.touch();

create table public.state_calendar_settings (
  org_id uuid primary key references public.orgs(id),
  -- Proposed window, still to be confirmed with ARYA (ARYA-08b). Null turns auto-accept off.
  auto_accept_days int default 14 check (auto_accept_days between 1 and 90),
  updated_at timestamptz not null default now()
);
create trigger touch before update on public.state_calendar_settings for each row execute function app.touch();

-- ---------------------------------------------------------------- who may write an event
create function app.can_write_event(p_org uuid, p_state uuid, p_tier text) returns boolean
language sql stable security definer set search_path = '' as $$
  select app.is_system_admin() or case
    when p_tier = 'national' then app.is_national(array['arya_admin','arya_events'])
    when p_tier in ('state','regional') then app.has_state_role(p_state, array['state_admin','regatta_officer'])
    else (app.has_role(p_org, array['club_admin','race_officer']) and app.area_source(p_org, 'events') = 'portal')
      or app.has_role(p_org, array['class_registrar'])
      or (app.has_state_role(p_state, array['state_admin','regatta_officer']) and app.area_source(p_org, 'events') = 'portal')
  end
$$;
create function app.can_read_event(p_event uuid) returns boolean
language sql stable security definer set search_path = '' as $$
  select exists (select 1 from public.events e where e.id = p_event
    and (app.can_read_org(e.org_id) or app.has_state_role(e.state_id)))
$$;

-- ---------------------------------------------------------------- clash checks
create function app.clashes(p_start date, p_end date, p_classes uuid[], p_venue uuid, p_tier text, p_state uuid, p_host uuid, p_exclude uuid)
returns table (severity text, rule text, event_id uuid, event_name text, start_date date, end_date date, host text, state text)
language sql stable security definer set search_path = '' as $$
  with others as (
    select e.*, h.short_name as host_short, h.name as host_name, s.region_code
    from public.events e
    join public.orgs h on h.id = e.org_id and h.status <> 'suspended'
    left join public.orgs s on s.id = e.state_id
    left join public.schedules sc on sc.id = e.schedule_id
    where e.id is distinct from p_exclude
      and e.status not in ('withdrawn','postponed')
      and e.start_date <= p_end + 2 and e.end_date >= p_start - 2
      -- A draft schedule is private to its own state (or ARYA).
      and (sc.id is null or sc.status = 'published' or e.state_id = p_state or app.is_national())
  ), found as (
    select o.*, (o.start_date <= p_end and o.end_date >= p_start) as is_over, (o.class_ids && p_classes) as same_class
    from others o
  )
  select case
      when is_over and same_class and p_tier <> 'club' and tier in ('state','national') then 'clash'
      when is_over then 'warning' else 'info' end,
    case
      when is_over and same_class and p_tier <> 'club' and tier in ('state','national') then 'State or National event for the same class'
      when is_over and same_class and tier <> 'club' then 'Sanctioned event for the same class'
      when is_over and same_class and show_on_state and state_id = p_state then 'Open club event for the same class'
      when is_over then 'Same venue'
      else 'Same class in another state within 2 days' end,
    id, name, start_date, end_date, coalesce(host_short, host_name), region_code
  from found
  where (is_over and same_class and tier <> 'club')
     or (is_over and same_class and show_on_state and state_id = p_state and org_id is distinct from p_host)
     or (is_over and venue_id = p_venue and not (org_id is not distinct from p_host and tier = 'club' and p_tier = 'club'))
     or (not is_over and same_class and tier <> 'club' and p_tier <> 'club' and state_id is distinct from p_state)
  union all
  select 'warning', 'Closed date: ' || k.label, null, k.label, k.start_date, k.end_date, s.name, s.region_code
  from public.state_key_dates k join public.orgs s on s.id = k.org_id
  where k.org_id = p_state and k.kind = 'closed' and k.start_date <= p_end and k.end_date >= p_start
    and (cardinality(k.class_ids) = 0 or k.class_ids && p_classes)
$$;

create function public.check_clashes(p_start date, p_end date, p_class_ids uuid[], p_venue_id uuid, p_tier text, p_state_id uuid, p_org_id uuid, p_exclude uuid default null)
returns table (severity text, rule text, event_id uuid, event_name text, start_date date, end_date date, host text, state text)
language sql stable security definer set search_path = '' as $$
  select c.* from app.clashes(p_start, p_end, p_class_ids, p_venue_id, p_tier, p_state_id, p_org_id, p_exclude) c
  where app.can_read_org(p_org_id)
  order by case c.severity when 'clash' then 0 when 'warning' then 1 else 2 end, c.start_date
$$;

-- Season planning view: each clash once, against the event that took the date later.
create function public.state_clashes(p_state_id uuid, p_from date, p_to date)
returns table (event_id uuid, event_name text, start_date date, end_date date, severity text, rule text, other_event_id uuid, other_name text, other_start date, other_end date, other_state text)
language sql stable security definer set search_path = '' as $$
  select e.id, e.name, e.start_date, e.end_date, c.severity, c.rule, c.event_id, c.event_name, c.start_date, c.end_date, c.state
  from public.events e
  cross join lateral app.clashes(e.start_date, e.end_date, e.class_ids, e.venue_id, e.tier, e.state_id, e.org_id, e.id) c
  left join public.events o on o.id = c.event_id
  where (app.has_state_role(p_state_id) or app.is_national())
    and e.state_id = p_state_id and e.start_date between p_from and p_to
    and e.status not in ('withdrawn','postponed')
    and (e.tier <> 'club' or e.show_on_state)
    and (o.id is null or o.state_id is distinct from e.state_id or (o.held_from, o.id) < (e.held_from, e.id)
         or (o.tier = 'club' and not o.show_on_state))
  order by e.start_date, e.name
$$;

-- ---------------------------------------------------------------- notices and event history
create function app.notify_event(p_event uuid, p_code text, p_note text, p_once text) returns void
language plpgsql security definer set search_path = '' as $$
declare e record; v_to text; v_vars jsonb;
begin
  select ev.*, h.name as host, s.name as state_name into e
  from public.events ev join public.orgs h on h.id = ev.org_id left join public.orgs s on s.id = ev.state_id where ev.id = p_event;
  v_vars := jsonb_build_object('event', e.name, 'host', e.host, 'note', coalesce(p_note, ''),
    'dates', to_char(e.start_date, 'FMDD Mon YYYY') || case when e.end_date > e.start_date then ' to ' || to_char(e.end_date, 'FMDD Mon YYYY') else '' end);
  for v_to in
    select * from app.org_recipients(e.org_id, array['club_admin','race_officer','class_registrar'])
    union select * from app.org_recipients(e.state_id, array['regatta_officer','state_admin'])
    union select r.* from public.orgs n, app.org_recipients(n.id, array['arya_events']) r where n.type = 'national' and e.tier <> 'club'
  loop
    perform app.queue_email(p_code, coalesce(e.state_id, e.org_id), v_to, v_vars, 'event', p_event, p_once);
  end loop;
end $$;

create function app.events_after() returns trigger
language plpgsql security definer set search_path = '' as $$
declare v_changes jsonb := '{}'; v_action text; k text; v_old jsonb; v_new jsonb := to_jsonb(new); v_public boolean;
begin
  if tg_op = 'INSERT' then
    insert into public.event_audit (event_id, action, by_user, source) values (new.id, 'create', auth.uid(), new.source);
    return null;
  end if;
  v_old := to_jsonb(old);
  foreach k in array array['name','start_date','end_date','start_time','end_time','venue_id','venue_text','class_ids','tier','status','entry_url','description','show_on_state','org_id'] loop
    if v_new -> k is distinct from v_old -> k then
      v_changes := v_changes || jsonb_build_object(k, jsonb_build_array(v_old -> k, v_new -> k));
    end if;
  end loop;
  if v_changes = '{}' then return null; end if;
  v_action := case
    when new.status is distinct from old.status and new.status = 'withdrawn' then 'withdraw'
    when new.status is distinct from old.status and new.status = 'postponed' then 'postpone'
    when new.status is distinct from old.status and new.status = 'reschedule_pending' then 'reschedule_request'
    when new.status is distinct from old.status and new.status = 'sanctioned' and old.status = 'provisional' then 'sanction'
    else 'change' end;
  insert into public.event_audit (event_id, action, changed_fields, by_user, source)
  values (new.id, v_action, v_changes, auth.uid(), coalesce(nullif(current_setting('app.source', true), ''), new.source));

  v_public := new.schedule_id is null or exists (select 1 from public.schedules s where s.id = new.schedule_id and s.status = 'published');
  -- Rolling a season forward can touch hundreds of sessions, so it sends no notices.
  if v_public and not app.guarded() then
    if v_action = 'withdraw' then perform app.notify_event(new.id, 'EVENT_WITHDRAWN', null, new.sequence::text);
    elsif v_action = 'postpone' then perform app.notify_event(new.id, 'EVENT_POSTPONED', null, new.sequence::text);
    elsif new.tier <> 'club' or v_changes ? 'start_date' or v_changes ? 'end_date' then
      perform app.notify_event(new.id, 'EVENT_CHANGED', null, new.sequence::text);
    end if;
  end if;
  return null;
end $$;
create trigger history after insert or update on public.events for each row execute function app.events_after();

-- ---------------------------------------------------------------- reschedules
create function public.propose_reschedule(p_event_id uuid, p_start date, p_end date, p_reason text default null)
returns uuid language plpgsql security definer set search_path = '' as $$
declare e public.events; v_id uuid; v_clashes jsonb;
begin
  select * into e from public.events where id = p_event_id for update;
  if e.id is null or not (app.can_write_event(e.org_id, e.state_id, e.tier) or app.has_role(e.org_id, array['club_admin','race_officer'])) then
    raise exception 'You cannot reschedule this event' using errcode = '42501';
  end if;
  if e.tier = 'club' then raise exception 'A club event can be edited directly' using errcode = '22023'; end if;
  if e.status not in ('provisional','sanctioned','postponed') then
    raise exception 'This event is % and cannot be rescheduled', replace(e.status, '_', ' ') using errcode = '22023';
  end if;
  if (p_start, p_end) = (e.start_date, e.end_date) and e.status <> 'postponed' then raise exception 'The new dates are the same as the current ones' using errcode = '22023'; end if;
  select coalesce(jsonb_agg(to_jsonb(c)), '[]') into v_clashes
  from app.clashes(p_start, p_end, e.class_ids, e.venue_id, e.tier, e.state_id, e.org_id, e.id) c;
  insert into public.event_reschedules (event_id, from_start, from_end, to_start, to_end, reason, clashes)
  values (e.id, e.start_date, e.end_date, p_start, p_end, p_reason, v_clashes) returning id into v_id;
  perform app.allow_guarded(true);
  update public.events set status = 'reschedule_pending', status_before_reschedule = e.status where id = e.id;
  perform app.allow_guarded(false);
  perform app.notify_event(e.id, 'EVENT_RESCHEDULE_REQUEST',
    format('New dates: %s to %s. %s clash warning(s).', to_char(p_start, 'FMDD Mon YYYY'), to_char(p_end, 'FMDD Mon YYYY'), jsonb_array_length(v_clashes)), v_id::text);
  return v_id;
end $$;

create function app.apply_reschedule(p_id uuid, p_accept boolean, p_note text) returns void
language plpgsql security definer set search_path = '' as $$
declare r public.event_reschedules; v_back text;
begin
  select * into r from public.event_reschedules where id = p_id and status = 'pending' for update;
  if r.id is null then raise exception 'This request has already been decided' using errcode = '22023'; end if;
  update public.event_reschedules set status = case when p_accept then 'accepted' else 'rejected' end,
    decided_by = auth.uid(), decided_at = now(), decision_note = p_note where id = p_id;
  select coalesce(status_before_reschedule, 'provisional') into v_back from public.events where id = r.event_id;
  perform app.allow_guarded(true);
  if p_accept then
    update public.events set start_date = r.to_start, end_date = r.to_end, held_from = now(),
      status = case when v_back = 'postponed' then 'provisional' else v_back end, status_before_reschedule = null where id = r.event_id;
  else
    update public.events set status = v_back, status_before_reschedule = null where id = r.event_id;
  end if;
  perform app.allow_guarded(false);
  perform app.notify_event(r.event_id, 'EVENT_RESCHEDULE_DECISION',
    case when p_accept then 'Accepted. ' else 'Not accepted, so the original dates stand. ' end || coalesce(p_note, ''), p_id::text);
end $$;

create function public.decide_reschedule(p_id uuid, p_accept boolean, p_note text default null)
returns void language plpgsql security definer set search_path = '' as $$
declare e record;
begin
  select ev.state_id, ev.tier into e from public.event_reschedules r join public.events ev on ev.id = r.event_id where r.id = p_id;
  -- National events are ARYA's to decide; State and Regional events can be decided by either.
  if e is null or not (app.is_system_admin() or app.is_national(array['arya_admin','arya_events'])
     or (e.tier in ('state','regional') and app.has_state_role(e.state_id, array['state_admin','regatta_officer']))) then
    raise exception 'You cannot decide this request' using errcode = '42501';
  end if;
  perform app.apply_reschedule(p_id, p_accept, p_note);
end $$;

-- An event that is withdrawn or postponed closes its open request.
create function app.close_open_reschedule() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  update public.event_reschedules set status = 'cancelled', decided_at = now(), decision_note = 'Event ' || new.status
  where event_id = new.id and status = 'pending';
  return null;
end $$;
create trigger close_reschedule after update of status on public.events for each row
  when (old.status = 'reschedule_pending' and new.status in ('withdrawn','postponed')) execute function app.close_open_reschedule();

create function app.auto_accept_reschedules() returns int
language plpgsql security definer set search_path = '' as $$
declare r record; n int := 0;
begin
  for r in
    select x.id, s.auto_accept_days from public.event_reschedules x
    join public.events e on e.id = x.event_id
    join public.state_calendar_settings s on s.org_id = e.state_id
    where x.status = 'pending' and s.auto_accept_days is not null and x.created_at < now() - make_interval(days => s.auto_accept_days)
  loop
    perform app.apply_reschedule(r.id, true, format('No objection within %s days.', r.auto_accept_days));
    n := n + 1;
  end loop;
  return n;
end $$;

-- ---------------------------------------------------------------- yearly schedules
create function public.publish_schedule(p_id uuid) returns int
language plpgsql security definer set search_path = '' as $$
declare s record; n int; v_to text;
begin
  select sc.*, o.type, o.name as org_name, o.state_id into s from public.schedules sc join public.orgs o on o.id = sc.org_id where sc.id = p_id;
  if s.id is null or not (app.is_system_admin()
     or (s.type = 'national' and app.is_national(array['arya_admin','arya_events']))
     or (s.type = 'state' and app.has_state_role(s.org_id, array['state_admin','regatta_officer']))) then
    raise exception 'You cannot publish this schedule' using errcode = '42501';
  end if;
  update public.schedules set status = 'published', published_at = now() where id = p_id;
  select count(*) into n from public.events where schedule_id = p_id;
  for v_to in
    select r.* from public.orgs o, app.org_recipients(o.id, array['state_admin','regatta_officer','arya_events']) r
    where (s.type = 'national' and o.type = 'state' and o.status = 'active') or (s.type = 'state' and o.type = 'national')
  loop
    perform app.queue_email('SCHEDULE_PUBLISHED', s.org_id, v_to, jsonb_build_object('org', s.org_name, 'schedule', s.name, 'count', n), 'schedule', p_id);
  end loop;
  return n;
end $$;

-- ---------------------------------------------------------------- club season NoR
create function app.season_sessions(p_schedule uuid, p_season uuid)
returns table (session_date date, slot_start time, slot_end time, series_id uuid, series_name text, class_id uuid, race_day int)
language sql stable security definer set search_path = '' as $$
  with cs as (select * from public.club_schedules where id = p_schedule),
  days as (
    select d::date as day, extract(month from d)::int as mon, ceil(extract(day from d) / 7.0)::int as wk
    from public.seasons s, cs, generate_series(s.start_date, s.end_date, interval '1 day') d
    where s.id = p_season and extract(dow from d) = cs.weekday
      and extract(month from d)::int = any (cs.months) and ceil(extract(day from d) / 7.0)::int = any (cs.week_of_month)
  )
  select days.day, (slot ->> 'start')::time, (slot ->> 'end')::time, r.id, r.name, r.class_id,
    case when r.id is not null then row_number() over (partition by r.id order by days.day)::int end
  from days cross join cs cross join lateral jsonb_array_elements(cs.time_slots) slot
  left join public.club_series r on r.schedule_id = cs.id and r.active and r.slot_start = (slot ->> 'start')::time
    and days.wk = any (r.week_of_month) and (r.months is null or days.mon = any (r.months))
$$;

create function public.preview_season(p_schedule_id uuid, p_season_id uuid)
returns table (session_date date, slot_start time, slot_end time, series_id uuid, series_name text, class_id uuid, race_day int)
language sql stable security definer set search_path = '' as $$
  select x.* from app.season_sessions(p_schedule_id, p_season_id) x
  where app.can_read_org((select club_id from public.club_schedules where id = p_schedule_id))
  order by 1, 2, 5
$$;

-- Creates (or brings up to date) the dated sessions for a season. Safe to run again:
-- it adds what is missing and withdraws future sessions that left the pattern.
create function app.roll_season(p_schedule_id uuid, p_season_id uuid, p_exceptions date[])
returns jsonb language plpgsql security definer set search_path = '' as $$
declare cs public.club_schedules; v_css public.club_schedule_seasons; v_added int; v_withdrawn int; v_restored int; v_today date;
begin
  select * into cs from public.club_schedules where id = p_schedule_id;
  if not exists (select 1 from public.seasons s join public.orgs o on o.id = cs.club_id where s.id = p_season_id and s.org_id = o.state_id) then
    raise exception 'That season belongs to another state' using errcode = '22023';
  end if;
  insert into public.club_schedule_seasons (club_id, schedule_id, season_id, exceptions)
  values (cs.club_id, cs.id, p_season_id, coalesce(p_exceptions, '{}'))
  on conflict (schedule_id, season_id) do update set exceptions = coalesce(p_exceptions, public.club_schedule_seasons.exceptions)
  returning * into v_css;
  v_today := (now() at time zone (select time_zone from public.orgs where id = cs.club_id))::date;

  create temp table if not exists pg_temp.wanted (ext_id text primary key, d date, s time, f time, series uuid, title text, class uuid) on commit drop;
  truncate pg_temp.wanted;
  insert into pg_temp.wanted
  select concat_ws(':', 'season', v_css.id, x.session_date, to_char(x.slot_start, 'HH24MI'), coalesce(x.series_id::text, 'open')),
    x.session_date, x.slot_start, x.slot_end, x.series_id,
    case when x.series_id is null then cs.name else x.series_name || ', Race day ' || x.race_day end, x.class_id
  from app.season_sessions(cs.id, p_season_id) x where x.session_date <> all (v_css.exceptions);

  perform app.allow_guarded(true);
  perform set_config('app.source', 'season', true);
  update public.events e set status = 'withdrawn'
  where e.club_schedule_season_id = v_css.id and e.start_date >= v_today and e.status not in ('withdrawn','completed')
    and not exists (select 1 from pg_temp.wanted w where w.ext_id = e.ext_id);
  get diagnostics v_withdrawn = row_count;
  -- Restores sessions this function withdrew, not ones the club cancelled by hand.
  update public.events e set status = 'sanctioned'
  from pg_temp.wanted w where w.ext_id = e.ext_id and e.org_id = cs.club_id and e.status = 'withdrawn' and e.start_date >= v_today
    and not exists (select 1 from public.event_audit a where a.event_id = e.id and a.action = 'withdraw' and a.source <> 'season');
  get diagnostics v_restored = row_count;
  insert into public.events (org_id, club_schedule_season_id, series_id, name, start_date, end_date, start_time, end_time, venue_id, class_ids, tier, show_on_state, ext_id, source)
  select cs.club_id, v_css.id, w.series, w.title, w.d, w.d, w.s, w.f, cs.venue_id,
    case when w.class is null then '{}' else array[w.class] end, 'club', cs.show_on_state, w.ext_id, 'portal'
  from pg_temp.wanted w
  on conflict (org_id, ext_id) do nothing;
  get diagnostics v_added = row_count;
  perform app.allow_guarded(false);
  perform set_config('app.source', '', true);
  return jsonb_build_object('added', v_added, 'withdrawn', v_withdrawn, 'restored', v_restored, 'sessions', (select count(*) from pg_temp.wanted));
end $$;

create function public.roll_forward_season(p_schedule_id uuid, p_season_id uuid, p_exceptions date[] default null)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_club uuid := (select club_id from public.club_schedules where id = p_schedule_id);
begin
  if v_club is null or not app.can_write_event(v_club, (select state_id from public.orgs where id = v_club), 'club') then
    raise exception 'You cannot change this club''s calendar' using errcode = '42501';
  end if;
  return app.roll_season(p_schedule_id, p_season_id, p_exceptions);
end $$;

select app.audit(t) from unnest(array['club_data_config','schedules','club_schedules','club_series','club_schedule_seasons','events','event_reschedules','state_key_dates','state_calendar_settings']) t;

-- ---------------------------------------------------------------- RLS
alter table public.club_data_config enable row level security;
alter table public.schedules enable row level security;
alter table public.club_schedules enable row level security;
alter table public.club_series enable row level security;
alter table public.club_schedule_seasons enable row level security;
alter table public.events enable row level security;
alter table public.event_reschedules enable row level security;
alter table public.event_audit enable row level security;
alter table public.state_key_dates enable row level security;
alter table public.state_calendar_settings enable row level security;

create policy read on public.club_data_config for select to authenticated using (app.can_read_org(club_id));
-- Changing a source is a State admin action (portal-feed.md).
create policy add on public.club_data_config for insert to authenticated
  with check (app.is_system_admin() or app.has_state_role((select o.state_id from public.orgs o where o.id = club_id), array['state_admin']));
create policy edit on public.club_data_config for update to authenticated
  using (app.is_system_admin() or app.has_state_role((select o.state_id from public.orgs o where o.id = club_id), array['state_admin']))
  with check (app.is_system_admin() or app.has_state_role((select o.state_id from public.orgs o where o.id = club_id), array['state_admin']));

create policy read on public.schedules for select to authenticated using (status = 'published' or app.can_read_org(org_id));
create policy add on public.schedules for insert to authenticated with check (status = 'draft' and
  (app.has_state_role(org_id, array['state_admin','regatta_officer']) or (app.is_national() and app.has_role(org_id, array['arya_admin','arya_events','system_admin']))));
create policy rename on public.schedules for update to authenticated
  using (app.has_state_role(org_id, array['state_admin','regatta_officer']) or app.has_role(org_id, array['arya_admin','arya_events','system_admin']))
  with check (app.has_state_role(org_id, array['state_admin','regatta_officer']) or app.has_role(org_id, array['arya_admin','arya_events','system_admin']));

create policy read on public.club_schedules for select to authenticated using (app.can_read_org(club_id));
create policy write on public.club_schedules for all to authenticated
  using (app.can_write_event(club_id, (select o.state_id from public.orgs o where o.id = club_id), 'club'))
  with check (app.can_write_event(club_id, (select o.state_id from public.orgs o where o.id = club_id), 'club'));
create policy read on public.club_series for select to authenticated using (app.can_read_org(club_id));
create policy write on public.club_series for all to authenticated
  using (app.can_write_event(club_id, (select o.state_id from public.orgs o where o.id = club_id), 'club'))
  with check (app.can_write_event(club_id, (select o.state_id from public.orgs o where o.id = club_id), 'club')
    and exists (select 1 from public.club_schedules s where s.id = schedule_id and s.club_id = club_series.club_id));
create policy read on public.club_schedule_seasons for select to authenticated using (app.can_read_org(club_id));

create policy read on public.events for select to authenticated using (app.can_read_org(org_id) or app.has_state_role(state_id));
create policy add on public.events for insert to authenticated
  with check (app.can_write_event(org_id, state_id, tier) and source in ('portal','csv') and club_schedule_season_id is null
    and (schedule_id is null or exists (select 1 from public.schedules s where s.id = schedule_id
      and (s.org_id = events.state_id or app.is_national(array['arya_admin','arya_events','system_admin'])))));
create policy edit on public.events for update to authenticated
  using (app.can_write_event(org_id, state_id, tier)) with check (app.can_write_event(org_id, state_id, tier));

create policy read on public.event_reschedules for select to authenticated using (app.can_read_event(event_id));
create policy read on public.event_audit for select to authenticated using (app.can_read_event(event_id));

create policy read on public.state_key_dates for select to authenticated using (true);
create policy write on public.state_key_dates for all to authenticated
  using (app.is_system_admin() or app.has_state_role(org_id, array['state_admin','regatta_officer']))
  with check (app.is_system_admin() or app.has_state_role(org_id, array['state_admin','regatta_officer']));
create policy read on public.state_calendar_settings for select to authenticated using (true);
create policy edit on public.state_calendar_settings for update to authenticated
  using (app.is_system_admin() or app.has_state_role(org_id, array['state_admin']))
  with check (app.is_system_admin() or app.has_state_role(org_id, array['state_admin']));
