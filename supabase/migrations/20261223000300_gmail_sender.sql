-- Email can go through Gmail as well as Resend: the send-email function picks by the Send from address.
-- The same rules as before, with messages that fit both.
-- p_http: the answer from the email service, as an HTTP number, 0 = no answer, -1 = not tried because an earlier one in the batch failed.
create or replace function public.svc_email_result(p_id uuid, p_http int, p_error text default null, p_message text default null, p_provider_id text default null) returns text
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
    perform app.log_fault('error', 'integration', 'EMAIL_REFUSED', 'The email service refused to send: ' || v_err);
  elsif p_http = 429 and p_error like '%quota%' then
    v_at := date_trunc('day', now() at time zone 'UTC') at time zone 'UTC' + interval '1 day 5 minutes';
    perform app.log_fault('warn', 'integration', 'EMAIL_QUOTA', 'The daily email limit is used up. Emails wait until the next day.');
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

-- The draft policy, only where nobody has changed that part yet.
update public.privacy_policies set body_md = replace(body_md,
  'Emails are sent by Resend, a company in the United States, which keeps a copy of each email for a time.',
  'During the pilot, emails are sent through a Gmail account run by a system admin, and that account keeps a copy of each email. Google may store them outside Australia.')
where status = 'draft' and version = '1';
