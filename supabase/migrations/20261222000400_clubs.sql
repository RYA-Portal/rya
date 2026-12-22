-- Phase 1: officials, club websites, new club approval, invitations.
-- Design: club-website.md; data-model.md s2, s3; levels-matrix.md s2; ARYA-09 (placeholder rules).

create table public.officials (
  id uuid primary key default gen_random_uuid(),
  org_id uuid not null references public.orgs(id),
  person_name text not null check (length(person_name) between 2 and 80),
  title text not null check (length(title) between 2 and 60),
  email text check (email = lower(email) and email ~ '^[^@\s]+@[^@\s]+\.[^@\s]+$'),   -- never public
  show_public boolean not null default true,
  sort int not null default 100,
  from_date date not null default current_date,
  to_date date,
  ext_id text,
  source text not null default 'portal' check (source in ('portal','feed','csv')),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  created_by uuid default auth.uid(),
  check (to_date is null or to_date >= from_date),
  unique (org_id, ext_id)
);
create trigger touch before update on public.officials for each row execute function app.touch();

create function app.can_edit_officials(p_org uuid) returns boolean
language sql stable security definer set search_path = '' as $$
  select app.can_edit_org(p_org) and app.area_source(p_org, 'officials') = 'portal'
$$;

create table public.club_site (
  club_id uuid primary key references public.orgs(id) on delete cascade,
  mode text not null default 'listing' check (mode in ('full','embed','listing')),
  home_layout text not null default 'a' check (home_layout in ('a','b')),
  logo_url text check (logo_url ~ '^(https://|/)'),
  hero_url text check (hero_url ~ '^(https://|/)'),
  brand_colour text not null default '#0f3550' check (brand_colour ~ '^#[0-9a-fA-F]{6}$'),
  accent_colour text not null default '#5eead4' check (accent_colour ~ '^#[0-9a-fA-F]{6}$'),
  eyebrow text check (length(eyebrow) <= 80),
  headline text check (length(headline) <= 80),
  intro text check (length(intro) <= 600),
  about_md text check (length(about_md) <= 20000),
  membership_intro text check (length(membership_intro) <= 600),
  join_url text check (join_url ~ '^https?://'),
  constitution_url text check (constitution_url ~ '^https?://'),
  tiers jsonb not null default '[]',      -- [{name, description, includes[], fees[{label, amount, kind}]}]
  published jsonb,                        -- what the public site shows
  published_at timestamptz,
  updated_at timestamptz not null default now()
);
create trigger touch before update on public.club_site for each row execute function app.touch();

create function app.valid_tiers(p jsonb) returns boolean
language plpgsql immutable set search_path = '' as $$
declare t jsonb; f jsonb;
begin
  if jsonb_typeof(p) <> 'array' or jsonb_array_length(p) > 12 then return false; end if;
  for t in select * from jsonb_array_elements(p) loop
    if coalesce(length(t ->> 'name'), 0) not between 1 and 60 then return false; end if;
    if jsonb_typeof(coalesce(t -> 'includes', '[]')) <> 'array' or jsonb_typeof(coalesce(t -> 'fees', '[]')) <> 'array' then return false; end if;
    for f in select * from jsonb_array_elements(coalesce(t -> 'fees', '[]')) loop
      if coalesce(f ->> 'kind', '') not in ('joining','club','state') or (f ->> 'amount') is null or (f ->> 'amount')::numeric < 0 then return false; end if;
    end loop;
  end loop;
  return true;
exception when others then return false;
end $$;
alter table public.club_site add constraint tiers_valid check (app.valid_tiers(tiers));

create function app.guard_club_site() returns trigger
language plpgsql set search_path = '' as $$
begin
  if auth.uid() is not null and not app.guarded() then
    if tg_op = 'INSERT' then new.published := null; new.published_at := null;
    else new.published := old.published; new.published_at := old.published_at; end if;
  end if;
  return new;
end $$;
create trigger guard before insert or update on public.club_site for each row execute function app.guard_club_site();

create function public.publish_club_site(p_club_id uuid) returns timestamptz
language plpgsql security definer set search_path = '' as $$
declare v_at timestamptz;
begin
  if not app.can_edit_org(p_club_id) then raise exception 'You cannot publish this club''s site' using errcode = '42501'; end if;
  perform app.allow_guarded(true);
  update public.club_site s set published_at = now(),
    published = to_jsonb(s) - 'published' - 'published_at' - 'updated_at' - 'club_id'
  where club_id = p_club_id returning published_at into v_at;
  perform app.allow_guarded(false);
  if v_at is null then raise exception 'Save the site settings first' using errcode = '22023'; end if;
  return v_at;
end $$;

-- ---------------------------------------------------------------- granting and ending roles
create function public.grant_role(p_email text, p_org_id uuid, p_role text) returns text
language plpgsql security definer set search_path = '' as $$
declare v_email text := lower(trim(p_email)); v_user uuid; v_org text;
begin
  if not app.can_grant(p_org_id, p_role) then
    raise exception 'Your role cannot give out "%" here', p_role using errcode = '42501';
  end if;
  select name into v_org from public.orgs where id = p_org_id;
  select id into v_user from auth.users where email = v_email and email_confirmed_at is not null;
  insert into public.role_invites (email, org_id, role, accepted_at)
  values (v_email, p_org_id, p_role, case when v_user is not null then now() end)
  on conflict (email, org_id, role) where accepted_at is null and revoked_at is null do update set expires_at = now() + interval '30 days';
  if v_user is not null then
    insert into public.user_roles (auth_user_id, org_id, role) values (v_user, p_org_id, p_role)
    on conflict (auth_user_id, org_id, role) where ends_at is null do nothing;
  end if;
  perform app.queue_email('ROLE_GRANTED', p_org_id, v_email,
    jsonb_build_object('org', v_org, 'role', (select label from public.roles where code = p_role)), 'org', p_org_id, p_role || now()::date);
  return 'invited';                                           -- the same answer whether or not the person has a login
end $$;

-- Called by the Portal after sign-in. Only a verified email can pick up its invitations.
create function public.accept_my_invites() returns int
language plpgsql security definer set search_path = '' as $$
declare v_email text; i record; n int := 0;
begin
  select lower(email) into v_email from auth.users where id = auth.uid() and email_confirmed_at is not null;
  if v_email is null then return 0; end if;
  for i in update public.role_invites set accepted_at = now()
           where email = v_email and accepted_at is null and revoked_at is null and expires_at > now() returning * loop
    insert into public.user_roles (auth_user_id, org_id, role, created_by) values (auth.uid(), i.org_id, i.role, i.created_by)
    on conflict (auth_user_id, org_id, role) where ends_at is null do nothing;
    n := n + 1;
  end loop;
  return n;
end $$;

create function public.end_role(p_id uuid) returns void
language plpgsql security definer set search_path = '' as $$
declare r public.user_roles;
begin
  select * into r from public.user_roles where id = p_id and ends_at is null;
  if r.id is null then raise exception 'That role has already ended' using errcode = '22023'; end if;
  if not (r.auth_user_id = auth.uid() or app.can_grant(r.org_id, r.role)
          or (r.role = 'club_admin' and app.has_state_role((select state_id from public.orgs where id = r.org_id), array['state_admin']))) then
    raise exception 'You cannot end this role' using errcode = '42501';
  end if;
  update public.user_roles set ends_at = now() where id = p_id;
end $$;

create function public.revoke_invite(p_id uuid) returns void
language plpgsql security definer set search_path = '' as $$
declare i public.role_invites;
begin
  select * into i from public.role_invites where id = p_id and accepted_at is null;
  if i.id is null or not (i.created_by = auth.uid() or app.can_grant(i.org_id, i.role) or app.can_edit_org(i.org_id)) then
    raise exception 'You cannot cancel this invitation' using errcode = '42501';
  end if;
  update public.role_invites set revoked_at = now() where id = p_id;
end $$;

-- Who has access to an org, with email, for the people who manage it.
create function public.org_access(p_org_id uuid)
returns table (id uuid, kind text, email text, role text, label text, since timestamptz)
language sql stable security definer set search_path = '' as $$
  select ur.id, 'role', u.email::text, ur.role, r.label, ur.starts_at
  from public.user_roles ur join auth.users u on u.id = ur.auth_user_id join public.roles r on r.code = ur.role
  where ur.org_id = p_org_id and (ur.ends_at is null or ur.ends_at > now()) and app.can_edit_org(p_org_id)
  union all
  select i.id, 'invite', i.email, i.role, r.label, i.created_at
  from public.role_invites i join public.roles r on r.code = i.role
  where i.org_id = p_org_id and i.accepted_at is null and i.revoked_at is null and i.expires_at > now() and app.can_edit_org(p_org_id)
  order by 2 desc, 5, 3
$$;

create function public.grantable_roles(p_org_id uuid) returns table (code text, label text)
language sql stable security definer set search_path = '' as $$
  select r.code, r.label from public.roles r join public.orgs o on o.id = p_org_id
  where (r.level = o.type or r.level = 'any') and app.can_grant(p_org_id, r.code) order by r.sort
$$;

create function public.my_roles()
returns table (org_id uuid, role text, label text, org_name text, org_type text, state_id uuid, org_slug text, mfa_required boolean, active boolean)
language sql stable security definer set search_path = '' as $$
  select ur.org_id, ur.role, r.label, o.name, o.type, o.state_id, o.slug, r.mfa_required,
    exists (select 1 from app.effective_roles() e where e.org_id = ur.org_id and e.role = ur.role)
  from public.user_roles ur join public.roles r on r.code = ur.role join public.orgs o on o.id = ur.org_id
  where ur.auth_user_id = auth.uid() and ur.starts_at <= now() and (ur.ends_at is null or ur.ends_at > now())
  order by r.sort, o.name
$$;

-- ---------------------------------------------------------------- approvals (generic engine) and NEW_CLUB
create table public.approval_processes (
  code text primary key,
  name text not null,
  owner_level text not null check (owner_level in ('club','state','class','national'))
);
create table public.approval_steps (
  process_code text not null references public.approval_processes(code),
  step_no int not null,
  approver_level text not null check (approver_level in ('club','state','class','national')),
  approver_role text not null references public.roles(code),
  primary key (process_code, step_no)
);
create table public.approvals (
  id uuid primary key default gen_random_uuid(),
  process_code text not null references public.approval_processes(code),
  step_no int not null default 1,
  entity text not null,
  entity_id uuid not null,
  from_org_id uuid references public.orgs(id),
  to_org_id uuid not null references public.orgs(id),
  payload jsonb not null default '{}',
  decision text not null default 'submitted' check (decision in ('submitted','approved','rejected','returned')),
  comment text,
  submitted_by uuid default auth.uid(),
  decided_by uuid,
  decided_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create unique index approvals_open on public.approvals (process_code, entity_id) where decision = 'submitted';
create trigger touch before update on public.approvals for each row execute function app.touch();

create function app.slugify(p text) returns text
language sql immutable set search_path = '' as $$
  select trim(both '-' from regexp_replace(lower(p), '[^a-z0-9]+', '-', 'g'))
$$;
create function app.free_club_slug(p_state uuid, p_want text) returns text
language plpgsql stable security definer set search_path = '' as $$
declare v_base text := left(coalesce(nullif(app.slugify(p_want), ''), 'club'), 40); v text; n int := 1;
begin
  v := v_base;
  while exists (select 1 from public.orgs where type = 'club' and state_id = p_state and slug = v) loop
    n := n + 1; v := v_base || '-' || n;
  end loop;
  return v;
end $$;

create function public.apply_new_club(p_state_id uuid, p_name text, p_short_name text, p_location text, p_message text default null)
returns uuid language plpgsql security definer set search_path = '' as $$
declare v_org uuid; v_email text; v_to text;
begin
  select lower(email) into v_email from auth.users where id = auth.uid() and email_confirmed_at is not null;
  if v_email is null then raise exception 'Verify your email address first' using errcode = '42501'; end if;
  if not exists (select 1 from public.orgs where id = p_state_id and type = 'state' and status = 'active') then
    raise exception 'Choose a state' using errcode = '22023';
  end if;
  if not app.within_rate('new_club:' || auth.uid(), 3, 86400) then raise exception 'Too many applications today' using errcode = '22023'; end if;
  if exists (select 1 from public.orgs where type = 'club' and state_id = p_state_id and lower(name) = lower(trim(p_name))) then
    raise exception 'A club with that name is already registered in this state' using errcode = '22023';
  end if;
  insert into public.orgs (type, name, short_name, slug, state_id, parent_id, status, location, contact_email, time_zone)
  select 'club', trim(p_name), nullif(trim(p_short_name), ''), app.free_club_slug(p_state_id, coalesce(nullif(trim(p_short_name), ''), p_name)),
    p_state_id, p_state_id, 'pending', p_location, v_email, s.time_zone from public.orgs s where s.id = p_state_id
  returning id into v_org;
  insert into public.approvals (process_code, entity, entity_id, to_org_id, payload)
  values ('NEW_CLUB', 'org', v_org, p_state_id, jsonb_build_object('applicant_email', v_email, 'message', left(p_message, 2000)));
  for v_to in select * from app.org_recipients(p_state_id, array['state_admin']) loop
    perform app.queue_email('NEW_CLUB_SUBMITTED', p_state_id, v_to, jsonb_build_object('club', trim(p_name)), 'org', v_org);
  end loop;
  return v_org;
end $$;

create function public.decide_new_club(p_approval_id uuid, p_approve boolean, p_comment text default null)
returns void language plpgsql security definer set search_path = '' as $$
declare a public.approvals; v_name text;
begin
  select * into a from public.approvals where id = p_approval_id and process_code = 'NEW_CLUB' for update;
  if a.id is null or not (app.is_system_admin() or app.has_state_role(a.to_org_id, array['state_admin'])) then
    raise exception 'You cannot decide this application' using errcode = '42501';
  end if;
  if a.decision <> 'submitted' then raise exception 'This application has already been decided' using errcode = '22023'; end if;
  update public.approvals set decision = case when p_approve then 'approved' else 'rejected' end,
    comment = p_comment, decided_by = auth.uid(), decided_at = now() where id = a.id;
  select name into v_name from public.orgs where id = a.entity_id;
  if p_approve then
    update public.orgs set status = 'active' where id = a.entity_id;
    insert into public.user_roles (auth_user_id, org_id, role) values (a.submitted_by, a.entity_id, 'club_admin') on conflict do nothing;
  end if;
  perform app.queue_email('NEW_CLUB_DECISION', a.to_org_id, a.payload ->> 'applicant_email',
    jsonb_build_object('club', v_name, 'decision', case when p_approve then 'approved' else 'not approved' end, 'note', coalesce(p_comment, '')), 'org', a.entity_id);
end $$;

select app.audit(t) from unnest(array['officials','club_site','approvals']) t;

alter table public.officials enable row level security;
alter table public.club_site enable row level security;
alter table public.approval_processes enable row level security;
alter table public.approval_steps enable row level security;
alter table public.approvals enable row level security;

create policy read on public.officials for select to authenticated using (app.can_read_org(org_id));
create policy write on public.officials for all to authenticated using (app.can_edit_officials(org_id)) with check (app.can_edit_officials(org_id) and source in ('portal','csv'));
create policy read on public.club_site for select to authenticated using (app.can_read_org(club_id));
create policy add on public.club_site for insert to authenticated with check (app.can_edit_org(club_id));
create policy edit on public.club_site for update to authenticated using (app.can_edit_org(club_id)) with check (app.can_edit_org(club_id));
create policy read on public.approval_processes for select to authenticated using (true);
create policy read on public.approval_steps for select to authenticated using (true);
create policy read on public.approvals for select to authenticated
  using (submitted_by = (select auth.uid()) or app.has_state_role(to_org_id, array['state_admin']) or app.is_national());
