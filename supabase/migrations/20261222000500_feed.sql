-- Phase 1: Feed API. Keys, and one upsert function per table.
-- Only the feed Edge Function (service role) can call the svc_ functions.
-- Design: portal-feed.md; key lifecycle agreed 14 Dec.

create table public.sync_keys (
  id uuid primary key default gen_random_uuid(),
  club_id uuid not null references public.orgs(id) on delete cascade,
  label text not null check (length(label) between 2 and 60),
  prefix text not null,
  key_hash text not null unique,
  scopes text[] not null default array['club','officials','events','status']
    check (scopes <@ array['club','officials','events','status'] and cardinality(scopes) > 0),
  last_used_at timestamptz,
  expires_at timestamptz,
  revoked_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  created_by uuid default auth.uid()
);
create index sync_keys_club on public.sync_keys (club_id);
create trigger touch before update on public.sync_keys for each row execute function app.touch();
-- last_used_at changes on every call, so only real changes are audited, and never the values.
create trigger audit after insert or delete or update of label, scopes, expires_at, revoked_at on public.sync_keys
  for each row execute function app.write_audit('names_only');

create function app.make_key(p_club uuid, p_label text, p_scopes text[], p_expires timestamptz) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare v_prefix text := encode(extensions.gen_random_bytes(4), 'hex'); v_key text; v_id uuid;
begin
  v_key := 'rya_' || v_prefix || '_' || encode(extensions.gen_random_bytes(24), 'hex');
  insert into public.sync_keys (club_id, label, prefix, key_hash, scopes, expires_at)
  values (p_club, p_label, v_prefix, encode(extensions.digest(v_key, 'sha256'), 'hex'), p_scopes, p_expires) returning id into v_id;
  return jsonb_build_object('id', v_id, 'key', v_key);        -- the only time the key is ever shown
end $$;

create function public.issue_sync_key(p_club_id uuid, p_label text, p_scopes text[], p_expires_months int default 12) returns jsonb
language plpgsql security definer set search_path = '' as $$
begin
  if not app.can_edit_org(p_club_id) or not exists (select 1 from public.orgs where id = p_club_id and type = 'club') then
    raise exception 'You cannot create a key for this club' using errcode = '42501';
  end if;
  return app.make_key(p_club_id, p_label, p_scopes, case when p_expires_months is not null then now() + make_interval(months => p_expires_months) end);
end $$;

-- The old key keeps working for 7 days so the club can swap it over.
create function public.regenerate_sync_key(p_id uuid) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare k public.sync_keys;
begin
  select * into k from public.sync_keys where id = p_id and revoked_at is null for update;
  if k.id is null or not app.can_edit_org(k.club_id) then raise exception 'You cannot replace this key' using errcode = '42501'; end if;
  update public.sync_keys set expires_at = least(coalesce(expires_at, 'infinity'), now() + interval '7 days'), label = left(label, 52) || ' (old)' where id = p_id;
  return app.make_key(k.club_id, k.label, k.scopes, case when k.expires_at is not null then now() + interval '12 months' end);
end $$;

create function public.revoke_sync_key(p_id uuid) returns void
language plpgsql security definer set search_path = '' as $$
declare v_club uuid;
begin
  select club_id into v_club from public.sync_keys where id = p_id;
  if v_club is null or not app.can_edit_org(v_club) then raise exception 'You cannot revoke this key' using errcode = '42501'; end if;
  update public.sync_keys set revoked_at = coalesce(revoked_at, now()) where id = p_id;
end $$;

alter table public.sync_keys enable row level security;
create policy read on public.sync_keys for select to authenticated using (app.can_edit_org(club_id));

-- ---------------------------------------------------------------- service functions
create function public.svc_check_key(p_hash text, p_scope text) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare k record;
begin
  select s.*, o.status as club_status into k from public.sync_keys s join public.orgs o on o.id = s.club_id where s.key_hash = p_hash;
  if k.id is null or k.revoked_at is not null or k.expires_at < now() then return jsonb_build_object('error', 'KEY_INVALID'); end if;
  if k.club_status not in ('active','lapsed') then return jsonb_build_object('error', 'CLUB_NOT_ACTIVE'); end if;
  if not app.within_rate('feed:' || k.id, 60, 60) then return jsonb_build_object('error', 'RATE_LIMITED'); end if;
  if p_scope <> all (k.scopes) then return jsonb_build_object('error', 'KEY_SCOPE'); end if;
  if p_scope <> 'status' and app.area_source(k.club_id, p_scope) <> 'feed' then return jsonb_build_object('error', 'AREA_IS_PORTAL'); end if;
  update public.sync_keys set last_used_at = now() where id = k.id;
  return jsonb_build_object('club_id', k.club_id);
end $$;

create function app.feed_summary(p_club uuid, p_area text, p_results jsonb) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare c int; u int; s int; r int; v_reasons jsonb;
begin
  select count(*) filter (where x ->> 'status' = 'created'), count(*) filter (where x ->> 'status' = 'updated'),
         count(*) filter (where x ->> 'status' = 'unchanged'), count(*) filter (where x ->> 'status' = 'rejected'),
         coalesce(jsonb_agg(jsonb_build_object('ext_id', x -> 'ext_id', 'code', x -> 'code', 'reason', x -> 'reason')) filter (where x ->> 'status' = 'rejected'), '[]')
    into c, u, s, r, v_reasons from jsonb_array_elements(p_results) x;
  insert into public.sync_log (club_id, area, source, created, updated, unchanged, rejected, reasons) values (p_club, p_area, 'feed', c, u, s, r, v_reasons);
  return jsonb_build_object('results', p_results, 'summary', jsonb_build_object('created', c, 'updated', u, 'unchanged', s, 'rejected', r));
end $$;

create function app.reject(p_ext text, p_code text, p_reason text) returns jsonb
language sql immutable set search_path = '' as $$
  select jsonb_build_object('ext_id', p_ext, 'status', 'rejected', 'code', p_code, 'reason', p_reason, 'help', '/help/api/#' || lower(replace(p_code, '_', '-')))
$$;

create function public.svc_feed_club(p_club uuid, p_row jsonb) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare v_before timestamptz; v_after timestamptz; v_res jsonb;
begin
  perform set_config('app.source', 'feed', true);
  select updated_at into v_before from public.orgs where id = p_club;
  begin
    update public.orgs o set
      website_url = case when p_row ? 'website_url' then p_row ->> 'website_url' else website_url end,
      location = case when p_row ? 'location' then p_row ->> 'location' else location end,
      contact_email = case when p_row ? 'contact_email' then p_row ->> 'contact_email' else contact_email end
    where id = p_club and (
      (p_row ? 'website_url' and website_url is distinct from p_row ->> 'website_url')
      or (p_row ? 'location' and location is distinct from p_row ->> 'location')
      or (p_row ? 'contact_email' and contact_email is distinct from p_row ->> 'contact_email'))
    returning updated_at into v_after;
    v_res := jsonb_build_object('ext_id', p_row ->> 'ext_id', 'status', case when v_after is null then 'unchanged' else 'updated' end);
  exception when check_violation then v_res := app.reject(p_row ->> 'ext_id', 'INVALID_FIELD', 'A web address must start with http and the email must be valid');
  end;
  return app.feed_summary(p_club, 'club', jsonb_build_array(v_res));
end $$;

create function public.svc_feed_officials(p_club uuid, p_rows jsonb) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare r jsonb; v_out jsonb := '[]'; v_ext text; v_old public.officials; v_new public.officials;
begin
  perform set_config('app.source', 'feed', true);
  for r in select * from jsonb_array_elements(p_rows) loop
    v_ext := r ->> 'ext_id';
    begin
      if coalesce(v_ext, '') = '' then v_out := v_out || app.reject(null, 'EXT_ID_MISSING', 'Every row needs ext_id'); continue; end if;
      select * into v_old from public.officials where org_id = p_club and ext_id = v_ext;
      if coalesce((r ->> 'deleted')::boolean, false) then
        if v_old.id is null or v_old.to_date is not null then v_out := v_out || jsonb_build_object('ext_id', v_ext, 'status', 'unchanged');
        else
          update public.officials set to_date = greatest(current_date, from_date) where id = v_old.id;
          v_out := v_out || jsonb_build_object('ext_id', v_ext, 'status', 'updated', 'id', v_old.id);
        end if;
        continue;
      end if;
      insert into public.officials as o (org_id, ext_id, person_name, title, email, show_public, from_date, to_date, source)
      values (p_club, v_ext, r ->> 'name', r ->> 'title', lower(r ->> 'email'), coalesce((r ->> 'show_public')::boolean, true),
        coalesce((r ->> 'from')::date, v_old.from_date, current_date), (r ->> 'to')::date, 'feed')
      on conflict (org_id, ext_id) do update set person_name = excluded.person_name, title = excluded.title, email = excluded.email,
        show_public = excluded.show_public, from_date = excluded.from_date, to_date = excluded.to_date, source = 'feed'
      where (o.person_name, o.title, o.email, o.show_public, o.from_date, o.to_date)
        is distinct from (excluded.person_name, excluded.title, excluded.email, excluded.show_public, excluded.from_date, excluded.to_date)
      returning * into v_new;
      v_out := v_out || jsonb_build_object('ext_id', v_ext, 'id', coalesce(v_new.id, v_old.id),
        'status', case when v_old.id is null then 'created' when v_new.id is null then 'unchanged' else 'updated' end);
      v_new := null;
    exception
      when not_null_violation or check_violation then v_out := v_out || app.reject(v_ext, 'INVALID_FIELD', 'name and title are required, and dates and email must be valid');
      when invalid_datetime_format or datetime_field_overflow or invalid_text_representation then v_out := v_out || app.reject(v_ext, 'INVALID_FORMAT', 'Dates are YYYY-MM-DD and flags are true or false');
    end;
  end loop;
  return app.feed_summary(p_club, 'officials', v_out);
end $$;

-- Club calendar rows. The Feed only ever creates club-level events.
create function public.svc_feed_events(p_club uuid, p_rows jsonb) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare r jsonb; v_out jsonb := '[]'; v_ext text; v_old public.events; v_new public.events; v_classes uuid[]; v_bad text; v_venue uuid; v_status text;
begin
  perform set_config('app.source', 'feed', true);
  for r in select * from jsonb_array_elements(p_rows) loop
    v_ext := r ->> 'ext_id'; v_new := null;
    begin
      if coalesce(v_ext, '') = '' then v_out := v_out || app.reject(null, 'EXT_ID_MISSING', 'Every row needs ext_id'); continue; end if;
      if coalesce(r ->> 'tier', 'club') <> 'club' then v_out := v_out || app.reject(v_ext, 'TIER_NOT_ALLOWED', 'State and National events are entered in the Portal'); continue; end if;
      select * into v_old from public.events where org_id = p_club and ext_id = v_ext;
      if v_old.id is not null and v_old.tier <> 'club' then v_out := v_out || app.reject(v_ext, 'TIER_NOT_ALLOWED', 'This event is managed in the Portal'); continue; end if;
      if coalesce((r ->> 'deleted')::boolean, false) then
        if v_old.id is null or v_old.status = 'withdrawn' then v_out := v_out || jsonb_build_object('ext_id', v_ext, 'status', 'unchanged');
        else
          update public.events set status = 'withdrawn' where id = v_old.id;
          v_out := v_out || jsonb_build_object('ext_id', v_ext, 'status', 'updated', 'id', v_old.id);
        end if;
        continue;
      end if;
      v_status := coalesce(r ->> 'status', 'scheduled');
      if v_status not in ('scheduled','postponed','cancelled') then v_out := v_out || app.reject(v_ext, 'INVALID_FIELD', 'status is scheduled, postponed or cancelled'); continue; end if;
      v_status := case v_status when 'scheduled' then 'sanctioned' when 'cancelled' then 'withdrawn' else v_status end;
      select array_agg(k.id order by k.sort), string_agg(c, ', ') filter (where k.id is null) into v_classes, v_bad
      from jsonb_array_elements_text(coalesce(r -> 'classes', '[]')) c left join public.classes k on k.code = upper(c);
      if v_bad is not null then v_out := v_out || app.reject(v_ext, 'UNKNOWN_CLASS', 'Unknown class: ' || v_bad); continue; end if;
      select id into v_venue from public.venues where org_id = p_club and lower(name) = lower(r ->> 'venue');
      insert into public.events as e (org_id, ext_id, name, start_date, end_date, start_time, end_time, venue_id, venue_text, class_ids, tier, status, show_on_state, entry_url, description, source)
      values (p_club, v_ext, r ->> 'name', (r ->> 'start_date')::date, coalesce(r ->> 'end_date', r ->> 'start_date')::date, (r ->> 'start_time')::time, (r ->> 'end_time')::time,
        v_venue, case when v_venue is null then r ->> 'venue' end, coalesce(v_classes, '{}'), 'club', v_status,
        coalesce((r ->> 'show_on_state')::boolean, false), r ->> 'entry_url', r ->> 'description', 'feed')
      on conflict (org_id, ext_id) do update set name = excluded.name, start_date = excluded.start_date, end_date = excluded.end_date,
        start_time = excluded.start_time, end_time = excluded.end_time, venue_id = excluded.venue_id, venue_text = excluded.venue_text, class_ids = excluded.class_ids,
        status = excluded.status, show_on_state = excluded.show_on_state, entry_url = excluded.entry_url, description = excluded.description, source = 'feed'
      where (e.name, e.start_date, e.end_date, e.start_time, e.end_time, e.venue_id, e.venue_text, e.class_ids, e.status, e.show_on_state, e.entry_url, e.description)
        is distinct from (excluded.name, excluded.start_date, excluded.end_date, excluded.start_time, excluded.end_time, excluded.venue_id, excluded.venue_text,
          excluded.class_ids, excluded.status, excluded.show_on_state, excluded.entry_url, excluded.description)
      returning * into v_new;
      v_out := v_out || jsonb_build_object('ext_id', v_ext, 'id', coalesce(v_new.id, v_old.id),
        'status', case when v_old.id is null then 'created' when v_new.id is null then 'unchanged' else 'updated' end);
    exception
      when not_null_violation then v_out := v_out || app.reject(v_ext, 'MISSING_FIELD', 'name and start_date are required');
      when check_violation then v_out := v_out || app.reject(v_ext, 'INVALID_FIELD', 'Check that the end is after the start and that web addresses start with http');
      when invalid_datetime_format or datetime_field_overflow or invalid_text_representation then v_out := v_out || app.reject(v_ext, 'INVALID_FORMAT', 'Dates are YYYY-MM-DD, times are HH:MM and flags are true or false');
    end;
  end loop;
  return app.feed_summary(p_club, 'events', v_out);
end $$;

-- What has happened to the club's events since a moment, including State events it hosts.
create function public.svc_feed_status(p_club uuid, p_since timestamptz) returns jsonb
language sql stable security definer set search_path = '' as $$
  select jsonb_build_object('as_of', now(),
    'events', coalesce((select jsonb_agg(jsonb_build_object('ext_id', e.ext_id, 'id', e.id, 'name', e.name, 'tier', e.tier, 'status', e.status,
        'start_date', e.start_date, 'end_date', e.end_date, 'updated_at', e.updated_at) order by e.updated_at)
      from public.events e left join public.schedules s on s.id = e.schedule_id
      where e.org_id = p_club and e.updated_at > p_since and (s.id is null or s.status = 'published')), '[]'),
    'rejected', coalesce((select jsonb_agg(jsonb_build_object('at', l.at, 'area', l.area, 'rows', l.reasons) order by l.at)
      from public.sync_log l where l.club_id = p_club and l.at > p_since and l.rejected > 0), '[]'))
$$;

create function public.svc_log_fault(p_severity text, p_source text, p_code text, p_message text, p_org uuid default null) returns uuid
language sql security definer set search_path = '' as $$ select app.log_fault(p_severity, p_source, p_code, p_message, p_org) $$;
