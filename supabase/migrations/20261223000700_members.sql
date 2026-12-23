-- Phase 2, step 1: people, State records, memberships and consent.
-- Design: data-model.md s3; membership-application.md s3; security-privacy.md s5, s6; roadmap.md, Phase 2 plan.
-- No health or emergency details (John, 23 Dec). Nothing here is public: no view in 0800 reads these tables.
-- Nobody writes to these tables directly. Every change goes through the functions below.

-- ---------------------------------------------------------------- tables
-- One row for each person in Australia, whatever clubs and States they belong to.
create table public.people (
  id uuid primary key default gen_random_uuid(),
  arya_no text check (arya_no ~ '^[A-Z0-9-]{1,20}$'),
  tidyhq_contact_id text,
  given_name text not null check (length(given_name) between 1 and 80),
  family_name text not null check (length(family_name) between 1 and 80),
  dob date check (dob > '1900-01-01'),
  email text check (email = lower(email) and email ~ '^[^@\s]+@[^@\s]+\.[^@\s]+$'),   -- not unique: families share one
  public_name_mode text check (public_name_mode in ('full','initial','hidden')),       -- null = nobody has chosen: adults full, juniors initial
  confirmed_at timestamptz,                                    -- a State has checked who this is
  auth_user_id uuid unique references auth.users(id) on delete set null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  created_by uuid default auth.uid()
);
create unique index people_arya_no on public.people (arya_no);
create index people_email on public.people (email);
create index people_name on public.people (lower(family_name), lower(given_name));
create trigger touch before update on public.people for each row execute function app.touch();

-- One row for each State the person is registered in. Contact details belong to the parent club.
create table public.state_members (
  id uuid primary key default gen_random_uuid(),
  person_id uuid not null references public.people(id),
  state_id uuid not null references public.orgs(id),
  parent_club_id uuid not null references public.orgs(id),
  phone text check (length(phone) between 6 and 30),
  address text check (length(address) between 3 and 300),
  guardian_name text check (length(guardian_name) between 2 and 160),
  guardian_email text check (guardian_email = lower(guardian_email) and guardian_email ~ '^[^@\s]+@[^@\s]+\.[^@\s]+$'),
  guardian_phone text check (length(guardian_phone) between 6 and 30),
  validated_at timestamptz,
  validated_by uuid,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  created_by uuid default auth.uid(),
  unique (person_id, state_id)
);
create index state_members_state on public.state_members (state_id);
create index state_members_club on public.state_members (parent_club_id);
create trigger touch before update on public.state_members for each row execute function app.touch();

create table public.memberships (
  id uuid primary key default gen_random_uuid(),
  state_member_id uuid not null references public.state_members(id),
  state_id uuid not null references public.orgs(id),
  club_id uuid not null references public.orgs(id),
  season_id uuid not null references public.seasons(id),
  type text not null default 'senior' check (type in ('senior','junior','family','social','life','affiliate')),   -- affiliate: belongs to the State through a home club
  status text not null default 'pending' check (status in ('pending','returned','active','lapsed')),
  ext_id text check (length(ext_id) between 1 and 60),         -- the club's own number for the member
  paid boolean not null default false,
  paid_on date,                                                -- optional: some clubs keep no date
  source text not null default 'portal' check (source in ('portal','feed','csv')),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  created_by uuid default auth.uid(),
  unique (state_member_id, club_id, season_id),
  unique (club_id, season_id, ext_id)
);
create index memberships_ext on public.memberships (club_id, ext_id);
create index memberships_state on public.memberships (state_id, status);
create trigger touch before update on public.memberships for each row execute function app.touch();

-- Each answer is a new row and none is changed, so the newest row for a kind is the current answer.
create table public.consents (
  id bigint generated always as identity primary key,
  person_id uuid not null references public.people(id),
  kind text not null check (kind in ('policy','results','boat_owner','photos','marketing','share_arya','sms_urgent')),
  given boolean not null,
  given_by text not null check (given_by in ('self','guardian')),
  policy_id uuid not null references public.privacy_policies(id),
  recorded_by uuid default auth.uid(),
  source text not null default 'portal' check (source in ('portal','feed')),
  at timestamptz not null default now()
);
create index consents_person on public.consents (person_id, kind, id desc);

-- Who was shown someone else's details. Triggers cannot see reads, so the functions write here.
create table public.sensitive_read_log (
  id bigint generated always as identity primary key,
  at timestamptz not null default now(),
  user_id uuid default auth.uid(),
  org_id uuid references public.orgs(id),
  person_id uuid not null references public.people(id),
  reason text not null
);
create index sensitive_read_log_person on public.sensitive_read_log (person_id, at desc);

-- ---------------------------------------------------------------- change log
-- As before, and a State record's entry now belongs to the parent club, so that club's State admin can read it.
create or replace function app.write_audit() returns trigger
language plpgsql security definer set search_path = '' as $$
declare
  v_old jsonb := case when tg_op <> 'INSERT' then to_jsonb(old) end;
  v_new jsonb := case when tg_op <> 'DELETE' then to_jsonb(new) end;
  v_row jsonb := coalesce(v_new, v_old);
  v_changed text[];
  v_org uuid;
begin
  if tg_op = 'UPDATE' then
    select array_agg(k order by k) into v_changed
    from jsonb_object_keys(v_new) k
    where k <> 'updated_at' and v_new -> k is distinct from v_old -> k;
    if v_changed is null then return null; end if;
  end if;
  v_org := case when tg_table_name = 'orgs' then (v_row ->> 'id')::uuid
                else coalesce(v_row ->> 'org_id', v_row ->> 'club_id', v_row ->> 'parent_club_id')::uuid end;
  insert into public.audit_log (table_name, row_id, action, changed, old, new, org_id, state_id, by_user, source)
  values (tg_table_name, coalesce(v_row ->> 'id', v_row ->> 'club_id', v_row ->> 'key'), lower(tg_op), v_changed,
    case when tg_nargs = 0 and tg_op = 'UPDATE' then (select jsonb_object_agg(k, v_old -> k) from unnest(v_changed) k)
         when tg_nargs = 0 then v_old end,
    case when tg_nargs = 0 and tg_op = 'UPDATE' then (select jsonb_object_agg(k, v_new -> k) from unnest(v_changed) k)
         when tg_nargs = 0 then v_new end,
    v_org, (select o.state_id from public.orgs o where o.id = v_org),
    auth.uid(), coalesce(nullif(current_setting('app.source', true), ''), case when auth.uid() is null then 'system' else 'portal' end));
  return null;
end $$;
select app.audit(t) from unnest(array['people','state_members','memberships']) t;

-- ---------------------------------------------------------------- who may see and change members
create function app.flag(p_key text, p_org uuid) returns boolean
language sql stable security definer set search_path = '' as $$
  select coalesce((select enabled from public.feature_flags where key = p_key and scope_org_id = p_org), false)
$$;

-- These return sets, so a policy works them out once for a query and not once for every row.
create function app.member_states() returns setof uuid
language sql stable security definer set search_path = '' as $$
  select org_id from app.effective_roles() where org_type = 'state' and role in ('state_admin','registrar')
$$;
create function app.member_clubs() returns setof uuid
language sql stable security definer set search_path = '' as $$
  select org_id from app.effective_roles() where org_type = 'club' and role in ('club_admin','membership_secretary')
$$;
create function app.can_keep_members(p_club uuid) returns boolean
language sql stable security definer set search_path = '' as $$
  select p_club in (select app.member_clubs())
      or (select state_id from public.orgs where id = p_club and type = 'club') in (select app.member_states())
$$;

-- When a club may see someone's details: once the State has approved them there, or from the day the club adds them if no
-- other club has them. So a club that links to someone else's member learns nothing until the State has checked it.
-- It ends 12 months after the last season they were a member.
create function app.club_sees(p_state_member uuid, p_club uuid) returns boolean
language sql stable security definer set search_path = '' as $$
  select exists (select 1 from public.memberships m join public.seasons s on s.id = m.season_id
                 where m.state_member_id = p_state_member and m.club_id = p_club and s.end_date > current_date - interval '12 months'
                   and (m.status = 'active'
                     or exists (select 1 from public.approvals a where a.entity_id = m.id and a.process_code = 'MEMBER_REG' and a.decision = 'approved')
                     or not exists (select 1 from public.memberships x join public.state_members sx on sx.id = x.state_member_id
                                    where sx.person_id = (select person_id from public.state_members where id = p_state_member) and x.club_id <> p_club)))
$$;

-- Who keeps the details, of those who may see them: the parent club. If the person has no membership there, as with an
-- affiliate whose home club does not use the Portal, the club that added them does, or nobody would.
create function app.keeps_details(p_state_member uuid, p_club uuid) returns boolean
language sql stable security definer set search_path = '' as $$
  select app.club_sees(sm.id, p_club) and (sm.parent_club_id = p_club
      or (not exists (select 1 from public.memberships m where m.state_member_id = sm.id and m.club_id = sm.parent_club_id)
          and p_club = (select m.club_id from public.memberships m where m.state_member_id = sm.id order by m.created_at, m.id limit 1)))
  from public.state_members sm where sm.id = p_state_member
$$;

-- ARYA admins see no members until the data-sharing agreement (ARYA-04) is signed.
create function app.visible_state_members() returns setof uuid
language sql stable security definer set search_path = '' as $$
  select id from public.state_members where state_id in (select app.member_states()) or app.is_system_admin()
  union
  select sm.id from public.state_members sm join public.people p on p.id = sm.person_id where p.auth_user_id = auth.uid()
  union
  select m.state_member_id from public.memberships m where m.club_id in (select app.member_clubs()) and app.club_sees(m.state_member_id, m.club_id)
$$;
create function app.visible_people() returns setof uuid
language sql stable security definer set search_path = '' as $$
  select person_id from public.state_members where id in (select app.visible_state_members())
  union
  select id from public.people where auth_user_id = auth.uid()
$$;

alter table public.people enable row level security;
alter table public.state_members enable row level security;
alter table public.memberships enable row level security;
alter table public.consents enable row level security;
alter table public.sensitive_read_log enable row level security;

create policy read on public.people for select to authenticated using (id in (select app.visible_people()));
create policy read on public.state_members for select to authenticated using (id in (select app.visible_state_members()));
create policy read on public.memberships for select to authenticated
  using (club_id in (select app.member_clubs()) or state_id in (select app.member_states()) or (select app.is_system_admin())
         or state_member_id in (select sm.id from public.state_members sm join public.people p on p.id = sm.person_id where p.auth_user_id = (select auth.uid())));
create policy read on public.consents for select to authenticated using (person_id in (select app.visible_people()));
create policy read on public.sensitive_read_log for select to authenticated using (app.is_system_admin());

-- ---------------------------------------------------------------- matching: one person, one record
create function app.clean(p jsonb, p_key text) returns text
language sql immutable set search_path = '' as $$ select nullif(btrim(p ->> p_key), '') $$;

create function app.is_junior(p_dob date, p_season uuid) returns boolean
language sql stable security definer set search_path = '' as $$
  select coalesce(p_dob > (select start_date from public.seasons where id = p_season) - interval '18 years', false)
$$;

-- People these details might belong to. Only an ARYA number links by itself (see add_member). Everything here is a
-- suggestion for a person to confirm, because families share an email (John, 13 Dec).
create function app.possible_people(p_club uuid, p_given text, p_family text, p_dob date, p_email text)
returns table (person_id uuid, why text) language sql stable security definer set search_path = '' as $$
  select p.id, case when p.dob = p_dob then 'name and date of birth' when p.email = lower(p_email) then 'email' else 'name, in this club' end
  from public.people p
  where p.email = lower(p_email)
     or (lower(p.family_name) = lower(p_family) and lower(p.given_name) = lower(p_given) and (
           p.dob = p_dob
        -- A name alone is only suggested to a club that already has that person, so it tells no club about another's members.
        or ((p.dob is null or p_dob is null) and exists (select 1 from public.state_members sm join public.memberships m on m.state_member_id = sm.id
                                                         where sm.person_id = p.id and m.club_id = p_club))))
$$;

-- ---------------------------------------------------------------- adding and changing members
-- p_member: given_name, family_name, dob, email, arya_no, phone, address, guardian_name, guardian_email, guardian_phone,
--           type, ext_id, paid, paid_on, home_club_id (an affiliate's own club).
-- Answers {"status":"possible","matches":[...]} and saves nothing when the person may already be here. The caller then
-- sends the same details again with the chosen person, or with p_new = true.
create function public.add_member(p_club_id uuid, p_season_id uuid, p_member jsonb, p_person_id uuid default null, p_new boolean default false)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_state uuid := (select state_id from public.orgs where id = p_club_id and type = 'club' and status = 'active');
  v_given text := app.clean(p_member, 'given_name'); v_family text := app.clean(p_member, 'family_name');
  v_dob date := app.clean(p_member, 'dob')::date; v_email text := lower(app.clean(p_member, 'email'));
  v_no text := upper(app.clean(p_member, 'arya_no'));
  v_person public.people; v_ids uuid[]; v_matches jsonb; v_sm uuid; v_id uuid; v_parent uuid := coalesce(app.clean(p_member, 'home_club_id')::uuid, p_club_id);
begin
  if not app.can_keep_members(p_club_id) then raise exception 'Your role cannot add members here' using errcode = '42501'; end if;
  if v_state is null then raise exception 'This club is not active' using errcode = '22023'; end if;
  if not app.flag('members', v_state) then raise exception 'Member records are not open in this State yet' using errcode = '22023'; end if;
  if app.area_source(p_club_id, 'memberships') <> 'portal' then
    raise exception 'This club''s own system keeps its members, so change them there' using errcode = '42501';
  end if;
  if not exists (select 1 from public.seasons where id = p_season_id and org_id = v_state) then raise exception 'Choose a season of this State' using errcode = '22023'; end if;
  if not exists (select 1 from public.orgs where id = v_parent and type = 'club' and state_id = v_state) then raise exception 'Choose a home club in this State' using errcode = '22023'; end if;
  if v_given is null or v_family is null then raise exception 'Enter the member''s given name and family name' using errcode = '22023'; end if;
  if v_dob > current_date then raise exception 'The date of birth is in the future' using errcode = '22023'; end if;

  if v_no is not null then
    select * into v_person from public.people where arya_no = v_no;
    if v_person.id is not null and lower(v_person.family_name) <> lower(v_family) then
      raise exception 'ARYA number % belongs to someone with a different family name. Check the number', v_no using errcode = '22023';
    end if;
  end if;
  if v_person.id is null then
    select array_agg(person_id) into v_ids from app.possible_people(p_club_id, v_given, v_family, v_dob, v_email);
    if p_person_id is not null then
      if p_person_id <> all (coalesce(v_ids, '{}')) then raise exception 'That person does not match these details' using errcode = '22023'; end if;
      select * into v_person from public.people where id = p_person_id;
      if v_person.arya_no <> v_no then raise exception 'That person has a different ARYA number. Check the number' using errcode = '22023'; end if;
    elsif v_ids is not null and not p_new then
      if not app.within_rate('member_match:' || auth.uid(), 200, 3600) then raise exception 'Too many matches looked up. Try again in an hour' using errcode = '22023'; end if;
      insert into public.sensitive_read_log (org_id, person_id, reason) select p_club_id, x, 'possible match shown' from unnest(v_ids) x;
      -- Name, ARYA number and parent club only.
      select jsonb_agg(jsonb_build_object('person_id', p.id, 'name', p.given_name || ' ' || p.family_name, 'arya_no', p.arya_no, 'why', m.why,
               'clubs', (select jsonb_agg(o.name order by o.name) from public.state_members sm join public.orgs o on o.id = sm.parent_club_id where sm.person_id = p.id)) order by p.family_name, p.given_name)
        into v_matches from app.possible_people(p_club_id, v_given, v_family, v_dob, v_email) m join public.people p on p.id = m.person_id;
      return jsonb_build_object('status', 'possible', 'matches', v_matches);
    end if;
  end if;

  if v_person.id is null then
    insert into public.people (given_name, family_name, dob, email, arya_no) values (v_given, v_family, v_dob, v_email, v_no) returning * into v_person;
  end if;
  -- Someone already registered in this State keeps their parent club and that club's contact details.
  insert into public.state_members (person_id, state_id, parent_club_id, phone, address, guardian_name, guardian_email, guardian_phone)
  values (v_person.id, v_state, v_parent, app.clean(p_member, 'phone'), app.clean(p_member, 'address'), app.clean(p_member, 'guardian_name'),
          lower(app.clean(p_member, 'guardian_email')), app.clean(p_member, 'guardian_phone'))
  on conflict (person_id, state_id) do nothing;
  select id into v_sm from public.state_members where person_id = v_person.id and state_id = v_state;
  if exists (select 1 from public.memberships where state_member_id = v_sm and club_id = p_club_id and season_id = p_season_id) then
    raise exception 'This person is already on the club''s list for the season' using errcode = '22023';
  end if;
  insert into public.memberships (state_member_id, state_id, club_id, season_id, type, ext_id, paid, paid_on)
  values (v_sm, v_state, p_club_id, p_season_id, coalesce(app.clean(p_member, 'type'), 'senior'), app.clean(p_member, 'ext_id'), coalesce((p_member ->> 'paid')::boolean, false), app.clean(p_member, 'paid_on')::date)
  returning id into v_id;
  return jsonb_build_object('status', 'added', 'membership_id', v_id);
end $$;

create function app.in_two_states(p_person uuid) returns boolean
language sql stable security definer set search_path = '' as $$
  select count(*) > 1 from public.state_members where person_id = p_person
$$;

-- Writes the fields that are present and leaves the rest. True when something changed. The name, date of birth, email and
-- ARYA number of someone registered in two States are one record, so there only a State changes them.
create function app.write_details(p_state_member uuid, p_member jsonb, p_identity boolean, p_state boolean) returns boolean
language plpgsql security definer set search_path = '' as $$
declare a int := 0; b int := 0; v_person uuid := (select person_id from public.state_members where id = p_state_member);
  v_own boolean := p_state or not app.in_two_states(v_person);
begin
  p_identity := p_identity and v_own;
  update public.people p set given_name = x.given_name, family_name = x.family_name, dob = x.dob, email = x.email, arya_no = x.arya_no
  from (select
      case when p_identity and p_member ? 'given_name' then app.clean(p_member, 'given_name') else given_name end as given_name,
      case when p_identity and p_member ? 'family_name' then app.clean(p_member, 'family_name') else family_name end as family_name,
      case when p_identity and p_member ? 'dob' then app.clean(p_member, 'dob')::date else dob end as dob,
      case when v_own and p_member ? 'email' then lower(app.clean(p_member, 'email')) else email end as email,
      case when p_identity and p_member ? 'arya_no' then upper(app.clean(p_member, 'arya_no')) else arya_no end as arya_no
    from public.people where id = v_person) x
  where p.id = v_person and (p.given_name, p.family_name, p.dob, p.email, p.arya_no) is distinct from (x.given_name, x.family_name, x.dob, x.email, x.arya_no);
  get diagnostics a = row_count;
  update public.state_members s set phone = x.phone, address = x.address, guardian_name = x.guardian_name, guardian_email = x.guardian_email, guardian_phone = x.guardian_phone
  from (select
      case when p_member ? 'phone' then app.clean(p_member, 'phone') else phone end as phone,
      case when p_member ? 'address' then app.clean(p_member, 'address') else address end as address,
      case when p_member ? 'guardian_name' then app.clean(p_member, 'guardian_name') else guardian_name end as guardian_name,
      case when p_member ? 'guardian_email' then lower(app.clean(p_member, 'guardian_email')) else guardian_email end as guardian_email,
      case when p_member ? 'guardian_phone' then app.clean(p_member, 'guardian_phone') else guardian_phone end as guardian_phone
    from public.state_members where id = p_state_member) x
  where s.id = p_state_member and (s.phone, s.address, s.guardian_name, s.guardian_email, s.guardian_phone) is distinct from (x.phone, x.address, x.guardian_name, x.guardian_email, x.guardian_phone);
  get diagnostics b = row_count;
  return a + b > 0;
end $$;

-- Changes only the fields that are sent. An empty value clears the field. When the State changes who a person is, that confirms them, so
-- the club's own system cannot change it back.
create function public.update_member(p_membership_id uuid, p_member jsonb) returns void
language plpgsql security definer set search_path = '' as $$
declare m public.memberships; sm public.state_members; p public.people; v_state_role boolean; v_no text := upper(app.clean(p_member, 'arya_no'));
  v_who text[] := array['given_name','family_name','dob','arya_no'];
begin
  select * into m from public.memberships where id = p_membership_id for update;
  if m.id is null or not app.can_keep_members(m.club_id) then raise exception 'You cannot change this member' using errcode = '42501'; end if;
  select * into sm from public.state_members where id = m.state_member_id for update;
  select * into p from public.people where id = sm.person_id for update;
  v_state_role := m.state_id in (select app.member_states());
  -- When the club's own system keeps its members, only the State's own part, who the person is, can change here.
  if app.area_source(m.club_id, 'memberships') <> 'portal' and (not v_state_role or p_member - v_who <> '{}'::jsonb) then
    raise exception 'This club''s own system keeps its members, so change them there' using errcode = '42501';
  end if;
  if p_member ?| (v_who || array['email','phone','address','guardian_name','guardian_email','guardian_phone']) then
    if not v_state_role and not app.keeps_details(sm.id, m.club_id) then
      raise exception '% keeps these details, or the State has not approved this member yet', (select name from public.orgs where id = sm.parent_club_id) using errcode = '42501';
    end if;
    if (p.confirmed_at is not null or app.in_two_states(p.id)) and not v_state_role and (
         (p_member ? 'given_name' and app.clean(p_member, 'given_name') is distinct from p.given_name) or (p_member ? 'family_name' and app.clean(p_member, 'family_name') is distinct from p.family_name)
      or (p_member ? 'dob' and app.clean(p_member, 'dob')::date is distinct from p.dob) or (p_member ? 'arya_no' and v_no is distinct from p.arya_no)) then
      raise exception 'The State has confirmed this person, so ask the State registrar to change their name, date of birth or ARYA number' using errcode = '42501';
    end if;
    if not v_state_role and p_member ? 'email' and lower(app.clean(p_member, 'email')) is distinct from p.email and app.in_two_states(p.id) then
      raise exception 'This person is registered in two States, so ask the State registrar to change their email' using errcode = '42501';
    end if;
    if app.clean(p_member, 'dob')::date > current_date then raise exception 'The date of birth is in the future' using errcode = '22023'; end if;
    if v_no is not null and exists (select 1 from public.people where arya_no = v_no and id <> p.id) then
      raise exception 'ARYA number % already belongs to someone else', v_no using errcode = '22023';
    end if;
    perform app.write_details(sm.id, p_member, true, v_state_role);
    if v_state_role then
      update public.people n set confirmed_at = now() where n.id = p.id and n.confirmed_at is null
        and (n.given_name, n.family_name, n.dob, n.arya_no) is distinct from (p.given_name, p.family_name, p.dob, p.arya_no);
    end if;
  end if;
  -- A membership the State sent back goes to the State again once the club has changed something.
  update public.memberships set
    type = case when p_member ? 'type' then app.clean(p_member, 'type') else type end,
    ext_id = case when p_member ? 'ext_id' then app.clean(p_member, 'ext_id') else ext_id end,
    paid_on = case when p_member ? 'paid_on' then app.clean(p_member, 'paid_on')::date else paid_on end,
    paid = case when p_member ? 'paid' then coalesce((p_member ->> 'paid')::boolean, false) else paid end,
    status = case when status = 'returned' and not v_state_role then 'pending' else status end
  where id = m.id;
end $$;

-- ---------------------------------------------------------------- the State's decision (MEMBER_REG)
-- Approval stops at the State until ARYA gives access to TidyHQ (John, 23 Dec).
insert into public.approval_processes values ('MEMBER_REG', 'Member registration', 'club');
insert into public.approval_steps values ('MEMBER_REG', 1, 'state', 'registrar');
drop policy read on public.approvals;
create policy read on public.approvals for select to authenticated
  using (submitted_by = (select auth.uid()) or app.has_state_role(to_org_id, array['state_admin']) or app.is_national()
         or (process_code = 'MEMBER_REG' and (to_org_id in (select app.member_states()) or from_org_id in (select app.member_clubs()))));

-- Takes many at once. Those that cannot be approved are left waiting and listed with the reason.
-- The decisions go in with one insert, so a club gets one email for the lot.
create function public.decide_members(p_ids uuid[], p_approve boolean, p_comment text default null) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare r record; v_done uuid[] := '{}'; v_skipped jsonb := '[]'; v_why text;
begin
  if not p_approve and coalesce(btrim(p_comment), '') = '' then raise exception 'Say what the club needs to fix' using errcode = '22023'; end if;
  if exists (select 1 from unnest(p_ids) x left join public.memberships m on m.id = x where m.id is null or m.state_id not in (select app.member_states())) then
    raise exception 'You cannot decide these memberships' using errcode = '42501';
  end if;
  for r in select m.*, sm.person_id, sm.guardian_name, sm.guardian_email, p.dob, p.arya_no, p.given_name || ' ' || p.family_name as name
           from public.memberships m join public.state_members sm on sm.id = m.state_member_id join public.people p on p.id = sm.person_id
           where m.id = any (p_ids) order by p.family_name, p.given_name for update of m loop
    v_why := case when r.status <> 'pending' then 'Not waiting for a decision'
                  when p_approve and (r.type = 'junior' or app.is_junior(r.dob, r.season_id)) and (r.guardian_name is null or r.guardian_email is null)
                    then 'A junior needs a parent or guardian''s name and email' end;
    if v_why is not null then v_skipped := v_skipped || jsonb_build_object('membership_id', r.id, 'name', r.name, 'reason', v_why); continue; end if;
    update public.memberships set status = case when p_approve then 'active' else 'returned' end where id = r.id;
    if p_approve then
      update public.state_members set validated_at = now(), validated_by = auth.uid() where id = r.state_member_id;
      update public.people set confirmed_at = now() where id = r.person_id and confirmed_at is null and arya_no is not null;
    end if;
    v_done := v_done || r.id;
  end loop;
  insert into public.approvals (process_code, entity, entity_id, from_org_id, to_org_id, decision, comment, submitted_by, decided_by, decided_at)
  select 'MEMBER_REG', 'membership', m.id, m.club_id, m.state_id, case when p_approve then 'approved' else 'returned' end, left(btrim(p_comment), 2000), m.created_by, auth.uid(), now()
  from public.memberships m where m.id = any (v_done);
  return jsonb_build_object('decided', cardinality(v_done), 'skipped', v_skipped);
end $$;

-- ---------------------------------------------------------------- the club's list
-- One row for each member of the season. Contact details are empty where the club may not see them yet.
create function public.club_members(p_club_id uuid, p_season_id uuid)
returns table (membership_id uuid, state_member_id uuid, name text, given_name text, family_name text, arya_no text, type text, status text, ext_id text, paid boolean, paid_on date,
  parent_club text, keeps_details boolean, confirmed boolean, dob date, email text, phone text, address text, guardian_name text, guardian_email text, guardian_phone text, details_hidden boolean)
language sql stable security definer set search_path = '' as $$
  select m.id, sm.id, p.given_name || ' ' || p.family_name, p.given_name, p.family_name, p.arya_no, m.type, m.status, m.ext_id, m.paid, m.paid_on,
    o.name, app.keeps_details(sm.id, m.club_id), p.confirmed_at is not null,
    case when v.ok then p.dob end, case when v.ok then p.email end, case when v.ok then sm.phone end, case when v.ok then sm.address end,
    case when v.ok then sm.guardian_name end, case when v.ok then sm.guardian_email end, case when v.ok then sm.guardian_phone end, not v.ok
  from public.memberships m
  join public.state_members sm on sm.id = m.state_member_id
  join public.people p on p.id = sm.person_id
  join public.orgs o on o.id = sm.parent_club_id
  cross join lateral (select sm.id in (select app.visible_state_members()) as ok) v
  where m.club_id = p_club_id and m.season_id = p_season_id
    and (app.can_keep_members(p_club_id) or app.is_system_admin())
    and ((select s.end_date from public.seasons s where s.id = p_season_id) > current_date - interval '12 months' or m.state_id in (select app.member_states()))
  order by p.family_name, p.given_name
$$;

-- ---------------------------------------------------------------- consent
-- The person, their parent club (from a signed form) or the State records an answer against the State's published policy.
create function public.record_consent(p_state_member_id uuid, p_kind text, p_given boolean, p_given_by text default 'self') returns void
language plpgsql security definer set search_path = '' as $$
declare sm public.state_members; p public.people; v_policy uuid;
begin
  select * into sm from public.state_members where id = p_state_member_id;
  select * into p from public.people where id = sm.person_id;
  if p.id is null or not coalesce(p.auth_user_id = auth.uid() or exists (select 1 from app.member_clubs() c where app.keeps_details(sm.id, c)) or sm.state_id in (select app.member_states()), false) then
    raise exception 'You cannot record consent for this person' using errcode = '42501';
  end if;
  if p.dob > current_date - interval '18 years' and p_given_by <> 'guardian' then
    raise exception 'A parent or guardian answers for someone under 18' using errcode = '22023';
  end if;
  select id into v_policy from public.privacy_policies where org_id = sm.state_id and status = 'published' and effective_from <= current_date order by effective_from desc, created_at desc limit 1;
  if v_policy is null then raise exception 'The State has not published a privacy policy yet' using errcode = '22023'; end if;
  insert into public.consents (person_id, kind, given, given_by, policy_id) values (p.id, p_kind, p_given, p_given_by, v_policy);
end $$;

-- ---------------------------------------------------------------- grants
grant select on public.people, public.state_members, public.memberships, public.consents, public.sensitive_read_log to authenticated;
grant all on public.people, public.state_members, public.memberships, public.consents, public.sensitive_read_log to service_role;

revoke execute on function app.flag(text, uuid), app.member_states(), app.member_clubs(), app.can_keep_members(uuid), app.club_sees(uuid, uuid), app.keeps_details(uuid, uuid), app.in_two_states(uuid), app.write_details(uuid, jsonb, boolean, boolean), app.visible_state_members(), app.visible_people(),
  app.clean(jsonb, text), app.is_junior(date, uuid), app.possible_people(uuid, text, text, date, text) from public, anon, authenticated;
grant execute on function app.member_states(), app.member_clubs(), app.visible_state_members(), app.visible_people() to authenticated;

revoke execute on function public.add_member(uuid, uuid, jsonb, uuid, boolean), public.update_member(uuid, jsonb), public.decide_members(uuid[], boolean, text),
  public.club_members(uuid, uuid), public.record_consent(uuid, text, boolean, text) from public, anon;
grant execute on function public.add_member(uuid, uuid, jsonb, uuid, boolean), public.update_member(uuid, jsonb), public.decide_members(uuid[], boolean, text),
  public.club_members(uuid, uuid), public.record_consent(uuid, text, boolean, text) to authenticated;

-- Closed everywhere. A system admin opens it for a State once the checks in roadmap.md are done.
insert into public.feature_flags (key, scope_org_id, enabled) select 'members', id, false from public.orgs where type = 'state';
