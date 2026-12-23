-- Phase 2, step 3: boats, owners and sail numbers.
-- Design: data-model.md s4; portal-feed.md, Boats; arya-features-placeholders.md, ARYA-10 and 11; roadmap.md, Phase 2 plan.
-- Nothing here is public. Boats use the same switch as members, because an owner is a person.

-- ---------------------------------------------------------------- tables
-- One row for each hull in Australia. The hull registration number (HRN) comes from the class association, so it is unique
-- within a class. A boat with none is unregistered. A retired boat keeps its row, so its number is never used again.
create table public.boats (
  id uuid primary key default gen_random_uuid(),
  class_id uuid not null references public.classes(id),
  hrn text check (hrn ~ '^[A-Z0-9]{1,20}$' and hrn ~ '[0-9]'),
  name text check (length(name) between 1 and 60),
  model text check (length(model) between 1 and 80),
  colour text check (length(colour) between 1 and 60),
  class_checked_at timestamptz,                                -- the class registrar has checked the hull number
  class_checked_by uuid,
  class_note text check (length(class_note) between 1 and 500),  -- why the class registrar sent it back
  retired_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  created_by uuid default auth.uid(),
  unique (class_id, hrn),
  check (class_checked_at is null or (class_note is null and hrn is not null))
);
create trigger touch before update on public.boats for each row execute function app.touch();

-- claimed: a club says its member owns the boat, and someone else is the owner on record.
create table public.boat_owners (
  id uuid primary key default gen_random_uuid(),
  boat_id uuid not null references public.boats(id) on delete cascade,
  person_id uuid not null references public.people(id),
  club_id uuid not null references public.orgs(id),              -- the club that recorded it
  status text not null check (status in ('current','claimed','refused','past')),
  from_date date not null default current_date,
  to_date date,
  decided_by uuid,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  created_by uuid default auth.uid()
);
create unique index boat_owners_current on public.boat_owners (boat_id) where status = 'current';
create unique index boat_owners_claim on public.boat_owners (boat_id, person_id) where status in ('claimed','refused');
create index boat_owners_person on public.boat_owners (person_id);
create trigger touch before update on public.boat_owners for each row execute function app.touch();

-- The boats on each club's list, with the club's own number for each.
create table public.club_boats (
  id uuid primary key default gen_random_uuid(),
  club_id uuid not null references public.orgs(id),
  state_id uuid not null references public.orgs(id),
  boat_id uuid not null references public.boats(id),
  ext_id text check (length(ext_id) between 1 and 60),
  active boolean not null default true,                         -- a club can keep a boat inactive
  ended_at timestamptz,                                         -- it has left the club
  source text not null default 'portal' check (source in ('portal','feed')),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  created_by uuid default auth.uid(),
  unique (club_id, boat_id),
  unique (club_id, ext_id)
);
create index club_boats_boat on public.club_boats (boat_id);
create index club_boats_state on public.club_boats (state_id);
create trigger touch before update on public.club_boats for each row execute function app.touch();

-- A personal number belongs to a person, in every class. Class and club numbers belong to a boat.
create table public.sail_numbers (
  id uuid primary key default gen_random_uuid(),
  source text not null check (source in ('personal','class','club')),
  number text not null check (number ~ '^[A-Z0-9]{1,12}$'),
  person_id uuid references public.people(id),
  boat_id uuid references public.boats(id) on delete cascade,
  club_id uuid references public.orgs(id),                      -- the club that recorded it
  from_date date not null default current_date,
  to_date date,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  created_by uuid default auth.uid(),
  check ((source = 'personal') = (person_id is not null)),
  check ((source <> 'personal') = (boat_id is not null))
);
create unique index sail_numbers_person on public.sail_numbers (person_id) where to_date is null and person_id is not null;
create unique index sail_numbers_personal on public.sail_numbers (number) where to_date is null and person_id is not null;
create unique index sail_numbers_boat on public.sail_numbers (boat_id, source) where to_date is null and boat_id is not null;
create trigger touch before update on public.sail_numbers for each row execute function app.touch();

select app.audit(t) from unnest(array['boats','boat_owners','club_boats','sail_numbers']) t;
alter table public.sync_keys drop constraint sync_keys_scopes_check;
alter table public.sync_keys add constraint sync_keys_scopes_check check (scopes <@ array['club','officials','events','status','memberships','boats'] and cardinality(scopes) > 0);

-- ---------------------------------------------------------------- reading a boat
create function app.boat_owner(p_boat uuid) returns uuid
language sql stable security definer set search_path = '' as $$ select person_id from public.boat_owners where boat_id = p_boat and status = 'current' $$;

-- Is this person the club's, in the sense that the club may see who they are (club_sees, in 0700)?
create function app.club_has(p_club uuid, p_person uuid) returns boolean
language sql stable security definer set search_path = '' as $$
  select exists (select 1 from public.state_members sm join public.memberships m on m.state_member_id = sm.id
                 where sm.person_id = p_person and m.club_id = p_club and app.club_sees(sm.id, p_club))
$$;

-- The owner's personal number, then the class number, then the club number.
create function app.sail_no(p_boat uuid) returns text
language sql stable security definer set search_path = '' as $$
  select n.number from public.sail_numbers n where n.to_date is null and (n.boat_id = p_boat or n.person_id = app.boat_owner(p_boat))
  order by array_position(array['personal','class','club'], n.source) limit 1
$$;

-- The State's step is worked out, not stored: a boat is registered in a State when it has a hull number, the class association has
-- not sent it back, and its owner is an approved member there now.
create function app.boat_registration(p_boat uuid, p_state uuid) returns text
language sql stable security definer set search_path = '' as $$
  select case when b.retired_at is not null then 'retired' when b.hrn is null then 'no_hull_number' when b.class_note is not null then 'sent_back'
    when app.boat_owner(b.id) is null then 'no_owner'
    when exists (select 1 from public.state_members sm join public.memberships m on m.state_member_id = sm.id join public.seasons s on s.id = m.season_id
                 where sm.person_id = app.boat_owner(b.id) and m.state_id = p_state and m.status = 'active' and current_date between s.start_date and s.end_date) then 'registered'
    else 'owner_not_approved' end
  from public.boats b where b.id = p_boat
$$;

-- What a club is told about the owner: ours, waiting, refused, other (someone in another club) or none.
create function app.owner_status(p_boat uuid, p_club uuid) returns text
language sql stable security definer set search_path = '' as $$
  select case when app.club_has(p_club, app.boat_owner(p_boat)) then 'ours'
    when exists (select 1 from public.boat_owners where boat_id = p_boat and club_id = p_club and status = 'claimed') then 'waiting'
    when exists (select 1 from public.boat_owners where boat_id = p_boat and club_id = p_club and status = 'refused') then 'refused'
    when app.boat_owner(p_boat) is null then 'none' else 'other' end
$$;

create function app.boat_changed(p_boat uuid, p_club uuid) returns timestamptz
language sql stable security definer set search_path = '' as $$
  select greatest((select updated_at from public.boats where id = p_boat), (select updated_at from public.club_boats where boat_id = p_boat and club_id = p_club),
    (select max(updated_at) from public.boat_owners where boat_id = p_boat), (select max(updated_at) from public.sail_numbers where boat_id = p_boat or person_id = app.boat_owner(p_boat)),
    (select max(m.updated_at) from public.state_members sm join public.memberships m on m.state_member_id = sm.id where sm.person_id = app.boat_owner(p_boat)))
$$;

-- ---------------------------------------------------------------- who may see and change boats
create function app.registrar_classes() returns setof uuid
language sql stable security definer set search_path = '' as $$
  select c.id from public.classes c where c.org_id in (select org_id from app.effective_roles() where org_type = 'class' and role = 'class_registrar')
$$;

-- The club that looks after a boat: its member owns it, or nobody does and no other club has it.
create function app.keeps_boat(p_boat uuid, p_club uuid) returns boolean
language sql stable security definer set search_path = '' as $$
  select exists (select 1 from public.club_boats where boat_id = p_boat and club_id = p_club)
    and case when app.boat_owner(p_boat) is null then not exists (select 1 from public.club_boats where boat_id = p_boat and club_id <> p_club and ended_at is null)
             else app.club_has(p_club, app.boat_owner(p_boat)) end
$$;

create function app.visible_boats() returns setof uuid
language sql stable security definer set search_path = '' as $$
  select boat_id from public.club_boats where club_id in (select app.member_clubs()) or state_id in (select app.member_states())
  union select id from public.boats where class_id in (select app.registrar_classes()) or app.is_system_admin()
  union select b.boat_id from public.boat_owners b join public.people p on p.id = b.person_id where p.auth_user_id = auth.uid() and b.status = 'current'
$$;

alter table public.boats enable row level security;
alter table public.boat_owners enable row level security;
alter table public.club_boats enable row level security;
alter table public.sail_numbers enable row level security;
create policy read on public.boats for select to authenticated using (id in (select app.visible_boats()));
create policy read on public.club_boats for select to authenticated using (club_id in (select app.member_clubs()) or state_id in (select app.member_states()) or (select app.is_system_admin()));
-- Who owns a boat, and a person's own number, are shown only to those who may see that person. boat_list gives a class registrar the name.
create policy read on public.boat_owners for select to authenticated using (person_id in (select app.visible_people()));
create policy read on public.sail_numbers for select to authenticated using (boat_id in (select app.visible_boats()) or person_id in (select app.visible_people()));

-- ---------------------------------------------------------------- emails, with no names in them
insert into public.email_templates (code, subject, body) values
  ('BOAT_OWNER_CLAIM', 'A {{class}} boat may have a new owner', '{{club}} has recorded a new owner for {{class}} hull {{hrn}}. Open Portal > Boats to agree or refuse.'),
  ('BOAT_SENT_BACK', 'A {{class}} boat needs a change', 'The class association has sent back {{class}} hull {{hrn}}: {{note}} Open Portal > Boats to change it.');

create function app.tell_about_boat(p_code text, p_boat uuid, p_org uuid, p_vars jsonb, p_once text) returns void
language plpgsql security definer set search_path = '' as $$
declare v_to text; b record;
begin
  select x.hrn, c.code into b from public.boats x join public.classes c on c.id = x.class_id where x.id = p_boat;
  for v_to in select * from app.org_recipients(p_org, case when (select type from public.orgs where id = p_org) = 'class' then array['class_registrar'] else array['membership_secretary','club_admin'] end) loop
    perform app.queue_email(p_code, p_org, v_to, jsonb_build_object('class', b.code, 'hrn', coalesce(b.hrn, 'with no number')) || p_vars, 'boat', p_boat, p_once);
  end loop;
end $$;

-- ---------------------------------------------------------------- changing a boat
create function app.tidy_no(p text) returns text
language sql immutable set search_path = '' as $$ select nullif(regexp_replace(upper(p), '[^A-Z0-9]', '', 'g'), '') $$;

create function app.set_sail_no(p_boat uuid, p_source text, p_number text, p_club uuid) returns void
language plpgsql security definer set search_path = '' as $$
declare v_no text := app.tidy_no(p_number); v_person uuid := case when p_source = 'personal' then app.boat_owner(p_boat) end;
begin
  if p_source not in ('personal','class','club') then raise exception 'A sail number is personal, class or club' using errcode = '22023'; end if;
  if p_source = 'personal' and v_person is null then raise exception 'A personal sail number needs an owner' using errcode = '22023'; end if;
  if exists (select 1 from public.sail_numbers where to_date is null and source = p_source and number = v_no and (boat_id = p_boat or person_id = v_person)) then return; end if;
  if p_source = 'personal' and exists (select 1 from public.sail_numbers where to_date is null and source = 'personal' and number = v_no) then
    raise exception 'Personal sail number % belongs to someone else', v_no using errcode = '22023';
  end if;
  if p_source = 'club' and v_no is not null and exists (select 1 from public.sail_numbers where to_date is null and source = 'class' and boat_id = p_boat) then
    raise exception 'This boat has a class number, so it does not need a club number' using errcode = '22023';
  end if;
  update public.sail_numbers set to_date = current_date where to_date is null and source = p_source and (boat_id = p_boat or person_id = v_person);
  if v_no is null then return; end if;
  insert into public.sail_numbers (source, number, person_id, boat_id, club_id) values (p_source, v_no, v_person, case when v_person is null then p_boat end, p_club);
  -- A club number is only for a boat with no class number.
  if p_source = 'class' then update public.sail_numbers set to_date = current_date where to_date is null and source = 'club' and boat_id = p_boat; end if;
end $$;

create function app.make_owner(p_boat uuid, p_person uuid, p_club uuid) returns void
language plpgsql security definer set search_path = '' as $$
begin
  update public.boat_owners set status = 'past', to_date = current_date, decided_by = auth.uid() where boat_id = p_boat and status = 'current';
  delete from public.boat_owners where boat_id = p_boat and person_id = p_person and status in ('claimed','refused');
  if p_person is not null then insert into public.boat_owners (boat_id, person_id, club_id, status, decided_by) values (p_boat, p_person, p_club, 'current', auth.uid()); end if;
end $$;

-- A club names an owner. If the owner on record is in another club, that club or the class registrar decides.
create function app.name_owner(p_boat uuid, p_person uuid, p_club uuid, p_power boolean) returns void
language plpgsql security definer set search_path = '' as $$
declare v_now uuid := app.boat_owner(p_boat); v_org uuid; v_class text;
begin
  if v_now is not distinct from p_person then return; end if;
  if v_now is null or p_power or app.club_has(p_club, v_now) then perform app.make_owner(p_boat, p_person, p_club); return; end if;
  if p_person is null or exists (select 1 from public.boat_owners where boat_id = p_boat and person_id = p_person and status in ('claimed','refused')) then return; end if;
  insert into public.boat_owners (boat_id, person_id, club_id, status) values (p_boat, p_person, p_club, 'claimed');
  for v_org in select c.club_id from public.club_boats c where c.boat_id = p_boat and app.club_has(c.club_id, v_now)
               union select k.org_id from public.boats b join public.classes k on k.id = b.class_id where b.id = p_boat and k.org_id is not null loop
    perform app.tell_about_boat('BOAT_OWNER_CLAIM', p_boat, v_org, jsonb_build_object('club', (select name from public.orgs where id = p_club)), p_person::text);
  end loop;
end $$;

-- The one way a boat gets onto a club's list or changes there, from the Portal and the Feed. p_ref is the club's row, or null
-- for a new one. Only the fields that are sent change. p_owner is used when p_has_owner is true.
create function app.save_boat(p_club uuid, p_ref uuid, p_boat jsonb, p_has_owner boolean, p_owner uuid, p_power boolean, p_source text) returns uuid
language plpgsql security definer set search_path = '' as $$
declare r public.club_boats; b public.boats; t public.boats; v_class uuid; v_hrn text := app.tidy_no(p_boat ->> 'hrn'); v_mine boolean; v_old uuid;
begin
  if p_boat ? 'class' then
    select id into v_class from public.classes where active and lower(code) = lower(btrim(p_boat ->> 'class'));
    if v_class is null then raise exception 'That class is not in the Portal' using errcode = '22023'; end if;
  end if;
  if v_hrn !~ '[0-9]' or length(v_hrn) > 20 then raise exception 'A hull number has at least one digit, and up to 20 letters and digits' using errcode = '22023'; end if;
  if length(app.tidy_no(p_boat ->> 'sail_no')) > 12 then raise exception 'A sail number has up to 12 letters and digits' using errcode = '22023'; end if;
  if p_ref is not null then
    select * into r from public.club_boats where id = p_ref for update;
    select * into b from public.boats where id = r.boat_id for update;
  elsif v_class is null then raise exception 'Choose a class' using errcode = '22023';
  end if;
  -- Once the class registrar has checked a boat, its class, hull number and class sail number are the registrar's. The Feed sends
  -- every field each time, so an old value from there is ignored and not an error.
  if b.class_checked_at is not null and ((v_class is not null and v_class <> b.class_id) or (p_boat ? 'hrn' and v_hrn is distinct from b.hrn)
      or (p_boat ? 'sail_no' and coalesce(app.clean(p_boat, 'sail_no_type'), 'class') = 'class'
          and app.tidy_no(p_boat ->> 'sail_no') is distinct from (select number from public.sail_numbers where boat_id = b.id and source = 'class' and to_date is null))) then
    if p_source = 'portal' then raise exception 'The class association has checked this boat, so ask it to change the class, hull number or class sail number' using errcode = '22023'; end if;
    v_class := null; v_hrn := null; p_boat := p_boat - array['hrn','sail_no'];
  end if;

  if v_hrn is not null and (b.id is null or v_hrn is distinct from b.hrn) then
    select * into t from public.boats where class_id = coalesce(v_class, b.class_id) and hrn = v_hrn for update;
    if t.retired_at is not null then raise exception 'Hull number % belongs to a retired boat', v_hrn using errcode = '22023'; end if;
  end if;
  if t.id is not null then
    -- The hull is already here, so the club's row points to it. A record with no number that nobody else uses goes away.
    if exists (select 1 from public.club_boats where club_id = p_club and boat_id = t.id) then raise exception 'Hull number % is already on the club''s list', v_hrn using errcode = '22023'; end if;
    if p_ref is null then insert into public.club_boats (club_id, state_id, boat_id, source) select p_club, state_id, t.id, p_source from public.orgs where id = p_club returning * into r;
    else
      v_old := b.id;
      update public.club_boats set boat_id = t.id where id = r.id;
      if b.hrn is null and not exists (select 1 from public.club_boats where boat_id = v_old) then delete from public.boats where id = v_old; end if;
    end if;
    b := t;
  elsif p_ref is null then
    insert into public.boats (class_id, hrn) values (v_class, v_hrn) returning * into b;
    insert into public.club_boats (club_id, state_id, boat_id, source) select p_club, state_id, b.id, p_source from public.orgs where id = p_club returning * into r;
  end if;
  if p_has_owner then perform app.name_owner(b.id, p_owner, p_club, p_power); end if;

  v_mine := p_power or app.keeps_boat(b.id, p_club);
  if v_mine then
    if (v_class is not null and v_class <> b.class_id) or (p_boat ? 'hrn' and v_hrn is distinct from b.hrn) then
      update public.boats set class_id = coalesce(v_class, class_id), hrn = case when p_boat ? 'hrn' then v_hrn else hrn end, class_note = null where id = b.id;
    end if;
    update public.boats x set name = n.name, model = n.model, colour = n.colour from (select
        case when p_boat ? 'name' then app.clean(p_boat, 'name') else name end as name, case when p_boat ? 'model' then app.clean(p_boat, 'model') else model end as model,
        case when p_boat ? 'colour' then app.clean(p_boat, 'colour') else colour end as colour from public.boats where id = b.id) n
    where x.id = b.id and (x.name, x.model, x.colour) is distinct from (n.name, n.model, n.colour);
    if p_boat ? 'sail_no' then
      perform app.set_sail_no(b.id, coalesce(app.clean(p_boat, 'sail_no_type'), case when (select hrn from public.boats where id = b.id) is null then 'club' else 'class' end), p_boat ->> 'sail_no', p_club);
    end if;
  end if;
  update public.club_boats x set ext_id = n.ext_id, active = n.active, ended_at = null, source = p_source from (select
      case when p_boat ? 'ext_id' then app.clean(p_boat, 'ext_id') else ext_id end as ext_id,
      case when p_boat ? 'active' then coalesce((p_boat ->> 'active')::boolean, true) else active end as active from public.club_boats where id = r.id) n
  where x.id = r.id and (x.ext_id is distinct from n.ext_id or x.active <> n.active or x.ended_at is not null or x.source <> p_source);
  return r.id;
end $$;

-- Clubs and the State add and change boats here. p_owner is a State record from club_members; leave it out to keep the owner, or send p_no_owner.
create function public.save_boat(p_club_id uuid, p_club_boat_id uuid, p_boat jsonb, p_owner uuid default null, p_no_owner boolean default false) returns uuid
language plpgsql security definer set search_path = '' as $$
declare v_state uuid := (select state_id from public.orgs where id = p_club_id and type = 'club' and status = 'active'); v_power boolean; v_person uuid;
begin
  if not app.can_keep_members(p_club_id) then raise exception 'Your role cannot change boats here' using errcode = '42501'; end if;
  if v_state is null then raise exception 'This club is not active' using errcode = '22023'; end if;
  if not app.flag('members', v_state) then raise exception 'Member records are not open in this State yet' using errcode = '22023'; end if;
  if app.area_source(p_club_id, 'boats') <> 'portal' then raise exception 'This club''s own system keeps its boats, so change them there' using errcode = '42501'; end if;
  if p_club_boat_id is not null and not exists (select 1 from public.club_boats where id = p_club_boat_id and club_id = p_club_id) then raise exception 'That boat is not on this club''s list' using errcode = '42501'; end if;
  if p_owner is not null then
    select sm.person_id into v_person from public.state_members sm where sm.id = p_owner and app.club_sees(sm.id, p_club_id);
    if v_person is null then raise exception 'Choose an owner from the club''s members' using errcode = '22023'; end if;
  end if;
  v_power := v_state in (select app.member_states()) and (p_club_boat_id is null or app.boat_owner((select boat_id from public.club_boats where id = p_club_boat_id)) is null
    or exists (select 1 from public.state_members where state_id = v_state and person_id = app.boat_owner((select boat_id from public.club_boats where id = p_club_boat_id))));
  return app.save_boat(p_club_id, p_club_boat_id, p_boat, p_owner is not null or p_no_owner, v_person, coalesce(v_power, false) and p_club_boat_id is not null, 'portal');
end $$;

create function public.end_club_boat(p_club_boat_id uuid) returns void
language plpgsql security definer set search_path = '' as $$
declare r public.club_boats;
begin
  select * into r from public.club_boats where id = p_club_boat_id for update;
  if r.id is null or not app.can_keep_members(r.club_id) then raise exception 'You cannot change this boat' using errcode = '42501'; end if;
  if app.area_source(r.club_id, 'boats') <> 'portal' then raise exception 'This club''s own system keeps its boats, so change them there' using errcode = '42501'; end if;
  update public.club_boats set ended_at = now(), active = false where id = r.id and ended_at is null;
end $$;

-- May the signed-in person speak for the owner on record? Their club, their State, or the class registrar.
create function app.can_decide_boat(p_boat uuid) returns boolean
language sql stable security definer set search_path = '' as $$
  select (select class_id from public.boats where id = p_boat) in (select app.registrar_classes())
    or exists (select 1 from app.member_clubs() c where app.club_has(c, app.boat_owner(p_boat)))
    or exists (select 1 from public.state_members where person_id = app.boat_owner(p_boat) and state_id in (select app.member_states()))
$$;

create function public.decide_owner(p_claim_id uuid, p_agree boolean) returns void
language plpgsql security definer set search_path = '' as $$
declare c public.boat_owners;
begin
  select * into c from public.boat_owners where id = p_claim_id and status in ('claimed','refused') for update;
  if c.id is null or not app.can_decide_boat(c.boat_id) then raise exception 'You cannot decide who owns this boat' using errcode = '42501'; end if;
  if p_agree then perform app.make_owner(c.boat_id, c.person_id, c.club_id);
  else update public.boat_owners set status = 'refused', decided_by = auth.uid() where id = c.id; end if;
end $$;

-- A retired boat's hull number stays taken.
create function public.retire_boat(p_boat_id uuid, p_retired boolean) returns void
language plpgsql security definer set search_path = '' as $$
begin
  if not (app.can_decide_boat(p_boat_id) or exists (select 1 from public.club_boats c where c.boat_id = p_boat_id and app.can_keep_members(c.club_id) and app.keeps_boat(p_boat_id, c.club_id))) then
    raise exception 'You cannot retire this boat' using errcode = '42501';
  end if;
  update public.boats set retired_at = case when p_retired then now() end where id = p_boat_id and (retired_at is not null) <> p_retired;
end $$;

-- The class registrar checks a hull number, can correct it and the class sail number, or sends it back with a reason.
create function public.check_boat(p_boat_id uuid, p_ok boolean, p_note text default null, p_hrn text default null, p_sail_no text default null) returns void
language plpgsql security definer set search_path = '' as $$
declare b public.boats; v_club uuid;
begin
  select * into b from public.boats where id = p_boat_id for update;
  if b.id is null or b.class_id not in (select app.registrar_classes()) then raise exception 'Only this class''s registrar checks its boats' using errcode = '42501'; end if;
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

-- ---------------------------------------------------------------- lists
-- For a club, its own list. For a State or a class, one row for each boat with the clubs that have it. An owner's name is shown to
-- their club, their State and the class registrar.
create function public.boat_list(p_org_id uuid)
returns table (boat_id uuid, club_boat_id uuid, clubs text, class text, hrn text, name text, model text, colour text, sail_no text, sail_no_type text, owner_id uuid, owner text, owner_status text,
  registration text, note text, checked boolean, active boolean, ended boolean, ext_id text, may_change boolean)
language sql stable security definer set search_path = '' as $$
  with o as (select id, type, state_id from public.orgs where id = p_org_id),
  l as (
    select c.boat_id, c.id as ref, c.club_id, c.state_id, c.active, c.ended_at is not null as ended, c.ext_id from public.club_boats c, o
    where o.type = 'club' and c.club_id = o.id and (app.can_keep_members(o.id) or app.is_system_admin())
    union all
    select distinct on (c.boat_id) c.boat_id, null, null, o.id, exists (select 1 from public.club_boats x where x.boat_id = c.boat_id and x.active), false, null from public.club_boats c, o
    where o.type = 'state' and c.state_id = o.id and c.ended_at is null and (o.id in (select app.member_states()) or app.is_system_admin())
    union all
    select b.id, null, null, null, exists (select 1 from public.club_boats x where x.boat_id = b.id and x.active), false, null from public.boats b join public.classes k on k.id = b.class_id, o
    where o.type = 'class' and k.org_id = o.id and (b.class_id in (select app.registrar_classes()) or app.is_system_admin()))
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

-- New owners waiting for the signed-in person's answer, for a club, State or class.
create function public.boat_claims(p_org_id uuid)
returns table (claim_id uuid, class text, hrn text, sail_no text, owner text, new_owner text, new_club text, asked_at timestamptz)
language sql stable security definer set search_path = '' as $$
  select c.id, k.code, b.hrn, app.sail_no(b.id), p.given_name || ' ' || p.family_name, n.given_name || ' ' || n.family_name, g.name, c.created_at
  from public.boat_owners c join public.boats b on b.id = c.boat_id join public.classes k on k.id = b.class_id
  join public.people p on p.id = app.boat_owner(b.id) join public.people n on n.id = c.person_id join public.orgs g on g.id = c.club_id
  where c.status = 'claimed' and (
      (p_org_id in (select app.member_clubs()) and app.club_has(p_org_id, p.id))
   or (p_org_id in (select app.member_states()) and exists (select 1 from public.state_members where person_id = p.id and state_id = p_org_id))
   or (k.org_id = p_org_id and k.id in (select app.registrar_classes())))
  order by c.created_at
$$;

-- ---------------------------------------------------------------- Feed: POST /boats
create function public.svc_feed_boats(p_club uuid, p_rows jsonb) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare v_state uuid := (select state_id from public.orgs where id = p_club); r jsonb; v_out jsonb := '[]'; v_ext text; v_ref uuid; v_new boolean; v_before jsonb; v_after jsonb; v_owner uuid; v_warn text;
begin
  if not app.flag('members', v_state) then return jsonb_build_object('error', 'MEMBERS_CLOSED'); end if;
  perform set_config('app.source', 'feed', true);
  for r in select * from jsonb_array_elements(p_rows) loop
    v_ext := app.clean(r, 'ext_id'); v_warn := null; v_owner := null; v_before := null;
    begin
      if v_ext is null then v_out := v_out || app.reject(null, 'EXT_ID_MISSING', 'Every row needs ext_id'); continue; end if;
      select id into v_ref from public.club_boats where club_id = p_club and ext_id = v_ext; v_new := v_ref is null;
      if coalesce((r ->> 'deleted')::boolean, false) then
        update public.club_boats set ended_at = now(), active = false where id = v_ref and ended_at is null;
        v_out := v_out || jsonb_build_object('ext_id', v_ext, 'status', case when found then 'updated' else 'unchanged' end);
        continue;
      end if;
      if app.clean(r, 'class') is null then v_out := v_out || app.reject(v_ext, 'MISSING_FIELD', 'class is required'); continue; end if;
      if app.clean(r, 'owner_ext_id') is not null then
        select s.person_id into v_owner from public.memberships m join public.state_members s on s.id = m.state_member_id where m.club_id = p_club and m.ext_id = app.clean(r, 'owner_ext_id') order by m.created_at desc limit 1;
        if v_owner is null then v_warn := 'owner_ext_id is not a member you have sent, so the owner is not set'; end if;
      end if;
      if not v_new then v_before := app.boat_facts(v_ref); end if;
      v_ref := app.save_boat(p_club, v_ref, r, r ? 'owner_ext_id' and v_warn is null, v_owner, false, 'feed');
      v_after := app.boat_facts(v_ref);
      v_out := v_out || jsonb_strip_nulls(jsonb_build_object('ext_id', v_ext, 'id', v_after -> 'id', 'status', case when v_new then 'created' when v_after is distinct from v_before then 'updated' else 'unchanged' end,
        'registration', v_after -> 'registration', 'sail_no', v_after -> 'sail_no', 'owner_status', v_after -> 'owner_status', 'warning', v_warn));
    exception
      when sqlstate '22023' then v_out := v_out || app.reject(v_ext, 'BOAT_REFUSED', sqlerrm);
      when unique_violation then v_out := v_out || app.reject(v_ext, 'DUPLICATE_BOAT', 'This boat is already on your list, under another ext_id');
      when check_violation or not_null_violation then v_out := v_out || app.reject(v_ext, 'INVALID_FIELD', 'Check the hull number, sail number, name, model and colour');
      when invalid_datetime_format or invalid_text_representation then v_out := v_out || app.reject(v_ext, 'INVALID_FORMAT', 'Flags are true or false');
    end;
  end loop;
  return app.feed_summary(p_club, 'boats', v_out);
end $$;

create function app.boat_facts(p_ref uuid) returns jsonb
language sql stable security definer set search_path = '' as $$
  select jsonb_build_object('id', b.id, 'class', b.class_id, 'hrn', b.hrn, 'name', b.name, 'model', b.model, 'colour', b.colour, 'active', c.active, 'ended', c.ended_at, 'owner', app.boat_owner(b.id),
    'sail_no', app.sail_no(b.id), 'registration', app.boat_registration(b.id, c.state_id), 'owner_status', app.owner_status(b.id, c.club_id))
  from public.club_boats c join public.boats b on b.id = c.boat_id where c.id = p_ref
$$;

drop function public.svc_feed_status(uuid, timestamptz, boolean);
create function public.svc_feed_status(p_club uuid, p_since timestamptz, p_members boolean default false, p_boats boolean default false) returns jsonb
language sql stable security definer set search_path = '' as $$
  select jsonb_build_object('as_of', now(),
    'events', coalesce((select jsonb_agg(jsonb_build_object('ext_id', e.ext_id, 'id', e.id, 'name', e.name, 'tier', e.tier, 'status', e.status,
        'start_date', e.start_date, 'end_date', e.end_date, 'updated_at', e.updated_at) order by e.updated_at)
      from public.events e left join public.schedules s on s.id = e.schedule_id
      where e.org_id = p_club and e.updated_at > p_since and (s.id is null or s.status = 'published')), '[]'),
    'rejected', coalesce((select jsonb_agg(jsonb_build_object('at', l.at, 'area', l.area, 'rows', l.reasons) order by l.at)
      from public.sync_log l where l.club_id = p_club and l.at > p_since and l.rejected > 0), '[]'))
  || case when p_members then jsonb_build_object('memberships', coalesce((
      select jsonb_agg(jsonb_build_object('ext_id', m.ext_id, 'id', m.id, 'season', s.label, 'membership_status', m.status, 'arya_no', p.arya_no,
          'note', case when m.status = 'returned' then (select a.comment from public.approvals a where a.entity_id = m.id and a.process_code = 'MEMBER_REG' order by a.decided_at desc limit 1) end,
          'updated_at', greatest(m.updated_at, p.updated_at)) order by m.updated_at)
      from public.memberships m join public.seasons s on s.id = m.season_id join public.state_members sm on sm.id = m.state_member_id join public.people p on p.id = sm.person_id
      where m.club_id = p_club and s.end_date > current_date - interval '12 months' and greatest(m.updated_at, p.updated_at) > p_since), '[]')) else '{}'::jsonb end
  || case when p_boats then jsonb_build_object('boats', coalesce((
      select jsonb_agg(jsonb_build_object('ext_id', c.ext_id, 'id', c.boat_id, 'registration', app.boat_registration(c.boat_id, c.state_id), 'sail_no', app.sail_no(c.boat_id),
          'owner_status', app.owner_status(c.boat_id, c.club_id), 'note', b.class_note, 'updated_at', app.boat_changed(c.boat_id, c.club_id)) order by c.created_at)
      from public.club_boats c join public.boats b on b.id = c.boat_id
      where c.club_id = p_club and c.ended_at is null and app.boat_changed(c.boat_id, c.club_id) > p_since), '[]')) else '{}'::jsonb end
$$;

-- ---------------------------------------------------------------- merging people moves their boats too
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
  delete from public.people where id = p_drop;
  update public.people set arya_no = coalesce(arya_no, d.arya_no), dob = coalesce(dob, d.dob), email = coalesce(email, d.email), auth_user_id = coalesce(auth_user_id, d.auth_user_id),
    public_name_mode = coalesce(public_name_mode, d.public_name_mode), confirmed_at = coalesce(confirmed_at, d.confirmed_at) where id = p_keep;
end $$;

-- ---------------------------------------------------------------- grants
grant select on public.boats, public.boat_owners, public.club_boats, public.sail_numbers to authenticated;
grant all on public.boats, public.boat_owners, public.club_boats, public.sail_numbers to service_role;
revoke execute on function app.boat_owner(uuid), app.club_has(uuid, uuid), app.sail_no(uuid), app.boat_registration(uuid, uuid), app.owner_status(uuid, uuid), app.boat_changed(uuid, uuid), app.registrar_classes(), app.keeps_boat(uuid, uuid),
  app.visible_boats(), app.tell_about_boat(text, uuid, uuid, jsonb, text), app.tidy_no(text), app.set_sail_no(uuid, text, text, uuid), app.make_owner(uuid, uuid, uuid), app.name_owner(uuid, uuid, uuid, boolean),
  app.save_boat(uuid, uuid, jsonb, boolean, uuid, boolean, text), app.can_decide_boat(uuid), app.boat_facts(uuid) from public, anon, authenticated;
grant execute on function app.visible_boats() to authenticated;
revoke execute on function public.svc_feed_boats(uuid, jsonb), public.svc_feed_status(uuid, timestamptz, boolean, boolean) from public, anon, authenticated;
grant execute on function public.svc_feed_boats(uuid, jsonb), public.svc_feed_status(uuid, timestamptz, boolean, boolean) to service_role;
revoke execute on function public.save_boat(uuid, uuid, jsonb, uuid, boolean), public.end_club_boat(uuid), public.decide_owner(uuid, boolean), public.retire_boat(uuid, boolean),
  public.check_boat(uuid, boolean, text, text, text), public.boat_list(uuid), public.boat_claims(uuid) from public, anon;
grant execute on function public.save_boat(uuid, uuid, jsonb, uuid, boolean), public.end_club_boat(uuid), public.decide_owner(uuid, boolean), public.retire_boat(uuid, boolean),
  public.check_boat(uuid, boolean, text, text, text), public.boat_list(uuid), public.boat_claims(uuid) to authenticated;
