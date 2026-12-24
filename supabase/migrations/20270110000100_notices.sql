-- Phase 4, step 2: a club, a State or a class association writes to its people.
-- Design: email-handling.md s6. Club business, not a newsletter: plain text, two in 7 days, and a second admin agrees to a large one.
-- The sender never sees the addresses. Everyone can stop these notices with the link in each email.

create table public.notices (
  id uuid primary key default gen_random_uuid(),
  org_id uuid not null references public.orgs(id) on delete cascade,
  audience text not null check (audience in ('members','clubs','owners')),
  types text[] not null default '{}',                          -- kinds of membership. Empty = all
  class_id uuid references public.classes(id),                 -- only owners of a boat in this class
  subject text not null check (length(subject) between 1 and 150),
  body text not null check (length(body) between 1 and 5000),
  status text not null check (status in ('waiting','sent','refused')),
  recipients int not null,
  created_at timestamptz not null default now(),
  created_by uuid default auth.uid(),
  decided_by uuid,
  sent_at timestamptz
);
create index notices_org on public.notices (org_id, created_at desc);
select app.audit('notices');
-- Read and written through the functions below only.
alter table public.notices enable row level security;
revoke all on public.notices from anon, authenticated;
grant all on public.notices to service_role;

insert into public.email_templates (code, subject, body, kind) values
  ('NOTICE', '{{subject}}', '{{body}}', 'notice'),
  ('NOTICE_WAITING', 'A notice of {{org}} waits for a second admin', '{{org}} has a notice to {{count}} people. A second admin has to agree before it goes out. Open Portal > Notices to read it.', 'transactional');
insert into public.app_settings (key, value, note) values ('notices_a_day', '300', 'How many emails of notices go out in 24 hours. Gmail allows about 500 a day in all, sign-in emails included.');

-- ---------------------------------------------------------------- who may write, and to whom
create function app.may_notify(p_org uuid) returns boolean
language sql stable security definer set search_path = '' as $$ select app.has_role(p_org, array['club_admin','state_admin','class_registrar']) $$;

-- A junior's notices go to the parent or guardian. A State that has not opened member records has nobody to write to but its clubs.
create function app.notice_people(p_org uuid, p_audience text, p_types text[], p_class uuid) returns setof text
language sql stable security definer set search_path = '' as $$
  with o as (select * from public.orgs where id = p_org),
  members as (
    select distinct sm.person_id from o join public.memberships m on (o.type = 'club' and m.club_id = o.id) or (o.type = 'state' and m.state_id = o.id) or o.type = 'class'
      join public.state_members sm on sm.id = m.state_member_id join public.seasons s on s.id = m.season_id
    where p_audience in ('members','owners') and m.status = 'active' and app.flag('members', m.state_id) and current_date between s.start_date and app.covered_until(s.id)
      and (o.type <> 'class' or o.state_id is null or m.state_id = o.state_id) and (coalesce(cardinality(p_types), 0) = 0 or m.type = any (p_types))
      and ((p_audience = 'members' and p_class is null) or exists (select 1 from public.boat_owners w join public.boats b on b.id = w.boat_id join public.classes k on k.id = b.class_id
        where w.person_id = sm.person_id and w.status = 'current' and b.retired_at is null and (p_class is null or k.id = p_class) and (o.type <> 'class' or k.org_id = coalesce(case when o.state_id is not null then o.parent_id end, o.id)))))
  select distinct e from (
    select lower(app.person_contact(person_id)) as e from members
    union all select r from o join public.orgs c on c.state_id = o.id and c.type = 'club' and c.status = 'active' cross join lateral app.org_recipients(c.id, array['club_admin']) r where p_audience = 'clubs' and o.type = 'state') x
  where e is not null and not app.is_suppressed(e, 'notice', p_org)
$$;
create function app.check_notice(p_org uuid, p_audience text, p_class uuid) returns void
language plpgsql stable security definer set search_path = '' as $$
begin
  if not app.may_notify(p_org) then raise exception 'Only an admin can send a notice' using errcode = '42501'; end if;
  if p_audience is null or not (p_audience = any (case (select type from public.orgs where id = p_org) when 'club' then array['members'] when 'state' then array['members','clubs'] when 'class' then array['owners'] else '{}' end)) then
    raise exception 'Choose who gets the notice' using errcode = '22023'; end if;
end $$;
create function public.notice_count(p_org_id uuid, p_audience text, p_types text[] default '{}', p_class_id uuid default null) returns int
language plpgsql stable security definer set search_path = '' as $$
begin
  perform app.check_notice(p_org_id, p_audience, p_class_id);
  return (select count(*) from app.notice_people(p_org_id, p_audience, p_types, p_class_id));
end $$;

-- ---------------------------------------------------------------- sending
create function app.deliver_notice(p_id uuid) returns int
language plpgsql security definer set search_path = '' as $$
declare n public.notices; v_to text; v_count int := 0;
begin
  select * into n from public.notices where id = p_id;
  for v_to in select * from app.notice_people(n.org_id, n.audience, n.types, n.class_id) loop
    perform app.queue_email('NOTICE', n.org_id, v_to, jsonb_build_object('subject', n.subject, 'body', n.body), 'notice', n.id); v_count := v_count + 1;
  end loop;
  update public.notices set status = 'sent', sent_at = now(), recipients = v_count where id = p_id;
  return v_count;
end $$;
create function public.send_notice(p_org_id uuid, p_audience text, p_types text[], p_class_id uuid, p_subject text, p_body text) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare v_subject text := btrim(regexp_replace(coalesce(p_subject, ''), '\s+', ' ', 'g')); v_body text := btrim(replace(coalesce(p_body, ''), E'\r', ''), E' \n\t'); v_count int; v_id uuid; v_to text;
begin
  perform app.check_notice(p_org_id, p_audience, p_class_id);
  if v_subject = '' or v_body = '' then raise exception 'Enter a subject and a text' using errcode = '22023'; end if;
  if length(v_subject) > 150 or length(v_body) > 5000 then raise exception 'The subject has at most 150 characters, and the text 5,000' using errcode = '22023'; end if;
  perform 1 from public.orgs where id = p_org_id for update;   -- one at a time, so two clicks do not send twice
  if (select count(*) from public.notices where org_id = p_org_id and status <> 'refused' and created_at > now() - interval '7 days') >= 2 then
    raise exception 'You can send two notices in 7 days. Wait, or put it all in the next one' using errcode = '22023'; end if;
  v_count := (select count(*) from app.notice_people(p_org_id, p_audience, p_types, p_class_id));
  if v_count = 0 then raise exception 'Nobody would get this notice' using errcode = '22023'; end if;
  if v_count > 500 and not exists (select 1 from public.user_roles where org_id = p_org_id and role in ('club_admin','state_admin','class_registrar') and starts_at <= now() and (ends_at is null or ends_at > now()) and auth_user_id <> auth.uid()) then
    raise exception 'A notice to more than 500 people needs a second admin to agree. Add one in Access first' using errcode = '22023'; end if;
  insert into public.notices (org_id, audience, types, class_id, subject, body, status, recipients) values (p_org_id, p_audience, coalesce(p_types, '{}'), p_class_id, v_subject, v_body, 'waiting', v_count) returning id into v_id;
  if v_count <= 500 then perform app.deliver_notice(v_id); return jsonb_build_object('status', 'sent', 'count', v_count); end if;
  for v_to in select lower(u.email) from public.user_roles r join auth.users u on u.id = r.auth_user_id where r.org_id = p_org_id and r.role in ('club_admin','state_admin','class_registrar') and r.starts_at <= now() and (r.ends_at is null or r.ends_at > now()) and u.id <> auth.uid() group by 1 loop
    perform app.queue_email('NOTICE_WAITING', p_org_id, v_to, jsonb_build_object('org', (select name from public.orgs where id = p_org_id), 'count', v_count), 'notice', v_id);
  end loop;
  return jsonb_build_object('status', 'waiting', 'count', v_count);
end $$;
create function public.decide_notice(p_id uuid, p_send boolean) returns int
language plpgsql security definer set search_path = '' as $$
declare n public.notices;
begin
  select * into n from public.notices where id = p_id for update;
  if n.id is null or not app.may_notify(n.org_id) then raise exception 'Only an admin can decide this' using errcode = '42501'; end if;
  if n.status <> 'waiting' then raise exception 'This notice is already decided' using errcode = '22023'; end if;
  -- Whoever wrote it can still take it back.
  if p_send and n.created_by = auth.uid() then raise exception 'Someone else has to agree to your notice' using errcode = '42501'; end if;
  update public.notices set decided_by = auth.uid(), status = case when p_send then status else 'refused' end where id = p_id;
  return case when p_send then app.deliver_notice(p_id) else 0 end;
end $$;
create function public.test_notice(p_org_id uuid, p_subject text, p_body text) returns text
language plpgsql security definer set search_path = '' as $$
begin
  if not app.may_notify(p_org_id) then raise exception 'Only an admin can send a notice' using errcode = '42501'; end if;
  if coalesce(btrim(p_subject), '') = '' or coalesce(btrim(p_body), '') = '' then raise exception 'Enter a subject and a text' using errcode = '22023'; end if;
  if not app.within_rate('notice-test:' || auth.uid(), 10, 3600) then raise exception 'You have sent many tests. Try again in an hour' using errcode = '22023'; end if;
  perform app.queue_email('NOTICE', p_org_id, app.my_email(), jsonb_build_object('subject', 'Test: ' || left(p_subject, 150), 'body', left(p_body, 5000)), 'test', null, clock_timestamp()::text);
  return case when app.setting('email_mode') = '"send"' then app.my_email() end;
end $$;
create function public.notice_list(p_org_id uuid) returns jsonb
language sql stable security definer set search_path = '' as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', n.id, 'at', n.created_at, 'audience', n.audience, 'types', n.types, 'class_id', n.class_id, 'subject', n.subject, 'body', n.body, 'status', n.status, 'recipients', n.recipients,
      'mine', n.created_by = auth.uid(), 'by', (select email from auth.users where id = n.created_by), 'gone', t.gone, 'waiting', t.waiting, 'failed', t.failed) order by n.created_at desc), '[]')
  from public.notices n cross join lateral (select count(*) filter (where b.status in ('sent','delivered','logged')) as gone, count(*) filter (where b.status in ('pending','sending')) as waiting, count(*) filter (where b.status in ('failed','bounced','suppressed')) as failed
    from public.email_outbox b where b.entity_type = 'notice' and b.entity_id = n.id and b.code = 'NOTICE') t
  where n.org_id = p_org_id and app.may_notify(p_org_id)
$$;
-- For Home: notices that wait for the person who is looking.
create function public.notices_to_decide() returns table (org_id uuid)
language sql stable security definer set search_path = '' as $$ select n.org_id from public.notices n where n.status = 'waiting' and n.created_by is distinct from auth.uid() and app.may_notify(n.org_id) $$;
create index email_outbox_notice on public.email_outbox (entity_id) where entity_type = 'notice';
create index email_outbox_notice_sent on public.email_outbox (sent_at) where code = 'NOTICE';

-- A notice's addresses stay out of the Email log, because a class registrar may not see them, and a club's log would hold little else.
drop policy read on public.email_outbox;
create policy read on public.email_outbox for select to authenticated using ((code <> 'NOTICE' and app.can_edit_org(org_id)) or app.is_national(array['arya_admin','system_admin']));

-- ---------------------------------------------------------------- as before, and for notices
create or replace function app.email_path(p_code text, p_org uuid, p_type text, p_entity uuid) returns text
language sql stable security definer set search_path = '' as $$
  select coalesce(case
    when p_code = 'NOTICE' then '/inbox'
    when p_code = 'NOTICE_WAITING' then '/org/' || p_org || '/notices'
    when p_code = 'STATEMENT' then '/org/' || p_org || '/fees'
    when p_type = 'ticket' then '/support/' || p_entity
    when p_code in ('NEW_CLUB_SUBMITTED','NOR_SUBMITTED','RESULTS_SUBMITTED','RESULTS_WAITING') then '/org/' || p_org || '/approvals'
    when p_code = 'NOR_TO_ARYA' then '/org/' || p_org || '/nor/' || p_entity
    when p_code in ('NOR_RETURNED','NOR_REMINDER','SI_REMINDER') then (select '/org/' || e.org_id || '/nor/' || e.id from public.events e where e.id = p_entity)
    when p_code in ('RESULTS_RETURNED','RESULTS_PUBLISHED','RESULTS_DUE') then (select '/org/' || e.org_id || '/results/' || e.id from public.events e where e.id = p_entity)
    when p_type = 'season_nor' then (select '/org/' || n.club_id || '/season-nor/' || n.season_id from public.season_nors n where n.id = p_entity) end, '/')
$$;
create or replace function public.svc_email_claim(p_limit int default 20) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare m record; v_out jsonb := '[]'; v_from text := app.setting('email_from') #>> '{}'; v_site text := app.setting('site_url') #>> '{}';
begin
  if app.setting('email_mode') is distinct from '"send"' or coalesce(v_from, '') = '' or coalesce(v_site, '') = '' then return v_out; end if;
  -- A sender that died part way leaves "sending" rows. The same key goes with them, so Resend does not send twice.
  update public.email_outbox set status = 'pending' where status = 'sending' and claimed_at < now() - interval '10 minutes';
  -- Sign-in emails leave through the same account, so notices use only part of what it may send in a day. The rest wait an hour and look again.
  if (select count(*) from public.email_outbox where code = 'NOTICE' and sent_at > now() - interval '24 hours') >= (app.setting('notices_a_day') #>> '{}')::int then
    update public.email_outbox set next_attempt_at = now() + interval '1 hour' where code = 'NOTICE' and status = 'pending' and next_attempt_at <= now();
  end if;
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
      'path', app.email_path(m.code, m.org_id, m.entity_type, m.entity_id));
  end loop;
  return v_out;
end $$;
create or replace function app.run_daily_jobs() returns jsonb
language plpgsql security definer set search_path = '' as $$
declare v jsonb;
begin
  v := jsonb_build_object('reschedules_accepted', app.auto_accept_reschedules(), 'reminders', app.send_reminders(), 'told_arya', app.tell_arya());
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
  delete from public.notices where created_at < now() - interval '2 years';
  delete from public.msr_sync_queue where status = 'done' and updated_at < now() - interval '90 days';
  delete from public.ticket_requests where created_at < now() - interval '7 days';
  delete from public.client_errors where last_seen < now() - interval '30 days';
  delete from cron.job_run_details where end_time < now() - interval '7 days';
  return v;
end $$;

revoke execute on function app.may_notify(uuid), app.notice_people(uuid, text, text[], uuid), app.check_notice(uuid, text, uuid), app.deliver_notice(uuid),
  public.notice_count(uuid, text, text[], uuid), public.send_notice(uuid, text, text[], uuid, text, text), public.decide_notice(uuid, boolean), public.test_notice(uuid, text, text), public.notice_list(uuid), public.notices_to_decide() from public, anon, authenticated;
grant execute on function public.notice_count(uuid, text, text[], uuid), public.send_notice(uuid, text, text[], uuid, text, text), public.decide_notice(uuid, boolean), public.test_notice(uuid, text, text), public.notice_list(uuid), public.notices_to_decide() to authenticated;
