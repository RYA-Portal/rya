-- Phase 1: help centre, support tickets, access recovery.
-- Design: support-faults.md.

create table public.help_articles (
  id uuid primary key default gen_random_uuid(),
  org_id uuid not null references public.orgs(id),            -- ARYA, or a state for its own articles
  slug text not null check (slug ~ '^[a-z0-9]+(-[a-z0-9]+)*$'),
  audience text not null default 'public' check (audience in ('public','club_admin','state_admin','feeder')),
  category text not null,
  title text not null,
  body_md text not null,
  status text not null default 'draft' check (status in ('draft','published')),
  sort int not null default 100,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  created_by uuid default auth.uid(),
  unique (org_id, slug)
);
create trigger touch before update on public.help_articles for each row execute function app.touch();
create function app.can_edit_help(p_org uuid) returns boolean
language sql stable security definer set search_path = '' as $$
  select app.is_system_admin() or exists (select 1 from public.orgs o where o.id = p_org and (
    (o.type = 'national' and app.is_national(array['arya_admin'])) or (o.type = 'state' and app.has_state_role(o.id, array['state_admin']))))
$$;

create table public.ticket_counters (scope text not null, year int not null, n int not null, primary key (scope, year));

create table public.tickets (
  id uuid primary key default gen_random_uuid(),
  ref text not null unique,
  org_id uuid not null references public.orgs(id),            -- the org it is about
  raised_by uuid not null references auth.users(id),
  raised_by_email text not null,
  category text not null check (category in ('access_recovery','data_correction','bug','content','feed','privacy','other')),
  priority text not null default 'normal' check (priority in ('low','normal','high')),
  subject text not null check (length(subject) between 3 and 160),
  status text not null default 'new' check (status in ('new','open','waiting','escalated','resolved','closed')),
  assigned_org_id uuid not null references public.orgs(id),
  sla_due_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create trigger touch before update on public.tickets for each row execute function app.touch();
create table public.ticket_messages (
  id uuid primary key default gen_random_uuid(),
  ticket_id uuid not null references public.tickets(id) on delete cascade,
  author uuid,
  author_label text not null,
  body text not null check (length(body) between 1 and 10000),
  internal boolean not null default false,
  created_at timestamptz not null default now()
);
create index ticket_messages_ticket on public.ticket_messages (ticket_id, created_at);
alter table public.fault_log add constraint fault_log_ticket foreign key (ticket_id) references public.tickets(id);

create function app.add_business_days(p_from timestamptz, p_days int) returns timestamptz
language plpgsql immutable set search_path = '' as $$
declare d timestamptz := p_from; n int := 0;
begin
  while n < p_days loop
    d := d + interval '1 day';
    if extract(isodow from d) < 6 then n := n + 1; end if;
  end loop;
  return d;
end $$;

-- Handlers: people who run the org a ticket is assigned to, or any level above it.
create function app.can_handle_ticket(p_ticket uuid) returns boolean
language sql stable security definer set search_path = '' as $$
  select exists (select 1 from public.tickets t join public.orgs a on a.id = t.assigned_org_id where t.id = p_ticket and (
       app.is_system_admin()
    or (a.type = 'club' and (app.has_role(a.id, array['club_admin']) or app.has_state_role(a.state_id, array['state_admin'])))
    or (a.type = 'state' and app.has_state_role(a.id, array['state_admin']))
    or (a.type = 'class' and app.has_role(a.id, array['class_registrar']))
    or (a.type = 'national' and app.is_national(array['arya_admin']))))
$$;
-- A level that has passed a ticket up can still read it.
create function app.can_read_ticket(p_ticket uuid) returns boolean
language sql stable security definer set search_path = '' as $$
  select app.can_handle_ticket(p_ticket) or exists (select 1 from public.tickets t join public.orgs o on o.id = t.org_id where t.id = p_ticket and (
       t.raised_by = auth.uid() or app.has_role(o.id, array['club_admin']) or app.has_state_role(o.state_id, array['state_admin'])
    or (t.status = 'escalated' and app.is_national(array['arya_admin']))))
$$;

create function app.new_ticket(p_org uuid, p_user uuid, p_email text, p_category text, p_priority text, p_subject text, p_body text, p_assign uuid)
returns uuid language plpgsql security definer set search_path = '' as $$
declare v_scope text; v_n int; v_id uuid; v_year int := extract(year from now()); v_type text; v_to text; v_ref text;
begin
  select coalesce(s.region_code, 'AUS') into v_scope from public.orgs o left join public.orgs s on s.id = o.state_id where o.id = p_org;
  insert into public.ticket_counters as c (scope, year, n) values (v_scope, v_year, 1)
  on conflict (scope, year) do update set n = c.n + 1 returning n into v_n;
  v_ref := format('%s-%s-%s', v_scope, v_year, lpad(v_n::text, 4, '0'));
  select type into v_type from public.orgs where id = p_assign;
  insert into public.tickets (ref, org_id, raised_by, raised_by_email, category, priority, subject, assigned_org_id, sla_due_at)
  values (v_ref, p_org, p_user, p_email, p_category, p_priority, p_subject, p_assign, app.add_business_days(now(), case v_type when 'club' then 3 else 2 end))
  returning id into v_id;
  insert into public.ticket_messages (ticket_id, author, author_label, body) values (v_id, p_user, p_email, p_body);
  for v_to in select * from app.org_recipients(p_assign, array['club_admin','state_admin','system_admin']) loop
    perform app.queue_email('TICKET_NEW', p_assign, v_to, jsonb_build_object('ref', v_ref, 'subject', p_subject), 'ticket', v_id);
  end loop;
  return v_id;
end $$;

create function public.raise_ticket(p_org_id uuid, p_category text, p_priority text, p_subject text, p_body text) returns text
language plpgsql security definer set search_path = '' as $$
declare v_email text; o public.orgs; v_national uuid; v_assign uuid; v_own boolean; v_id uuid;
begin
  select lower(email) into v_email from auth.users where id = auth.uid() and email_confirmed_at is not null;
  if v_email is null then raise exception 'Verify your email address first' using errcode = '42501'; end if;
  if not app.within_rate('ticket:' || auth.uid(), 10, 3600) then raise exception 'Too many tickets. Try again in an hour.' using errcode = '22023'; end if;
  select * into o from public.orgs where id = p_org_id;
  if o.id is null then raise exception 'Choose a club or state' using errcode = '22023'; end if;
  select id into v_national from public.orgs where type = 'national';
  v_own := app.has_role(o.id, array['club_admin']);
  v_assign := case
    when p_category in ('bug','access_recovery') then v_national
    when o.type = 'national' or o.type = 'class' then v_national
    when o.type = 'state' then case when app.has_state_role(o.id, array['state_admin']) then v_national else o.id end
    when p_category in ('data_correction','feed') or v_own then o.state_id
    else o.id end;
  v_id := app.new_ticket(p_org_id, auth.uid(), v_email, p_category, p_priority, p_subject, p_body, v_assign);
  return (select ref from public.tickets where id = v_id);
end $$;

create function public.reply_ticket(p_id uuid, p_body text, p_internal boolean default false, p_status text default null) returns void
language plpgsql security definer set search_path = '' as $$
declare t public.tickets; v_handler boolean := app.can_handle_ticket(p_id); v_email text;
begin
  select * into t from public.tickets where id = p_id for update;
  if t.id is null or not (v_handler or t.raised_by = auth.uid()) then raise exception 'You cannot reply to this ticket' using errcode = '42501'; end if;
  if p_internal and not v_handler then raise exception 'Only the people handling a ticket can add internal notes' using errcode = '42501'; end if;
  if p_status is not null and p_status not in ('open','waiting','resolved','closed') then raise exception 'Unknown status' using errcode = '22023'; end if;
  if p_status is not null and not v_handler and p_status <> 'closed' then raise exception 'You can only close your own ticket' using errcode = '42501'; end if;
  select lower(email) into v_email from auth.users where id = auth.uid();
  insert into public.ticket_messages (ticket_id, author, author_label, body, internal) values (p_id, auth.uid(), v_email, p_body, p_internal);
  update public.tickets set status = coalesce(p_status, case when v_handler and t.raised_by <> auth.uid() then case when p_internal then status else 'waiting' end else 'open' end) where id = p_id;
  if not p_internal and t.raised_by <> auth.uid() then
    perform app.queue_email('TICKET_REPLY', t.assigned_org_id, t.raised_by_email, jsonb_build_object('ref', t.ref, 'subject', t.subject), 'ticket', p_id, clock_timestamp()::text);
  end if;
end $$;

create function public.escalate_ticket(p_id uuid, p_note text) returns void
language plpgsql security definer set search_path = '' as $$
declare t public.tickets; a public.orgs; v_up uuid; v_email text; v_to text;
begin
  select * into t from public.tickets where id = p_id for update;
  if t.id is null or not app.can_handle_ticket(p_id) then raise exception 'You cannot pass this ticket on' using errcode = '42501'; end if;
  select * into a from public.orgs where id = t.assigned_org_id;
  select case when a.type = 'club' then a.state_id else (select id from public.orgs where type = 'national') end into v_up;
  if a.type = 'national' then raise exception 'This ticket is already at the top level' using errcode = '22023'; end if;
  select lower(email) into v_email from auth.users where id = auth.uid();
  insert into public.ticket_messages (ticket_id, author, author_label, body, internal) values (p_id, auth.uid(), v_email, 'Passed up a level. ' || coalesce(p_note, ''), true);
  update public.tickets set assigned_org_id = v_up, status = 'escalated', sla_due_at = app.add_business_days(now(), 2) where id = p_id;
  for v_to in select * from app.org_recipients(v_up, array['state_admin','system_admin']) loop
    perform app.queue_email('TICKET_NEW', v_up, v_to, jsonb_build_object('ref', t.ref, 'subject', t.subject), 'ticket', p_id, 'escalated');
  end loop;
end $$;

-- ---------------------------------------------------------------- access recovery
-- Phase 1 has no membership data, so two paths run by themselves: an existing club admin
-- approves (a), or the person is a listed official with the same verified email (b).
-- Anything else becomes a ticket for the system admin. Co-signing (c) needs Phase 2.
create table public.access_requests (
  id uuid primary key default gen_random_uuid(),
  club_id uuid not null references public.orgs(id),
  auth_user_id uuid not null references auth.users(id) on delete cascade,
  email text not null,
  path text not null check (path in ('existing_admin','listed_official','fallback')),
  status text not null check (status in ('pending','cooling_off','granted','blocked','fallback')),
  message text,
  cooling_off_until timestamptz,
  ticket_id uuid references public.tickets(id),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create unique index access_requests_open on public.access_requests (club_id) where status in ('pending','cooling_off');
create trigger touch before update on public.access_requests for each row execute function app.touch();

create function app.access_to_ticket(p_id uuid, p_why text) returns void
language plpgsql security definer set search_path = '' as $$
declare r public.access_requests; v_ticket uuid; v_name text;
begin
  select * into r from public.access_requests where id = p_id;
  select name into v_name from public.orgs where id = r.club_id;
  v_ticket := app.new_ticket(r.club_id, r.auth_user_id, r.email, 'access_recovery', 'high', 'Club admin access for ' || v_name,
    p_why || E'\n\n' || coalesce(r.message, ''), (select id from public.orgs where type = 'national'));
  update public.access_requests set ticket_id = v_ticket, path = 'fallback', status = case when status = 'blocked' then 'blocked' else 'fallback' end where id = p_id;
end $$;

create function app.start_cooling_off(p_id uuid) returns void
language plpgsql security definer set search_path = '' as $$
declare r public.access_requests; v_to text; o public.orgs;
begin
  update public.access_requests set status = 'cooling_off', cooling_off_until = now() + interval '72 hours' where id = p_id returning * into r;
  select * into o from public.orgs where id = r.club_id;
  for v_to in
    select * from app.org_recipients(o.id, array['club_admin'])
    union select email from public.officials where org_id = o.id and email is not null and (to_date is null or to_date >= current_date)
    union select * from app.org_recipients(o.state_id, array['state_admin'])
  loop
    perform app.queue_email('ACCESS_COOLING_OFF', o.id, v_to, jsonb_build_object('club', o.name, 'email', r.email), 'access_request', p_id);
  end loop;
end $$;

create function public.request_club_access(p_club_id uuid, p_message text default null) returns text
language plpgsql security definer set search_path = '' as $$
declare v_email text; v_made timestamptz; v_id uuid; v_to text; v_name text;
begin
  select lower(email), created_at into v_email, v_made from auth.users where id = auth.uid() and email_confirmed_at is not null;
  if v_email is null then raise exception 'Verify your email address first' using errcode = '42501'; end if;
  select name into v_name from public.orgs where id = p_club_id and type = 'club' and status in ('active','lapsed');
  if v_name is null then raise exception 'Choose a club' using errcode = '22023'; end if;
  if app.has_role(p_club_id, array['club_admin']) then raise exception 'You are already a club admin here' using errcode = '22023'; end if;
  if (select count(*) from public.access_requests where auth_user_id = auth.uid() and created_at > now() - interval '30 days') >= 3 then
    raise exception 'You have reached the limit of 3 requests in 30 days' using errcode = '22023';
  end if;
  if exists (select 1 from public.access_requests where club_id = p_club_id and status in ('pending','cooling_off')) then
    raise exception 'A request for this club is already open' using errcode = '22023';
  end if;
  if exists (select 1 from public.user_roles where org_id = p_club_id and role = 'club_admin' and ends_at is null) then
    insert into public.access_requests (club_id, auth_user_id, email, path, status, message)
    values (p_club_id, auth.uid(), v_email, 'existing_admin', 'pending', left(p_message, 2000)) returning id into v_id;
    for v_to in select * from app.org_recipients(p_club_id, array['club_admin']) loop
      perform app.queue_email('ACCESS_REQUEST', p_club_id, v_to, jsonb_build_object('club', v_name, 'email', v_email), 'access_request', v_id);
    end loop;
    return 'pending';
  end if;
  if exists (select 1 from public.officials where org_id = p_club_id and email = v_email and from_date <= current_date and (to_date is null or to_date >= current_date)) then
    insert into public.access_requests (club_id, auth_user_id, email, path, status, message)
    values (p_club_id, auth.uid(), v_email, 'listed_official', 'cooling_off', left(p_message, 2000)) returning id into v_id;
    perform app.start_cooling_off(v_id);
    return 'cooling_off';
  end if;
  insert into public.access_requests (club_id, auth_user_id, email, path, status, message)
  values (p_club_id, auth.uid(), v_email, 'fallback', 'fallback', left(p_message, 2000)) returning id into v_id;
  perform app.access_to_ticket(v_id, 'The club has no admin, and the requester is not a listed official.');
  return 'fallback';
end $$;

-- p_action: approve (club admin, starts the 72 hours), block (club admin, or a listed official
-- of the club), grant (system admin, after checking by hand).
create function public.decide_access_request(p_id uuid, p_action text, p_note text default null) returns void
language plpgsql security definer set search_path = '' as $$
declare r public.access_requests; v_admin boolean; v_official boolean;
begin
  select * into r from public.access_requests where id = p_id for update;
  if r.id is null then raise exception 'Request not found' using errcode = '42501'; end if;
  v_admin := app.has_role(r.club_id, array['club_admin']);
  v_official := exists (select 1 from public.officials f join auth.users u on lower(u.email) = f.email
    where u.id = auth.uid() and u.email_confirmed_at is not null and f.org_id = r.club_id and (f.to_date is null or f.to_date >= current_date)) and r.auth_user_id <> auth.uid();
  if p_action = 'approve' and v_admin and r.status = 'pending' then
    perform app.start_cooling_off(p_id);
  elsif p_action = 'block' and (v_admin or v_official) and r.status in ('pending','cooling_off') then
    update public.access_requests set status = 'blocked' where id = p_id;
    perform app.access_to_ticket(p_id, 'Blocked by the club. ' || coalesce(p_note, ''));
  elsif p_action = 'grant' and app.is_system_admin() and r.status in ('fallback','blocked','pending') then
    insert into public.user_roles (auth_user_id, org_id, role) values (r.auth_user_id, r.club_id, 'club_admin') on conflict do nothing;
    update public.access_requests set status = 'granted' where id = p_id;
  else
    raise exception 'You cannot do that to this request' using errcode = '42501';
  end if;
end $$;

create function app.finish_access_requests() returns int
language plpgsql security definer set search_path = '' as $$
declare r public.access_requests; n int := 0; v_name text;
begin
  for r in select * from public.access_requests where status = 'cooling_off' and cooling_off_until <= now() for update loop
    insert into public.user_roles (auth_user_id, org_id, role) values (r.auth_user_id, r.club_id, 'club_admin') on conflict do nothing;
    update public.access_requests set status = 'granted' where id = r.id;
    select name into v_name from public.orgs where id = r.club_id;
    perform app.queue_email('ROLE_GRANTED', r.club_id, r.email, jsonb_build_object('org', v_name, 'role', 'Club admin'), 'access_request', r.id);
    n := n + 1;
  end loop;
  -- No answer from the existing admins in 7 days: listed officials move on, the rest go to a ticket.
  for r in select * from public.access_requests where status = 'pending' and created_at < now() - interval '7 days' for update loop
    if exists (select 1 from public.officials where org_id = r.club_id and email = r.email and (to_date is null or to_date >= current_date)) then
      update public.access_requests set path = 'listed_official' where id = r.id;
      perform app.start_cooling_off(r.id);
    else
      perform app.access_to_ticket(r.id, 'No answer from the club''s admins in 7 days.');
    end if;
    n := n + 1;
  end loop;
  return n;
end $$;

select app.audit(t) from unnest(array['help_articles','access_requests']) t;
select app.audit('tickets', 'names_only');

alter table public.help_articles enable row level security;
alter table public.ticket_counters enable row level security;
alter table public.tickets enable row level security;
alter table public.ticket_messages enable row level security;
alter table public.access_requests enable row level security;

create policy read on public.help_articles for select to authenticated using (status = 'published' or app.can_edit_help(org_id));
create policy write on public.help_articles for all to authenticated using (app.can_edit_help(org_id)) with check (app.can_edit_help(org_id));
create policy read on public.tickets for select to authenticated using (app.can_read_ticket(id));
create policy read on public.ticket_messages for select to authenticated
  using (app.can_read_ticket(ticket_id) and (not internal or (app.can_handle_ticket(ticket_id)
    and not exists (select 1 from public.tickets t where t.id = ticket_id and t.raised_by = (select auth.uid())))));
create policy read on public.access_requests for select to authenticated
  using (auth_user_id = (select auth.uid()) or app.has_role(club_id, array['club_admin']) or app.is_system_admin()
    or app.has_state_role((select o.state_id from public.orgs o where o.id = club_id), array['state_admin']));
