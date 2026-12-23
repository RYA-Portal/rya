-- mySailingResults gives the Portal one key for every club (John, 23 Dec). A club can still have its own, set by a system admin in api_key_ref.
-- The key is the server secret MSR_API_KEY_PORTAL. Only its name is stored here.
create or replace function public.svc_msr_result(p_job bigint, p_http int, p_hash text, p_want text, p_body jsonb) returns text
language plpgsql security definer set search_path = '' as $$
declare q public.msr_sync_queue; v_next text; v_wait interval; v_err text; v_to text; v_club text; v_ref text; v_own boolean; v_org uuid;
begin
  select * into q from public.msr_sync_queue where id = p_job and status = 'working' for update;
  if q.id is null then return 'ignored'; end if;
  insert into public.integration_log (direction, system, endpoint, entity, entity_id, status, payload_hash)
  values ('out', 'msr', 'events', 'event', q.event_id::text, p_http, p_hash);
  v_err := left(coalesce(p_body ->> 'error', p_body ->> 'message', 'HTTP ' || p_http) || coalesce(' ' || (p_body -> 'fields')::text, ''), 500);

  if p_http in (200, 201) then
    update public.msr_event_links set msr_event_id = coalesce((p_body ->> 'event_id')::bigint, msr_event_id), msr_status = coalesce(p_body ->> 'status', p_want),
      last_payload_hash = p_hash, last_synced_at = now(), state = 'synced', last_error = null where event_id = q.event_id and class_id = q.class_id;
    update public.club_msr_config set last_ok_at = now(), key_status = 'ok' where club_id = q.club_id;
    v_next := 'done';
  elsif p_http in (401, 403) then
    -- 401: the key itself is wrong, so stop every club that uses it. 403: it may not act for this club, so stop only this one.
    -- The job waits. The Portal's own key is the system admins' to fix; a club's own key is the club's.
    select api_key_ref into v_ref from public.club_msr_config where club_id = q.club_id;
    update public.club_msr_config set key_status = 'rejected'
    where key_status <> 'rejected' and (club_id = q.club_id or (p_http = 401 and api_key_ref = v_ref));
    if found then
      v_own := v_ref is distinct from 'MSR_API_KEY_PORTAL';
      select case when v_own or p_http = 403 then c.name else 'every club' end, case when v_own then c.id else n.id end into v_club, v_org
      from public.orgs c, public.orgs n where c.id = q.club_id and n.type = 'national';
      for v_to in select u.* from app.org_recipients(v_org, array[case when v_own then 'club_admin' else 'system_admin' end]) u loop
        perform app.queue_email('MSR_KEY_REJECTED', v_org, v_to, jsonb_build_object('club', v_club), 'org', q.club_id, now()::date::text);
      end loop;
    end if;
    v_next := 'pending'; v_wait := interval '0';
  elsif p_http = 0 or p_http >= 500 or p_http = 429 then
    -- Same id and payload again, so a create that did get through is not repeated.
    v_wait := case q.attempts when 1 then interval '1 minute' when 2 then interval '5 minutes' when 3 then interval '15 minutes' when 4 then interval '1 hour' else interval '6 hours' end;
    v_next := case when q.created_at < now() - interval '24 hours' then 'failed' else 'pending' end;
  elsif p_http = 404 then v_next := 'needs_review';
    update public.msr_event_links set state = 'orphaned' where event_id = q.event_id and class_id = q.class_id;
  elsif p_http in (409, 422) then v_next := 'needs_review';
  else v_next := 'failed';
  end if;

  if v_next in ('failed','needs_review') then
    update public.msr_event_links set state = case when state = 'orphaned' then state else v_next end, last_error = v_err where event_id = q.event_id and class_id = q.class_id;
    perform app.log_fault(case v_next when 'failed' then 'error' else 'warn' end, 'integration', 'MSR_' || p_http, 'mySailingResults: ' || v_err, q.club_id);
  end if;
  -- A newer change may already be waiting; it covers this one.
  if v_next = 'pending' and exists (select 1 from public.msr_sync_queue x where x.event_id = q.event_id and x.class_id = q.class_id and x.status = 'pending') then v_next := 'done'; end if;
  update public.msr_sync_queue set status = v_next, next_attempt_at = now() + coalesce(v_wait, interval '0') where id = p_job;
  return v_next;
end $$;

create or replace function public.set_msr_config(p_club_id uuid, p_enabled boolean, p_msr_club_id int, p_api_key_ref text, p_draft boolean) returns void
language plpgsql security definer set search_path = '' as $$
declare v_ref text;
begin
  if not app.can_edit_org(p_club_id) then raise exception 'You cannot do this for this club' using errcode = '42501'; end if;
  if p_enabled and app.area_source(p_club_id, 'events') = 'feed' then raise exception 'Your club''s own system sends its events, so the Portal does not send them to mySailingResults' using errcode = '22023'; end if;
  insert into public.club_msr_config as c (club_id, enabled, msr_club_id, api_key_ref, push_provisional_as_draft)
  values (p_club_id, p_enabled, p_msr_club_id, coalesce(nullif(p_api_key_ref, ''), 'MSR_API_KEY_PORTAL'), p_draft)
  on conflict (club_id) do update set enabled = excluded.enabled, msr_club_id = coalesce(excluded.msr_club_id, c.msr_club_id),
    api_key_ref = coalesce(nullif(p_api_key_ref, ''), c.api_key_ref, 'MSR_API_KEY_PORTAL'), push_provisional_as_draft = excluded.push_provisional_as_draft,
    -- Saving again is how an admin says "the key has been replaced".
    key_status = case when c.key_status = 'rejected' then 'missing' else c.key_status end
  returning c.api_key_ref into v_ref;
  -- The shared key works again for everyone, not only for the club that was saved.
  if v_ref = 'MSR_API_KEY_PORTAL' then update public.club_msr_config set key_status = 'missing' where api_key_ref = v_ref and key_status = 'rejected'; end if;
exception when unique_violation then raise exception 'Another club already uses that mySailingResults club number' using errcode = '22023';
end $$;

-- A club that sends its events to us by Feed sends them to mySailingResults itself (John, 23 Dec). The Portal stays out, so nothing is sent twice.
create or replace function app.msr_enqueue() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  if new.tier <> 'club' then return null; end if;             -- MSR has not supplied type ids for other tiers
  if app.area_source(new.org_id, 'events') = 'feed' then return null; end if;   -- the club's own system sends them
  if tg_op = 'UPDATE' and new.sequence = old.sequence then return null; end if;
  insert into public.msr_sync_queue (event_id, class_id, club_id)
  select new.id, m.class_id, new.org_id
  from public.club_msr_config c join public.msr_class_map m on m.enabled and m.class_id = any (new.class_ids)
  where c.club_id = new.org_id and c.enabled
    -- Past sessions are not back-filled.
    and new.end_date >= current_date
  on conflict (event_id, class_id) where status = 'pending' do nothing;
  return null;
end $$;

create or replace function public.msr_push_season(p_club_id uuid) returns int
language plpgsql security definer set search_path = '' as $$
declare n int;
begin
  if not app.can_edit_org(p_club_id) then raise exception 'You cannot do this for this club' using errcode = '42501'; end if;
  if app.area_source(p_club_id, 'events') = 'feed' then raise exception 'Your club''s own system sends its events, so the Portal does not send them to mySailingResults' using errcode = '22023'; end if;
  if not exists (select 1 from public.club_msr_config where club_id = p_club_id and enabled) then raise exception 'Switch on mySailingResults first' using errcode = '22023'; end if;
  insert into public.msr_sync_queue (event_id, class_id, club_id)
  select e.id, m.class_id, e.org_id from public.events e join public.msr_class_map m on m.enabled and m.class_id = any (e.class_ids)
  where e.org_id = p_club_id and e.tier = 'club' and e.end_date >= current_date
  order by e.start_date
  on conflict (event_id, class_id) where status = 'pending' do nothing;
  get diagnostics n = row_count;
  return n;
end $$;

create or replace function public.svc_msr_claim(p_limit int default 25) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare q record; e record; l public.msr_event_links; v_want text; v_payload jsonb; v_hash text; v_out jsonb := '[]'; v_ext text;
begin
  -- A worker that died part way leaves "working" rows; pick them up again after 10 minutes.
  update public.msr_sync_queue w set status = 'pending' where status = 'working' and updated_at < now() - interval '10 minutes'
    and not exists (select 1 from public.msr_sync_queue p where p.event_id = w.event_id and p.class_id = w.class_id and p.status = 'pending');
  for q in
    select s.* from public.msr_sync_queue s join public.club_msr_config c on c.club_id = s.club_id
    where s.status = 'pending' and s.next_attempt_at <= now() and c.enabled and c.msr_club_id is not null and c.key_status <> 'rejected' and c.api_key_ref is not null and app.area_source(s.club_id, 'events') = 'portal'
      and not exists (select 1 from public.msr_sync_queue w where w.event_id = s.event_id and w.class_id = s.class_id and w.status = 'working')
    order by s.created_at, s.id limit p_limit for update of s skip locked
  loop
    select ev.*, o.slug as club_slug, k.slug as class_slug, m.msr_class_id, c.msr_club_id, c.api_key_ref, c.push_provisional_as_draft, c.can_publish,
           st.region_code, coalesce(v.name || coalesce(', ' || v.address, ''), ev.venue_text, o.location) as place,
           t.msr_event_type_id
      into e
    from public.events ev join public.orgs o on o.id = ev.org_id join public.orgs st on st.id = ev.state_id
    join public.club_msr_config c on c.club_id = ev.org_id join public.classes k on k.id = q.class_id join public.msr_class_map m on m.class_id = q.class_id
    left join public.venues v on v.id = ev.venue_id left join public.club_series sr on sr.id = ev.series_id
    join public.msr_event_type_map t on t.scoring = coalesce(sr.scoring, 'none') and t.is_championship = coalesce(sr.is_championship, false)
    where ev.id = q.event_id;
    select * into l from public.msr_event_links where event_id = q.event_id and class_id = q.class_id;
    v_want := case e.status
      when 'provisional' then case when e.push_provisional_as_draft then 'draft' end
      when 'sanctioned' then case when e.can_publish then 'published' else 'draft' end
      when 'postponed' then 'cancelled'
      when 'withdrawn' then 'cancelled_hidden' end;
    if v_want is null or (l.msr_event_id is null and v_want like 'cancelled%') then
      update public.msr_sync_queue set status = 'done' where id = q.id; continue;
    end if;
    v_payload := jsonb_strip_nulls(jsonb_build_object('name', e.name, 'status', v_want, 'club_id', e.msr_club_id, 'class_id', e.msr_class_id, 'event_type_id', e.msr_event_type_id,
      'start_date', e.start_date, 'end_date', case when e.end_date > e.start_date then e.end_date end, 'location', e.place, 'region_code', e.region_code, 'country_code', 'AUS'));
    v_hash := md5(v_payload::text);
    if l.last_payload_hash = v_hash and l.state = 'synced' then update public.msr_sync_queue set status = 'done' where id = q.id; continue; end if;
    if l.event_id is null then
      v_ext := format('%s-%s-%s', e.club_slug, e.class_slug, e.start_date);
      if exists (select 1 from public.msr_event_links where external_event_id = v_ext) then v_ext := format('%s-%s', e.club_slug, e.id); end if;
      if exists (select 1 from public.msr_event_links where external_event_id = v_ext) then v_ext := format('%s-%s-%s', e.club_slug, e.class_slug, e.id); end if;
      insert into public.msr_event_links (event_id, class_id, external_event_id) values (q.event_id, q.class_id, v_ext) returning * into l;
    end if;
    update public.msr_sync_queue set status = 'working', attempts = attempts + 1 where id = q.id;
    v_out := v_out || jsonb_build_object('job', q.id, 'key_ref', e.api_key_ref, 'hash', v_hash,
      'method', case when l.msr_event_id is null then 'POST' else 'PATCH' end, 'msr_event_id', l.msr_event_id,
      'payload', case when l.msr_event_id is null then v_payload || jsonb_build_object('external_event_id', l.external_event_id)
                      when v_want like 'cancelled%' then jsonb_build_object('status', v_want)
                      when l.msr_status = v_want then v_payload - 'status' - 'club_id'
                      else v_payload - 'club_id' end,
      'want', v_want);
  end loop;
  return v_out;
end $$;

update public.club_msr_config set api_key_ref = 'MSR_API_KEY_PORTAL' where api_key_ref is null;
update public.email_templates set body = 'Events for {{club}} are not being sent to mySailingResults. Replace the key, then save the mySailingResults settings for a club in Portal > Data and keys.'
where code = 'MSR_KEY_REJECTED';

-- Each State answers for its own privacy policy, with the State secretary as the contact (John, 23 Dec). The ARYA draft is no longer used.
insert into public.privacy_policies (org_id, version, status, body_md)
select o.id, '1', 'draft', $md$## Who we are
"We" means the New South Wales Radio Yachting Association (NSWRYA). This policy covers the details held for NSW in the RYA Portal and shown on its public website. The Privacy Act 1988 and the Australian Privacy Principles apply.

## Who to contact
The NSW State secretary answers privacy questions. Send yours with the form on this site's Help page, and choose the category Privacy.

## What we hold now
- The names and titles of club and State officials who agree to be listed.
- The email address and roles of people who sign in to the Portal.
- Support requests, with the email address of the person who asked, and a record of who changed what.

We do not hold member lists, dates of birth, or medical or emergency contact details in the Portal. If that changes, a new version of this policy comes first.

## What is public
Club names, venues, events, and the names and titles of listed officials. Email addresses are never public.

## Where it is kept
In a database in Sydney. During the pilot, emails are sent through a Gmail account run by a system admin, and that account keeps a copy of each email. Google may store them outside Australia. Club events, with no personal details, may be sent to mySailingResults.

## Your choices
You can ask to see, correct or remove what we hold about you. We answer within 30 days.

## If something goes wrong
We follow the Notifiable Data Breaches scheme. We contain the problem, assess it within 30 days, and tell you and the regulator if serious harm is likely.$md$
from public.orgs o where o.type = 'state' and o.region_code = 'NSW'
on conflict (org_id, version) do nothing;
