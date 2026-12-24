-- Phase 4: the other States. Each one is set up in full, and stays off the public site until ARYA switches it on (John, 24 Dec).
-- People can be given access, and can work in it, before that. Clubs come from the public list at radiosailing.org.au/clubs, and the
-- calendars from mySailingResults. No contact details were copied. Design: migration-onboarding.md.

alter table public.orgs add column on_site boolean not null default true;
comment on column public.orgs.on_site is 'For a State: it and everything in it shows on the public site. Not used for other kinds.';
grant update (on_site) on public.orgs to authenticated;

-- A State that is not on the site, with its clubs and class branches. Visitors can call no functions, so the views below use this one.
create view app.off_site as select o.id from public.orgs o join public.orgs s on s.id = o.state_id and s.type = 'state' and not s.on_site;
revoke all on app.off_site from public, anon, authenticated;

create or replace view public.states_public with (security_barrier) as
  select id, name, short_name, slug, region_code, time_zone, website_url from public.orgs where type = 'state' and status = 'active' and on_site;
create or replace view public.clubs_public with (security_barrier) as
  select o.id, o.name, o.short_name, o.slug, o.location, o.website_url, o.status,
    s.id as state_id, s.slug as state_slug, s.region_code as state_code,
    coalesce((select array_agg(k.code order by k.sort) from public.org_classes oc join public.classes k on k.id = oc.class_id where oc.org_id = o.id), '{}') as classes,
    coalesce(cs.published ->> 'mode', 'listing') as site_mode
  from public.orgs o join public.orgs s on s.id = o.state_id left join public.club_site cs on cs.club_id = o.id
  where o.type = 'club' and o.status in ('active','lapsed') and s.status = 'active' and s.on_site;
create or replace view public.venues_public with (security_barrier) as
  select v.id, v.org_id, v.name, v.address, v.lat, v.lng, v.waterway
  from public.venues v join public.orgs o on o.id = v.org_id where v.active and o.status in ('active','lapsed') and o.id not in (select z.id from app.off_site z);
create or replace view public.officials_public with (security_barrier) as
  select f.org_id, f.person_name, f.title, f.sort
  from public.officials f join public.orgs o on o.id = f.org_id
  where f.show_public and f.from_date <= current_date and (f.to_date is null or f.to_date >= current_date) and o.status in ('active','lapsed') and o.id not in (select z.id from app.off_site z);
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
  where h.status in ('active','lapsed') and (sc.id is null or sc.status = 'published')
    and (e.tier = 'national' or not exists (select 1 from app.off_site z where z.id in (e.org_id, e.state_id)));
create or replace view public.key_dates_public with (security_barrier) as
  select k.label, k.start_date, k.end_date, k.kind, s.slug as state_slug,
    coalesce((select array_agg(c.code order by c.sort) from public.classes c where c.id = any (k.class_ids)), '{}') as classes
  from public.state_key_dates k join public.orgs s on s.id = k.org_id and s.on_site;
create or replace view public.club_sites_public with (security_barrier) as
  select cs.club_id, cs.published, cs.published_at from public.club_site cs join public.orgs o on o.id = cs.club_id
  where cs.published is not null and o.status in ('active','lapsed') and o.id not in (select z.id from app.off_site z);
create or replace view public.help_public with (security_barrier) as
  select h.slug, h.category, h.title, h.body_md, h.sort, o.slug as org_slug, o.type as org_type
  from public.help_articles h join public.orgs o on o.id = h.org_id where h.status = 'published' and h.audience in ('public','feeder') and o.id not in (select z.id from app.off_site z);
create or replace view public.privacy_public with (security_barrier) as
  select o.slug as org_slug, o.type as org_type, p.version, p.body_md, p.status, p.effective_from
  from public.privacy_policies p join public.orgs o on o.id = p.org_id where p.status = 'published' and o.id not in (select z.id from app.off_site z);
create or replace view public.join_public with (security_barrier) as
  select t.club_id, y.label as season, y.start_date, t.name, t.description, t.type, t.sort, t.joining_fee,
    case when current_date >= t.part_from then t.part_fee else t.club_fee end as club_fee, case when current_date >= f.part_from then f.part_amount else f.amount end as state_fee
  from public.membership_tiers t join public.seasons y on y.id = t.season_id join public.state_fees f on f.season_id = t.season_id and f.type = t.type
  join public.membership_settings m on m.org_id = t.club_id and m.is_open join public.orgs o on o.id = t.club_id and o.status = 'active'
  join app.membership_open k on k.season_id = y.id
  where t.active and y.end_date >= current_date and o.id not in (select z.id from app.off_site z) and k.opens_on <= current_date
    and exists (select 1 from public.feature_flags g where g.key = 'members' and g.scope_org_id = o.state_id and g.enabled)
    and not exists (select 1 from public.club_data_config c where c.club_id = o.id and c.area = 'memberships' and c.source <> 'portal')
    and exists (select 1 from public.privacy_policies v where v.org_id = o.state_id and v.status = 'published' and v.effective_from <= current_date);
create or replace view public.nor_public with (security_barrier) as
  select n.event_id, n.version, n.published_at, n.changed, n.facts,
    case when n.details ->> 'contact_public' = 'yes' then n.details else n.details - array['contact_email','contact_phone'] end as details,
    -- The calendar has moved on since this version. The page says so until the next one is out.
    ((n.facts ->> 'start_date')::date, (n.facts ->> 'end_date')::date, n.facts ->> 'venue', n.facts ->> 'host', n.facts -> 'classes') is distinct from
      (e.start_date, e.end_date, coalesce(v.name, e.venue_text), h.name, coalesce((select jsonb_agg(k.code order by k.sort) from public.classes k where k.id = any (e.class_ids)), '[]')) as outdated
  from public.nors n join public.events e on e.id = n.event_id join public.orgs h on h.id = e.org_id
  left join public.venues v on v.id = e.venue_id left join public.schedules sc on sc.id = e.schedule_id
  where n.status = 'published' and h.status in ('active','lapsed') and (sc.id is null or sc.status = 'published') and (e.tier = 'national' or not exists (select 1 from app.off_site z where z.id in (e.org_id, e.state_id)));
create or replace view public.season_nor_public with (security_barrier) as
  select n.club_id, n.version, n.published_at, n.changed, n.facts, case when n.details ->> 'contact_public' = 'yes' then n.details else n.details - array['contact_email','contact_phone'] end as details
  from public.season_nors n join public.orgs o on o.id = n.club_id where n.status = 'published' and o.status in ('active','lapsed') and o.id not in (select z.id from app.off_site z);
create or replace view public.results_public with (security_barrier) as
  select r.id, r.event_id, r.version, r.status, r.posted_at, r.published_at, r.report, r.protest_until, r.under_appeal, r.reason, r.reason_code, r.format ->> 'name' as format, r.format ->> 'system' as system, r.format ->> 'drop_after' as drop_after,
    case when r.status <> 'withdrawn' then (select jsonb_agg(jsonb_build_object('no', c.race_no, 'fleet', c.fleet, 'type', c.type, 'status', c.status, 'counted', c.counted) order by c.fleet, c.race_no) from public.races c where c.set_id = r.id) end as races
  from public.result_sets r join public.events e on e.id = r.event_id join public.orgs h on h.id = e.org_id
  where h.status in ('active','lapsed') and (e.tier = 'national' or not exists (select 1 from app.off_site z where z.id in (e.org_id, e.state_id))) and exists (select 1 from public.feature_flags f where f.key = 'results' and f.enabled and f.scope_org_id = coalesce(h.state_id, h.id)) and (
    r.status = 'published' or (r.status in ('provisional','submitted') and not exists (select 1 from public.result_sets o where o.event_id = r.event_id and o.status = 'published'))
    or (r.status = 'withdrawn' and not exists (select 1 from public.result_sets o where o.event_id = r.event_id and (o.status in ('provisional','submitted','published') or (o.status = 'withdrawn' and o.version > r.version)))));
create or replace view public.series_public with (security_barrier) as
  select s.id, s.org_id, s.name, s.slug, n.label as season, f.name as format, f.system, s.drop_after, s.min_races, s.status, s.scored_at from public.series s join public.seasons n on n.id = s.season_id join public.racing_formats f on f.id = s.format_id join public.orgs h on h.id = s.org_id
  where h.status in ('active','lapsed') and h.id not in (select z.id from app.off_site z) and exists (select 1 from public.feature_flags g where g.key = 'results' and g.enabled and g.scope_org_id = coalesce(h.state_id, h.id)) and exists (select 1 from public.series_standings t where t.series_id = s.id);
create or replace view public.rankings_public with (security_barrier) as
  select s.id, s.org_id, o.type as level, k.code as class, n.label as season, s.best_n, s.events, s.computed_at from (
    select distinct on (x.org_id, x.class_id, x.season_id) x.* from public.ranking_snapshots x where x.source = 'local' order by x.org_id, x.class_id, x.season_id, x.computed_at desc) s
  join public.orgs o on o.id = s.org_id and o.status in ('active','lapsed') and o.id not in (select z.id from app.off_site z) join public.classes k on k.id = s.class_id left join public.seasons n on n.id = s.season_id
  where exists (select 1 from public.feature_flags f where f.key = 'results' and f.enabled and f.scope_org_id = coalesce(o.state_id, o.id)) and exists (select 1 from public.ranking_entries e where e.snapshot_id = s.id);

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
     and not (old.type <> 'club' and app.is_national(array['arya_admin']))
     and not (old.type = 'class' and old.state_id is not null and app.has_role(old.parent_id, array['class_registrar'])) then
    raise exception 'Name, status and affiliation are set by the level above' using errcode = '42501';
  end if;
  return new;
end $$;

-- ---------------------------------------------------------------- setting up a State
create function app.set_up_state(p_name text, p_code text, p_zone text, p_legal text) returns uuid
language plpgsql security definer set search_path = '' as $$
declare v uuid := (select id from public.orgs where type = 'state' and region_code = p_code); v_root uuid := (select id from public.orgs where type = 'national');
begin
  if v is null then
    v := gen_random_uuid();
    insert into public.orgs (id, type, name, short_name, slug, state_id, parent_id, region_code, time_zone, status, on_site) values (v, 'state', p_name, p_code, lower(p_code), v, v_root, p_code, p_zone, 'active', false);
  else update public.orgs set on_site = false where id = v; end if;
  update public.orgs set legal_name = p_legal where id = v and legal_name is null;
  insert into public.seasons (org_id, label, start_date, end_date) select v, s.label, s.start_date, s.end_date from public.seasons s where s.org_id = v_root and not exists (select 1 from public.seasons x where x.org_id = v and x.label = s.label);
  insert into public.state_calendar_settings (org_id) values (v) on conflict do nothing;
  insert into public.feature_flags (key, scope_org_id, enabled) select k, v, false from unnest(array['members','results','email']) k where not exists (select 1 from public.feature_flags f where f.key = k and f.scope_org_id = v);
  insert into public.msr_calendars (org_id, mode) values (v, 'add') on conflict (org_id) do update set mode = 'add';
  return v;
end $$;

-- A club from the public list. p_msr is its number at mySailingResults, and p_days: its club days are kept there.
create function app.load_club(p_state text, p_name text, p_short text, p_location text, p_website text, p_msr int, p_days boolean) returns void
language plpgsql security definer set search_path = '' as $$
declare s public.orgs; v uuid;
begin
  select * into s from public.orgs where type = 'state' and region_code = p_state;
  select club_id into v from public.club_msr_config where msr_club_id = p_msr;
  if v is null then select id into v from public.orgs where type = 'club' and state_id = s.id and lower(name) = lower(p_name); end if;
  if v is null then
    insert into public.orgs (type, name, short_name, slug, state_id, parent_id, status, source, time_zone, location, website_url)
    values ('club', p_name, p_short, app.free_club_slug(s.id, p_short), s.id, s.id, 'active', 'import', s.time_zone, p_location, p_website) returning id into v;
  end if;
  if p_msr is not null then insert into public.club_msr_config (club_id, enabled, msr_club_id) values (v, false, p_msr) on conflict do nothing; end if;
  if p_days then insert into public.club_data_config (club_id, area, source) values (v, 'events', 'msr') on conflict do nothing; end if;
end $$;

select app.set_up_state(n, c, z, l) from (values
  ('Queensland','QLD','Australia/Brisbane','Queensland Radio Yachting Association Incorporated'), ('South Australia','SA','Australia/Adelaide','South Australian Radio Yachting Association'),
  ('Tasmania','TAS','Australia/Hobart','Radio Sailing Tasmania'), ('Victoria','VIC','Australia/Melbourne','Victorian Radio Yachting Association'), ('Western Australia','WA','Australia/Perth','Radio Sailing Association Western Australia')) x(n, c, z, l);

-- Copied on 24 December 2026. Tasmania's association is in that list as a club, and is left out here.
select app.load_club(s, n, a, l, w, m, d) from (values
  ('QLD', 'Brisbane RYC', 'BRYC', 'Carbrook Golf Club, Carbrook', null, 23::int, false),
  ('QLD', 'Bundaberg RYC', 'BRYC', 'Lake Ellen, Bundaberg', null, null, false),
  ('QLD', 'Capricornia Radio Sailing Club', 'CRSC', 'Anchor Dr, Rosslyn QLD 4703', null, null, false),
  ('QLD', 'Coomera RYC', 'CRYC', 'Regatta Waters Lake, Oxenford', null, 122, false),
  ('QLD', 'Eagleby RYC', 'ERYC', 'Nr 329 Eagleby Rd, Eagleby', null, 126, false),
  ('QLD', 'Fraser Coast RYC', 'FCRYC', 'Nikenbah', null, 29, false),
  ('QLD', 'Gladstone RCYC', 'GRCYC', 'Gladstone', null, 56, true),
  ('QLD', 'Gold Coast RYC', 'GCRYC', 'First Avenue, Palm Beach, Gold Coast', null, null, false),
  ('QLD', 'Lake Samsonvale WSA', 'LSWSA', 'Austin Rd, Lake Samsonvale', null, 111, false),
  ('QLD', 'Logan City Marine Modellers', 'LCMM', 'Logan', null, null, false),
  ('QLD', 'Mackay RSC', 'MRSC', 'Mackay', null, 55, false),
  ('QLD', 'Moreton RYS', 'MRYS', 'Newport', null, 38, false),
  ('QLD', 'North Brisbane RYC', 'NBRYC', 'Richard Road, Mango Hill', null, null, false),
  ('QLD', 'Paradise RYC', 'PRYC', 'Emerald Lakes', null, 2, true),
  ('QLD', 'Pine Rivers RYC', 'PRRYC', 'Lakeside Raceway, Dakabin', null, 43, false),
  ('QLD', 'Raby Bay YC', 'RBYC', 'Raby Bay', null, 117, false),
  ('QLD', 'Redlands RSC', 'RRSC', 'Sovereign Waters Lake, Wellington Pt', null, null, false),
  ('QLD', 'Springfield Lakes RYC', 'SLRYC', 'Springfield Lakes', null, 68, false),
  ('QLD', 'Sunshine Coast RSC', 'SCRSC', 'Kawana', null, 110, true),
  ('QLD', 'Townsville RCYC', 'TRCYC', 'The Lakes, Townsville', null, 36, false),
  ('QLD', 'Whitsunday MBC', 'WMBC', 'Windemere Drive, Strathdickie', null, null, false),
  ('QLD', 'Wynnum Manly RMYC', 'WMRMYC', 'Wynnum Manly Yacht Club Marina', 'https://www.wmrmyc.club/', 50, false),
  ('SA', 'Adelaide RCYRC', 'ARCYRC', 'Harts Mill, Port Adelaide', null, 90, true),
  ('SA', 'Mawson Lakes MYC', 'MLMYC', 'Mawson Lakes', null, 76, false),
  ('SA', 'Sailing@Lightsview', 'SAL', 'Lightsview', null, null, false),
  ('SA', 'South Australian RYC', 'SARYC', 'Tiranna Way, West Lakes', null, 71, false),
  ('SA', 'South Eastern Hills MYC', 'SEHMYC', 'Schofields Dam, Paris Creek', null, 46, false),
  ('SA', 'Stirling MYRC', 'SMYRC', 'Stirling', null, 40, false),
  ('SA', 'Wallaroo SC', 'WSC', 'Wallaroo', null, 121, false),
  ('TAS', 'Montrose Bay YC', 'MBYC', 'Montrose Bay', null, 128, false),
  ('TAS', 'North West RYC', 'NWRYC', 'Penguin', null, 49, false),
  ('TAS', 'Northern Tasmania RYC', 'NTRYC', 'Trevallyn', null, 113, false),
  ('TAS', 'Risdon Brook RYC', 'RBRYC', 'Risdon Brook Dam', 'https://risdonbrookradioyachtclub.com', 4, true),
  ('TAS', 'Southern Tasmanian RYC', 'STRYC', null, null, 35, false),
  ('VIC', 'Albert Park MYC', 'APMYC', 'Albert Park', null, 44, false),
  ('VIC', 'Geelong MBC', 'GMBC', 'Geelong', null, null, false),
  ('VIC', 'Lilydale RYC', 'LRYC', 'Lilydale Lake Reserve', null, 133, false),
  ('VIC', 'Patterson Lakes RMYC', 'PLRMYC', 'Patterson Lakes', null, 5, false),
  ('VIC', 'Portland YC', 'PYC', 'Portland', null, 105, false),
  ('WA', 'Albany RSC', 'ARSC', 'Nth Road Lake, Albany', 'https://albany.rsawa.asn.au', 24, false),
  ('WA', 'Austin Lakes RS', 'ALRS', 'Austin Lakes', 'https://austinlakes.radiosailing.club', 116, true),
  ('WA', 'Champion Lakes', 'CLRSC', 'Champion Lakes', 'https://clrsc.com', 8, true),
  ('WA', 'Dunsborough RS', 'DRS', 'Dunsborough', null, null, false),
  ('WA', 'Emu Lakes RYC', 'ELRYC', 'Emu Lakes, Ballajura', 'https://emulakes.rsawa.asn.au', 10, false),
  ('WA', 'Geographe RYC', 'GRYC', 'Busselton', null, 32, false),
  ('WA', 'Harrington Waters RS', 'HWRS', 'Harrington Waters', 'https://harringtonwaters.rsawa.asn.au', 6, true),
  ('WA', 'Maylands YC', 'MYC', 'Maylands', 'https://maylands.rsawa.asn.au', 41, true),
  ('WA', 'Perth RSC', 'PRSC', 'Jackadder Lake, Woodlands', 'https://perthradiosailing.com.au', 3, true),
  ('WA', 'RS Busselton', 'RSB', 'Busselton', 'https://busselton.rsawa.asn.au', 114, true),
  ('WA', 'Wanderers RSC', 'WRSC', 'Central Park Ave, Canning Vale', 'https://wanderers.rsawa.asn.au/', 37, true)) x(s, n, a, l, w, m, d);

-- The numbers of the NSW clubs there, so an event that is added from its list has the right host. Nothing is sent or read for them.
insert into public.club_msr_config (club_id, enabled, msr_club_id) select o.id, false, x.m from (values ('BRYC', 52), ('CPRSC', 48), ('DAC', 51), ('IRYC', 127), ('KBRYC', 31), ('KBSC', 34), ('LMRYC', 53), ('LMWRSC', 130), ('NCYC', 125), ('NMRS', 45), ('PHSSC', 160), ('RPAYC', 131), ('RSYS', 112), ('TTRYC', 39), ('WMYC', 88), ('WHMBC', 69)) x(a, m)
  join public.orgs s on s.type = 'state' and s.region_code = 'NSW' join public.orgs o on o.type = 'club' and o.state_id = s.id and o.short_name = x.a on conflict do nothing;

-- ---------------------------------------------------------------- ARYA's screen
create function public.show_state(p_state_id uuid, p_on boolean) returns void
language plpgsql security definer set search_path = '' as $$
begin
  if not app.is_national(array['arya_admin','system_admin']) then raise exception 'ARYA puts a State on the public site' using errcode = '42501'; end if;
  perform app.allow_guarded(true);
  update public.orgs set on_site = p_on where id = p_state_id and type = 'state' and on_site is distinct from p_on;
  perform app.allow_guarded(false);
end $$;
create function public.state_overview() returns table (id uuid, name text, region_code text, on_site boolean, sends boolean, admins int, clubs int, clubs_run int, coming int)
language sql stable security definer set search_path = '' as $$
  select s.id, s.name, s.region_code, s.on_site, app.flag('email', s.id),
    (select count(distinct r.auth_user_id)::int from public.user_roles r where r.org_id = s.id and r.role = 'state_admin' and r.starts_at <= now() and (r.ends_at is null or r.ends_at > now())),
    (select count(*)::int from public.orgs c where c.state_id = s.id and c.type = 'club' and c.status = 'active'),
    (select count(distinct c.id)::int from public.orgs c join public.user_roles r on r.org_id = c.id and r.role = 'club_admin' and (r.ends_at is null or r.ends_at > now()) where c.state_id = s.id and c.type = 'club' and c.status = 'active'),
    (select count(*)::int from public.events e where e.state_id = s.id and e.end_date >= current_date and e.status not in ('withdrawn','completed'))
  from public.orgs s where s.type = 'state' and app.is_national() order by s.name
$$;

-- ---------------------------------------------------------------- reading clubs there
-- The same as before, and once a day is enough for a State that is not on the site. The live ones come first.
create or replace function public.svc_msr_read_clubs() returns jsonb
language sql stable security definer set search_path = '' as $$
  select coalesce(jsonb_agg(jsonb_build_object('club', c.club_id, 'msr_club_id', c.msr_club_id) order by s.on_site desc, c.last_read_at nulls first, c.msr_club_id), '[]')
  from public.club_msr_config c join public.orgs o on o.id = c.club_id join public.orgs s on s.id = o.state_id
  where c.msr_club_id is not null and o.status = 'active' and app.area_source(c.club_id, 'events') = 'msr' and (s.on_site or c.last_read_at is null or c.last_read_at < now() - interval '20 hours')
$$;

revoke execute on function app.set_up_state(text, text, text, text), app.load_club(text, text, text, text, text, int, boolean), public.show_state(uuid, boolean), public.state_overview(), public.svc_msr_read_clubs() from public, anon, authenticated;
grant execute on function public.show_state(uuid, boolean), public.state_overview() to authenticated;
grant execute on function public.svc_msr_read_clubs() to service_role;
