-- Phase 2, step 2: memberships through the Feed, duplicates, and emails to the State and the club.
-- SMMC's own system, smmcApp, sends its members (John, 23 Dec). Design: portal-feed.md; membership-application.md s3; roadmap.md.

-- ---------------------------------------------------------------- keys
alter table public.sync_keys drop constraint sync_keys_scopes_check;
alter table public.sync_keys add constraint sync_keys_scopes_check check (scopes <@ array['club','officials','events','status','memberships'] and cardinality(scopes) > 0);

-- ---------------------------------------------------------------- emails: no names in them, and one a day at most to the State
insert into public.email_templates (code, subject, body) values
  ('MEMBERS_WAITING','Members to approve from {{club}}','{{club}} has members waiting for the State to approve. Open Portal > Members.'),
  ('MEMBERS_RETURNED','{{count}} of your members need a change','The State has sent back {{count}} of {{club}}''s members: {{note}} Open Portal > Members to see which ones.');

create function app.tell_registrar(p_club uuid, p_state uuid) returns void
language plpgsql security definer set search_path = '' as $$
declare v_to text;
begin
  for v_to in select * from app.org_recipients(p_state, array['registrar','state_admin']) loop
    perform app.queue_email('MEMBERS_WAITING', p_state, v_to, jsonb_build_object('club', (select name from public.orgs where id = p_club)), 'org', p_club, current_date::text);
  end loop;
end $$;
create function app.membership_waiting() returns trigger
language plpgsql security definer set search_path = '' as $$
begin perform app.tell_registrar(new.club_id, new.state_id); return null; end $$;
create trigger tell after insert or update of status on public.memberships for each row when (new.status = 'pending') execute function app.membership_waiting();

create function app.membership_returned() returns trigger
language plpgsql security definer set search_path = '' as $$
declare r record; v_to text;
begin
  for r in select a.from_org_id, a.comment, count(*) as n from changed a where a.process_code = 'MEMBER_REG' and a.decision = 'returned' group by 1, 2 loop
    for v_to in select * from app.org_recipients(r.from_org_id, array['membership_secretary','club_admin']) loop
      perform app.queue_email('MEMBERS_RETURNED', r.from_org_id, v_to, jsonb_build_object('club', (select name from public.orgs where id = r.from_org_id), 'count', r.n, 'note', r.comment),
        'org', r.from_org_id, md5(r.comment || now()::text));
    end loop;
  end loop;
  return null;
end $$;

create trigger tell after insert on public.approvals referencing new table as changed for each statement execute function app.membership_returned();

-- ---------------------------------------------------------------- Feed: POST /memberships
-- A row that might be someone already here is still added, because a system cannot answer a question. It comes back with
-- possible_match, and the State sees it under Possible duplicates.
create function public.svc_feed_memberships(p_club uuid, p_rows jsonb) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  v_state uuid := (select state_id from public.orgs where id = p_club); r jsonb; v_out jsonb := '[]'; v_ext text; v_season public.seasons; v_no text;
  m public.memberships; n public.memberships; sm public.state_members; p public.people; v_parent uuid; v_changed boolean; v_maybe boolean; v_warn text; v_new boolean;
begin
  if not app.flag('members', v_state) then return jsonb_build_object('error', 'MEMBERS_CLOSED'); end if;
  perform set_config('app.source', 'feed', true);
  for r in select * from jsonb_array_elements(p_rows) loop
    v_ext := app.clean(r, 'ext_id'); m := null; n := null; sm := null; p := null; v_changed := false; v_maybe := false; v_warn := null;
    begin
      if v_ext is null then v_out := v_out || app.reject(null, 'EXT_ID_MISSING', 'Every row needs ext_id'); continue; end if;
      -- With no season named, the one that is running.
      select * into v_season from public.seasons where org_id = v_state and (label = r ->> 'season' or (not r ? 'season' and current_date between start_date and end_date)) order by start_date desc limit 1;
      if v_season.id is null then v_out := v_out || app.reject(v_ext, 'UNKNOWN_SEASON', 'That season is not set up in this State. Seasons look like 2026-27'); continue; end if;
      select * into m from public.memberships where club_id = p_club and season_id = v_season.id and ext_id = v_ext for update;

      if coalesce((r ->> 'deleted')::boolean, false) then
        if m.id is null or m.status = 'lapsed' then v_out := v_out || jsonb_build_object('ext_id', v_ext, 'status', 'unchanged');
        else
          update public.memberships set status = 'lapsed' where id = m.id;
          v_out := v_out || jsonb_build_object('ext_id', v_ext, 'status', 'updated', 'id', m.id, 'membership_status', 'lapsed');
        end if;
        continue;
      end if;
      if app.clean(r, 'given_name') is null or app.clean(r, 'family_name') is null then v_out := v_out || app.reject(v_ext, 'MISSING_FIELD', 'given_name and family_name are required'); continue; end if;
      if (r ->> 'dob')::date > current_date then v_out := v_out || app.reject(v_ext, 'INVALID_FIELD', 'dob is in the future'); continue; end if;
      v_no := upper(app.clean(r, 'arya_no'));

      -- The club's own number is the same person every season. After that, only an ARYA number links by itself.
      select s.* into sm from public.memberships x join public.state_members s on s.id = x.state_member_id where x.club_id = p_club and x.ext_id = v_ext order by x.created_at desc limit 1;
      v_new := sm.id is null;
      if v_no is not null then
        select * into p from public.people where arya_no = v_no;
        if p.id is not null and (lower(p.family_name) <> lower(app.clean(r, 'family_name')) or (not v_new and p.id <> sm.person_id)) then
          v_out := v_out || app.reject(v_ext, 'ARYA_NO_MISMATCH', 'That ARYA number belongs to someone else. Check the number'); continue;
        end if;
      end if;
      if v_new then
        if p.id is null then
          v_maybe := exists (select 1 from app.possible_people(p_club, app.clean(r, 'given_name'), app.clean(r, 'family_name'), (r ->> 'dob')::date, app.clean(r, 'email')) q
                             join public.people o on o.id = q.person_id where lower(o.given_name) = lower(app.clean(r, 'given_name')) and lower(o.family_name) = lower(app.clean(r, 'family_name')));
          insert into public.people (given_name, family_name, dob, email, arya_no)
          values (app.clean(r, 'given_name'), app.clean(r, 'family_name'), (r ->> 'dob')::date, lower(app.clean(r, 'email')), v_no) returning * into p;
        end if;
        select * into sm from public.state_members where person_id = p.id and state_id = v_state;
        if sm.id is null then
          v_parent := p_club;
          if app.clean(r, 'home_club') is not null then
            select o.id into v_parent from public.orgs o where o.type = 'club' and o.state_id = v_state and o.status in ('active','lapsed')
              and lower(app.clean(r, 'home_club')) in (lower(o.name), lower(o.short_name), o.slug) limit 1;
            if v_parent is null then v_parent := p_club; v_warn := 'home_club is not a club in this State, so your club is the parent club'; end if;
          end if;
          insert into public.state_members (person_id, state_id, parent_club_id, phone, address, guardian_name, guardian_email, guardian_phone)
          values (p.id, v_state, v_parent, app.clean(r, 'phone'), app.clean(r, 'address'), app.clean(r, 'guardian_name'), lower(app.clean(r, 'guardian_email')), app.clean(r, 'guardian_phone')) returning * into sm;
        end if;
      end if;

      if m.id is null then
        insert into public.memberships (state_member_id, state_id, club_id, season_id, type, ext_id, paid, paid_on, source)
        values (sm.id, v_state, p_club, v_season.id, coalesce(app.clean(r, 'type'), 'senior'), v_ext, coalesce((r ->> 'paid')::boolean, false), (r ->> 'paid_on')::date, 'feed') returning * into n;
      end if;
      if app.keeps_details(sm.id, p_club) then
        select * into p from public.people where id = sm.person_id;
        v_changed := app.write_details(sm.id, r, p.confirmed_at is null, false);
      end if;
      if m.id is not null then
        -- Back with the State when the club fixed something that was sent back, or when a lapsed member returns.
        update public.memberships x set type = coalesce(app.clean(r, 'type'), 'senior'), paid = coalesce((r ->> 'paid')::boolean, false), paid_on = (r ->> 'paid_on')::date, source = 'feed',
          status = case when x.status = 'lapsed' or (x.status = 'returned' and (v_changed or x.type <> coalesce(app.clean(r, 'type'), 'senior'))) then 'pending' else x.status end
        where x.id = m.id and ((x.type, x.paid, x.paid_on) is distinct from (coalesce(app.clean(r, 'type'), 'senior'), coalesce((r ->> 'paid')::boolean, false), (r ->> 'paid_on')::date)
                               or x.status = 'lapsed' or (x.status = 'returned' and v_changed)) returning * into n;
      end if;
      select * into p from public.people where id = sm.person_id;
      v_out := v_out || jsonb_strip_nulls(jsonb_build_object('ext_id', v_ext, 'id', coalesce(n.id, m.id), 'status', case when m.id is null then 'created' when n.id is not null or v_changed then 'updated' else 'unchanged' end,
        'membership_status', coalesce(n.status, m.status), 'arya_no', p.arya_no, 'possible_match', nullif(v_maybe, false), 'warning', v_warn));
    exception
      when unique_violation then v_out := v_out || app.reject(v_ext, 'DUPLICATE_MEMBER', 'This person is already on your list for the season, under another ext_id');
      when check_violation or not_null_violation then v_out := v_out || app.reject(v_ext, 'INVALID_FIELD', 'Check the email, phone, ARYA number and type');
      when invalid_datetime_format or datetime_field_overflow or invalid_text_representation then v_out := v_out || app.reject(v_ext, 'INVALID_FORMAT', 'Dates are YYYY-MM-DD and flags are true or false');
    end;
  end loop;
  return app.feed_summary(p_club, 'memberships', v_out);
end $$;

-- The key's areas come back too, so that member details go only to a key that may send them.
create or replace function public.svc_check_key(p_hash text, p_scope text) returns jsonb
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
  return jsonb_build_object('club_id', k.club_id, 'scopes', to_jsonb(k.scopes));
end $$;

drop function public.svc_feed_status(uuid, timestamptz);
create function public.svc_feed_status(p_club uuid, p_since timestamptz, p_members boolean default false) returns jsonb
language sql stable security definer set search_path = '' as $$
  select jsonb_build_object('as_of', now(),
    'events', coalesce((select jsonb_agg(jsonb_build_object('ext_id', e.ext_id, 'id', e.id, 'name', e.name, 'tier', e.tier, 'status', e.status,
        'start_date', e.start_date, 'end_date', e.end_date, 'updated_at', e.updated_at) order by e.updated_at)
      from public.events e left join public.schedules s on s.id = e.schedule_id
      where e.org_id = p_club and e.updated_at > p_since and (s.id is null or s.status = 'published')), '[]'),
    'rejected', coalesce((select jsonb_agg(jsonb_build_object('at', l.at, 'area', l.area, 'rows', l.reasons) order by l.at)
      from public.sync_log l where l.club_id = p_club and l.at > p_since and l.rejected > 0), '[]'))
  || case when p_members then jsonb_build_object('memberships', coalesce((
      select jsonb_agg(jsonb_build_object('ext_id', m.ext_id, 'id', m.id, 'season', s.label, 'membership_status', m.status, 'arya_no', p.arya_no,
          'note', case when m.status = 'returned' then (select a.comment from public.approvals a where a.entity_id = m.id and a.process_code = 'MEMBER_REG' order by a.decided_at desc limit 1) end,
          'updated_at', greatest(m.updated_at, p.updated_at)) order by m.updated_at)
      from public.memberships m join public.seasons s on s.id = m.season_id join public.state_members sm on sm.id = m.state_member_id join public.people p on p.id = sm.person_id
      where m.club_id = p_club and s.end_date > current_date - interval '12 months' and greatest(m.updated_at, p.updated_at) > p_since), '[]')) else '{}'::jsonb end
$$;

-- ---------------------------------------------------------------- ending a membership in the Portal
-- Someone who left, or was added by mistake. Taking them back sends them to the State again.
create function public.end_membership(p_membership_id uuid, p_ended boolean) returns void
language plpgsql security definer set search_path = '' as $$
declare m public.memberships;
begin
  select * into m from public.memberships where id = p_membership_id for update;
  if m.id is null or not app.can_keep_members(m.club_id) then raise exception 'You cannot change this member' using errcode = '42501'; end if;
  if app.area_source(m.club_id, 'memberships') <> 'portal' then
    raise exception 'This club''s own system keeps its members, so change them there' using errcode = '42501';
  end if;
  if not p_ended and not app.flag('members', m.state_id) then raise exception 'Member records are not open in this State yet' using errcode = '22023'; end if;
  update public.memberships set status = case when p_ended then 'lapsed' else 'pending' end where id = m.id and (status = 'lapsed') <> p_ended;
end $$;

-- ---------------------------------------------------------------- duplicates
-- Two records in one State with the same name, unless both have a date of birth and they differ.
create function public.possible_duplicates(p_state_id uuid)
returns table (person_a uuid, person_b uuid, name text, a jsonb, b jsonb)
language sql stable security definer set search_path = '' as $$
  with x as (
    select p.*, sm.phone, (select jsonb_agg(distinct o.name) from public.memberships m join public.orgs o on o.id = m.club_id where m.state_member_id = sm.id) as clubs
    from public.people p join public.state_members sm on sm.person_id = p.id
    where sm.state_id = p_state_id and p_state_id in (select app.member_states()))
  select l.id, r.id, l.given_name || ' ' || l.family_name,
    jsonb_build_object('arya_no', l.arya_no, 'dob', l.dob, 'email', l.email, 'phone', l.phone, 'clubs', l.clubs),
    jsonb_build_object('arya_no', r.arya_no, 'dob', r.dob, 'email', r.email, 'phone', r.phone, 'clubs', r.clubs)
  from x l join x r on lower(l.family_name) = lower(r.family_name) and lower(l.given_name) = lower(r.given_name)
    and (l.dob = r.dob or l.dob is null or r.dob is null) and (l.arya_no is null or r.arya_no is null)
    -- The record with an ARYA number comes first, then the older one, and it is the one to keep.
    and ((r.arya_no is null and l.arya_no is not null) or ((l.arya_no is null) = (r.arya_no is null) and (l.created_at, l.id) < (r.created_at, r.id)))
  order by l.family_name, l.given_name
$$;

-- Moves everything from one record to the other and removes the empty one. Gaps in the kept record are filled.
create function public.merge_people(p_keep uuid, p_drop uuid) returns void
language plpgsql security definer set search_path = '' as $$
declare k public.people; d public.people; s record; c record; v_sm uuid;
begin
  if p_keep = p_drop then raise exception 'Choose two different people' using errcode = '22023'; end if;
  perform 1 from public.people where id in (p_keep, p_drop) order by id for update;
  select * into k from public.people where id = p_keep; select * into d from public.people where id = p_drop;
  if k.id is null or d.id is null
     or not exists (select 1 from public.state_members where person_id = p_keep and state_id in (select app.member_states()))
     or not exists (select 1 from public.state_members where person_id = p_drop and state_id in (select app.member_states()))
     or exists (select 1 from public.state_members where person_id = p_drop and state_id not in (select app.member_states())) then
    raise exception 'You can merge only people in your own State' using errcode = '42501';
  end if;
  if k.arya_no is not null and d.arya_no is not null then raise exception 'These people have different ARYA numbers' using errcode = '22023'; end if;
  if k.dob <> d.dob then raise exception 'These people have different dates of birth' using errcode = '22023'; end if;
  if k.auth_user_id is not null and d.auth_user_id is not null then raise exception 'Both people sign in to the Portal. Ask the system admin' using errcode = '22023'; end if;

  for s in select * from public.state_members where person_id = p_drop loop
    select id into v_sm from public.state_members where person_id = p_keep and state_id = s.state_id;
    if v_sm is null then update public.state_members set person_id = p_keep where id = s.id; continue; end if;
    -- Both records may be on one club's list for one season. The kept record's row stays.
    for c in select x.id as gone, x.ext_id, y.id as stays from public.memberships x join public.memberships y on y.club_id = x.club_id and y.season_id = x.season_id
             where x.state_member_id = s.id and y.state_member_id = v_sm loop
      delete from public.memberships where id = c.gone;
      update public.memberships set ext_id = coalesce(ext_id, c.ext_id) where id = c.stays;
    end loop;
    update public.memberships set state_member_id = v_sm where state_member_id = s.id;
    update public.state_members t set phone = coalesce(t.phone, o.phone), address = coalesce(t.address, o.address), guardian_name = coalesce(t.guardian_name, o.guardian_name),
      guardian_email = coalesce(t.guardian_email, o.guardian_email), guardian_phone = coalesce(t.guardian_phone, o.guardian_phone) from public.state_members o where t.id = v_sm and o.id = s.id;
    delete from public.state_members where id = s.id;
  end loop;
  update public.consents set person_id = p_keep where person_id = p_drop;
  update public.sensitive_read_log set person_id = p_keep where person_id = p_drop;
  delete from public.people where id = p_drop;
  update public.people set arya_no = coalesce(arya_no, d.arya_no), dob = coalesce(dob, d.dob), email = coalesce(email, d.email), auth_user_id = coalesce(auth_user_id, d.auth_user_id),
    public_name_mode = coalesce(public_name_mode, d.public_name_mode), confirmed_at = coalesce(confirmed_at, d.confirmed_at) where id = p_keep;
end $$;

-- ---------------------------------------------------------------- grants
revoke execute on function app.tell_registrar(uuid, uuid), app.membership_waiting(), app.membership_returned() from public, anon, authenticated;
revoke execute on function public.svc_feed_memberships(uuid, jsonb), public.svc_feed_status(uuid, timestamptz, boolean) from public, anon, authenticated;
grant execute on function public.svc_feed_memberships(uuid, jsonb), public.svc_feed_status(uuid, timestamptz, boolean) to service_role;
revoke execute on function public.possible_duplicates(uuid), public.merge_people(uuid, uuid), public.end_membership(uuid, boolean) from public, anon;
grant execute on function public.possible_duplicates(uuid), public.merge_people(uuid, uuid), public.end_membership(uuid, boolean) to authenticated;
