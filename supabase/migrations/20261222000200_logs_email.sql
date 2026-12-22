-- Phase 0: audit, integration, sync and fault logs, rate limits, and the email log.
-- Design: data-model.md s7; security-privacy.md s6, s7; support-faults.md s3; email-handling.md s1.

create table public.audit_log (
  id bigint generated always as identity primary key,
  at timestamptz not null default now(),
  table_name text not null,
  row_id text,
  action text not null,
  changed text[],
  old jsonb,
  new jsonb,
  org_id uuid,
  state_id uuid,
  by_user uuid,
  source text not null default 'portal'
);
create index audit_log_state on public.audit_log (state_id, at desc);
create index audit_log_row on public.audit_log (table_name, row_id);

-- Attach with app.audit('table') or app.audit('table', 'names_only') for tables whose
-- values must never be copied (health, emergency contacts, case messages, key hashes).
create function app.write_audit() returns trigger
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
                else coalesce(v_row ->> 'org_id', v_row ->> 'club_id')::uuid end;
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

create function app.audit(p_table text, p_mode text default 'full') returns void
language plpgsql set search_path = '' as $$
begin
  execute format('create trigger audit after insert or update or delete on public.%I for each row execute function app.write_audit(%s)',
    p_table, case when p_mode = 'full' then '' else quote_literal(p_mode) end);
end $$;

select app.audit(t) from unnest(array['orgs','seasons','classes','venues','user_roles','role_invites','app_settings','feature_flags','privacy_policies']) t;

create table public.integration_log (
  id bigint generated always as identity primary key,
  at timestamptz not null default now(),
  direction text not null check (direction in ('in','out')),
  system text not null check (system in ('tidyhq','arya','msr','email','feed')),
  endpoint text not null,
  entity text,
  entity_id text,
  status int,
  payload_hash text
);

create table public.sync_log (
  id bigint generated always as identity primary key,
  at timestamptz not null default now(),
  club_id uuid not null references public.orgs(id),
  area text not null,
  source text not null check (source in ('feed','csv')),
  created int not null default 0,
  updated int not null default 0,
  unchanged int not null default 0,
  rejected int not null default 0,
  reasons jsonb not null default '[]'
);
create index sync_log_club on public.sync_log (club_id, at desc);

create table public.fault_log (
  id uuid primary key default gen_random_uuid(),
  severity text not null check (severity in ('info','warn','error','critical')),
  source text not null check (source in ('feed','portal','build','integration','db')),
  org_id uuid references public.orgs(id),
  code text not null,
  message text not null,
  context jsonb not null default '{}',
  fingerprint text not null,
  count int not null default 1,
  first_seen timestamptz not null default now(),
  last_seen timestamptz not null default now(),
  status text not null default 'open' check (status in ('open','ack','fixed')),
  ticket_id uuid
);
create index fault_log_fingerprint on public.fault_log (fingerprint, last_seen desc);

create function app.log_fault(p_severity text, p_source text, p_code text, p_message text, p_org uuid default null, p_context jsonb default '{}')
returns uuid language plpgsql security definer set search_path = '' as $$
declare v_id uuid; v_print text := md5(p_source || '|' || p_code || '|' || coalesce(p_org::text, ''));
begin
  update public.fault_log set count = count + 1, last_seen = now(), message = p_message, context = p_context
  where id = (select id from public.fault_log where fingerprint = v_print and status = 'open'
              and last_seen > now() - interval '24 hours' order by last_seen desc limit 1)
  returning id into v_id;
  if v_id is null then
    insert into public.fault_log (severity, source, org_id, code, message, context, fingerprint)
    values (p_severity, p_source, p_org, p_code, p_message, p_context, v_print) returning id into v_id;
  end if;
  return v_id;
end $$;

create table public.rate_limits (
  bucket text not null,
  window_start timestamptz not null,
  hits int not null default 1,
  primary key (bucket, window_start)
);
-- True while the caller is inside the limit.
create function app.within_rate(p_bucket text, p_limit int, p_seconds int) returns boolean
language plpgsql security definer set search_path = '' as $$
declare v_hits int; v_start timestamptz := to_timestamp(floor(extract(epoch from now()) / p_seconds) * p_seconds);
begin
  insert into public.rate_limits (bucket, window_start) values (p_bucket, v_start)
  on conflict (bucket, window_start) do update set hits = public.rate_limits.hits + 1
  returning hits into v_hits;
  return v_hits <= p_limit;
end $$;

-- ---------------------------------------------------------------- email log
-- Decision 22 Dec: no real emails yet. With app_settings.email_mode = "log" every message
-- is written here and can be read in the Portal. Resend is connected before launch.
create table public.email_templates (
  code text primary key,
  subject text not null,
  body text not null,
  kind text not null default 'transactional' check (kind in ('transactional','notice'))
);
create table public.email_outbox (
  id uuid primary key default gen_random_uuid(),
  code text not null references public.email_templates(code),
  org_id uuid references public.orgs(id),                      -- whose log it shows in
  recipient text not null,
  subject text not null,
  body text not null,
  entity_type text,
  entity_id uuid,
  dedupe_key text not null unique,
  status text not null default 'pending' check (status in ('logged','pending','sent','failed')),
  attempts int not null default 0,
  created_at timestamptz not null default now(),
  sent_at timestamptz
);
create index email_outbox_org on public.email_outbox (org_id, created_at desc);

create function app.queue_email(p_code text, p_org uuid, p_to text, p_vars jsonb, p_entity_type text, p_entity_id uuid, p_once text default null)
returns void language plpgsql security definer set search_path = '' as $$
declare t record; v_key text; v_val text; v_subject text; v_body text;
begin
  if p_to is null then return; end if;
  select * into t from public.email_templates where code = p_code;
  if not found then
    perform app.log_fault('error', 'db', 'EMAIL_TEMPLATE_MISSING', 'No email template for ' || p_code, p_org);
    return;
  end if;
  v_subject := t.subject; v_body := t.body;
  for v_key, v_val in select key, value from jsonb_each_text(p_vars) loop
    v_subject := replace(v_subject, '{{' || v_key || '}}', coalesce(v_val, ''));
    v_body := replace(v_body, '{{' || v_key || '}}', coalesce(v_val, ''));
  end loop;
  insert into public.email_outbox (code, org_id, recipient, subject, body, entity_type, entity_id, dedupe_key, status)
  values (p_code, p_org, lower(p_to), v_subject, v_body, p_entity_type, p_entity_id,
    concat_ws('|', p_code, p_entity_type, p_entity_id, lower(p_to), coalesce(p_once, '')),
    case when app.setting('email_mode') = '"log"' then 'logged' else 'pending' end)
  on conflict (dedupe_key) do nothing;
end $$;

-- Contact address of an org plus the people who hold the given roles on it.
create function app.org_recipients(p_org uuid, p_roles text[]) returns setof text
language sql stable security definer set search_path = '' as $$
  select lower(o.contact_email) from public.orgs o where o.id = p_org and o.contact_email is not null
  union
  select lower(u.email) from public.user_roles ur join auth.users u on u.id = ur.auth_user_id
  where ur.org_id = p_org and ur.role = any (p_roles) and (ur.ends_at is null or ur.ends_at > now()) and u.email is not null
$$;

-- ---------------------------------------------------------------- RLS
alter table public.audit_log enable row level security;
alter table public.integration_log enable row level security;
alter table public.sync_log enable row level security;
alter table public.fault_log enable row level security;
alter table public.rate_limits enable row level security;
alter table public.email_templates enable row level security;
alter table public.email_outbox enable row level security;

create policy read on public.audit_log for select to authenticated
  using (app.is_system_admin() or app.has_state_role(state_id, array['state_admin']));
create policy read on public.integration_log for select to authenticated using (app.is_system_admin());
create policy read on public.sync_log for select to authenticated using (app.can_edit_org(club_id) or app.is_national());
-- Clubs see their own faults through my_club_faults (message only); see 20261222000900.
create policy read on public.fault_log for select to authenticated
  using (app.is_national() or app.has_state_role((select o.state_id from public.orgs o where o.id = org_id), array['state_admin']));
create policy edit on public.fault_log for update to authenticated using (app.is_system_admin()) with check (app.is_system_admin());
create policy read on public.email_templates for select to authenticated using (true);
create policy edit on public.email_templates for update to authenticated using (app.is_system_admin()) with check (app.is_system_admin());
create policy read on public.email_outbox for select to authenticated using (app.can_edit_org(org_id) or app.is_national(array['arya_admin','system_admin']));
