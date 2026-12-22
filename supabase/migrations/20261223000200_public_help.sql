-- Phase 1: help requests from people with no sign-in, late answers passed up a level, and browser errors.
-- Design: support-faults.md s2, s3.

-- ---------------------------------------------------------------- tickets with no sign-in
-- raised_by is null when the ticket came from the public form. The person uses the link in their email instead.
alter table public.tickets alter column raised_by drop not null;

-- Waits here until the person opens the link in the email, which proves the address is theirs.
create table public.ticket_requests (
  id uuid primary key default gen_random_uuid(),
  org_id uuid not null references public.orgs(id) on delete cascade,
  email text not null,
  category text not null,
  subject text not null,
  body text not null,
  created_at timestamptz not null default now()
);
alter table public.ticket_requests enable row level security;      -- no policies: only the service functions use it
grant all on public.ticket_requests to service_role;

insert into public.email_templates (code, subject, body) values
  ('TICKET_CONFIRM', 'Confirm your question: {{subject}}', E'You asked for help with "{{subject}}".\n\nOpen the link to send it. The link works for 7 days. If this was not you, ignore this email and nothing is sent.'),
  ('TICKET_REPLY_PUBLIC', '[{{ref}}] New reply', 'There is a new reply to your question "{{subject}}". Open the link to read it and answer.'),
  ('TICKET_LATE', '[{{ref}}] Answer overdue', 'Nobody has answered "{{subject}}" by the due date. Open Portal > Support.');

create function app.has_admin(p_org uuid, p_role text) returns boolean
language sql stable security definer set search_path = '' as $$
  select exists (select 1 from public.user_roles where org_id = p_org and role = p_role and (ends_at is null or ends_at > now()))
$$;
-- The first level that has someone to answer: the club, then the State, then ARYA.
create function app.ticket_assignee(p_org uuid, p_category text, p_skip boolean) returns uuid
language plpgsql stable security definer set search_path = '' as $$
declare o public.orgs; v_national uuid;
begin
  select * into o from public.orgs where id = p_org;
  select id into v_national from public.orgs where type = 'national';
  if p_category in ('bug','access_recovery') or o.type in ('national','class') then return v_national; end if;
  if o.type = 'club' and not p_skip and p_category not in ('data_correction','feed') and app.has_admin(o.id, 'club_admin') then return o.id; end if;
  if (o.type = 'club' or not p_skip) and app.has_admin(o.state_id, 'state_admin') then return o.state_id; end if;
  return v_national;
end $$;
create function app.ticket_due(p_org uuid) returns timestamptz
language sql stable security definer set search_path = '' as $$
  select app.add_business_days(now(), case (select type from public.orgs where id = p_org) when 'club' then 3 else 2 end)
$$;
create function app.tell_handlers(p_ticket uuid, p_code text, p_once text) returns void
language plpgsql security definer set search_path = '' as $$
declare t public.tickets; v_to text;
begin
  select * into t from public.tickets where id = p_ticket;
  for v_to in select * from app.org_recipients(t.assigned_org_id, array['club_admin','state_admin','system_admin']) loop
    perform app.queue_email(p_code, t.assigned_org_id, v_to, jsonb_build_object('ref', t.ref, 'subject', t.subject), 'ticket', t.id, p_once);
  end loop;
end $$;

drop function app.new_ticket(uuid, uuid, text, text, text, text, text, uuid);
create function app.new_ticket(p_org uuid, p_user uuid, p_email text, p_category text, p_priority text, p_subject text, p_body text, p_assign uuid, p_id uuid default gen_random_uuid())
returns uuid language plpgsql security definer set search_path = '' as $$
declare v_scope text; v_n int; v_year int := extract(year from now());
begin
  select coalesce(s.region_code, 'AUS') into v_scope from public.orgs o left join public.orgs s on s.id = o.state_id where o.id = p_org;
  insert into public.ticket_counters as c (scope, year, n) values (v_scope, v_year, 1)
  on conflict (scope, year) do update set n = c.n + 1 returning n into v_n;
  insert into public.tickets (id, ref, org_id, raised_by, raised_by_email, category, priority, subject, assigned_org_id, sla_due_at)
  values (p_id, format('%s-%s-%s', v_scope, v_year, lpad(v_n::text, 4, '0')), p_org, p_user, p_email, p_category, p_priority, p_subject, p_assign, app.ticket_due(p_assign));
  insert into public.ticket_messages (ticket_id, author, author_label, body) values (p_id, p_user, p_email, p_body);
  perform app.tell_handlers(p_id, 'TICKET_NEW', null);
  return p_id;
end $$;

create or replace function public.raise_ticket(p_org_id uuid, p_category text, p_priority text, p_subject text, p_body text) returns text
language plpgsql security definer set search_path = '' as $$
declare v_email text; o public.orgs; v_own boolean; v_id uuid;
begin
  select lower(email) into v_email from auth.users where id = auth.uid() and email_confirmed_at is not null;
  if v_email is null then raise exception 'Verify your email address first' using errcode = '42501'; end if;
  if not app.within_rate('ticket:' || auth.uid(), 10, 3600) then raise exception 'Too many tickets. Try again in an hour.' using errcode = '22023'; end if;
  select * into o from public.orgs where id = p_org_id;
  if o.id is null then raise exception 'Choose a club or state' using errcode = '22023'; end if;
  -- People do not answer their own tickets, so an admin's ticket starts one level up.
  v_own := case o.type when 'club' then app.has_role(o.id, array['club_admin']) else app.has_state_role(o.id, array['state_admin']) end;
  v_id := app.new_ticket(p_org_id, auth.uid(), v_email, p_category, p_priority, p_subject, p_body, app.ticket_assignee(p_org_id, p_category, v_own));
  return (select ref from public.tickets where id = v_id);
end $$;

create or replace function public.reply_ticket(p_id uuid, p_body text, p_internal boolean default false, p_status text default null) returns void
language plpgsql security definer set search_path = '' as $$
declare t public.tickets; v_handler boolean := app.can_handle_ticket(p_id); v_email text; v_mine boolean;
begin
  select * into t from public.tickets where id = p_id for update;
  v_mine := t.raised_by is not distinct from auth.uid();
  if t.id is null or not (v_handler or v_mine) then raise exception 'You cannot reply to this ticket' using errcode = '42501'; end if;
  if p_internal and not v_handler then raise exception 'Only the people handling a ticket can add internal notes' using errcode = '42501'; end if;
  if p_status is not null and p_status not in ('open','waiting','resolved','closed') then raise exception 'Unknown status' using errcode = '22023'; end if;
  if p_status is not null and not v_handler and p_status <> 'closed' then raise exception 'You can only close your own ticket' using errcode = '42501'; end if;
  select lower(email) into v_email from auth.users where id = auth.uid();
  insert into public.ticket_messages (ticket_id, author, author_label, body, internal) values (p_id, auth.uid(), v_email, p_body, p_internal);
  update public.tickets set status = coalesce(p_status, case when p_internal then status when v_mine then 'open' else 'waiting' end),
    sla_due_at = case when p_internal then sla_due_at else app.ticket_due(assigned_org_id) end where id = p_id;
  if p_internal then return; end if;
  if v_mine then
    if p_status is distinct from 'closed' then perform app.tell_handlers(p_id, 'TICKET_REPLY', clock_timestamp()::text); end if;
  else
    perform app.queue_email(case when t.raised_by is null then 'TICKET_REPLY_PUBLIC' else 'TICKET_REPLY' end, t.assigned_org_id, t.raised_by_email,
      jsonb_build_object('ref', t.ref, 'subject', t.subject), 'ticket', p_id, clock_timestamp()::text);
  end if;
end $$;

create function app.pass_up(p_id uuid, p_author uuid, p_label text, p_note text) returns void
language plpgsql security definer set search_path = '' as $$
declare v_up uuid;
begin
  select case when a.type = 'club' and app.has_admin(a.state_id, 'state_admin') then a.state_id else (select id from public.orgs where type = 'national') end
    into v_up from public.tickets t join public.orgs a on a.id = t.assigned_org_id where t.id = p_id;
  insert into public.ticket_messages (ticket_id, author, author_label, body, internal) values (p_id, p_author, p_label, p_note, true);
  update public.tickets set assigned_org_id = v_up, status = 'escalated', sla_due_at = app.ticket_due(v_up) where id = p_id;
  perform app.tell_handlers(p_id, 'TICKET_NEW', 'escalated ' || v_up);
end $$;
create or replace function public.escalate_ticket(p_id uuid, p_note text) returns void
language plpgsql security definer set search_path = '' as $$
declare v_type text;
begin
  perform 1 from public.tickets where id = p_id for update;
  if not found or not app.can_handle_ticket(p_id) then raise exception 'You cannot pass this ticket on' using errcode = '42501'; end if;
  select a.type into v_type from public.tickets t join public.orgs a on a.id = t.assigned_org_id where t.id = p_id;
  if v_type = 'national' then raise exception 'This ticket is already at the top level' using errcode = '22023'; end if;
  perform app.pass_up(p_id, auth.uid(), (select lower(email) from auth.users where id = auth.uid()), 'Passed up a level. ' || coalesce(p_note, ''));
end $$;

-- Every hour: a ticket nobody has answered by its due date goes up a level. At the top, the system admin is reminded once.
create function app.chase_tickets() returns int
language plpgsql security definer set search_path = '' as $$
declare t record; n int := 0;
begin
  for t in select k.id, k.sla_due_at, a.type from public.tickets k join public.orgs a on a.id = k.assigned_org_id
    where k.status in ('new','open','escalated') and k.sla_due_at < now() for update of k loop
    if t.type = 'national' then perform app.tell_handlers(t.id, 'TICKET_LATE', t.sla_due_at::text);
    else perform app.pass_up(t.id, null, 'RYA Portal', 'Passed up a level because nobody answered by the due date.'); end if;
    n := n + 1;
  end loop;
  return n;
end $$;
select cron.schedule('rya-late-tickets', '7 * * * *', 'select app.chase_tickets()');

-- ---------------------------------------------------------------- called by the public function
create function public.svc_help_open() returns boolean
language sql stable security definer set search_path = '' as $$ select coalesce(app.setting('email_mode') = '"send"', false) $$;

create function public.svc_ticket_request(p_org uuid, p_email text, p_category text, p_subject text, p_body text, p_ip text) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare v_id uuid; v_email text := lower(trim(p_email)); v_assign uuid;
begin
  if not public.svc_help_open() then return '{"http":503,"error":"CLOSED"}'; end if;
  if v_email is null or v_email !~ '^[^@\s<>",;]+@[^@\s<>",;]+\.[a-z]{2,}$' or length(v_email) > 254 then return '{"http":422,"error":"EMAIL"}'; end if;
  if p_category is null or p_category not in ('data_correction','content','bug','privacy','other') or coalesce(length(trim(p_subject)), 0) not between 3 and 160
    or coalesce(length(trim(p_body)), 0) not between 1 and 5000 then return '{"http":422,"error":"FIELDS"}'; end if;
  if not exists (select 1 from public.orgs where id = p_org and type in ('club','state') and status in ('active','lapsed')) then return '{"http":422,"error":"ORG"}'; end if;
  -- The last limit leaves room for other email inside Resend's 100 a day.
  if not app.within_rate('help-ip:' || p_ip, 5, 3600) or not app.within_rate('help-email:' || md5(v_email), 3, 86400) or not app.within_rate('help-all', 40, 86400) then
    return '{"http":429,"error":"TOO_MANY"}';
  end if;
  v_assign := app.ticket_assignee(p_org, p_category, false);
  insert into public.ticket_requests (org_id, email, category, subject, body) values (p_org, v_email, p_category, trim(p_subject), trim(p_body)) returning id into v_id;
  perform app.queue_email('TICKET_CONFIRM', v_assign, v_email, jsonb_build_object('subject', trim(p_subject)), 'ticket_request', v_id);
  return '{"http":202}';
end $$;

-- p_id comes from a signed link, so whoever holds it owns the address. Staff names and internal notes stay out.
create function public.svc_ticket_view(p_id uuid) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare r public.ticket_requests; t public.tickets;
begin
  select * into r from public.ticket_requests where id = p_id and created_at > now() - interval '7 days';
  if r.id is not null then return jsonb_build_object('state', 'unconfirmed', 'subject', r.subject, 'body', r.body); end if;
  select * into t from public.tickets where id = p_id and raised_by is null and (status not in ('resolved','closed') or updated_at > now() - interval '90 days');
  if t.id is null then return null; end if;
  return jsonb_build_object('state', case when t.status = 'closed' then 'closed' else 'open' end, 'ref', t.ref, 'subject', t.subject,
    'with', (select name from public.orgs where id = t.assigned_org_id),
    'messages', (select jsonb_agg(jsonb_build_object('mine', m.author is null, 'at', m.created_at, 'body', m.body) order by m.created_at)
      from public.ticket_messages m where m.ticket_id = t.id and not m.internal));
end $$;
create function public.svc_ticket_confirm(p_id uuid) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare r public.ticket_requests;
begin
  delete from public.ticket_requests where id = p_id and created_at > now() - interval '7 days' returning * into r;
  if r.id is not null then
    perform app.new_ticket(r.org_id, null, r.email, r.category, 'normal', r.subject, r.body, app.ticket_assignee(r.org_id, r.category, false), r.id);
  end if;
  return public.svc_ticket_view(p_id);
end $$;
create function public.svc_ticket_reply(p_id uuid, p_body text, p_close boolean) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare t public.tickets; v_body text := coalesce(nullif(trim(p_body), ''), case when p_close then 'Closed by the person who asked.' end);
begin
  select * into t from public.tickets where id = p_id and raised_by is null and status <> 'closed' for update;
  if t.id is null or public.svc_ticket_view(p_id) is null then return '{"http":404,"error":"GONE"}'; end if;
  if coalesce(length(v_body), 0) not between 1 and 5000 then return '{"http":422,"error":"FIELDS"}'; end if;
  if not app.within_rate('help-reply:' || p_id, 10, 3600) then return '{"http":429,"error":"TOO_MANY"}'; end if;
  insert into public.ticket_messages (ticket_id, author, author_label, body) values (p_id, null, t.raised_by_email, v_body);
  update public.tickets set status = case when p_close then 'closed' else 'open' end, sla_due_at = app.ticket_due(assigned_org_id) where id = p_id;
  if not p_close then perform app.tell_handlers(p_id, 'TICKET_REPLY', clock_timestamp()::text); end if;
  return '{"http":200}';
end $$;

-- ---------------------------------------------------------------- browser errors
create table public.client_errors (
  id uuid primary key default gen_random_uuid(),
  fingerprint text not null unique,
  page text not null,
  message text not null,
  source text,
  browser text,
  count int not null default 1,
  first_seen timestamptz not null default now(),
  last_seen timestamptz not null default now()
);
alter table public.client_errors enable row level security;
create policy read on public.client_errors for select to authenticated using (app.is_national(array['arya_admin','system_admin']));
create policy remove on public.client_errors for delete to authenticated using (app.is_system_admin());
grant select, delete on public.client_errors to authenticated;
grant all on public.client_errors to service_role;

create function public.svc_client_error(p_page text, p_message text, p_source text, p_browser text, p_ip text) returns boolean
language plpgsql security definer set search_path = '' as $$
declare v_ids text := '[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}'; v_page text := left(regexp_replace(split_part(p_page, '?', 1), v_ids, ':id', 'g'), 200);
  v_message text := left(regexp_replace(app.scrub(p_message), v_ids, ':id', 'g'), 300);
begin
  if coalesce(v_message, '') = '' or coalesce(v_page, '') = '' then return false; end if;
  if not app.within_rate('error-ip:' || p_ip, 20, 3600) or not app.within_rate('error-all', 300, 3600) then return false; end if;
  insert into public.client_errors as c (fingerprint, page, message, source, browser)
  values (md5(v_page || '|' || v_message), v_page, v_message, left(app.scrub(split_part(p_source, '?', 1)), 200), left(p_browser, 40))
  on conflict (fingerprint) do update set count = c.count + 1, last_seen = now(), source = excluded.source, browser = excluded.browser;
  return true;
end $$;

create or replace function app.run_daily_jobs() returns jsonb
language plpgsql security definer set search_path = '' as $$
declare v jsonb;
begin
  v := jsonb_build_object('reschedules_accepted', app.auto_accept_reschedules());
  -- An event is over the day after it ends, unless it was cancelled.
  perform app.allow_guarded(true);
  update public.events set status = 'completed' where status = 'sanctioned' and end_date < (now() at time zone time_zone)::date;
  perform app.allow_guarded(false);
  -- Retention: security-privacy.md s7.
  delete from public.rate_limits where window_start < now() - interval '2 days';
  delete from public.integration_log where at < now() - interval '12 months';
  delete from public.sync_log where at < now() - interval '12 months';
  delete from public.msr_inbound_log where received_at < now() - interval '12 months';
  delete from public.fault_log where last_seen < now() - interval '90 days' and ticket_id is null;
  delete from public.email_outbox where created_at < now() - interval '2 years';
  delete from public.msr_sync_queue where status = 'done' and updated_at < now() - interval '90 days';
  delete from public.ticket_requests where created_at < now() - interval '7 days';
  delete from public.client_errors where last_seen < now() - interval '30 days';
  delete from cron.job_run_details where end_time < now() - interval '7 days';
  return v;
end $$;

revoke execute on function app.has_admin(uuid, text), app.ticket_assignee(uuid, text, boolean), app.ticket_due(uuid), app.tell_handlers(uuid, text, text),
  app.new_ticket(uuid, uuid, text, text, text, text, text, uuid, uuid), app.pass_up(uuid, uuid, text, text), app.chase_tickets() from public, anon, authenticated;
revoke execute on function public.svc_help_open(), public.svc_ticket_request(uuid, text, text, text, text, text), public.svc_ticket_view(uuid), public.svc_ticket_confirm(uuid),
  public.svc_ticket_reply(uuid, text, boolean), public.svc_client_error(text, text, text, text, text) from public, anon, authenticated;
grant execute on function public.svc_help_open(), public.svc_ticket_request(uuid, text, text, text, text, text), public.svc_ticket_view(uuid), public.svc_ticket_confirm(uuid),
  public.svc_ticket_reply(uuid, text, boolean), public.svc_client_error(text, text, text, text, text) to service_role;

-- The draft policy, only where nobody has changed it yet.
update public.privacy_policies set body_md = replace(replace(body_md,
  '- Support requests, and a record of who changed what.', '- Support requests, with the email address of the person who asked, and a record of who changed what.'),
  'In a database in Sydney.', 'In a database in Sydney. Emails are sent by Resend, a company in the United States, which keeps a copy of each email for a time.')
where status = 'draft' and version = '1';
