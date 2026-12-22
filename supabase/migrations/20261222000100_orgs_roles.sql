-- Phase 0: organisations, roles and the helpers that every access rule uses.
-- Design: data-model.md s1, s3, s9; levels-matrix.md s2; security-privacy.md s1, s4.

create extension if not exists pgcrypto with schema extensions;

-- Private schema: helper functions only. It is not exposed through the REST API.
create schema if not exists app;
revoke all on schema app from public;
grant usage on schema app to authenticated, service_role;

create function app.touch() returns trigger
language plpgsql set search_path = '' as $$
begin
  new.updated_at := now();
  return new;
end $$;

-- ---------------------------------------------------------------- organisations
create table public.orgs (
  id uuid primary key default gen_random_uuid(),
  type text not null check (type in ('national','state','club','class')),
  name text not null check (length(name) between 2 and 120),
  short_name text check (length(short_name) <= 20),
  slug text not null check (slug ~ '^[a-z0-9]+(-[a-z0-9]+)*$'),
  -- State orgs point at themselves, so "state_id = my state" covers the state and its clubs.
  state_id uuid references public.orgs(id),
  parent_id uuid references public.orgs(id),
  region_code text check (region_code ~ '^[A-Z]{2,3}$'),
  time_zone text not null default 'Australia/Sydney',
  status text not null default 'pending' check (status in ('pending','active','lapsed','suspended')),
  source text not null default 'portal' check (source in ('portal','msr','feed','import')),
  affiliation_no text,
  tidyhq_org_id text,
  website_url text check (website_url ~ '^https?://'),
  location text,
  contact_email text check (contact_email ~* '^[^@\s]+@[^@\s]+\.[^@\s]+$'),
  registration_url text check (registration_url ~ '^https?://'),
  registration_info text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  created_by uuid default auth.uid(),
  check (type <> 'club' or state_id is not null),
  check (type <> 'state' or (state_id = id and region_code is not null)),
  check (type <> 'national' or state_id is null)
);
create unique index orgs_one_national on public.orgs (type) where type = 'national';
create unique index orgs_state_slug on public.orgs (slug) where type = 'state';
create unique index orgs_class_slug on public.orgs (slug, coalesce(state_id, '00000000-0000-0000-0000-000000000000')) where type = 'class';
create unique index orgs_club_slug on public.orgs (state_id, slug) where type = 'club';
create index orgs_state on public.orgs (state_id);
create trigger touch before update on public.orgs for each row execute function app.touch();

create table public.seasons (
  id uuid primary key default gen_random_uuid(),
  org_id uuid not null references public.orgs(id),          -- a state, or ARYA for the national season
  label text not null check (label ~ '^[0-9]{4}(-[0-9]{2})?$'),
  start_date date not null,
  end_date date not null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  created_by uuid default auth.uid(),
  check (end_date > start_date),
  unique (org_id, label)
);
create trigger touch before update on public.seasons for each row execute function app.touch();

create table public.classes (
  id uuid primary key default gen_random_uuid(),
  org_id uuid references public.orgs(id),                    -- the class association, once it is on board
  code text not null unique,
  name text not null,
  slug text not null unique check (slug ~ '^[a-z0-9]+(-[a-z0-9]+)*$'),
  sail_no_prefix text,
  sort int not null default 100,
  active boolean not null default true,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  created_by uuid default auth.uid()
);
create trigger touch before update on public.classes for each row execute function app.touch();

create table public.org_classes (
  org_id uuid not null references public.orgs(id) on delete cascade,
  class_id uuid not null references public.classes(id),
  primary key (org_id, class_id)
);

create table public.venues (
  id uuid primary key default gen_random_uuid(),
  org_id uuid not null references public.orgs(id),
  name text not null check (length(name) between 2 and 120),
  address text,
  lat numeric(9,6) check (lat between -90 and 90),
  lng numeric(9,6) check (lng between -180 and 180),
  waterway text,
  time_zone text,
  active boolean not null default true,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  created_by uuid default auth.uid(),
  unique (org_id, name)
);
create trigger touch before update on public.venues for each row execute function app.touch();

-- ---------------------------------------------------------------- roles
create table public.roles (
  code text primary key,
  level text not null check (level in ('national','state','club','class','any')),
  label text not null,
  mfa_required boolean not null default false,
  sort int not null default 100
);

create table public.role_grants (
  granting_role text not null references public.roles(code),
  grantable_role text not null references public.roles(code),
  -- own_org: the granter's own org. own_state: any club or the state itself.
  -- any: any org. first_club_admin: a club in the granter's state that has no club admin yet.
  scope text not null check (scope in ('own_org','own_state','any','first_club_admin')),
  primary key (granting_role, grantable_role, scope)
);

create table public.user_roles (
  id uuid primary key default gen_random_uuid(),
  auth_user_id uuid not null references auth.users(id) on delete cascade,
  org_id uuid not null references public.orgs(id),
  role text not null references public.roles(code),
  starts_at timestamptz not null default now(),
  ends_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  created_by uuid default auth.uid()
);
create unique index user_roles_current on public.user_roles (auth_user_id, org_id, role) where ends_at is null;
create index user_roles_org on public.user_roles (org_id);
create trigger touch before update on public.user_roles for each row execute function app.touch();

create table public.role_invites (
  id uuid primary key default gen_random_uuid(),
  email text not null check (email = lower(email) and email ~ '^[^@\s]+@[^@\s]+\.[^@\s]+$'),
  org_id uuid not null references public.orgs(id),
  role text not null references public.roles(code),
  expires_at timestamptz not null default now() + interval '30 days',
  accepted_at timestamptz,
  revoked_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  created_by uuid default auth.uid()
);
create unique index role_invites_open on public.role_invites (email, org_id, role) where accepted_at is null and revoked_at is null;
create trigger touch before update on public.role_invites for each row execute function app.touch();

create function app.check_role_level() returns trigger
language plpgsql set search_path = '' as $$
declare v_level text; v_type text;
begin
  select level into v_level from public.roles where code = new.role;
  select type into v_type from public.orgs where id = new.org_id;
  if v_level <> 'any' and v_level <> v_type then
    raise exception 'Role % belongs to a % organisation, not a %', new.role, v_level, v_type using errcode = '22023';
  end if;
  return new;
end $$;
create trigger role_level before insert or update of role, org_id on public.user_roles for each row execute function app.check_role_level();
create trigger role_level before insert or update of role, org_id on public.role_invites for each row execute function app.check_role_level();

-- ---------------------------------------------------------------- access helpers
-- Every RLS policy goes through these. A role that needs two-step login counts only
-- when the session has passed it (aal2). A role on a suspended org does not count.
create function app.effective_roles()
returns table (org_id uuid, role text, org_type text, state_id uuid)
language sql stable security definer set search_path = '' as $$
  select ur.org_id, ur.role, o.type, o.state_id
  from public.user_roles ur
  join public.roles r on r.code = ur.role
  join public.orgs o on o.id = ur.org_id
  where ur.auth_user_id = (select auth.uid())
    and ur.starts_at <= now()
    and (ur.ends_at is null or ur.ends_at > now())
    and o.status <> 'suspended'
    and (not r.mfa_required or coalesce((select auth.jwt()) ->> 'aal', 'aal1') = 'aal2')
$$;

create function app.has_role(p_org uuid, p_roles text[]) returns boolean
language sql stable security definer set search_path = '' as $$
  select exists (select 1 from app.effective_roles() e where e.org_id = p_org and e.role = any (p_roles))
$$;

create function app.is_system_admin() returns boolean
language sql stable security definer set search_path = '' as $$
  select exists (select 1 from app.effective_roles() e where e.role = 'system_admin')
$$;

-- ARYA staff: read everything outside the health data that arrives in Phase 2.
create function app.is_national(p_roles text[] default array['arya_admin','arya_events','system_admin']) returns boolean
language sql stable security definer set search_path = '' as $$
  select exists (select 1 from app.effective_roles() e where e.org_type = 'national' and e.role = any (p_roles))
$$;

create function app.has_state_role(p_state uuid, p_roles text[] default array['state_admin','registrar','results_approver','regatta_officer','state_results_officer']) returns boolean
language sql stable security definer set search_path = '' as $$
  select p_state is not null
     and exists (select 1 from app.effective_roles() e where e.org_id = p_state and e.org_type = 'state' and e.role = any (p_roles))
$$;

create function app.can_read_org(p_org uuid) returns boolean
language sql stable security definer set search_path = '' as $$
  select app.is_national()
      or exists (select 1 from app.effective_roles() e where e.org_id = p_org)
      or app.has_state_role((select o.state_id from public.orgs o where o.id = p_org))
$$;

create function app.can_edit_org(p_org uuid) returns boolean
language sql stable security definer set search_path = '' as $$
  select app.is_system_admin()
      or exists (
        select 1 from public.orgs o
        where o.id = p_org and (
             (o.type in ('club','state') and app.has_state_role(o.state_id, array['state_admin']))
          or (o.type = 'club' and app.has_role(o.id, array['club_admin']))
          or (o.type = 'class' and app.has_role(o.id, array['class_registrar']))
          or (o.type in ('national','state','class') and app.is_national(array['arya_admin']))))
$$;

-- Definer functions use this to change fields that a direct edit may not touch.
create function app.allow_guarded(p_on boolean) returns void
language sql set search_path = '' as $$
  select set_config('app.guarded', case when p_on then 'on' else 'off' end, true)
$$;
create function app.guarded() returns boolean
language sql stable set search_path = '' as $$
  select coalesce(current_setting('app.guarded', true), '') = 'on'
$$;

create function app.guard_orgs() returns trigger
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
     and not (old.type <> 'club' and app.is_national(array['arya_admin'])) then
    raise exception 'Name, status and affiliation are set by the level above' using errcode = '42501';
  end if;
  return new;
end $$;
create trigger guard before update on public.orgs for each row execute function app.guard_orgs();

-- ---------------------------------------------------------------- granting roles
create function app.can_grant(p_org uuid, p_role text) returns boolean
language sql stable security definer set search_path = '' as $$
  select exists (
    select 1
    from app.effective_roles() e
    join public.role_grants g on g.granting_role = e.role and g.grantable_role = p_role
    join public.orgs o on o.id = p_org
    where o.status in ('active','lapsed')
      and case g.scope
        when 'any' then true
        when 'own_org' then e.org_id = o.id
        when 'own_state' then e.org_id = o.state_id
        when 'first_club_admin' then e.org_id = o.state_id and o.type = 'club' and not exists (
          select 1 from public.user_roles x
          where x.org_id = o.id and x.role = 'club_admin' and (x.ends_at is null or x.ends_at > now()))
      end)
$$;

-- ---------------------------------------------------------------- settings
create table public.app_settings (
  key text primary key,
  value jsonb not null,
  note text,
  updated_at timestamptz not null default now()
);
create trigger touch before update on public.app_settings for each row execute function app.touch();
create function app.setting(p_key text) returns jsonb
language sql stable security definer set search_path = '' as $$
  select value from public.app_settings where key = p_key
$$;

create table public.feature_flags (
  key text not null,
  scope_org_id uuid references public.orgs(id),               -- null = everywhere
  enabled boolean not null default false,
  updated_at timestamptz not null default now()
);
create unique index feature_flags_key on public.feature_flags (key, coalesce(scope_org_id, '00000000-0000-0000-0000-000000000000'));
create trigger touch before update on public.feature_flags for each row execute function app.touch();

create table public.privacy_policies (
  id uuid primary key default gen_random_uuid(),
  org_id uuid not null references public.orgs(id),            -- ARYA for the base text, a state for its section
  version text not null,
  body_md text not null,
  status text not null default 'draft' check (status in ('draft','published')),
  effective_from date,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  created_by uuid default auth.uid(),
  unique (org_id, version)
);
create trigger touch before update on public.privacy_policies for each row execute function app.touch();

-- ---------------------------------------------------------------- RLS
alter table public.orgs enable row level security;
alter table public.seasons enable row level security;
alter table public.classes enable row level security;
alter table public.org_classes enable row level security;
alter table public.venues enable row level security;
alter table public.roles enable row level security;
alter table public.role_grants enable row level security;
alter table public.user_roles enable row level security;
alter table public.role_invites enable row level security;
alter table public.app_settings enable row level security;
alter table public.feature_flags enable row level security;
alter table public.privacy_policies enable row level security;

create policy read on public.orgs for select to authenticated using (app.can_read_org(id));
create policy edit on public.orgs for update to authenticated using (app.can_edit_org(id)) with check (app.can_edit_org(id));

create policy read on public.seasons for select to authenticated using (true);
create policy add on public.seasons for insert to authenticated with check (app.can_edit_org(org_id));
create policy edit on public.seasons for update to authenticated using (app.can_edit_org(org_id)) with check (app.can_edit_org(org_id));

create policy read on public.classes for select to authenticated using (true);
create policy edit on public.classes for update to authenticated
  using (app.is_national(array['arya_admin','system_admin']) or app.has_role(org_id, array['class_registrar']))
  with check (app.is_national(array['arya_admin','system_admin']) or app.has_role(org_id, array['class_registrar']));
create policy add on public.classes for insert to authenticated with check (app.is_national(array['arya_admin','system_admin']));

create policy read on public.org_classes for select to authenticated using (true);
create policy add on public.org_classes for insert to authenticated with check (app.can_edit_org(org_id));
create policy remove on public.org_classes for delete to authenticated using (app.can_edit_org(org_id));

create policy read on public.venues for select to authenticated using (true);
create policy add on public.venues for insert to authenticated with check (app.can_edit_org(org_id));
create policy edit on public.venues for update to authenticated using (app.can_edit_org(org_id)) with check (app.can_edit_org(org_id));

create policy read on public.roles for select to authenticated using (true);
create policy read on public.role_grants for select to authenticated using (true);

create policy read on public.user_roles for select to authenticated
  using (auth_user_id = (select auth.uid()) or app.can_edit_org(org_id) or app.is_national());
create policy read on public.role_invites for select to authenticated
  using (app.can_edit_org(org_id) or app.is_national());

create policy read on public.app_settings for select to authenticated using (true);
create policy edit on public.app_settings for update to authenticated using (app.is_system_admin()) with check (app.is_system_admin());
create policy read on public.feature_flags for select to authenticated using (true);
create policy edit on public.feature_flags for update to authenticated using (app.is_system_admin()) with check (app.is_system_admin());
create policy add on public.feature_flags for insert to authenticated with check (app.is_system_admin());

create policy read on public.privacy_policies for select to authenticated using (status = 'published' or app.can_edit_org(org_id));
create policy add on public.privacy_policies for insert to authenticated with check (app.can_edit_org(org_id));
create policy edit on public.privacy_policies for update to authenticated using (app.can_edit_org(org_id)) with check (app.can_edit_org(org_id));
