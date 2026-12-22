-- The public site reads these views and nothing else. They run as their owner on purpose:
-- anonymous visitors have no rights on any table, so a column is public only if it is listed here.

create view public.states_public with (security_barrier) as
  select id, name, short_name, slug, region_code, time_zone, website_url from public.orgs where type = 'state' and status = 'active';

create view public.classes_public with (security_barrier) as
  select id, code, name, slug from public.classes where active;

create view public.clubs_public with (security_barrier) as
  select o.id, o.name, o.short_name, o.slug, o.location, o.website_url, o.status,
    s.id as state_id, s.slug as state_slug, s.region_code as state_code,
    coalesce((select array_agg(k.code order by k.sort) from public.org_classes oc join public.classes k on k.id = oc.class_id where oc.org_id = o.id), '{}') as classes,
    coalesce(cs.published ->> 'mode', 'listing') as site_mode
  from public.orgs o join public.orgs s on s.id = o.state_id left join public.club_site cs on cs.club_id = o.id
  where o.type = 'club' and o.status in ('active','lapsed') and s.status = 'active';

create view public.venues_public with (security_barrier) as
  select v.id, v.org_id, v.name, v.address, v.lat, v.lng, v.waterway
  from public.venues v join public.orgs o on o.id = v.org_id where v.active and o.status in ('active','lapsed');

create view public.officials_public with (security_barrier) as
  select f.org_id, f.person_name, f.title, f.sort
  from public.officials f join public.orgs o on o.id = f.org_id
  where f.show_public and f.from_date <= current_date and (f.to_date is null or f.to_date >= current_date) and o.status in ('active','lapsed');

create view public.calendar_public with (security_barrier) as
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
    r.to_start as proposed_start, r.to_end as proposed_end
  from public.events e
  join public.orgs h on h.id = e.org_id
  left join public.orgs s on s.id = e.state_id
  left join public.venues v on v.id = e.venue_id
  left join public.schedules sc on sc.id = e.schedule_id
  left join public.event_reschedules r on r.event_id = e.id and r.status = 'pending'
  where h.status in ('active','lapsed') and (sc.id is null or sc.status = 'published');

create view public.key_dates_public with (security_barrier) as
  select k.label, k.start_date, k.end_date, k.kind, s.slug as state_slug,
    coalesce((select array_agg(c.code order by c.sort) from public.classes c where c.id = any (k.class_ids)), '{}') as classes
  from public.state_key_dates k join public.orgs s on s.id = k.org_id;

create view public.club_sites_public with (security_barrier) as
  select cs.club_id, cs.published, cs.published_at from public.club_site cs join public.orgs o on o.id = cs.club_id
  where cs.published is not null and o.status in ('active','lapsed');

create view public.help_public with (security_barrier) as
  select h.slug, h.category, h.title, h.body_md, h.sort, o.slug as org_slug, o.type as org_type
  from public.help_articles h join public.orgs o on o.id = h.org_id where h.status = 'published' and h.audience in ('public','feeder');

create view public.privacy_public with (security_barrier) as
  select o.slug as org_slug, o.type as org_type, p.version, p.body_md, p.status, p.effective_from
  from public.privacy_policies p join public.orgs o on o.id = p.org_id where p.status = 'published';

-- ---------------------------------------------------------------- club admins see their own faults, message only
create function public.my_club_faults(p_club_id uuid)
returns table (severity text, code text, message text, count int, last_seen timestamptz, status text)
language sql stable security definer set search_path = '' as $$
  select severity, code, message, count, last_seen, status from public.fault_log
  where org_id = p_club_id and app.can_edit_org(p_club_id) order by last_seen desc limit 50
$$;
