-- Phase 3, step 2: Notice of Race reminders, sailing instructions, and a club's season Notice of Race.
-- Design: state-calendar.md (Event triggers and reminders, Club season NoR).

-- ---------------------------------------------------------------- reminders
-- ARYA sets the days for everyone. A State can have its own.
create table public.event_trigger_rules (
  org_id uuid not null references public.orgs(id) on delete cascade,
  trigger_code text not null check (trigger_code in ('NOR_EARLY','NOR_REQUEST','NOR_WARNING','NOR_OVERDUE','SI_DUE')),
  days int not null check (days between 1 and 180),           -- before the event starts
  active boolean not null default true,
  updated_at timestamptz not null default now(),
  primary key (org_id, trigger_code)
);
create trigger touch before update on public.event_trigger_rules for each row execute function app.touch();
insert into public.event_trigger_rules (org_id, trigger_code, days)
select o.id, c, d from public.orgs o, (values ('NOR_EARLY',56),('NOR_REQUEST',42),('NOR_WARNING',28),('NOR_OVERDUE',14),('SI_DUE',7)) x(c, d) where o.type = 'national';

-- One row for each reminder that went out. An event with a new date is reminded again.
create table public.event_reminders (
  event_id uuid not null references public.events(id) on delete cascade,
  trigger_code text not null,
  start_date date not null,
  sent_at timestamptz not null default now(),
  primary key (event_id, trigger_code, start_date)
);

create function app.trigger_days(p_state uuid, p_code text) returns int
language sql stable security definer set search_path = '' as $$
  select case when r.active then r.days end from public.event_trigger_rules r join public.orgs o on o.id = r.org_id
  where r.trigger_code = p_code and (r.org_id = p_state or o.type = 'national') order by (o.type = 'national') limit 1
$$;

-- The days in use for a State or ARYA. own: the State has set its own.
create function public.reminder_days(p_org_id uuid) returns table (trigger_code text, days int, active boolean, own boolean)
language sql stable security definer set search_path = '' as $$
  select distinct on (r.trigger_code) r.trigger_code, r.days, r.active, r.org_id = p_org_id from public.event_trigger_rules r join public.orgs o on o.id = r.org_id
  where r.org_id = p_org_id or o.type = 'national' order by r.trigger_code, (r.org_id = p_org_id) desc
$$;

-- ---------------------------------------------------------------- papers kept somewhere else
alter table public.events
  add column si_url text check (si_url ~ '^https?://' and length(si_url) <= 500),       -- the sailing instructions
  add column nor_url text check (nor_url ~ '^https?://' and length(nor_url) <= 500);    -- a Notice of Race that was not made in the Portal

-- The host adds the sailing instructions. Only whoever approves the Notice of Race can say that it is somewhere else.
create function public.set_event_papers(p_event_id uuid, p_si_url text, p_nor_url text) returns void
language plpgsql security definer set search_path = '' as $$
declare e public.events; v_si text := nullif(btrim(p_si_url), ''); v_nor text := nullif(btrim(p_nor_url), '');
begin
  if not app.can_write_nor(p_event_id) then raise exception 'You cannot change this event''s papers' using errcode = '42501'; end if;
  select * into e from public.events where id = p_event_id for update;
  if v_nor is distinct from e.nor_url and e.tier <> 'club' and not app.can_decide_nor(e.id) then raise exception 'Only the State or ARYA can link a Notice of Race made somewhere else' using errcode = '42501'; end if;
  if coalesce(v_si, 'https://x') !~ '^https?://' or coalesce(v_nor, 'https://x') !~ '^https?://' then raise exception 'A web address starts with https://' using errcode = '22023'; end if;
  if v_nor is not null and e.nor_url is null then perform app.nor_ready(e.id); end if;
  perform app.allow_guarded(true);
  update public.events set si_url = v_si, nor_url = v_nor, status = case when v_nor is not null and status = 'provisional' then 'sanctioned' else status end where id = e.id;
  perform app.allow_guarded(false);
  if (v_si, v_nor) is distinct from (e.si_url, e.nor_url) then
    insert into public.event_audit (event_id, action, changed_fields, by_user, source)
    values (e.id, 'papers', jsonb_build_object('si_url', jsonb_build_array(e.si_url, v_si), 'nor_url', jsonb_build_array(e.nor_url, v_nor)), auth.uid(), 'portal');
  end if;
end $$;

create function app.host_people(p_event uuid) returns setof text
language sql stable security definer set search_path = '' as $$
  select r.* from public.events e, app.org_recipients(e.org_id, array['club_admin','race_officer','class_registrar','state_admin','regatta_officer','arya_admin','arya_events']) r where e.id = p_event
$$;

-- Each event gets the latest reminder it has reached, once. One that is reached late, because the event was added late, does not bring the earlier ones with it.
create function app.send_reminders() returns int
language plpgsql security definer set search_path = '' as $$
declare e record; v_code text; v_n int := 0; v_mail text; v_waiting boolean; v_left int; v_arya uuid := (select id from public.orgs where type = 'national');
begin
  for e in
    select ev.*, h.name as host, (now() at time zone ev.time_zone)::date as today,
      ev.nor_url is not null or exists (select 1 from public.nors n where n.event_id = ev.id and n.status = 'published') as has_nor
    from public.events ev join public.orgs h on h.id = ev.org_id left join public.schedules sc on sc.id = ev.schedule_id
    where ev.tier <> 'club' and ev.status in ('provisional','sanctioned') and h.status in ('active','lapsed') and (sc.id is null or sc.status = 'published')
      and ev.start_date > (now() at time zone ev.time_zone)::date
  loop
    v_left := e.start_date - e.today;
    if e.has_nor then
      v_code := case when e.si_url is null and v_left <= app.trigger_days(e.state_id, 'SI_DUE') then 'SI_DUE' end;
    else
      select c into v_code from unnest(array['NOR_EARLY','NOR_REQUEST','NOR_WARNING','NOR_OVERDUE']) c where v_left <= app.trigger_days(e.state_id, c) order by app.trigger_days(e.state_id, c) limit 1;
    end if;
    if v_code is null then continue; end if;
    insert into public.event_reminders (event_id, trigger_code, start_date) values (e.id, v_code, e.start_date) on conflict do nothing;
    if not found then continue; end if;
    v_n := v_n + 1;
    -- While it waits for approval, the ones to remind are those who approve it.
    v_waiting := v_code <> 'SI_DUE' and exists (select 1 from public.nors n where n.event_id = e.id and n.status = 'submitted');
    for v_mail in
      select * from app.host_people(e.id) where not v_waiting
      union select * from app.org_recipients(app.nor_approver(e.id), array['state_admin','regatta_officer','arya_admin','arya_events']) where v_waiting or v_code in ('NOR_EARLY','NOR_WARNING','NOR_OVERDUE')
      union select * from app.org_recipients(v_arya, array['arya_events']) where v_code = 'NOR_OVERDUE'
    loop
      perform app.queue_email(case when v_code = 'SI_DUE' then 'SI_REMINDER' else 'NOR_REMINDER' end, coalesce(e.state_id, e.org_id), v_mail,
        jsonb_build_object('event', e.name, 'host', e.host, 'dates', app.event_dates(e.id), 'days', v_left || case when v_left = 1 then ' day' else ' days' end,
          'note', case when v_waiting then 'It has been written and is waiting to be approved.' else '' end), 'event', e.id, v_code || e.start_date);
    end loop;
  end loop;
  return v_n;
end $$;

-- ---------------------------------------------------------------- a club's season
-- One notice for a club's regular racing. It goes straight to ARYA (John, 14 Dec), for insurance.
create table public.season_nors (
  id uuid primary key default gen_random_uuid(),
  club_id uuid not null references public.orgs(id) on delete cascade,
  season_id uuid not null references public.seasons(id),
  version int not null check (version > 0),
  status text not null default 'draft' check (status in ('draft','published','replaced')),
  details jsonb not null default '{}',                        -- what the club fills in, see app.clean_season
  facts jsonb,                                                -- the pattern, series and race days when this version was published
  told jsonb,                                                 -- the race days ARYA has been told about
  changed text check (length(changed) <= 1000),
  published_by uuid, published_at timestamptz,
  to_arya_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  created_by uuid default auth.uid(),
  unique (club_id, season_id, version),
  check ((status = 'draft') = (published_at is null) and (published_at is null) = (facts is null))
);
create unique index season_nors_draft on public.season_nors (club_id, season_id) where status = 'draft';
create unique index season_nors_out on public.season_nors (club_id, season_id) where status = 'published';
create trigger touch before update on public.season_nors for each row execute function app.touch();
select app.audit('season_nors', 'names'), app.audit('event_trigger_rules');

create function app.can_write_season(p_club uuid) returns boolean
language sql stable security definer set search_path = '' as $$
  select exists (select 1 from public.orgs o where o.id = p_club and o.type = 'club' and o.status in ('active','lapsed')
    and (app.is_system_admin() or app.has_role(o.id, array['club_admin','race_officer']) or app.has_state_role(o.state_id, array['state_admin','regatta_officer'])))
$$;

create function app.season_days(p_club uuid, p_season uuid) returns jsonb
language sql stable security definer set search_path = '' as $$
  select coalesce(jsonb_agg(jsonb_build_object('date', e.start_date, 'time', to_char(e.start_time, 'HH24:MI'), 'name', e.name) order by e.start_date, e.start_time, e.name), '[]')
  from public.events e join public.seasons s on s.id = p_season
  where e.org_id = p_club and e.tier = 'club' and e.start_date between s.start_date and s.end_date and e.status not in ('withdrawn','postponed')
$$;
create function app.season_facts(p_club uuid, p_season uuid) returns jsonb
language sql stable security definer set search_path = '' as $$
  select jsonb_build_object('club', o.name, 'state', coalesce(st.legal_name, st.name), 'state_slug', st.slug, 'season', s.label, 'start_date', s.start_date, 'end_date', s.end_date,
    'patterns', coalesce((select jsonb_agg(jsonb_build_object('name', p.name, 'weekday', p.weekday, 'weeks', p.week_of_month, 'months', p.months, 'slots', p.time_slots, 'venue', v.name, 'address', v.address, 'skipped', x.exceptions,
        'series', coalesce((select jsonb_agg(jsonb_build_object('name', r.name, 'class', k.name, 'scoring', r.scoring, 'weeks', r.week_of_month, 'months', r.months, 'start', to_char(r.slot_start, 'HH24:MI')) order by r.slot_start, r.name)
          from public.club_series r join public.classes k on k.id = r.class_id where r.schedule_id = p.id and r.active), '[]')) order by p.name)
      from public.club_schedule_seasons x join public.club_schedules p on p.id = x.schedule_id left join public.venues v on v.id = p.venue_id where x.club_id = o.id and x.season_id = s.id), '[]'),
    'venues', coalesce((select jsonb_agg(distinct concat_ws(', ', coalesce(v.name, e.venue_text), v.address)) from public.events e left join public.venues v on v.id = e.venue_id
      where e.org_id = o.id and e.tier = 'club' and e.start_date between s.start_date and s.end_date and e.status not in ('withdrawn','postponed') and coalesce(v.name, e.venue_text) is not null), '[]'),
    'days', app.season_days(o.id, s.id))
  from public.orgs o join public.orgs st on st.id = o.state_id join public.seasons s on s.org_id = o.state_id where o.id = p_club and s.id = p_season
$$;
create function public.season_facts(p_club_id uuid, p_season_id uuid) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
begin
  if not app.can_read_org(p_club_id) then raise exception 'You cannot see this club''s season' using errcode = '42501'; end if;
  return app.season_facts(p_club_id, p_season_id);
end $$;

create function app.clean_season(p jsonb) returns jsonb
language plpgsql immutable set search_path = '' as $$
declare v jsonb := '{}'; f record; t text;
begin
  for f in select * from (values ('eligibility',2000), ('instructions',2000), ('notes',4000), ('contact_name',120), ('contact_email',254), ('contact_phone',40), ('contact_public',3)) x(k, size) loop
    t := btrim(replace(coalesce(p ->> f.k, ''), E'\r', ''), E' \n\t');
    if t = '' then continue; end if;
    if length(t) > f.size then raise exception 'One of the texts is longer than % characters', f.size using errcode = '22023'; end if;
    v := v || jsonb_build_object(f.k, t);
  end loop;
  return case when v ->> 'contact_public' = 'yes' then v else v - 'contact_public' end;
end $$;

create function public.save_season_nor(p_club_id uuid, p_season_id uuid, p_details jsonb, p_changed text default null) returns uuid
language plpgsql security definer set search_path = '' as $$
declare v_id uuid; v_details jsonb;
begin
  if not app.can_write_season(p_club_id) then raise exception 'You cannot write this club''s season Notice of Race' using errcode = '42501'; end if;
  if app.season_facts(p_club_id, p_season_id) is null then raise exception 'That season belongs to another state' using errcode = '22023'; end if;
  v_details := app.clean_season(p_details);
  perform 1 from public.orgs where id = p_club_id for update;
  update public.season_nors set details = v_details, changed = left(nullif(btrim(p_changed), ''), 1000) where club_id = p_club_id and season_id = p_season_id and status = 'draft' returning id into v_id;
  if v_id is null then
    insert into public.season_nors (club_id, season_id, version, details, changed)
    values (p_club_id, p_season_id, 1 + coalesce((select max(version) from public.season_nors where club_id = p_club_id and season_id = p_season_id), 0), v_details, left(nullif(btrim(p_changed), ''), 1000)) returning id into v_id;
  end if;
  return v_id;
end $$;

create function app.season_to_arya(p_id uuid) returns int
language plpgsql security definer set search_path = '' as $$
declare n public.season_nors; v_mail text; v_count int := 0; v_arya uuid := (select id from public.orgs where type = 'national');
begin
  select * into n from public.season_nors where id = p_id;
  for v_mail in select * from app.org_recipients(v_arya, array['arya_admin','arya_events']) loop
    perform app.queue_email('SEASON_NOR', v_arya, v_mail, jsonb_build_object('club', n.facts ->> 'club', 'season', n.facts ->> 'season', 'count', jsonb_array_length(n.facts -> 'days'), 'version', n.version,
      'page', (select rtrim(coalesce(app.setting('site_url') #>> '{}', ''), '/') || '/' || st.slug || '/c/' || o.slug || '/season/' || (n.facts ->> 'season') || '/' from public.orgs o join public.orgs st on st.id = o.state_id where o.id = n.club_id)),
      'season_nor', n.id, clock_timestamp()::text);
    v_count := v_count + 1;
  end loop;
  if v_count > 0 then update public.season_nors set to_arya_at = now(), told = facts -> 'days' where id = n.id; end if;
  return v_count;
end $$;

create function public.publish_season_nor(p_id uuid) returns void
language plpgsql security definer set search_path = '' as $$
declare n public.season_nors; v_facts jsonb; v text[] := '{}'; d jsonb; k record;
begin
  select * into n from public.season_nors where id = p_id;
  if n.id is null or not app.can_write_season(n.club_id) then raise exception 'You cannot publish this Notice of Race' using errcode = '42501'; end if;
  perform 1 from public.orgs where id = n.club_id for update;
  select * into n from public.season_nors where id = p_id;
  if n.status <> 'draft' then raise exception 'This version is published already' using errcode = '22023'; end if;
  v_facts := app.season_facts(n.club_id, n.season_id); d := n.details;
  if jsonb_array_length(v_facts -> 'days') = 0 then v := v || 'race days in the calendar for this season'::text; end if;
  for k in select * from (values (1,'contact_name','a contact''s name'), (2,'contact_email','a contact''s email address'), (3,'eligibility','who can race'), (4,'instructions','where to find the sailing instructions')) x(i, f, label) order by i loop
    if d ->> k.f is null then v := v || k.label::text; end if;
  end loop;
  if d ->> 'contact_email' !~ '^[^@\s]+@[^@\s]+\.[^@\s]+$' then v := v || 'a full email address for the contact'::text; end if;
  if n.changed is null and exists (select 1 from public.season_nors where club_id = n.club_id and season_id = n.season_id and status = 'published') then v := v || 'what has changed since the last version'::text; end if;
  if cardinality(v) > 0 then raise exception 'Still needed: %', array_to_string(v, '; ') using errcode = '22023'; end if;
  update public.season_nors set status = 'replaced' where club_id = n.club_id and season_id = n.season_id and status = 'published';
  update public.season_nors set status = 'published', facts = v_facts, published_at = now(), published_by = auth.uid() where id = n.id;
  update public.club_schedule_seasons set status = 'submitted' where club_id = n.club_id and season_id = n.season_id and status = 'rolled_forward';
  perform app.season_to_arya(n.id);
end $$;

create function public.delete_season_nor(p_id uuid) returns void
language plpgsql security definer set search_path = '' as $$
begin
  if not coalesce(app.can_write_season((select club_id from public.season_nors where id = p_id)), false) then raise exception 'You cannot change this Notice of Race' using errcode = '42501'; end if;
  delete from public.season_nors where id = p_id and status = 'draft';
  if not found then raise exception 'Only a draft can be deleted' using errcode = '22023'; end if;
end $$;

-- ARYA hears about race days that were added, moved or dropped since, without a new version (agreed 14 Dec). Also sends what could not go before, because ARYA had nobody to send it to.
create function app.tell_arya() returns int
language plpgsql security definer set search_path = '' as $$
declare n public.season_nors; e uuid; v_now jsonb; v_text text; v_mail text; v_sum int := 0; v_arya uuid := (select id from public.orgs where type = 'national');
begin
  for e in select x.id from public.nors x join public.events ev on ev.id = x.event_id where x.status = 'published' and x.to_arya_at is null and ev.tier in ('state','regional') and ev.end_date >= current_date loop v_sum := v_sum + app.nor_to_arya(e); end loop;
  for n in select x.* from public.season_nors x join public.seasons s on s.id = x.season_id where x.status = 'published' and s.end_date >= current_date loop
    if n.to_arya_at is null then v_sum := v_sum + app.season_to_arya(n.id); continue; end if;
    v_now := app.season_days(n.club_id, n.season_id);
    if v_now = n.told then continue; end if;
    select string_agg(line, E'\n' order by d, line) into v_text from (
      select a ->> 'date' as d, 'Added: ' || to_char((a ->> 'date')::date, 'FMDD Mon YYYY') || coalesce(' ' || (a ->> 'time'), '') || ', ' || (a ->> 'name') as line from jsonb_array_elements(v_now) a where not n.told @> jsonb_build_array(a)
      union all select a ->> 'date', 'Dropped: ' || to_char((a ->> 'date')::date, 'FMDD Mon YYYY') || coalesce(' ' || (a ->> 'time'), '') || ', ' || (a ->> 'name') from jsonb_array_elements(n.told) a where not v_now @> jsonb_build_array(a)) c;
    update public.season_nors set told = v_now where id = n.id;
    if v_text is null then continue; end if;
    for v_mail in select * from app.org_recipients(v_arya, array['arya_admin','arya_events']) loop
      perform app.queue_email('SEASON_CHANGED', v_arya, v_mail, jsonb_build_object('club', n.facts ->> 'club', 'season', n.facts ->> 'season', 'note', left(v_text, 6000)), 'season_nor', n.id, clock_timestamp()::text);
      v_sum := v_sum + 1;
    end loop;
  end loop;
  return v_sum;
end $$;

-- ---------------------------------------------------------------- emails
insert into public.email_templates (code, subject, body, kind, name, about, area, level, fields, needs) values
  ('NOR_REMINDER', 'Notice of Race needed: {{event}}', E'{{event}}, run by {{host}}, starts in {{days}}, on {{dates}}. Its Notice of Race is not published yet. {{note}}\n\nOpen the event''s Notice of Race in the Portal to write it, or to check it.', 'notice', 'Notice of Race reminder', 'The host, and the State when it is late. The State chooses the days in Key dates.', 'Calendar', 'state', '{event,host,dates,days,note}', '{event,days}'),
  ('SI_REMINDER', 'Sailing instructions needed: {{event}}', E'{{event}} starts in {{days}}, on {{dates}}. Its page has no sailing instructions yet.\n\nAdd their web address on the event''s Notice of Race screen in the Portal.', 'notice', 'Sailing instructions reminder', 'The host, in the last week.', 'Calendar', 'state', '{event,host,dates,days}', '{event,days}'),
  ('SEASON_NOR', 'Season Notice of Race: {{club}}, {{season}}', E'{{club}} has published its season Notice of Race for {{season}}, with {{count}} race sessions. This is version {{version}}.\n\nRead it, print it or save it as a PDF here. A new version shows within an hour or so:\n{{page}}', 'transactional', null, null, null, null, '{}', '{}'),
  ('SEASON_CHANGED', 'Race days changed: {{club}}, {{season}}', E'These race days of {{club}} have changed since its season Notice of Race for {{season}}:\n\n{{note}}', 'transactional', null, null, null, null, '{}', '{}');

-- Where the button in an email leads. Later steps add to this, and not to the sender below.
create function app.email_path(p_code text, p_org uuid, p_type text, p_entity uuid) returns text
language sql stable security definer set search_path = '' as $$
  select coalesce(case
    when p_type = 'ticket' then '/support/' || p_entity
    when p_code in ('NEW_CLUB_SUBMITTED','NOR_SUBMITTED') then '/org/' || p_org || '/approvals'
    when p_code = 'NOR_TO_ARYA' then '/org/' || p_org || '/nor/' || p_entity
    when p_code in ('NOR_RETURNED','NOR_REMINDER','SI_REMINDER') then (select '/org/' || e.org_id || '/nor/' || e.id from public.events e where e.id = p_entity)
    when p_type = 'season_nor' then (select '/org/' || n.club_id || '/season-nor/' || n.season_id from public.season_nors n where n.id = p_entity) end, '/')
$$;
create or replace function public.svc_email_claim(p_limit int default 20) returns jsonb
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
      'path', app.email_path(m.code, m.org_id, m.entity_type, m.entity_id));
  end loop;
  return v_out;
end $$;

-- The daily work, with the reminders first.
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
  delete from public.msr_sync_queue where status = 'done' and updated_at < now() - interval '90 days';
  delete from public.ticket_requests where created_at < now() - interval '7 days';
  delete from public.client_errors where last_seen < now() - interval '30 days';
  delete from cron.job_run_details where end_time < now() - interval '7 days';
  return v;
end $$;

-- ---------------------------------------------------------------- what the public sees
create or replace view public.calendar_public with (security_barrier) as
  select e.id, e.name, e.start_date, e.end_date, e.start_time, e.end_time, e.time_zone, e.tier, e.status,
    e.show_on_state, e.description, e.entry_url, e.source_url, e.sequence, e.updated_at,
    h.id as host_id, h.name as host_name, h.short_name as host_short_name, h.slug as host_slug, h.type as host_type,
    s.slug as state_slug, s.region_code as state_code,
    v.name as venue_name, v.address as venue_address, v.lat as venue_lat, v.lng as venue_lng,
    coalesce(v.name, e.venue_text) as venue_label,
    coalesce((select array_agg(k.code order by k.sort) from public.classes k where k.id = any (e.class_ids)), '{}') as classes,
    -- The old date stays visible for 14 days after a move.
    case when e.moved_at > now() - interval '14 days' then lower(e.replaced_dates) end as moved_from_start,
    case when e.moved_at > now() - interval '14 days' then upper(e.replaced_dates) - 1 end as moved_from_end,
    r.to_start as proposed_start, r.to_end as proposed_end,
    e.results_url, e.nor_url, e.si_url,
    -- The start is close and there is still no Notice of Race.
    coalesce(e.tier <> 'club' and e.status in ('provisional','sanctioned') and e.nor_url is null and e.start_date >= (now() at time zone e.time_zone)::date
      and not exists (select 1 from public.nors n where n.event_id = e.id and n.status = 'published')
      and e.start_date - (now() at time zone e.time_zone)::date <= (select case when t.active then t.days end from public.event_trigger_rules t join public.orgs o on o.id = t.org_id
        where t.trigger_code = 'NOR_OVERDUE' and (t.org_id = e.state_id or o.type = 'national') order by (o.type = 'national') limit 1), false) as nor_late
  from public.events e
  join public.orgs h on h.id = e.org_id
  left join public.orgs s on s.id = e.state_id
  left join public.venues v on v.id = e.venue_id
  left join public.schedules sc on sc.id = e.schedule_id
  left join public.event_reschedules r on r.event_id = e.id and r.status = 'pending'
  where h.status in ('active','lapsed') and (sc.id is null or sc.status = 'published');

create view public.season_nor_public with (security_barrier) as
  select n.club_id, n.version, n.published_at, n.changed, n.facts, case when n.details ->> 'contact_public' = 'yes' then n.details else n.details - array['contact_email','contact_phone'] end as details
  from public.season_nors n join public.orgs o on o.id = n.club_id where n.status = 'published' and o.status in ('active','lapsed');

-- ---------------------------------------------------------------- access
alter table public.event_trigger_rules enable row level security;
alter table public.event_reminders enable row level security;
alter table public.season_nors enable row level security;
revoke all on public.event_trigger_rules, public.event_reminders, public.season_nors from anon, authenticated;
grant select, insert, update, delete on public.event_trigger_rules to authenticated;
grant select on public.event_reminders, public.season_nors to authenticated;
grant all on public.event_trigger_rules, public.event_reminders, public.season_nors to service_role;
create policy read on public.event_trigger_rules for select to authenticated using (true);
create policy write on public.event_trigger_rules for all to authenticated
  using (app.is_system_admin() or app.has_state_role(org_id, array['state_admin','regatta_officer']) or (app.is_national(array['arya_admin','arya_events']) and app.has_role(org_id, array['arya_admin','arya_events'])))
  with check (exists (select 1 from public.orgs o where o.id = org_id and o.type in ('national','state')) and
    (app.is_system_admin() or app.has_state_role(org_id, array['state_admin','regatta_officer']) or (app.is_national(array['arya_admin','arya_events']) and app.has_role(org_id, array['arya_admin','arya_events']))));
create policy read on public.event_reminders for select to authenticated using (app.can_read_event(event_id));
create policy read on public.season_nors for select to authenticated using (app.can_read_org(club_id));
revoke all on public.season_nor_public from anon, authenticated;
grant select on public.season_nor_public to anon, authenticated, service_role;

revoke execute on function app.trigger_days(uuid, text), app.host_people(uuid), app.send_reminders(), app.season_days(uuid, uuid), app.season_facts(uuid, uuid), app.clean_season(jsonb), app.season_to_arya(uuid), app.tell_arya(),
  app.email_path(text, uuid, text, uuid) from public, anon, authenticated;
revoke execute on function app.can_write_season(uuid) from public, anon, authenticated;
revoke execute on function public.set_event_papers(uuid, text, text), public.season_facts(uuid, uuid), public.save_season_nor(uuid, uuid, jsonb, text), public.publish_season_nor(uuid), public.delete_season_nor(uuid), public.reminder_days(uuid) from public, anon;
grant execute on function public.set_event_papers(uuid, text, text), public.season_facts(uuid, uuid), public.save_season_nor(uuid, uuid, jsonb, text), public.publish_season_nor(uuid), public.delete_season_nor(uuid), public.reminder_days(uuid) to authenticated;

-- ---------------------------------------------------------------- help
insert into public.help_articles (org_id, slug, audience, category, title, body_md, status, sort)
select id, 'season-notice-of-race', 'public', 'Events', 'Send your club''s season to ARYA',
$md$One season Notice of Race covers your club's regular racing. ARYA uses it for insurance.

1. Put the season's race days in your club's **Calendar**. **Season** in the Portal can do it from a pattern, such as every Saturday.
2. In the Portal, open **Season notice**, choose the season and fill in the form.
3. Choose **Publish and send to ARYA**.

It has its own page on your club's site, where anyone can print it or save it as a PDF.

**When a race day changes**, change it in the calendar. ARYA is told, so you do not send a new version. Write a new version when who can race, the contact or the sailing instructions change.$md$, 'published', 56
from public.orgs where type = 'national';
update public.help_articles set body_md = body_md || $md$

**Reminders** go to the host 8, 6, 4 and 2 weeks before a State, Regional or National event that has no Notice of Race. A State can choose other days in **Key dates**.

**Sailing instructions:** add their web address on the same screen. They show on the event's page.$md$ where slug = 'notice-of-race' and body_md not like '%**Reminders** go%';
