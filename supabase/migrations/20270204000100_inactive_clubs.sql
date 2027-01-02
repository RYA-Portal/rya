-- Inactive clubs, and Manage for a club's own admins (John, 2 Jan). Design: data-model.md, "Club status effects".
-- An inactive club is off the public site and the calendar. Its final results stay and still count in rankings, and its admins can still sign in.
alter table public.orgs drop constraint orgs_status_check, add constraint orgs_status_check check (status in ('pending','active','lapsed','inactive','suspended'));

-- ---------------------------------------------------------------- who may change what
-- The State's admin sets any status. Only the State or a system admin suspends, lifts a suspension, or marks a club as lapsed.
create or replace function app.guard_orgs() returns trigger
language plpgsql set search_path = '' as $$
begin
  if auth.uid() is null or app.guarded() or app.is_system_admin() then return new; end if;
  if new.type is distinct from old.type or new.state_id is distinct from old.state_id
     or new.parent_id is distinct from old.parent_id or new.source is distinct from old.source then
    raise exception 'Only a system admin can change where an organisation sits' using errcode = '42501';
  end if;
  if new.on_site is distinct from old.on_site and not app.is_national(array['arya_admin']) then raise exception 'ARYA puts a State on the public site' using errcode = '42501'; end if;
  if (new.status is distinct from old.status or new.slug is distinct from old.slug
      or new.name is distinct from old.name or new.affiliation_no is distinct from old.affiliation_no
      or new.tidyhq_org_id is distinct from old.tidyhq_org_id or new.region_code is distinct from old.region_code)
     and not (old.type = 'club' and app.has_state_role(old.state_id, array['state_admin']))
     -- A club's own admin may switch it between active and inactive, and change nothing else here.
     and not (old.type = 'club' and app.has_role(old.id, array['club_admin']) and old.status in ('active','inactive') and new.status in ('active','inactive')
       and (new.slug, new.name, new.affiliation_no, new.tidyhq_org_id, new.region_code) is not distinct from (old.slug, old.name, old.affiliation_no, old.tidyhq_org_id, old.region_code))
     and not (old.type <> 'club' and app.is_national(array['arya_admin']))
     and not (old.type = 'class' and old.state_id is not null and app.has_role(old.parent_id, array['class_registrar'])) then
    raise exception 'Name, status and affiliation are set by the level above' using errcode = '42501';
  end if;
  return new;
end $$;

-- The parts of the Portal a club sees: its State's admin, and now its own.
create or replace function public.set_club_modules(p_club_id uuid, p_modules text[]) returns void
language plpgsql security definer set search_path = '' as $$
declare v_state uuid := (select state_id from public.orgs where id = p_club_id and type = 'club');
begin
  if v_state is null or not (app.has_state_role(v_state, array['state_admin']) or app.has_role(p_club_id, array['club_admin']) or app.is_system_admin()) then raise exception 'You cannot change this' using errcode = '42501'; end if;
  if exists (select 1 from unnest(p_modules) m where m not in ('racing','results','fees','website')) then raise exception 'Unknown part' using errcode = '22023'; end if;
  delete from public.org_modules where org_id = p_club_id and module <> all (coalesce(p_modules, '{}'));
  insert into public.org_modules (org_id, module) select p_club_id, m from unnest(coalesce(p_modules, '{}')) m on conflict do nothing;
end $$;

-- ---------------------------------------------------------------- what stays public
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
    e.results_url, e.nor_url, e.si_url,
    -- The start is close and there is still no Notice of Race.
    coalesce(e.tier <> 'club' and e.status in ('provisional','sanctioned') and e.nor_url is null and e.start_date >= (now() at time zone e.time_zone)::date
      and not exists (select 1 from public.nors n where n.event_id = e.id and n.status = 'published')
      and e.start_date - (now() at time zone e.time_zone)::date <= (select case when t.active then t.days end from public.event_trigger_rules t join public.orgs o on o.id = t.org_id
        where t.trigger_code = 'NOR_OVERDUE' and (t.org_id = e.state_id or o.type = 'national') order by (o.type = 'national') limit 1), false) as nor_late
  from public.events e
  join public.orgs h on h.id = e.org_id
  left join public.orgs s on s.id = e.state_id and s.on_site
  left join public.venues v on v.id = e.venue_id
  left join public.schedules sc on sc.id = e.schedule_id
  left join public.event_reschedules r on r.event_id = e.id and r.status = 'pending'
  where (h.status in ('active','lapsed')
      -- An inactive club's event stays only as the page its final results hang on. Rankings link to it.
      or (h.status = 'inactive' and e.end_date < current_date and exists (select 1 from public.result_sets f where f.event_id = e.id and f.status = 'published')
        and exists (select 1 from public.feature_flags f where f.key = 'results' and f.enabled and f.scope_org_id = coalesce(h.state_id, h.id)))) and (sc.id is null or sc.status = 'published')
    and (e.tier = 'national' or not exists (select 1 from app.off_site z where z.id in (e.org_id, e.state_id)));
create or replace view public.results_public with (security_barrier) as
  select r.id, r.event_id, r.version, r.status, r.posted_at, r.published_at, r.report, r.protest_until, r.under_appeal, r.reason, r.reason_code, r.format ->> 'name' as format, r.format ->> 'system' as system, r.format ->> 'drop_after' as drop_after,
    case when r.status <> 'withdrawn' then (select jsonb_agg(jsonb_build_object('no', c.race_no, 'fleet', c.fleet, 'type', c.type, 'status', c.status, 'counted', c.counted) order by c.fleet, c.race_no) from public.races c where c.set_id = r.id) end as races
  from public.result_sets r join public.events e on e.id = r.event_id join public.orgs h on h.id = e.org_id
  where (h.status in ('active','lapsed') or (h.status = 'inactive' and r.status = 'published' and e.end_date < current_date)) and (e.tier = 'national' or not exists (select 1 from app.off_site z where z.id in (e.org_id, e.state_id))) and exists (select 1 from public.feature_flags f where f.key = 'results' and f.enabled and f.scope_org_id = coalesce(h.state_id, h.id)) and (
    r.status = 'published' or (r.status in ('provisional','submitted') and not exists (select 1 from public.result_sets o where o.event_id = r.event_id and o.status = 'published'))
    or (r.status = 'withdrawn' and not exists (select 1 from public.result_sets o where o.event_id = r.event_id and (o.status in ('provisional','submitted','published') or (o.status = 'withdrawn' and o.version > r.version)))));

-- ---------------------------------------------------------------- rankings and dates
create or replace function app.ranking_events(p_org uuid, p_class uuid, p_on date default current_date)
returns table (event_id uuid, set_id uuid, name text, on_date date, start_time time, kind text, entries int, races int, note text)
language sql stable security definer set search_path = '' as $$
  with o as (select g.id, g.type, coalesce(g.state_id, g.id) as state from public.orgs g where g.id = p_org),
  n as (select s.start_date, s.end_date from public.seasons s, o where o.type = 'club' and s.org_id = o.state and p_on between s.start_date and s.end_date),
  e as (
    select v.id, r.id as set_id, v.name, v.end_date, v.start_time, case when o.type = 'club' then 'club' when v.tier = 'state' and v.name ilike '%championship%' then 'champ' else 'other' end as kind,
      (select count(*)::int from public.result_entries x where x.set_id = r.id and x.class_id = p_class) as entries,
      (select count(distinct c.race_no)::int from public.races c where c.set_id = r.id and c.status = 'sailed' and c.counted and (o.type = 'state' or c.type = 'scratch') and exists (select 1 from public.result_entries x where x.set_id = r.id and x.fleet = c.fleet and x.class_id = p_class)) as races,
      exists (select 1 from public.races c where c.set_id = r.id and c.status = 'sailed' and c.type = 'handicap') as handicap
    from o join public.events v on case when o.type = 'club' then v.org_id = o.id and v.tier = 'club' and exists (select 1 from n where v.start_date between n.start_date and n.end_date) else v.state_id = o.id and v.tier in ('state','regional') end
    join public.result_sets r on r.event_id = v.id and r.status = 'published' join public.orgs h on h.id = v.org_id and h.status in ('active','lapsed','inactive')
    where v.status <> 'withdrawn' and v.end_date <= p_on),
  k as (select e.*, case when e.kind = 'club' then case when e.races = 0 then 'No scratch races that count' when e.entries < 4 then 'Fewer than 4 boats' end when e.handicap then 'Handicap races' when e.entries < 6 then 'Fewer than 6 boats' when e.races < 4 then 'Fewer than 4 races' end as note from e where e.entries > 0),
  c as (select k.*, case when k.kind = 'champ' and k.note is null then row_number() over (partition by k.kind, k.note order by k.end_date desc, k.id) end as nth from k)
  select c.id, c.set_id, c.name, c.end_date, c.start_time, c.kind, c.entries, c.races, case when c.nth > 1 then 'A later State championship counts' else c.note end from c
  where c.kind = 'club' or c.end_date > p_on - interval '12 months' or c.nth = 1
$$;

-- An inactive club's dates are no longer in anyone's way.
create or replace function app.clashes(p_start date, p_end date, p_classes uuid[], p_venue uuid, p_tier text, p_state uuid, p_host uuid, p_exclude uuid)
returns table (severity text, rule text, event_id uuid, event_name text, start_date date, end_date date, host text, state text)
language sql stable security definer set search_path = '' as $$
  with others as (
    select e.*, h.short_name as host_short, h.name as host_name, s.region_code
    from public.events e
    join public.orgs h on h.id = e.org_id and h.status not in ('suspended','inactive')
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

-- The public site follows a change of status in a few minutes.
create trigger want_build after update of status on public.orgs for each row when (new.status is distinct from old.status) execute function app.want_site_build();

update public.help_articles set body_md = replace(body_md, 'Your State switches on racing, results, fees and the website when you are ready for them, and you can ask it to.',
  'Switch on racing, results, fees and the website when you are ready for them: open **Details** and press **Manage**. Your State can do this for you too.') || $md$

If your club stops sailing, press **Manage** in **Details**, then **Make inactive**. The club leaves the public club list and the calendar. Its final results stay and still count in rankings. You can still sign in, and **Make active** brings the club back. Only your State can suspend a club.
$md$ where slug = 'club-setup';
