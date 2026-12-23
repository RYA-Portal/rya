-- Phase 3, step 1: the Notice of Race.
-- Design: arya-features-placeholders.md ARYA-08, state-calendar.md (Sanctioning).
-- An NoR belongs to an event that is already in the calendar and never creates or moves one. The dates, times, venue and classes come from the event.
-- It asks what ARYA's Notice of Race form asks, and makes the ARYA Standard Notice of Race (Ver 1.4): see site/assets/nor.js.
-- The State checks and approves the NoR of a State or Regional event, which sends it to ARYA. ARYA approves that of a National event. A club's own events need no approval.

create table public.nors (
  id uuid primary key default gen_random_uuid(),
  event_id uuid not null references public.events(id) on delete cascade,
  version int not null check (version > 0),
  status text not null default 'draft' check (status in ('draft','submitted','returned','published','replaced')),
  details jsonb not null default '{}',                        -- what the host fills in, see app.clean_nor
  facts jsonb,                                                -- what the calendar said when this version was published
  changed text check (length(changed) <= 1000),               -- from version 2: what is different
  comment text,                                               -- why it was sent back
  submitted_by uuid, submitted_at timestamptz,
  decided_by uuid, decided_at timestamptz,
  published_at timestamptz,
  to_arya_at timestamptz,                                     -- State and Regional events: when it was sent to ARYA
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  created_by uuid default auth.uid(),
  unique (event_id, version),
  check ((status in ('published','replaced')) = (published_at is not null and facts is not null))
);
create unique index nors_open on public.nors (event_id) where status in ('draft','submitted','returned');
create unique index nors_published on public.nors (event_id) where status = 'published';
create trigger touch before update on public.nors for each row execute function app.touch();
-- Field names only: the contact's email address and phone number stay out of the change log.
select app.audit('nors', 'names');

-- The State associations' full names, as the standard document writes them.
alter table public.orgs add column legal_name text check (length(legal_name) between 2 and 160);
update public.orgs o set legal_name = x.n from (values ('ACT','Australian Capital Territory Radio Sailing'), ('NSW','New South Wales Radio Yachting Association Inc'), ('QLD','Queensland Radio Yachting Association Incorporated'),
  ('WA','Radio Sailing Association Western Australia'), ('SA','South Australian Radio Yachting Association'), ('TAS','Radio Sailing Tasmania'), ('VIC','Victorian Radio Yachting Association')) x(c, n)
  where o.type = 'state' and o.region_code = x.c;

-- ---------------------------------------------------------------- who
create function app.can_write_nor(p_event uuid) returns boolean
language sql stable security definer set search_path = '' as $$
  select exists (select 1 from public.events e where e.id = p_event and (app.is_system_admin()
    or app.has_role(e.org_id, array['club_admin','race_officer','class_registrar'])
    or (e.tier = 'national' and app.is_national(array['arya_admin','arya_events']))
    or (e.tier <> 'national' and app.has_state_role(e.state_id, array['state_admin','regatta_officer']))))
$$;
-- Who has to approve it. Nobody for a club's own event.
create function app.nor_approver(p_event uuid) returns uuid
language sql stable security definer set search_path = '' as $$
  select case e.tier when 'national' then (select id from public.orgs where type = 'national') when 'club' then null else e.state_id end from public.events e where e.id = p_event
$$;
create function app.can_decide_nor(p_event uuid) returns boolean
language sql stable security definer set search_path = '' as $$
  select exists (select 1 from public.events e where e.id = p_event and e.tier <> 'club' and (app.is_system_admin()
    or app.is_national(array['arya_admin','arya_events'])
    or (e.tier <> 'national' and app.has_state_role(e.state_id, array['state_admin','regatta_officer']))))
$$;

-- ---------------------------------------------------------------- what is in it
create function app.nor_facts(p_event uuid) returns jsonb
language sql stable security definer set search_path = '' as $$
  select jsonb_build_object('template', '1.4', 'name', e.name, 'host', h.name, 'tier', e.tier, 'state', (select coalesce(s.legal_name, s.name) from public.orgs s where s.id = e.state_id and s.id <> h.id), 'state_host', h.type <> 'club', 'start_date', e.start_date, 'end_date', e.end_date,
    'venue', coalesce(v.name, e.venue_text), 'address', v.address,
    'classes', coalesce((select jsonb_agg(k.code order by k.sort) from public.classes k where k.id = any (e.class_ids)), '[]'),
    'class_names', coalesce((select jsonb_agg(k.name order by k.sort) from public.classes k where k.id = any (e.class_ids)), '[]'))
  from public.events e join public.orgs h on h.id = e.org_id left join public.venues v on v.id = e.venue_id where e.id = p_event
$$;

-- For the Portal's preview. A club cannot read its State's details, only the names that go in the document.
create function public.nor_facts(p_event_id uuid) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
begin
  if not app.can_read_event(p_event_id) then raise exception 'You cannot see this event' using errcode = '42501'; end if;
  return app.nor_facts(p_event_id) || jsonb_build_object('approver', (select jsonb_build_object('id', id, 'name', name) from public.orgs where id = app.nor_approver(p_event_id)));
end $$;

-- Keeps the fields the form has, each in its own format, and nothing else.
create function app.clean_nor(p jsonb) returns jsonb
language plpgsql immutable set search_path = '' as $$
declare v jsonb := '{}'; f record; t text; d jsonb; o jsonb; v_days jsonb := '[]';
begin
  for f in select * from (values
    ('ranking','yes,no',0), ('entry_method','online,form,either',0), ('late_entry','none,paid,paid_before',0), ('other_fees','none,notes,adfrsa_in,adfrsa_there,adfrsa_no',0), ('scoring','hms,shrs',0),
    ('launching','wet,dry,both',0), ('arbitration','yes,no',0), ('catering','drinks,no_drinks,cafe_or_own,cafe,own',0), ('contact_public','yes',0),
    ('entry_closes','date',0), ('entry_closes_time','time',0), ('entry_final','date',0), ('entry_final_time','time',0), ('fee','money',0), ('late_fee','money',0),
    ('entry_site','text',300), ('payment','text',1000), ('presentation','text',500), ('prizes','text',1000), ('venue_detail','text',1000), ('notes','text',4000),
    ('contact_name','text',120), ('contact_email','text',254), ('contact_phone','text',40)) x(k, kind, size) loop
    t := btrim(replace(coalesce(p ->> f.k, ''), E'\r', ''), E' \n\t');
    if t = '' then continue; end if;
    if f.kind = 'text' and length(t) > f.size then raise exception 'One of the texts is longer than % characters', f.size using errcode = '22023'; end if;
    if f.kind = 'money' and t::int not between 0 and 9999 then raise exception 'A fee is from $0 to $9,999, in whole dollars' using errcode = '22023'; end if;
    if f.kind not in ('text','money','date','time') and t <> all (string_to_array(f.kind, ',')) then raise exception 'Choose an answer from the list' using errcode = '22023'; end if;
    v := v || jsonb_build_object(f.k, case f.kind when 'date' then to_char(t::date, 'YYYY-MM-DD') when 'time' then to_char(t::time, 'HH24:MI') when 'money' then t::int::text else t end);
  end loop;
  -- One entry for each racing day, in order. Registration and measurement are on the first day.
  if jsonb_typeof(p -> 'days') = 'array' then
    for d in select x from jsonb_array_elements(p -> 'days') with ordinality y(x, i) order by i limit 14 loop
      o := '{}';
      foreach t in array array['reg_from','reg_to','measure_from','measure_to','briefing','first','last'] loop
        if nullif(btrim(d ->> t), '') is not null then o := o || jsonb_build_object(t, to_char((d ->> t)::time, 'HH24:MI')); end if;
      end loop;
      v_days := v_days || jsonb_build_array(o);
    end loop;
  end if;
  return v || jsonb_build_object('days', v_days);
exception when invalid_datetime_format or datetime_field_overflow or invalid_text_representation or numeric_value_out_of_range then
  raise exception 'Check the dates, times and fees' using errcode = '22023';
end $$;

-- What is still missing before it can go to the State or the public. These are the answers ARYA's form makes you give.
create function app.nor_missing(p_event uuid, p_details jsonb) returns text[]
language plpgsql stable security definer set search_path = '' as $$
declare f jsonb := app.nor_facts(p_event); d jsonb := p_details; v text[] := '{}'; x record; o jsonb; n int := (f ->> 'end_date')::date - (f ->> 'start_date')::date + 1; v_day text;
begin
  if f ->> 'venue' is null then v := v || 'the venue, in the calendar event'::text; end if;
  if jsonb_array_length(f -> 'classes') = 0 then v := v || 'the class, in the calendar event'::text; end if;
  for x in select * from (values (1,'contact_name','the event organiser''s name'), (2,'contact_email','the event organiser''s email address'), (3,'contact_phone','the event organiser''s phone number'),
    (4,'ranking','whether it is a ranking event'), (5,'entry_method','how to enter'), (6,'entry_closes','the day entries close'), (7,'entry_closes_time','the time entries close'), (8,'late_entry','the late entry conditions'),
    (9,'entry_final','the day no more entries are taken'), (10,'entry_final_time','the time no more entries are taken'), (11,'fee','the entry fee'), (12,'other_fees','the other fees'), (13,'payment','how to pay'),
    (14,'presentation','the presentation'), (15,'catering','the catering'), (16,'venue_detail','the detailed venue location'), (17,'launching','the launching'), (18,'arbitration','whether arbitration is used'),
    (19,'scoring','the scoring system'), (20,'prizes','the prizes')) y(i, k, label) order by i loop
    if d ->> x.k is null then v := v || x.label::text; end if;
  end loop;
  if d ->> 'contact_email' !~ '^[^@\s]+@[^@\s]+\.[^@\s]+$' then v := v || 'a full email address for the event organiser'::text; end if;
  if d ->> 'entry_method' in ('online','either') and d ->> 'entry_site' is null then v := v || 'the website to enter at'::text; end if;
  if d ->> 'late_entry' in ('paid','paid_before') and d ->> 'late_fee' is null then v := v || 'the late fee, which can be 0'::text; end if;
  if d ->> 'other_fees' = 'notes' and d ->> 'notes' is null then v := v || 'the other fees, in the notes'::text; end if;
  if (d ->> 'entry_closes')::date > (f ->> 'end_date')::date or (d ->> 'entry_final')::date > (f ->> 'end_date')::date then v := v || 'closing days for entries that are not after the event'::text; end if;
  if (d ->> 'entry_final')::date + (d ->> 'entry_final_time')::time < (d ->> 'entry_closes')::date + (d ->> 'entry_closes_time')::time then v := v || 'a last time for entries that is not before they close'::text; end if;
  for i in 0 .. least(n, 14) - 1 loop
    o := coalesce(d -> 'days' -> i, '{}'); v_day := case when n > 1 then ' on day ' || (i + 1) else '' end;
    if i = 0 and not (o ?& array['reg_from','reg_to','measure_from','measure_to']) then v := v || ('the registration and measurement times' || v_day); end if;
    if not (o ?& array['briefing','first','last']) then v := v || ('the briefing, first race and last heat times' || v_day);
    elsif (o ->> 'last') <= (o ->> 'first') then v := v || ('a last heat time after the first race' || v_day); end if;
  end loop;
  return v;
end $$;

-- ---------------------------------------------------------------- writing it
-- Changes the open version, or starts the next one.
create function public.save_nor(p_event_id uuid, p_details jsonb, p_changed text default null) returns uuid
language plpgsql security definer set search_path = '' as $$
declare e public.events; n public.nors; v_details jsonb;
begin
  if not app.can_write_nor(p_event_id) then raise exception 'You cannot write the Notice of Race for this event' using errcode = '42501'; end if;
  select * into e from public.events where id = p_event_id for update;
  if e.status in ('withdrawn','completed') then raise exception 'This event is over or cancelled' using errcode = '22023'; end if;
  v_details := app.clean_nor(p_details);
  select * into n from public.nors where event_id = e.id and status in ('draft','submitted','returned');
  if n.status = 'submitted' then raise exception 'This version is being checked. Take it back to change it' using errcode = '22023'; end if;
  if n.id is null then
    insert into public.nors (event_id, version, details, changed)
    values (e.id, 1 + coalesce((select max(version) from public.nors where event_id = e.id), 0), v_details, left(nullif(btrim(p_changed), ''), 1000)) returning * into n;
  else
    update public.nors set details = v_details, changed = left(nullif(btrim(p_changed), ''), 1000) where id = n.id;
  end if;
  return n.id;
end $$;

create function app.nor_note(p_nor uuid, p_action text) returns void
language sql security definer set search_path = '' as $$
  insert into public.event_audit (event_id, action, changed_fields, by_user, source)
  select event_id, p_action, jsonb_build_object('nor_version', jsonb_build_array(null, version)), auth.uid(), 'portal' from public.nors where id = p_nor
$$;

-- An event that is moving, postponed, cancelled or over cannot have its NoR confirmed.
create function app.nor_ready(p_event uuid) returns void
language plpgsql stable security definer set search_path = '' as $$
declare v_status text := (select status from public.events where id = p_event);
begin
  if v_status = 'reschedule_pending' then raise exception 'A new date for this event is waiting for a decision. The Notice of Race can go on after that' using errcode = '22023'; end if;
  if v_status = 'postponed' then raise exception 'This event is postponed. Give it a new date first' using errcode = '22023'; end if;
  if v_status in ('withdrawn','completed') then raise exception 'This event is over or cancelled' using errcode = '22023'; end if;
end $$;

-- A State or Regional NoR goes to ARYA's events people, and to ARYA's contact address if it has one. Says how many that was.
create function app.nor_to_arya(p_nor uuid) returns int
language plpgsql security definer set search_path = '' as $$
declare n public.nors; e public.events; v_mail text; v_count int := 0; v_arya uuid := (select id from public.orgs where type = 'national');
begin
  select * into n from public.nors where id = p_nor;
  select * into e from public.events where id = n.event_id;
  for v_mail in select * from app.org_recipients(v_arya, array['arya_admin','arya_events']) loop
    perform app.queue_email('NOR_TO_ARYA', v_arya, v_mail, jsonb_build_object('event', e.name, 'host', (select name from public.orgs where id = e.org_id), 'state', (select name from public.orgs where id = e.state_id),
      'dates', app.event_dates(e.id), 'version', n.version, 'page', rtrim(coalesce(app.setting('site_url') #>> '{}', ''), '/') || '/events/' || e.id || '/nor/'), 'event', e.id, n.id || clock_timestamp()::text);
    v_count := v_count + 1;
  end loop;
  if v_count > 0 then
    update public.nors set to_arya_at = now() where id = n.id;
    perform app.nor_note(n.id, 'nor_sent_to_arya');
  end if;
  return v_count;
end $$;

create function app.publish_nor(p_nor uuid) returns void
language plpgsql security definer set search_path = '' as $$
declare n public.nors;
begin
  select * into n from public.nors where id = p_nor;
  update public.nors set status = 'replaced' where event_id = n.event_id and status = 'published';
  update public.nors set status = 'published', facts = app.nor_facts(n.event_id), published_at = now(), comment = null where id = n.id;
  perform app.nor_note(n.id, 'nor_published');
  perform app.allow_guarded(true);
  update public.events set status = 'sanctioned' where id = n.event_id and status = 'provisional';
  perform app.allow_guarded(false);
  if (select tier in ('state','regional') from public.events where id = n.event_id) then perform app.nor_to_arya(n.id); end if;
  perform app.notify_event(n.event_id, 'NOR_PUBLISHED', case when n.version > 1 then 'This is version ' || n.version || '. What changed: ' || n.changed end, n.id::text);
end $$;

-- Sends it to the State or ARYA. It is published at once when the host is the one who approves, or when nobody has to.
create function public.submit_nor(p_nor_id uuid) returns text
language plpgsql security definer set search_path = '' as $$
declare n public.nors; e public.events; v_missing text[]; v_to uuid; v_mail text;
begin
  select * into n from public.nors where id = p_nor_id;
  if n.id is null or not app.can_write_nor(n.event_id) then raise exception 'You cannot send this Notice of Race' using errcode = '42501'; end if;
  select * into e from public.events where id = n.event_id for update;
  select * into n from public.nors where id = p_nor_id;
  if n.status not in ('draft','returned') then raise exception 'This version has been sent already' using errcode = '22023'; end if;
  perform app.nor_ready(e.id);
  v_missing := app.nor_missing(e.id, n.details);
  if n.version > 1 and n.changed is null and exists (select 1 from public.nors where event_id = e.id and status = 'published') then v_missing := v_missing || 'what has changed since the last version'::text; end if;
  if cardinality(v_missing) > 0 then raise exception 'Still needed: %', array_to_string(v_missing, '; ') using errcode = '22023'; end if;
  update public.nors set submitted_by = auth.uid(), submitted_at = clock_timestamp(), decided_by = null, decided_at = null, status = 'submitted' where id = n.id;
  v_to := app.nor_approver(e.id);
  if v_to is null or v_to = e.org_id then perform app.publish_nor(n.id); return 'published'; end if;
  perform app.nor_note(n.id, 'nor_submitted');
  for v_mail in select * from app.org_recipients(v_to, case when e.tier = 'national' then array['arya_admin','arya_events'] else array['state_admin','regatta_officer'] end) loop
    perform app.queue_email('NOR_SUBMITTED', v_to, v_mail, jsonb_build_object('event', e.name, 'host', (select name from public.orgs where id = e.org_id), 'dates', app.event_dates(e.id)), 'event', e.id, n.id || clock_timestamp()::text);
  end loop;
  return 'submitted';
end $$;

create function public.take_back_nor(p_nor_id uuid) returns void
language plpgsql security definer set search_path = '' as $$
declare v_event uuid := (select event_id from public.nors where id = p_nor_id);
begin
  if v_event is null or not app.can_write_nor(v_event) then raise exception 'You cannot change this Notice of Race' using errcode = '42501'; end if;
  update public.nors set status = 'draft', submitted_at = null, submitted_by = null where id = p_nor_id and status = 'submitted';
  if not found then raise exception 'This version has been decided already' using errcode = '22023'; end if;
end $$;

-- Drops a version that was never published.
create function public.delete_nor(p_nor_id uuid) returns void
language plpgsql security definer set search_path = '' as $$
declare v_event uuid := (select event_id from public.nors where id = p_nor_id);
begin
  if v_event is null or not app.can_write_nor(v_event) then raise exception 'You cannot change this Notice of Race' using errcode = '42501'; end if;
  delete from public.nors where id = p_nor_id and status in ('draft','returned');
  if not found then raise exception 'Only a draft can be deleted' using errcode = '22023'; end if;
end $$;

insert into public.approval_processes values ('NOR', 'Notice of Race', 'club');
insert into public.approval_steps values ('NOR', 1, 'state', 'regatta_officer');

create function public.decide_nor(p_nor_id uuid, p_approve boolean, p_comment text default null) returns void
language plpgsql security definer set search_path = '' as $$
declare n public.nors; e public.events; v_mail text; v_comment text := left(nullif(btrim(p_comment), ''), 1000);
begin
  select * into n from public.nors where id = p_nor_id;
  if n.id is null or not app.can_decide_nor(n.event_id) then raise exception 'You cannot decide this Notice of Race' using errcode = '42501'; end if;
  select * into e from public.events where id = n.event_id for update;
  select * into n from public.nors where id = p_nor_id;
  if n.status <> 'submitted' then raise exception 'This version is no longer waiting for a decision' using errcode = '22023'; end if;
  if p_approve then
    perform app.nor_ready(e.id);
    -- The calendar event may have changed since it was sent.
    if cardinality(app.nor_missing(e.id, n.details)) > 0 then raise exception 'Still needed: %', array_to_string(app.nor_missing(e.id, n.details), '; ') using errcode = '22023'; end if;
  elsif v_comment is null then raise exception 'Say what the host needs to fix' using errcode = '22023'; end if;
  insert into public.approvals (process_code, entity, entity_id, from_org_id, to_org_id, decision, comment, submitted_by, decided_by, decided_at)
  values ('NOR', 'nor', n.id, e.org_id, app.nor_approver(e.id), case when p_approve then 'approved' else 'returned' end, v_comment, n.submitted_by, auth.uid(), now());
  update public.nors set decided_by = auth.uid(), decided_at = now(), comment = v_comment, status = case when p_approve then status else 'returned' end where id = n.id;
  if p_approve then perform app.publish_nor(n.id); return; end if;
  perform app.nor_note(n.id, 'nor_sent_back');
  for v_mail in select * from app.org_recipients(e.org_id, array['club_admin','race_officer','class_registrar']) union select lower(email) from auth.users where id = n.submitted_by loop
    perform app.queue_email('NOR_RETURNED', coalesce(e.state_id, e.org_id), v_mail, jsonb_build_object('event', e.name, 'host', (select name from public.orgs where id = e.org_id), 'dates', app.event_dates(e.id), 'note', v_comment), 'event', e.id, n.id || clock_timestamp()::text);
  end loop;
end $$;

-- For a published version that ARYA has not had yet, or needs again.
create function public.send_nor_to_arya(p_nor_id uuid) returns void
language plpgsql security definer set search_path = '' as $$
declare n public.nors;
begin
  select * into n from public.nors where id = p_nor_id for update;
  if n.id is null or not app.can_decide_nor(n.event_id) then raise exception 'You cannot send this Notice of Race to ARYA' using errcode = '42501'; end if;
  if n.status <> 'published' or (select tier from public.events where id = n.event_id) not in ('state','regional') then raise exception 'Only the published Notice of Race of a State or Regional event goes to ARYA' using errcode = '22023'; end if;
  if app.nor_to_arya(n.id) = 0 then raise exception 'ARYA has no contact email address or events person in the Portal yet. Ask the system admin to add one' using errcode = '22023'; end if;
end $$;

create function app.event_dates(p_event uuid) returns text
language sql stable security definer set search_path = '' as $$
  select to_char(start_date, 'FMDD Mon YYYY') || case when end_date > start_date then ' to ' || to_char(end_date, 'FMDD Mon YYYY') else '' end from public.events where id = p_event
$$;

-- ---------------------------------------------------------------- emails
insert into public.email_templates (code, subject, body, kind, name, about, area, level, fields, needs) values
  ('NOR_SUBMITTED', 'Notice of Race to check: {{event}}', '{{host}} has sent the Notice of Race for {{event}}, {{dates}}. Open Portal > Approvals to approve it or send it back.', 'transactional', null, null, null, null, '{}', '{}'),
  ('NOR_TO_ARYA', 'Notice of Race from {{state}}: {{event}}', E'{{state}} has checked and approved the Notice of Race for {{event}}, run by {{host}}, {{dates}}. This is version {{version}}.\n\nRead it, print it or save it as a PDF here. A new version shows within an hour or so:\n{{page}}', 'transactional', null, null, null, null, '{}', '{}'),
  ('NOR_RETURNED', 'Notice of Race sent back: {{event}}', E'The Notice of Race for {{event}}, {{dates}}, needs a change before it can be published:\n\n{{note}}\n\nChange it in the Portal, then send it again.', 'transactional', 'Notice of Race sent back', 'The host, when its Notice of Race needs a change.', 'Calendar', 'state', '{event,host,dates,note}', '{event,note}'),
  ('NOR_PUBLISHED', 'Notice of Race published: {{event}}', 'The Notice of Race for {{event}} ({{host}}), {{dates}}, is published. {{note}}', 'notice', 'Notice of Race published', 'The host''s and the State''s calendar people.', 'Calendar', 'state', '{event,host,dates,note}', '{event}');

-- The same as before, and the NoR emails open the right screen.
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
      'path', case when m.entity_type = 'ticket' then '/support/' || m.entity_id
                   when m.code in ('NEW_CLUB_SUBMITTED','NOR_SUBMITTED') then '/org/' || m.org_id || '/approvals'
                   when m.code in ('NOR_RETURNED','NOR_TO_ARYA') then coalesce('/org/' || case m.code when 'NOR_TO_ARYA' then m.org_id else (select e.org_id from public.events e where e.id = m.entity_id) end || '/nor/' || m.entity_id, '/') else '/' end);
  end loop;
  return v_out;
end $$;

-- ---------------------------------------------------------------- what the public sees
-- The organiser's name. Their email address and phone number only when the host says they agreed.
create view public.nor_public with (security_barrier) as
  select n.event_id, n.version, n.published_at, n.changed, n.facts,
    case when n.details ->> 'contact_public' = 'yes' then n.details else n.details - array['contact_email','contact_phone'] end as details,
    -- The calendar has moved on since this version. The page says so until the next one is out.
    ((n.facts ->> 'start_date')::date, (n.facts ->> 'end_date')::date, n.facts ->> 'venue', n.facts ->> 'host', n.facts -> 'classes') is distinct from
      (e.start_date, e.end_date, coalesce(v.name, e.venue_text), h.name, coalesce((select jsonb_agg(k.code order by k.sort) from public.classes k where k.id = any (e.class_ids)), '[]')) as outdated
  from public.nors n join public.events e on e.id = n.event_id join public.orgs h on h.id = e.org_id
  left join public.venues v on v.id = e.venue_id left join public.schedules sc on sc.id = e.schedule_id
  where n.status = 'published' and h.status in ('active','lapsed') and (sc.id is null or sc.status = 'published');

-- ---------------------------------------------------------------- access
alter table public.nors enable row level security;
revoke all on public.nors from anon, authenticated;
grant select on public.nors to authenticated;
grant all on public.nors to service_role;
create policy read on public.nors for select to authenticated using (app.can_read_event(event_id));
revoke all on public.nor_public from anon, authenticated;
grant select on public.nor_public to anon, authenticated, service_role;

revoke execute on function app.can_write_nor(uuid), app.nor_approver(uuid), app.can_decide_nor(uuid), app.nor_facts(uuid), app.clean_nor(jsonb), app.nor_missing(uuid, jsonb), app.nor_note(uuid, text),
  app.nor_ready(uuid), app.publish_nor(uuid), app.event_dates(uuid), app.nor_to_arya(uuid) from public, anon, authenticated;
revoke execute on function public.save_nor(uuid, jsonb, text), public.submit_nor(uuid), public.take_back_nor(uuid), public.delete_nor(uuid), public.decide_nor(uuid, boolean, text), public.send_nor_to_arya(uuid), public.nor_facts(uuid) from public, anon;
grant execute on function public.save_nor(uuid, jsonb, text), public.submit_nor(uuid), public.take_back_nor(uuid), public.delete_nor(uuid), public.decide_nor(uuid, boolean, text), public.send_nor_to_arya(uuid), public.nor_facts(uuid) to authenticated;

-- ---------------------------------------------------------------- privacy
-- The one place an email address or phone number can be public. A policy in use gets a new version, so the one people agreed to is kept.
insert into public.privacy_policies (org_id, version, status, effective_from, body_md)
select org_id, version || '.1', 'published', current_date, body_md from (select distinct on (org_id) * from public.privacy_policies where status = 'published' and effective_from <= current_date order by org_id, effective_from desc, created_at desc) p
where body_md like '%Email addresses are never public.%' on conflict (org_id, version) do nothing;
update public.privacy_policies set body_md = replace(body_md, 'Email addresses are never public.', 'Email addresses are never public, with one exception: the organiser of an event can agree to show their email address and phone number in its Notice of Race.')
where status = 'draft' or version like '%.1' and status = 'published' and effective_from = current_date;

-- ---------------------------------------------------------------- help
insert into public.help_articles (org_id, slug, audience, category, title, body_md, status, sort)
select id, 'notice-of-race', 'public', 'Events', 'Write a Notice of Race',
$md$The Notice of Race goes with an event that is already in the calendar. Its dates, venue and classes come from there.

1. In the Portal, open the event in your club's **Calendar** and choose **Write the Notice of Race**.
2. Answer the questions and save. They are the ones on ARYA's Notice of Race form. A draft can wait as long as you like.
3. Choose **Preview** to see the ARYA Standard Notice of Race with your answers in it.
4. Choose **Send to the State**. For your club's own events, choose **Publish**.

The State checks it, then approves it or sends it back with a comment. Approving confirms the event, puts the Notice of Race on the event's page, where anyone can print it or save it as a PDF, and sends it to ARYA.

**Is the event missing from your club's calendar?** The State names the club that runs each State and Regional event. Ask your State to add your club as the host.

**To change it later**, write a new version and say what has changed. The old one stays public until the new one is approved. A new date is asked for on the event itself, not in the Notice of Race.

The event organiser's name is public. Their email address and phone number are public only if they agree.$md$, 'published', 55
from public.orgs where type = 'national';
