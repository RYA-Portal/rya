-- Phase 0/1: mySailingResults. Clubs come in through club-added; club events go out through a queue.
-- Design: mysailingresults-integration.md. Results and the ranking pull are Phase 3 and 4.

create table public.inbound_tokens (
  id uuid primary key default gen_random_uuid(),
  scope text not null check (scope in ('msr_club_added')),
  label text not null,
  token_hash text not null unique,
  last_used_at timestamptz,
  revoked_at timestamptz,
  created_at timestamptz not null default now(),
  created_by uuid default auth.uid()
);
create function public.issue_inbound_token(p_label text) returns text
language plpgsql security definer set search_path = '' as $$
declare v text := 'ryain_' || encode(extensions.gen_random_bytes(32), 'hex');
begin
  if not app.is_national(array['arya_admin','system_admin']) then raise exception 'Only ARYA can issue this token' using errcode = '42501'; end if;
  insert into public.inbound_tokens (scope, label, token_hash) values ('msr_club_added', p_label, encode(extensions.digest(v, 'sha256'), 'hex'));
  return v;
end $$;
create function public.revoke_inbound_token(p_id uuid) returns void
language plpgsql security definer set search_path = '' as $$
begin
  if not app.is_national(array['arya_admin','system_admin']) then raise exception 'Only ARYA can revoke this token' using errcode = '42501'; end if;
  update public.inbound_tokens set revoked_at = coalesce(revoked_at, now()) where id = p_id;
end $$;

create table public.club_msr_config (
  club_id uuid primary key references public.orgs(id) on delete cascade,
  enabled boolean not null default false,
  msr_club_id int unique,
  api_key_ref text check (api_key_ref ~ '^MSR_API_KEY_[A-Z0-9_]+$'),   -- the name of a server secret, never the key
  push_provisional_as_draft boolean not null default false,
  can_publish boolean not null default true,
  key_status text not null default 'missing' check (key_status in ('ok','rejected','missing')),
  last_ok_at timestamptz,
  updated_at timestamptz not null default now()
);
create trigger touch before update on public.club_msr_config for each row execute function app.touch();
create table public.msr_class_map (
  class_id uuid primary key references public.classes(id),
  msr_code text not null unique,
  msr_class_id int not null unique,
  enabled boolean not null default true
);
create table public.msr_event_type_map (
  scoring text not null check (scoring in ('scratch','handicap','none')),
  is_championship boolean not null,
  msr_event_type_id int not null,
  primary key (scoring, is_championship)
);
create table public.msr_inbound_log (
  id bigint generated always as identity primary key,
  event_id text,
  msr_club_id int,
  received_at timestamptz not null default now(),
  result text not null,
  http_status int not null,
  payload_hash text,
  note jsonb
);
create table public.msr_event_links (
  event_id uuid not null references public.events(id) on delete cascade,
  class_id uuid not null references public.classes(id),
  external_event_id text not null unique check (external_event_id ~ '^[A-Za-z0-9][A-Za-z0-9._:-]{0,127}$'),
  msr_event_id bigint,
  msr_status text,
  last_payload_hash text,
  last_synced_at timestamptz,
  state text not null default 'new' check (state in ('new','synced','needs_review','orphaned','failed')),
  last_error text,
  primary key (event_id, class_id)
);
create table public.msr_sync_queue (
  id bigint generated always as identity primary key,
  event_id uuid not null references public.events(id) on delete cascade,
  class_id uuid not null references public.classes(id),
  club_id uuid not null references public.orgs(id),
  attempts int not null default 0,
  next_attempt_at timestamptz not null default now(),
  status text not null default 'pending' check (status in ('pending','working','done','failed','needs_review')),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
-- One waiting job per event and class. The worker sends the state at the time it runs,
-- so a cancel can never overtake its create.
create unique index msr_sync_queue_waiting on public.msr_sync_queue (event_id, class_id) where status = 'pending';
create trigger touch before update on public.msr_sync_queue for each row execute function app.touch();

-- ---------------------------------------------------------------- inbound: a club from mySailingResults
create function public.svc_check_inbound(p_hash text, p_scope text) returns boolean
language plpgsql security definer set search_path = '' as $$
declare v uuid;
begin
  update public.inbound_tokens set last_used_at = now() where token_hash = p_hash and scope = p_scope and revoked_at is null returning id into v;
  return v is not null;
end $$;

create function public.svc_msr_club_added(p jsonb) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare v_id uuid; v_state public.orgs; v_match public.orgs; v_msr int; v_bad text[] := '{}'; v_status int; v_result text; v_by text; v_diff jsonb := '{}'; c text; v_national uuid; v_body jsonb; v_to text;
begin
  perform set_config('app.source', 'msr', true);
  begin v_msr := (p ->> 'msr_club_id')::int; exception when others then v_msr := null; end;
  if v_msr is null then v_bad := v_bad || 'msr_club_id'::text; end if;
  if coalesce(length(trim(p ->> 'name')), 0) not between 2 and 120 then v_bad := v_bad || 'name'::text; end if;
  select * into v_state from public.orgs where type = 'state' and region_code = upper(coalesce(p ->> 'state', p ->> 'region_code'));
  if v_state.id is null then v_bad := v_bad || 'state'::text; end if;
  if coalesce(upper(p ->> 'country_code'), '') not in ('AUS','AU') then v_bad := v_bad || 'country_code'::text; end if;
  if jsonb_typeof(coalesce(p -> 'classes', '[]')) <> 'array' then v_bad := v_bad || 'classes'::text;
  else
    for c in select * from jsonb_array_elements_text(coalesce(p -> 'classes', '[]')) loop
      if not exists (select 1 from public.msr_class_map where msr_code = upper(c)) then v_bad := v_bad || ('classes:' || left(c, 20)); end if;
    end loop;
  end if;
  if cardinality(v_bad) > 0 then
    v_status := 422; v_result := 'invalid'; v_body := jsonb_build_object('ok', false, 'error', 'invalid', 'fields', to_jsonb(v_bad));
  else
    -- Match order: external_ref, msr_club_id, arya_club_id, then exact name and state.
    if p ->> 'external_ref' ~ '^[0-9a-f-]{36}$' then select * into v_match from public.orgs where id = (p ->> 'external_ref')::uuid and type = 'club'; v_by := 'external_ref'; end if;
    if v_match.id is null then select o.* into v_match from public.orgs o join public.club_msr_config m on m.club_id = o.id where m.msr_club_id = v_msr; v_by := 'msr_club_id'; end if;
    if v_match.id is null and p ->> 'arya_club_id' is not null then
      select * into v_match from public.orgs where type = 'club' and p ->> 'arya_club_id' in (tidyhq_org_id, affiliation_no) limit 1; v_by := 'arya_club_id';
    end if;
    if v_match.id is null then select * into v_match from public.orgs where type = 'club' and state_id = v_state.id and lower(name) = lower(trim(p ->> 'name')); v_by := 'name'; end if;

    if v_match.id is not null and exists (select 1 from public.club_msr_config where club_id = v_match.id and msr_club_id <> v_msr) then
      v_status := 409; v_result := 'possible_duplicate';
      v_body := jsonb_build_object('ok', false, 'error', 'conflict', 'fields', jsonb_build_array('msr_club_id'));
      perform app.log_fault('warn', 'integration', 'MSR_POSSIBLE_DUPLICATE', format('mySailingResults club %s has the same %s as %s', v_msr, v_by, v_match.name), v_match.id);
    elsif v_match.id is not null then
      -- mySailingResults owns the club's id and name. Anything the club keeps in the Portal is only compared.
      if v_match.website_url is distinct from p ->> 'website' and p ? 'website' then v_diff := v_diff || jsonb_build_object('website', p ->> 'website'); end if;
      if v_match.state_id <> v_state.id then v_diff := v_diff || jsonb_build_object('state', v_state.region_code); end if;
      insert into public.club_msr_config (club_id, msr_club_id) values (v_match.id, v_msr)
      on conflict (club_id) do update set msr_club_id = excluded.msr_club_id where public.club_msr_config.msr_club_id is null;
      update public.orgs set name = trim(p ->> 'name'), short_name = coalesce(short_name, left(p ->> 'short_name', 20)), location = coalesce(location, p ->> 'venue')
      where id = v_match.id and (name <> trim(p ->> 'name') or (short_name is null and p ? 'short_name') or (location is null and p ? 'venue'));
      v_status := 200; v_result := case when found then 'updated' else 'exists' end; v_id := v_match.id;
    else
      select id into v_national from public.orgs where type = 'national';
      insert into public.orgs (type, name, short_name, slug, state_id, parent_id, status, source, time_zone, location, website_url, contact_email, tidyhq_org_id)
      values ('club', trim(p ->> 'name'), left(p ->> 'short_name', 20), app.free_club_slug(v_state.id, coalesce(p ->> 'short_name', p ->> 'name')), v_state.id, v_state.id, 'active', 'msr', v_state.time_zone,
        p ->> 'venue', case when p ->> 'website' ~ '^https?://' then p ->> 'website' end,
        case when p ->> 'contact_email' ~* '^[^@\s]+@[^@\s]+\.[^@\s]+$' then p ->> 'contact_email' end, p ->> 'arya_club_id')
      returning id into v_id;
      insert into public.club_msr_config (club_id, msr_club_id) values (v_id, v_msr);
      insert into public.org_classes (org_id, class_id)
      select distinct v_id, m.class_id from jsonb_array_elements_text(coalesce(p -> 'classes', '[]')) x join public.msr_class_map m on m.msr_code = upper(x);
      for v_to in select * from app.org_recipients(v_state.id, array['state_admin']) loop
        perform app.queue_email('CLUB_FROM_MSR', v_state.id, v_to, jsonb_build_object('club', trim(p ->> 'name')), 'org', v_id);
      end loop;
      v_status := 201; v_result := 'created';
    end if;
    v_body := coalesce(v_body, jsonb_build_object('ok', true, 'club_id', v_id, 'status', v_result));
  end if;
  insert into public.msr_inbound_log (event_id, msr_club_id, result, http_status, payload_hash, note)
  values (p ->> 'event_id', v_msr, v_result, v_status, md5(p::text), nullif(v_diff, '{}'));
  insert into public.integration_log (direction, system, endpoint, entity, entity_id, status, payload_hash)
  values ('in', 'msr', 'club-added', 'org', v_id::text, v_status, md5(p::text));
  return jsonb_build_object('http', v_status, 'body', v_body || jsonb_build_object('msr_club_id', v_msr));
end $$;

-- ---------------------------------------------------------------- outbound: club events
create function app.msr_enqueue() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  if new.tier <> 'club' then return null; end if;             -- MSR has not supplied type ids for other tiers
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
create trigger msr after insert or update on public.events for each row execute function app.msr_enqueue();

create function public.msr_push_season(p_club_id uuid) returns int
language plpgsql security definer set search_path = '' as $$
declare n int;
begin
  if not app.can_edit_org(p_club_id) then raise exception 'You cannot do this for this club' using errcode = '42501'; end if;
  if not exists (select 1 from public.club_msr_config where club_id = p_club_id and enabled) then raise exception 'Switch on mySailingResults first' using errcode = '22023'; end if;
  insert into public.msr_sync_queue (event_id, class_id, club_id)
  select e.id, m.class_id, e.org_id from public.events e join public.msr_class_map m on m.enabled and m.class_id = any (e.class_ids)
  where e.org_id = p_club_id and e.tier = 'club' and e.end_date >= current_date
  order by e.start_date
  on conflict (event_id, class_id) where status = 'pending' do nothing;
  get diagnostics n = row_count;
  return n;
end $$;

-- Takes the next jobs and works out the request for each. Returns jobs that need a call;
-- jobs with nothing to send are closed here.
create function public.svc_msr_claim(p_limit int default 25) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare q record; e record; l public.msr_event_links; v_want text; v_payload jsonb; v_hash text; v_out jsonb := '[]'; v_ext text;
begin
  -- A worker that died part way leaves "working" rows; pick them up again after 10 minutes.
  update public.msr_sync_queue w set status = 'pending' where status = 'working' and updated_at < now() - interval '10 minutes'
    and not exists (select 1 from public.msr_sync_queue p where p.event_id = w.event_id and p.class_id = w.class_id and p.status = 'pending');
  for q in
    select s.* from public.msr_sync_queue s join public.club_msr_config c on c.club_id = s.club_id
    where s.status = 'pending' and s.next_attempt_at <= now() and c.enabled and c.msr_club_id is not null and c.key_status <> 'rejected' and c.api_key_ref is not null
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

create function public.svc_msr_result(p_job bigint, p_http int, p_hash text, p_want text, p_body jsonb) returns text
language plpgsql security definer set search_path = '' as $$
declare q public.msr_sync_queue; v_next text; v_wait interval; v_err text; v_to text; v_club text;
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
    -- Stop everything for the club until the key is replaced. The job waits.
    update public.club_msr_config set key_status = 'rejected' where club_id = q.club_id and key_status <> 'rejected';
    if found then
      select name into v_club from public.orgs where id = q.club_id;
      for v_to in select * from app.org_recipients(q.club_id, array['club_admin']) loop
        perform app.queue_email('MSR_KEY_REJECTED', q.club_id, v_to, jsonb_build_object('club', v_club), 'org', q.club_id, now()::date::text);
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

create function public.set_msr_config(p_club_id uuid, p_enabled boolean, p_msr_club_id int, p_api_key_ref text, p_draft boolean) returns void
language plpgsql security definer set search_path = '' as $$
begin
  if not app.can_edit_org(p_club_id) then raise exception 'You cannot do this for this club' using errcode = '42501'; end if;
  insert into public.club_msr_config as c (club_id, enabled, msr_club_id, api_key_ref, push_provisional_as_draft)
  values (p_club_id, p_enabled, p_msr_club_id, p_api_key_ref, p_draft)
  on conflict (club_id) do update set enabled = excluded.enabled, msr_club_id = coalesce(excluded.msr_club_id, c.msr_club_id),
    api_key_ref = excluded.api_key_ref, push_provisional_as_draft = excluded.push_provisional_as_draft,
    -- Saving again is how an admin says "the key has been replaced".
    key_status = case when c.key_status = 'rejected' then 'missing' else c.key_status end;
exception when unique_violation then raise exception 'Another club already uses that mySailingResults club number' using errcode = '22023';
end $$;

select app.audit('club_msr_config');
select app.audit('inbound_tokens', 'names_only');

alter table public.inbound_tokens enable row level security;
alter table public.club_msr_config enable row level security;
alter table public.msr_class_map enable row level security;
alter table public.msr_event_type_map enable row level security;
alter table public.msr_inbound_log enable row level security;
alter table public.msr_event_links enable row level security;
alter table public.msr_sync_queue enable row level security;

create policy read on public.inbound_tokens for select to authenticated using (app.is_national(array['arya_admin','system_admin']));
create policy read on public.club_msr_config for select to authenticated using (app.can_edit_org(club_id) or app.is_national());
create policy read on public.msr_class_map for select to authenticated using (true);
create policy read on public.msr_event_type_map for select to authenticated using (true);
create policy read on public.msr_inbound_log for select to authenticated using (app.is_national());
create policy read on public.msr_event_links for select to authenticated using (app.can_read_event(event_id));
create policy read on public.msr_sync_queue for select to authenticated using (app.can_edit_org(club_id) or app.is_national());
