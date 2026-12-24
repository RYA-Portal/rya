-- Phase 4: class associations, and their branches in a State. A branch is optional: a class makes one only where it wants to.
-- It has its own calendar and registrar, and looks after the class's boats in that State. Design: data-model.md, levels-matrix.md.

-- The registrar of a class association also acts for its branches.
create function app.class_admin(p_org uuid) returns boolean
language sql stable security definer set search_path = '' as $$
  select exists (select 1 from public.orgs o join app.effective_roles() e on e.role = 'class_registrar' and (e.org_id = o.id or (o.state_id is not null and e.org_id = o.parent_id))
    where o.id = p_org and o.type = 'class')
$$;

create or replace function app.can_read_org(p_org uuid) returns boolean
language sql stable security definer set search_path = '' as $$
  select app.is_national()
      or exists (select 1 from app.effective_roles() e where e.org_id = p_org)
      or app.class_admin(p_org)
      or app.has_state_role((select o.state_id from public.orgs o where o.id = p_org))
$$;

create or replace function app.can_edit_org(p_org uuid) returns boolean
language sql stable security definer set search_path = '' as $$
  select app.is_system_admin()
      or exists (
        select 1 from public.orgs o
        where o.id = p_org and (
             (o.type in ('club','state') and app.has_state_role(o.state_id, array['state_admin']))
          or (o.type = 'club' and app.has_role(o.id, array['club_admin']))
          or (o.type = 'class' and app.class_admin(o.id))
          or (o.type in ('national','state','class') and app.is_national(array['arya_admin']))))
$$;

create or replace function app.can_grant(p_org uuid, p_role text) returns boolean
language sql stable security definer set search_path = '' as $$
  select exists (
    select 1
    from app.effective_roles() e
    join public.role_grants g on g.granting_role = e.role and g.grantable_role = p_role
    join public.orgs o on o.id = p_org
    where o.status in ('active','lapsed')
      and case g.scope
        when 'any' then true
        when 'own_org' then e.org_id = o.id or (o.type = 'class' and o.state_id is not null and e.org_id = o.parent_id and e.role = 'class_registrar')
        when 'own_state' then e.org_id = o.state_id
        when 'first_club_admin' then e.org_id = o.state_id and o.type = 'club' and not exists (
          select 1 from public.user_roles x
          where x.org_id = o.id and x.role = 'club_admin' and (x.ends_at is null or x.ends_at > now()))
      end)
$$;

create or replace function app.guard_orgs() returns trigger
language plpgsql set search_path = '' as $$
begin
  if auth.uid() is null or app.guarded() or app.is_system_admin() then return new; end if;
  if new.type is distinct from old.type or new.state_id is distinct from old.state_id
     or new.parent_id is distinct from old.parent_id or new.source is distinct from old.source then
    raise exception 'Only a system admin can change where an organisation sits' using errcode = '42501';
  end if;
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

-- A branch's events are in its State, like a club's.
create or replace function app.events_before() returns trigger
language plpgsql security definer set search_path = '' as $$
declare v_host record; v_user boolean := auth.uid() is not null and not app.guarded();
begin
  select o.type, o.state_id, o.time_zone into v_host from public.orgs o where o.id = new.org_id;
  if v_host.type in ('club','state') or (v_host.type = 'class' and v_host.state_id is not null) then new.state_id := v_host.state_id; end if;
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

create or replace function app.can_write_event(p_org uuid, p_state uuid, p_tier text) returns boolean
language sql stable security definer set search_path = '' as $$
  select app.is_system_admin() or case
    when p_tier = 'national' then app.is_national(array['arya_admin','arya_events'])
    when p_tier in ('state','regional') then app.has_state_role(p_state, array['state_admin','regatta_officer'])
    else (app.has_role(p_org, array['club_admin','race_officer']) and app.area_source(p_org, 'events') = 'portal')
      or app.class_admin(p_org)
      or (app.has_state_role(p_state, array['state_admin','regatta_officer']) and app.area_source(p_org, 'events') = 'portal')
  end
$$;

-- Boats a registrar looks after: a class association has every boat in its classes, and a branch has the ones in clubs of its State.
create function app.registrar_boats() returns setof uuid
language sql stable security definer set search_path = '' as $$
  select id from public.boats where class_id in (select app.registrar_classes())
  union select b.id from app.effective_roles() e join public.orgs o on o.id = e.org_id and o.type = 'class' and o.state_id is not null
    join public.classes k on k.org_id = o.parent_id join public.boats b on b.class_id = k.id
    join public.club_boats c on c.boat_id = b.id and c.state_id = o.state_id and c.ended_at is null
  where e.role = 'class_registrar'
$$;

create or replace function app.visible_boats() returns SETOF uuid
language sql stable security definer set search_path = '' as $$
  select boat_id from public.club_boats where club_id in (select app.member_clubs()) or state_id in (select app.member_states())
  union select app.registrar_boats()
  union select id from public.boats where app.is_system_admin()
  union select b.boat_id from public.boat_owners b join public.people p on p.id = b.person_id where p.auth_user_id = auth.uid() and b.status = 'current'
$$;

create or replace function app.can_decide_boat(p_boat uuid) returns boolean
language sql stable security definer set search_path = '' as $$
  select p_boat in (select app.registrar_boats())
    or exists (select 1 from app.member_clubs() c where app.club_has(c, app.boat_owner(p_boat)))
    or exists (select 1 from public.state_members where person_id = app.boat_owner(p_boat) and state_id in (select app.member_states()))
$$;

create or replace function public.check_boat(p_boat_id uuid, p_ok boolean, p_note text DEFAULT NULL::text, p_hrn text DEFAULT NULL::text, p_sail_no text DEFAULT NULL::text) returns void
language plpgsql security definer set search_path = '' as $$
declare b public.boats; v_club uuid;
begin
  select * into b from public.boats where id = p_boat_id for update;
  if b.id is null or b.id not in (select app.registrar_boats()) then raise exception 'Only this class''s registrar checks its boats' using errcode = '42501'; end if;
  if p_ok then
    if coalesce(app.tidy_no(p_hrn), b.hrn) is null then raise exception 'Enter the hull registration number' using errcode = '22023'; end if;
    if exists (select 1 from public.boats where class_id = b.class_id and hrn = app.tidy_no(p_hrn) and id <> b.id) then raise exception 'Another boat in this class has that hull number' using errcode = '22023'; end if;
    update public.boats set hrn = coalesce(app.tidy_no(p_hrn), hrn), class_note = null, class_checked_at = now(), class_checked_by = auth.uid() where id = b.id;
    if app.tidy_no(p_sail_no) is not null then perform app.set_sail_no(b.id, 'class', p_sail_no, null); end if;
  else
    if coalesce(btrim(p_note), '') = '' then raise exception 'Say what the club needs to fix' using errcode = '22023'; end if;
    update public.boats set class_note = left(btrim(p_note), 500), class_checked_at = null, class_checked_by = null where id = b.id;
    for v_club in select club_id from public.club_boats where boat_id = b.id and ended_at is null loop
      perform app.tell_about_boat('BOAT_SENT_BACK', b.id, v_club, jsonb_build_object('note', left(btrim(p_note), 500)), md5(p_note || now()::text));
    end loop;
  end if;
end $$;

create or replace function public.boat_list(p_org_id uuid) returns TABLE(boat_id uuid, club_boat_id uuid, clubs text, class text, hrn text, name text, model text, colour text, sail_no text, sail_no_type text, owner_id uuid, owner text, owner_status text, registration text, note text, checked boolean, active boolean, ended boolean, ext_id text, may_change boolean)
language sql stable security definer set search_path = '' as $$
  with o as (select id, type, state_id, case when type = 'class' and state_id is not null then parent_id end as parent from public.orgs where id = p_org_id),
  l as (
    select c.boat_id, c.id as ref, c.club_id, c.state_id, c.active, c.ended_at is not null as ended, c.ext_id from public.club_boats c, o
    where o.type = 'club' and c.club_id = o.id and (app.can_keep_members(o.id) or app.is_system_admin())
    union all
    select distinct on (c.boat_id) c.boat_id, null, null, o.id, exists (select 1 from public.club_boats x where x.boat_id = c.boat_id and x.active), false, null from public.club_boats c, o
    where o.type = 'state' and c.state_id = o.id and c.ended_at is null and (o.id in (select app.member_states()) or app.is_system_admin())
    union all
    select b.id, null, null, null, exists (select 1 from public.club_boats x where x.boat_id = b.id and x.active), false, null from public.boats b join public.classes k on k.id = b.class_id, o
    where o.type = 'class' and k.org_id = coalesce(o.parent, o.id) and (app.class_admin(o.id) or app.is_system_admin())
      and (o.parent is null or exists (select 1 from public.club_boats x where x.boat_id = b.id and x.state_id = o.state_id and x.ended_at is null)))
  select b.id, l.ref, (select string_agg(coalesce(g.short_name, g.name), ', ' order by g.name) from public.club_boats x join public.orgs g on g.id = x.club_id where x.boat_id = b.id and x.ended_at is null),
    k.code, b.hrn, b.name, b.model, b.colour, n.number, n.source, case when v.ok then sm.id end, case when v.ok then p.given_name || ' ' || p.family_name end,
    case when l.ref is not null then app.owner_status(b.id, l.club_id) when p.id is null then 'none' else 'ours' end,
    app.boat_registration(b.id, coalesce(l.state_id, (select x.state_id from public.club_boats x where x.boat_id = b.id order by x.ended_at nulls first, x.created_at limit 1))),
    b.class_note, b.class_checked_at is not null, l.active, l.ended, l.ext_id, l.ref is not null and app.keeps_boat(b.id, l.club_id)
  from l join public.boats b on b.id = l.boat_id join public.classes k on k.id = b.class_id cross join o
  left join public.people p on p.id = app.boat_owner(b.id)
  left join public.state_members sm on sm.person_id = p.id and sm.state_id = coalesce(o.state_id, o.id)
  cross join lateral (select case o.type when 'club' then app.club_has(o.id, p.id) when 'state' then sm.id is not null else true end as ok) v
  left join lateral (select s.number, s.source from public.sail_numbers s where s.to_date is null and (s.boat_id = b.id or s.person_id = p.id)
                     order by array_position(array['personal','class','club'], s.source) limit 1) n on true
  order by k.sort, k.code, n.number, b.hrn
$$;

create or replace function public.boat_claims(p_org_id uuid) returns TABLE(claim_id uuid, class text, hrn text, sail_no text, owner text, new_owner text, new_club text, asked_at timestamp with time zone)
language sql stable security definer set search_path = '' as $$
  select c.id, k.code, b.hrn, app.sail_no(b.id), p.given_name || ' ' || p.family_name, n.given_name || ' ' || n.family_name, g.name, c.created_at
  from public.boat_owners c join public.boats b on b.id = c.boat_id join public.classes k on k.id = b.class_id
  join public.people p on p.id = app.boat_owner(b.id) join public.people n on n.id = c.person_id join public.orgs g on g.id = c.club_id
  where c.status = 'claimed' and (
      (p_org_id in (select app.member_clubs()) and app.club_has(p_org_id, p.id))
   or (p_org_id in (select app.member_states()) and exists (select 1 from public.state_members where person_id = p.id and state_id = p_org_id))
   or (app.class_admin(p_org_id) and exists (select 1 from public.orgs o where o.id = p_org_id and k.org_id = case when o.state_id is null then o.id else o.parent_id end
        and (o.state_id is null or exists (select 1 from public.club_boats x where x.boat_id = b.id and x.state_id = o.state_id and x.ended_at is null)))))
  order by c.created_at
$$;

-- ---------------------------------------------------------------- setting them up
-- ARYA adds a class association and says which classes it looks after. A class has one association at a time.
create function public.save_class_association(p_org_id uuid, p_name text, p_short_name text, p_class_ids uuid[]) returns uuid
language plpgsql security definer set search_path = '' as $$
declare v_id uuid := p_org_id; v_slug text := app.slugify(coalesce(nullif(btrim(p_short_name), ''), p_name)); v_taken text;
begin
  if not app.is_national(array['arya_admin','system_admin']) then raise exception 'Only ARYA sets up class associations' using errcode = '42501'; end if;
  if length(btrim(coalesce(p_name, ''))) < 3 then raise exception 'Enter the name of the association' using errcode = '22023'; end if;
  if coalesce(cardinality(p_class_ids), 0) = 0 then raise exception 'Choose at least one class' using errcode = '22023'; end if;
  select string_agg(k.name, ', ' order by k.sort) into v_taken from public.classes k where k.id = any (p_class_ids) and k.org_id is not null and k.org_id is distinct from p_org_id;
  if v_taken is not null then raise exception 'Another association already looks after: %', v_taken using errcode = '22023'; end if;
  if v_id is null then
    insert into public.orgs (type, name, short_name, slug, parent_id, status) select 'class', btrim(p_name), nullif(btrim(p_short_name), ''), v_slug, id, 'active' from public.orgs where type = 'national' returning id into v_id;
  else
    update public.orgs set name = btrim(p_name), short_name = nullif(btrim(p_short_name), '') where id = v_id and type = 'class' and state_id is null;
    if not found then raise exception 'That is not a class association' using errcode = '22023'; end if;
  end if;
  update public.classes set org_id = null where org_id = v_id and not (id = any (p_class_ids));
  update public.classes set org_id = v_id where id = any (p_class_ids) and org_id is distinct from v_id;
  return v_id;
exception when unique_violation then raise exception 'Another association has that name' using errcode = '22023';
end $$;

-- The association, or ARYA, opens a branch in a State. Opening one that was closed brings it back.
create function public.open_class_branch(p_org_id uuid, p_state_id uuid) returns uuid
language plpgsql security definer set search_path = '' as $$
declare o public.orgs; s public.orgs; v_id uuid;
begin
  select * into o from public.orgs where id = p_org_id and type = 'class' and state_id is null and status = 'active';
  select * into s from public.orgs where id = p_state_id and type = 'state';
  if o.id is null or s.id is null then raise exception 'Choose a class association and a State' using errcode = '22023'; end if;
  if not (app.is_national(array['arya_admin','system_admin']) or app.has_role(o.id, array['class_registrar'])) then raise exception 'Only the class association opens a branch' using errcode = '42501'; end if;
  perform app.allow_guarded(true);
  insert into public.orgs (type, name, short_name, slug, state_id, parent_id, time_zone, status)
  values ('class', left(o.name || ', ' || s.name, 120), left(coalesce(o.short_name, upper(o.slug)) || ' ' || s.region_code, 20), o.slug, s.id, o.id, s.time_zone, 'active')
  on conflict (slug, coalesce(state_id, '00000000-0000-0000-0000-000000000000')) where type = 'class' do update set status = 'active' where orgs.parent_id = o.id returning id into v_id;
  perform app.allow_guarded(false);
  if v_id is null then raise exception 'Another class branch in this State has that name' using errcode = '22023'; end if;
  return v_id;
end $$;

-- Closing keeps the branch and its past events. Its people lose access, and its coming events need to move or be cancelled first.
create function public.close_class_branch(p_org_id uuid) returns void
language plpgsql security definer set search_path = '' as $$
declare o public.orgs;
begin
  select * into o from public.orgs where id = p_org_id and type = 'class' and state_id is not null;
  if o.id is null or not (app.is_national(array['arya_admin','system_admin']) or app.has_role(o.parent_id, array['class_registrar'])) then raise exception 'Only the class association closes a branch' using errcode = '42501'; end if;
  if exists (select 1 from public.events where org_id = o.id and end_date >= current_date and status not in ('withdrawn','completed')) then
    raise exception 'This branch has coming events. Cancel them, or change who hosts them, first' using errcode = '22023';
  end if;
  update public.user_roles set ends_at = now() where org_id = o.id and (ends_at is null or ends_at > now());
  update public.role_invites set revoked_at = now() where org_id = o.id and accepted_at is null and revoked_at is null;
  perform app.allow_guarded(true);
  update public.orgs set status = 'lapsed' where id = o.id;
  perform app.allow_guarded(false);
end $$;

create function public.class_associations() returns table (id uuid, name text, short_name text, status text, state_id uuid, parent_id uuid, class_ids uuid[], registrars int, coming int)
language sql stable security definer set search_path = '' as $$
  select o.id, o.name, o.short_name, o.status, o.state_id, o.parent_id, coalesce((select array_agg(k.id order by k.sort) from public.classes k where k.org_id = coalesce(case when o.state_id is not null then o.parent_id end, o.id)), '{}'),
    (select count(*)::int from public.user_roles r where r.org_id = o.id and r.role = 'class_registrar' and r.starts_at <= now() and (r.ends_at is null or r.ends_at > now())),
    (select count(*)::int from public.events e where e.org_id = o.id and e.end_date >= current_date and e.status not in ('withdrawn','completed'))
  from public.orgs o where o.type = 'class' and app.can_read_org(o.id) order by o.name
$$;

-- A class registrar chooses a State, and cannot read the State's own record.
create function public.state_names() returns table (id uuid, name text, region_code text)
language sql stable security definer set search_path = '' as $$ select id, name, region_code from public.orgs where type = 'state' and status <> 'suspended' order by name $$;

revoke execute on function app.class_admin(uuid), app.registrar_boats(), public.save_class_association(uuid, text, text, uuid[]), public.open_class_branch(uuid, uuid), public.close_class_branch(uuid), public.class_associations(), public.state_names() from public, anon;
grant execute on function app.class_admin(uuid), app.registrar_boats(), public.save_class_association(uuid, text, text, uuid[]), public.open_class_branch(uuid, uuid), public.close_class_branch(uuid), public.class_associations(), public.state_names() to authenticated, service_role;
