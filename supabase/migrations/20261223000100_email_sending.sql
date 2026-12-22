-- Phase 1: sends the email log through Resend, and keeps track of bounces and unsubscribes.
-- Design: email-handling.md. Nothing is sent until a system admin turns it on in Portal > System.

-- ---------------------------------------------------------------- outbox
alter table public.email_outbox
  add column kind text not null default 'transactional' check (kind in ('transactional','notice')),
  add column queued_at timestamptz not null default now(),
  add column next_attempt_at timestamptz not null default now(),
  add column claimed_at timestamptz,
  add column generation int not null default 0,                 -- goes up when a person sends it again
  add column provider_id text,
  add column last_error text;
alter table public.email_outbox drop constraint email_outbox_status_check;
alter table public.email_outbox add constraint email_outbox_status_check
  check (status in ('logged','pending','sending','sent','delivered','bounced','complained','suppressed','failed'));
create index email_outbox_due on public.email_outbox (next_attempt_at) where status in ('pending','sending');

-- Addresses that get no more email. A bounce stops everything. A complaint or an unsubscribe stops notices.
create table public.email_suppressions (
  id uuid primary key default gen_random_uuid(),
  email text not null check (email = lower(email)),
  reason text not null check (reason in ('bounce','complaint','unsubscribed')),
  org_id uuid references public.orgs(id) on delete cascade,     -- null = from everyone
  note text,
  created_at timestamptz not null default now(),
  unique nulls not distinct (email, reason, org_id)
);
select app.audit('email_suppressions', 'names_only');
alter table public.email_suppressions enable row level security;
create policy read on public.email_suppressions for select to authenticated using (app.is_national(array['arya_admin','system_admin']));
-- Only a bounce can be cleared by hand. A complaint or an unsubscribe is the person's own choice.
create policy remove on public.email_suppressions for delete to authenticated using (app.is_system_admin() and reason = 'bounce');
grant select, delete on public.email_suppressions to authenticated;
grant all on public.email_suppressions to service_role;

update public.email_templates set kind = 'notice' where code in ('SCHEDULE_PUBLISHED','EVENT_CHANGED','EVENT_WITHDRAWN','EVENT_POSTPONED');
insert into public.email_templates (code, subject, body) values
  ('TEST_EMAIL', 'Test email from the RYA Portal', 'Email from the RYA Portal is working.');
insert into public.app_settings (key, value, note) values
  ('email_from', '""', 'The address emails come from. Its domain has to be verified in Resend.'),
  ('site_url', '""', 'Address of the public site, ending in /. Used for links in emails.');
update public.app_settings set note = 'log = write emails to the Portal email log only. send = hand them to Resend.' where key = 'email_mode';

create function app.is_suppressed(p_email text, p_kind text, p_org uuid) returns boolean
language sql stable security definer set search_path = '' as $$
  select exists (select 1 from public.email_suppressions s where s.email = lower(p_email) and (
    s.reason = 'bounce' or (p_kind = 'notice' and (s.reason = 'complaint' or s.org_id is null or s.org_id = p_org))))
$$;
-- Takes email addresses out of text that goes into a log.
create function app.scrub(p_text text) returns text
language sql immutable set search_path = '' as $$ select left(regexp_replace(p_text, '[^\s<>"'']+@[^\s<>"'']+', '[email]', 'g'), 500) $$;

create or replace function app.queue_email(p_code text, p_org uuid, p_to text, p_vars jsonb, p_entity_type text, p_entity_id uuid, p_once text default null)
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
  insert into public.email_outbox (code, org_id, recipient, subject, body, entity_type, entity_id, dedupe_key, kind, status)
  values (p_code, p_org, lower(p_to), v_subject, v_body, p_entity_type, p_entity_id,
    concat_ws('|', p_code, p_entity_type, p_entity_id, lower(p_to), coalesce(p_once, '')), t.kind,
    case when app.setting('email_mode') = '"send"' then 'pending' else 'logged' end)
  on conflict (dedupe_key) do nothing;
end $$;

-- ---------------------------------------------------------------- called by the send-email function
create function public.svc_email_claim(p_limit int default 20) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare m record; v_out jsonb := '[]'; v_from text := app.setting('email_from') #>> '{}'; v_site text := app.setting('site_url') #>> '{}';
begin
  if app.setting('email_mode') is distinct from '"send"' or coalesce(v_from, '') = '' or coalesce(v_site, '') = '' then return v_out; end if;
  -- A sender that died part way leaves "sending" rows. The same key goes with them, so Resend does not send twice.
  update public.email_outbox set status = 'pending' where status = 'sending' and claimed_at < now() - interval '10 minutes';
  for m in
    select b.*, o.name as org_name, o.contact_email from public.email_outbox b left join public.orgs o on o.id = b.org_id
    where b.status = 'pending' and b.next_attempt_at <= now() order by b.kind desc, b.queued_at limit p_limit for update of b skip locked
  loop
    if app.is_suppressed(m.recipient, m.kind, m.org_id) then
      update public.email_outbox set status = 'suppressed', last_error = 'This address bounced, or the person unsubscribed.' where id = m.id;
      continue;
    end if;
    update public.email_outbox set status = 'sending', claimed_at = now(), attempts = attempts + 1 where id = m.id;
    v_out := v_out || jsonb_build_object('id', m.id, 'key', m.id || '-' || m.generation, 'from', v_from, 'site', v_site, 'org', m.org_name,
      'reply_to', case when lower(m.contact_email) <> m.recipient then m.contact_email end,
      'to', m.recipient, 'subject', m.subject, 'body', m.body, 'kind', m.kind,
      'public_ticket', case when m.code in ('TICKET_CONFIRM','TICKET_REPLY_PUBLIC') then m.entity_id end,
      'path', case when m.entity_type = 'ticket' then '/support/' || m.entity_id
                   when m.code = 'NEW_CLUB_SUBMITTED' then '/org/' || m.org_id || '/approvals' else '/' end);
  end loop;
  return v_out;
end $$;

-- p_http: the answer from Resend, 0 = no answer, -1 = not tried because an earlier one in the batch failed.
create function public.svc_email_result(p_id uuid, p_http int, p_error text default null, p_message text default null, p_provider_id text default null) returns text
language plpgsql security definer set search_path = '' as $$
declare m public.email_outbox; v_next text := 'pending'; v_at timestamptz := now() + interval '1 minute'; v_tried boolean := false; v_err text := app.scrub(coalesce(p_message, p_error, 'HTTP ' || p_http));
begin
  select * into m from public.email_outbox where id = p_id for update;
  if m.id is null or m.status <> 'sending' then return 'ignored'; end if;
  if p_http between 200 and 299 then
    update public.email_outbox set status = 'sent', sent_at = now(), provider_id = p_provider_id, last_error = null where id = p_id;
    return 'sent';
  elsif p_http = -1 then v_err := m.last_error;
  elsif p_http in (401, 403) then
    -- The key or the domain is wrong, so every email would fail. Wait, and say so.
    v_at := now() + interval '1 hour';
    perform app.log_fault('error', 'integration', 'EMAIL_REFUSED', 'Resend refused to send: ' || v_err);
  elsif p_http = 429 and p_error like '%quota%' then
    v_at := date_trunc('day', now() at time zone 'UTC') at time zone 'UTC' + interval '1 day 5 minutes';
    perform app.log_fault('warn', 'integration', 'EMAIL_QUOTA', 'The Resend email limit is used up. Emails wait until the next day.');
  elsif p_http = 429 then null;
  elsif p_http = 0 or p_http >= 500 or (p_http = 409 and p_error is distinct from 'invalid_idempotent_request') then
    v_tried := true;
    v_at := now() + case m.attempts when 1 then interval '1 minute' when 2 then interval '10 minutes' when 3 then interval '1 hour' else interval '6 hours' end;
    if m.queued_at < now() - interval '24 hours' then v_next := 'failed'; end if;
  else v_tried := true; v_next := 'failed';
  end if;
  if m.queued_at < now() - interval '3 days' then v_next := 'failed'; end if;
  if v_next = 'failed' then perform app.log_fault('error', 'integration', 'EMAIL_FAILED', 'An email was not sent: ' || coalesce(v_err, 'it waited too long'), m.org_id); end if;
  update public.email_outbox set status = v_next, next_attempt_at = v_at, last_error = v_err, attempts = attempts - case when v_tried then 0 else 1 end where id = p_id;
  return v_next;
end $$;

-- ---------------------------------------------------------------- called by the email-webhook function
-- p_outbox is null for sign-in emails, which Supabase sends through the same Resend account.
create function public.svc_email_event(p_outbox uuid, p_type text, p_to text[], p_bounce text default null, p_message text default null) returns text
language plpgsql security definer set search_path = '' as $$
declare v_to text; v_state text := case p_type when 'email.delivered' then 'delivered' when 'email.bounced' then 'bounced' when 'email.complained' then 'complained'
  when 'email.failed' then 'failed' when 'email.suppressed' then 'suppressed' end;
begin
  if v_state is null then return 'ignored'; end if;
  -- Events can arrive late or twice, so "delivered" never replaces something worse.
  update public.email_outbox set status = v_state, last_error = case when v_state in ('delivered','complained') then last_error else coalesce(app.scrub(p_message), last_error) end
  where id = p_outbox and (status in ('sending','sent') or (v_state <> 'delivered' and status = 'delivered'));
  foreach v_to in array coalesce(p_to, '{}') loop
    v_to := lower(substring(v_to from '([^\s<>]+@[^\s<>]+)'));
    if v_to is null then continue; end if;
    if v_state = 'complained' then
      insert into public.email_suppressions (email, reason) values (v_to, 'complaint') on conflict do nothing;
    elsif v_state = 'suppressed' or (v_state = 'bounced' and (p_bounce = 'Permanent' or
      (select count(*) from public.email_outbox where recipient = v_to and status = 'bounced' and queued_at > now() - interval '7 days') >= 3)) then
      insert into public.email_suppressions (email, reason, note) values (v_to, 'bounce', app.scrub(p_message)) on conflict do nothing;
    end if;
  end loop;
  return v_state;
end $$;

-- The unsubscribe page. p_choice: org = notices from this sender, all = every notice, none = send them again, null = only look.
create function public.svc_unsubscribe(p_outbox uuid, p_choice text default null) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare m record;
begin
  select b.recipient, b.org_id, o.name into m from public.email_outbox b left join public.orgs o on o.id = b.org_id where b.id = p_outbox and b.kind = 'notice';
  if m.recipient is null then return null; end if;
  if p_choice in ('none','org','all') then
    delete from public.email_suppressions where email = m.recipient and reason = 'unsubscribed' and (org_id is null or org_id = m.org_id);
    if p_choice <> 'none' then
      insert into public.email_suppressions (email, reason, org_id) values (m.recipient, 'unsubscribed', case when p_choice = 'org' then m.org_id end) on conflict do nothing;
    end if;
  end if;
  return jsonb_build_object('org', m.name, 'choice', coalesce((select case when org_id is null then 'all' else 'org' end from public.email_suppressions
    where email = m.recipient and reason = 'unsubscribed' and (org_id is null or org_id = m.org_id) order by org_id nulls first limit 1), 'none'));
end $$;

-- ---------------------------------------------------------------- Portal > System and Email log
create function public.set_email_sending(p_on boolean, p_from text, p_site_url text) returns void
language plpgsql security definer set search_path = '' as $$
begin
  if not app.is_system_admin() then raise exception 'Only a system admin can change this' using errcode = '42501'; end if;
  if p_from !~ '^[^@\s<>",;]+@[^@\s<>",;]+\.[a-zA-Z]{2,}$' then raise exception 'Enter one email address, such as notify@mail.example.org' using errcode = '22023'; end if;
  if p_site_url !~ '^https?://\S+/$' then raise exception 'The site address has to start with https:// and end with /' using errcode = '22023'; end if;
  update public.app_settings set value = to_jsonb(lower(p_from)) where key = 'email_from';
  update public.app_settings set value = to_jsonb(p_site_url) where key = 'site_url';
  update public.app_settings set value = case when p_on then '"send"' else '"log"' end::jsonb where key = 'email_mode';
end $$;

create function public.send_test_email() returns text
language plpgsql security definer set search_path = '' as $$
declare v_to text;
begin
  if not app.is_system_admin() then raise exception 'Only a system admin can do this' using errcode = '42501'; end if;
  if app.setting('email_mode') is distinct from '"send"' then raise exception 'Turn on sending first' using errcode = '22023'; end if;
  select lower(email) into v_to from auth.users where id = auth.uid();
  perform app.queue_email('TEST_EMAIL', (select id from public.orgs where type = 'national'), v_to, '{}', 'test', null, clock_timestamp()::text);
  return v_to;
end $$;

create function public.retry_email(p_id uuid) returns void
language plpgsql security definer set search_path = '' as $$
begin
  update public.email_outbox set status = 'pending', generation = generation + 1, attempts = 0, queued_at = now(), next_attempt_at = now(), last_error = null
  where id = p_id and status = 'failed' and (app.can_edit_org(org_id) or app.is_national(array['arya_admin','system_admin']));
  if not found then raise exception 'Only an email that failed can be sent again' using errcode = '42501'; end if;
end $$;

-- ---------------------------------------------------------------- schedules
-- Both senders are Edge Functions. The address and the secret are in Vault, so nothing runs until setup.md s4 is done.
create extension if not exists pg_net with schema extensions;
create function app.call_function(p_name text) returns void
language plpgsql security definer set search_path = '' as $$
declare v_url text; v_secret text;
begin
  select decrypted_secret into v_url from vault.decrypted_secrets where name = 'functions_url';
  select decrypted_secret into v_secret from vault.decrypted_secrets where name = 'cron_secret';
  if v_url is null or v_secret is null then return; end if;
  perform net.http_post(url := rtrim(v_url, '/') || '/' || p_name, body := '{}'::jsonb,
    headers := jsonb_build_object('content-type', 'application/json', 'x-cron-secret', v_secret), timeout_milliseconds := 60000);
end $$;
create function app.run_senders(p_what text) returns void
language plpgsql security definer set search_path = '' as $$
begin
  if p_what = 'email' and app.setting('email_mode') = '"send"' and exists (select 1 from public.email_outbox
    where (status = 'pending' and next_attempt_at <= now()) or (status = 'sending' and claimed_at < now() - interval '10 minutes')) then
    perform app.call_function('send-email');
  elsif p_what = 'msr' and exists (select 1 from public.msr_sync_queue
    where (status = 'pending' and next_attempt_at <= now()) or (status = 'working' and updated_at < now() - interval '10 minutes')) then
    perform app.call_function('msr-push');
  end if;
end $$;
select cron.schedule('rya-email', '* * * * *', $$select app.run_senders('email')$$);
select cron.schedule('rya-msr-push', '*/5 * * * *', $$select app.run_senders('msr')$$);

revoke execute on function app.is_suppressed(text, text, uuid), app.scrub(text), app.call_function(text), app.run_senders(text) from public, anon, authenticated;
revoke execute on function public.svc_email_claim(int), public.svc_email_result(uuid, int, text, text, text), public.svc_email_event(uuid, text, text[], text, text),
  public.svc_unsubscribe(uuid, text), public.set_email_sending(boolean, text, text), public.send_test_email(), public.retry_email(uuid) from public, anon, authenticated;
grant execute on function public.svc_email_claim(int), public.svc_email_result(uuid, int, text, text, text), public.svc_email_event(uuid, text, text[], text, text), public.svc_unsubscribe(uuid, text) to service_role;
grant execute on function public.set_email_sending(boolean, text, text), public.send_test_email(), public.retry_email(uuid) to authenticated;
