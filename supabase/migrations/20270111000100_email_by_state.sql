-- Phase 4, step 3: email on or off for each State (John, 24 Dec). Off to start with, in every State.
-- Design: email-handling.md s2. While it is off, emails for the State, its clubs and its class branches are written to the Email log and to the Inbox, and not sent.
-- The switch for the whole Portal has to be on as well. Sign-in emails (confirm an address, reset a password) are sent by Supabase and do not follow it.

insert into public.feature_flags (key, scope_org_id, enabled) select 'email', id, false from public.orgs where type = 'state';

-- ARYA and the national class associations belong to no State, so only the switch for the whole Portal counts for them.
create function app.sends_email(p_org uuid) returns boolean
language sql stable security definer set search_path = '' as $$
  select coalesce(app.setting('email_mode') = '"send"', false) and coalesce((select o.state_id is null or app.flag('email', o.state_id) from public.orgs o where o.id = p_org), true)
$$;
create function public.sends_email(p_org_id uuid) returns boolean
language sql stable security definer set search_path = '' as $$ select app.sends_email(p_org_id) $$;

-- Switching off also holds back what was still waiting. Switching on does not send the old ones.
create function app.hold_email() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  update public.email_outbox b set status = 'logged' from public.orgs o where o.id = b.org_id and o.state_id = new.scope_org_id and b.status = 'pending';
  return null;
end $$;
create trigger hold_email after insert or update of enabled on public.feature_flags for each row when (new.key = 'email' and not new.enabled) execute function app.hold_email();
update public.email_outbox b set status = 'logged' from public.orgs o where o.id = b.org_id and o.state_id is not null and b.status = 'pending';

-- The public help form needs an email to confirm the address. So it takes no questions for a State without email.
create or replace function public.svc_help_open() returns boolean
language sql stable security definer set search_path = '' as $$ select coalesce(app.setting('email_mode') = '"send"', false) and exists (select 1 from public.feature_flags where key = 'email' and enabled) $$;
create function public.svc_help_off() returns uuid[]
language sql stable security definer set search_path = '' as $$ select coalesce(array_agg(id), '{}') from public.orgs where type = 'state' and not app.flag('email', id) $$;

-- ---------------------------------------------------------------- as before, and by State
create or replace function app.queue_email(p_code text, p_org uuid, p_to text, p_vars jsonb, p_entity_type text, p_entity_id uuid, p_once text default null) returns void
language plpgsql security definer set search_path = '' as $$
declare t record; w record;
begin
  if p_to is null then return; end if;
  select * into t from public.email_templates where code = p_code;
  if not found then
    perform app.log_fault('error', 'db', 'EMAIL_TEMPLATE_MISSING', 'No email template for ' || p_code, p_org);
    return;
  end if;
  select * into w from app.wording(p_code, p_org);
  insert into public.email_outbox (code, org_id, recipient, subject, body, entity_type, entity_id, dedupe_key, kind, status)
  values (p_code, p_org, lower(p_to), app.fill(w.subject, p_vars), app.fill(w.body, p_vars), p_entity_type, p_entity_id,
    concat_ws('|', p_code, p_entity_type, p_entity_id, lower(p_to), coalesce(p_once, '')), t.kind,
    case when app.sends_email(p_org) then 'pending' else 'logged' end)
  on conflict (dedupe_key) do nothing;
end $$;
create or replace function public.test_email_wording(p_org_id uuid, p_code text, p_subject text, p_body text) returns text
language plpgsql security definer set search_path = '' as $$
declare v_to text := app.my_email(); v_on boolean := app.sends_email(p_org_id); v_vars jsonb := app.sample_fields(p_org_id);
begin
  perform app.check_wording(p_org_id, p_code, btrim(coalesce(p_subject, '')), btrim(coalesce(p_body, '')));
  if v_to is null then raise exception 'Confirm your email address first' using errcode = '42501'; end if;
  if not app.within_rate('wording_test:' || auth.uid(), 20, 3600) then raise exception 'You have sent 20 tests in an hour. Try again later' using errcode = '22023'; end if;
  insert into public.email_outbox (code, org_id, recipient, subject, body, entity_type, dedupe_key, status)
  values (p_code, p_org_id, v_to, 'Test: ' || app.fill(btrim(p_subject), v_vars), app.fill(btrim(p_body), v_vars), 'test', concat_ws('|', 'test', p_code, auth.uid(), clock_timestamp()), case when v_on then 'pending' else 'logged' end);
  return case when v_on then v_to end;
end $$;
create or replace function public.test_notice(p_org_id uuid, p_subject text, p_body text) returns text
language plpgsql security definer set search_path = '' as $$
begin
  if not app.may_notify(p_org_id) then raise exception 'Only an admin can send a notice' using errcode = '42501'; end if;
  if coalesce(btrim(p_subject), '') = '' or coalesce(btrim(p_body), '') = '' then raise exception 'Enter a subject and a text' using errcode = '22023'; end if;
  if not app.within_rate('notice-test:' || auth.uid(), 10, 3600) then raise exception 'You have sent many tests. Try again in an hour' using errcode = '22023'; end if;
  perform app.queue_email('NOTICE', p_org_id, app.my_email(), jsonb_build_object('subject', 'Test: ' || left(p_subject, 150), 'body', left(p_body, 5000)), 'test', null, clock_timestamp()::text);
  return case when app.sends_email(p_org_id) then app.my_email() end;
end $$;
create or replace function public.svc_ticket_request(p_org uuid, p_email text, p_category text, p_subject text, p_body text, p_ip text) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare v_id uuid; v_email text := lower(trim(p_email)); v_assign uuid;
begin
  if not public.svc_help_open() then return '{"http":503,"error":"CLOSED"}'; end if;
  if v_email is null or v_email !~ '^[^@\s<>",;]+@[^@\s<>",;]+\.[a-z]{2,}$' or length(v_email) > 254 then return '{"http":422,"error":"EMAIL"}'; end if;
  if p_category is null or p_category not in ('data_correction','content','bug','privacy','other') or coalesce(length(trim(p_subject)), 0) not between 3 and 160
    or coalesce(length(trim(p_body)), 0) not between 1 and 5000 then return '{"http":422,"error":"FIELDS"}'; end if;
  if not exists (select 1 from public.orgs where id = p_org and type in ('club','state') and status in ('active','lapsed')) then return '{"http":422,"error":"ORG"}'; end if;
  if not app.sends_email(p_org) then return '{"http":503,"error":"EMAIL_OFF"}'; end if;
  -- The last limit leaves room for other email inside Gmail's daily limit.
  if not app.within_rate('help-ip:' || p_ip, 5, 3600) or not app.within_rate('help-email:' || md5(v_email), 3, 86400) or not app.within_rate('help-all', 40, 86400) then
    return '{"http":429,"error":"TOO_MANY"}';
  end if;
  v_assign := app.ticket_assignee(p_org, p_category, false);
  insert into public.ticket_requests (org_id, email, category, subject, body) values (p_org, v_email, p_category, trim(p_subject), trim(p_body)) returning id into v_id;
  perform app.queue_email('TICKET_CONFIRM', v_assign, v_email, jsonb_build_object('subject', trim(p_subject)), 'ticket_request', v_id);
  return '{"http":202}';
end $$;
create or replace function public.retry_email(p_id uuid) returns void
language plpgsql security definer set search_path = '' as $$
begin
  if exists (select 1 from public.email_outbox where id = p_id and not app.sends_email(org_id) and (app.can_edit_org(org_id) or app.is_national(array['arya_admin','system_admin']))) then raise exception 'Email is switched off here' using errcode = '22023'; end if;
  update public.email_outbox set status = 'pending', generation = generation + 1, attempts = 0, queued_at = now(), next_attempt_at = now(), last_error = null
  where id = p_id and status = 'failed' and (app.can_edit_org(org_id) or app.is_national(array['arya_admin','system_admin']));
  if not found then raise exception 'Only an email that failed can be sent again' using errcode = '42501'; end if;
end $$;
create or replace function app.finish_access_requests() returns integer
language plpgsql security definer set search_path = '' as $$
declare r public.access_requests; n int := 0; v_name text;
begin
  for r in select * from public.access_requests where status = 'cooling_off' and cooling_off_until <= now() for update loop
    -- With email off, nobody was warned during the 72 hours, so a person decides instead.
    if r.path = 'listed_official' and not app.sends_email(r.club_id) then
      perform app.access_to_ticket(r.id, 'Email is off for this State, so the club was not told about this request.'); n := n + 1; continue;
    end if;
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

revoke execute on function app.sends_email(uuid), app.hold_email(), public.sends_email(uuid), public.svc_help_off() from public, anon, authenticated;
grant execute on function public.sends_email(uuid) to authenticated;
grant execute on function public.svc_help_off() to service_role;
