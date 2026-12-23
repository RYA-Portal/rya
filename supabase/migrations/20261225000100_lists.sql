-- Phase 2, step 2b: member and boat lists in and out, for clubs and the State.
-- Design: portal-feed.md, Lists in and out; reporting.md s2; security-privacy.md s3; roadmap.md, Phase 2 plan.
-- Rows arrive already read from the file, because the browser reads the CSV. Every rule about who may see and change what is the
-- same as on the Members and Boats screens: the rows go through add_member, update_member and save_boat.

-- ---------------------------------------------------------------- downloads
create table public.export_log (
  id bigint generated always as identity primary key,
  at timestamptz not null default now(),
  user_id uuid default auth.uid(),
  org_id uuid not null references public.orgs(id),             -- whose list it was
  list text not null check (list in ('members','boats')),
  season_id uuid references public.seasons(id),
  row_count int not null
);
create index export_log_org on public.export_log (org_id, at desc);
alter table public.export_log enable row level security;
create policy read on public.export_log for select to authenticated using (app.can_edit_org(org_id));
grant select on public.export_log to authenticated;
grant all on public.export_log to service_role;

-- Kept for 7 years, like the change log.
create function app.log_export(p_org uuid, p_list text, p_season uuid, p_rows jsonb) returns void
language plpgsql security definer set search_path = '' as $$
begin
  delete from public.export_log where at < now() - interval '7 years';
  insert into public.export_log (org_id, list, season_id, row_count) values (p_org, p_list, p_season, jsonb_array_length(p_rows));
end $$;

-- The people who may change a list may download it, with what they already see on screen. A system admin can look but not download.
-- One jsonb value, so the limit on rows for one request does not cut the list short.
create function public.export_members(p_org_id uuid, p_season_id uuid) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare v_type text := (select type from public.orgs where id = p_org_id); v_rows jsonb;
begin
  if v_type = 'club' and app.can_keep_members(p_org_id) then
    select jsonb_agg(to_jsonb(c) - array['membership_id','state_member_id','name','keeps_details','confirmed','parent_club']
        || jsonb_build_object('home_club', c.parent_club, 'news', case when not c.details_hidden then app.wants_news(c.state_member_id) end))
      into v_rows from public.club_members(p_org_id, p_season_id) c;
  elsif v_type = 'state' and p_org_id in (select app.member_states()) then
    select jsonb_agg(jsonb_build_object('club', g.name, 'ext_id', m.ext_id, 'given_name', p.given_name, 'family_name', p.family_name, 'type', m.type, 'status', m.status, 'paid', m.paid, 'paid_on', m.paid_on,
        'arya_no', p.arya_no, 'dob', p.dob, 'email', p.email, 'phone', sm.phone, 'address', sm.address, 'guardian_name', sm.guardian_name, 'guardian_email', sm.guardian_email, 'guardian_phone', sm.guardian_phone,
        'home_club', h.name, 'news', app.wants_news(sm.id)) order by g.name, p.family_name, p.given_name)
      into v_rows from public.memberships m join public.state_members sm on sm.id = m.state_member_id join public.people p on p.id = sm.person_id
      join public.orgs g on g.id = m.club_id join public.orgs h on h.id = sm.parent_club_id where m.state_id = p_org_id and m.season_id = p_season_id;
  else raise exception 'Your role cannot download this list' using errcode = '42501'; end if;
  v_rows := coalesce(v_rows, '[]');
  perform app.log_export(p_org_id, 'members', p_season_id, v_rows);
  return v_rows;
end $$;

-- Null when the member has never answered.
create function app.wants_news(p_state_member uuid) returns boolean
language sql stable security definer set search_path = '' as $$
  select c.given from public.consents c where c.kind = 'marketing' and c.person_id = (select person_id from public.state_members where id = p_state_member) order by c.id desc limit 1
$$;

create function public.export_boats(p_org_id uuid) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare v_type text := (select type from public.orgs where id = p_org_id); v_rows jsonb;
begin
  if not coalesce((v_type = 'club' and app.can_keep_members(p_org_id)) or (v_type = 'state' and p_org_id in (select app.member_states())), false) then
    raise exception 'Your role cannot download this list' using errcode = '42501';
  end if;
  select coalesce(jsonb_agg(to_jsonb(b) - array['boat_id','club_boat_id','owner_id','may_change']
      || jsonb_build_object('owner_no', (select m.ext_id from public.memberships m where v_type = 'club' and m.club_id = p_org_id and m.state_member_id = b.owner_id and m.ext_id is not null order by m.created_at desc limit 1))), '[]')
    into v_rows from public.boat_list(p_org_id) b;
  perform app.log_export(p_org_id, 'boats', null, v_rows);
  return v_rows;
end $$;

-- Who downloaded what: a club's own downloads, and for a State its clubs' too.
create function public.export_list(p_org_id uuid)
returns table (at timestamptz, who text, org text, list text, season text, row_count int)
language sql stable security definer set search_path = '' as $$
  select l.at, u.email, o.name, l.list, s.label, l.row_count
  from public.export_log l join public.orgs o on o.id = l.org_id left join auth.users u on u.id = l.user_id left join public.seasons s on s.id = l.season_id
  where app.can_edit_org(p_org_id) and (l.org_id = p_org_id or o.state_id = p_org_id)
  order by l.id desc limit 50
$$;

-- ---------------------------------------------------------------- uploads
-- An upload is a sync_log row with source csv. The rows it added carry its id, so that it can be undone for 7 days.
alter table public.sync_log add column season_id uuid references public.seasons(id), add column by_user uuid, add column undone_at timestamptz;
alter table public.memberships add column import_id bigint;      -- no foreign key: sync_log rows go after 12 months
alter table public.club_boats add column import_id bigint;
create index memberships_import on public.memberships (import_id) where import_id is not null;
create index club_boats_import on public.club_boats (import_id) where import_id is not null;

-- Spreadsheets drop the zeros at the front of a number, so 0142 and 142 are the same.
create function app.same_no(a text, b text) returns boolean
language sql immutable set search_path = '' as $$ select ltrim(upper(btrim(a)), '0') = ltrim(upper(btrim(b)), '0') $$;

-- What went wrong with a row, in words for the person who made the file.
create function app.row_problem(p_state text, p_message text, p_constraint text) returns text
language sql immutable set search_path = '' as $$
  select case when p_state in ('22023','42501') then p_message
    when p_state = '23505' then 'Another row on the list already has this number'
    when p_state = '23514' then 'Check the ' || replace(replace(regexp_replace(p_constraint, '^(people|state_members|memberships|boats|club_boats|sail_numbers)_(.*?)_check\d*$', '\2'), '_', ' '), 'arya no', 'ARYA number')
    else 'Check the dates and the yes or no columns' end
$$;

create function app.can_import(p_club uuid, p_area text, p_rows jsonb) returns void
language plpgsql security definer set search_path = '' as $$
declare v_state uuid := (select state_id from public.orgs where id = p_club and type = 'club' and status = 'active');
begin
  if not app.can_keep_members(p_club) then raise exception 'Your role cannot upload a list here' using errcode = '42501'; end if;
  if v_state is null then raise exception 'This club is not active' using errcode = '22023'; end if;
  if not app.flag('members', v_state) then raise exception 'Member records are not open in this State yet' using errcode = '22023'; end if;
  if app.area_source(p_club, p_area) <> 'portal' then raise exception 'This club''s own system keeps this list, so change it there' using errcode = '42501'; end if;
  if jsonb_typeof(p_rows) is distinct from 'array' or jsonb_array_length(p_rows) not between 1 and 300 then raise exception 'A file has 1 to 300 rows. Split a longer one' using errcode = '22023'; end if;
  if not app.within_rate('list_upload:' || auth.uid(), 60, 3600) then raise exception 'Too many uploads. Try again in an hour' using errcode = '22023'; end if;
end $$;

-- ---------------------------------------------------------------- members
-- Each row: line, the fields of add_member, home_club (a name), and for a row the person was asked about, person_id or new.
-- Only filled cells count, so an empty cell never clears anything. Someone already in the club is found by member number, then ARYA
-- number, then name. Anyone else goes through add_member, which asks when the person may already be recorded.
create function app.import_members(p_club uuid, p_season uuid, p_rows jsonb, p_import bigint) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  c_who text[] := array['given_name','family_name','dob','arya_no']; c_contact text[] := array['email','phone','address','guardian_name','guardian_email','guardian_phone']; c_ours text[] := array['type','ext_id','paid','paid_on'];
  v_state uuid := (select state_id from public.orgs where id = p_club); v_state_role boolean := v_state in (select app.member_states());
  r jsonb; v_out jsonb := '[]'; v_seen uuid[] := '{}'; v_added uuid[] := '{}'; v_ids uuid[]; v_given text; v_family text; v_ext text; v_no text; v_dob date; v_email text; v_name text;
  sm public.state_members; p public.people; m public.memberships; last public.memberships; v_now jsonb; v_diff jsonb; v_status text; v_warn text; v_answer jsonb; v_person uuid; v_home uuid; v_con text;
begin
  for r in select jsonb_strip_nulls(value) from jsonb_array_elements(p_rows) loop
    sm := null; p := null; m := null; last := null; v_warn := null; v_home := null; v_diff := '{}'; v_now := '{}';
    v_given := app.clean(r, 'given_name'); v_family := app.clean(r, 'family_name'); v_name := concat_ws(' ', v_given, v_family); v_ext := app.clean(r, 'ext_id'); v_no := upper(app.clean(r, 'arya_no')); v_email := lower(app.clean(r, 'email'));
    begin
      if v_given is null or v_family is null then raise exception 'Needs a given name and a family name' using errcode = '22023'; end if;
      v_dob := app.clean(r, 'dob')::date; v_person := app.clean(r, 'person_id')::uuid;
      -- A member whose last season ended over a year ago is no longer the club's to look up, and their number may have been given to someone else.
      if v_ext is not null then
        select s.* into sm from public.memberships x join public.state_members s on s.id = x.state_member_id join public.seasons q on q.id = x.season_id
        where x.club_id = p_club and app.same_no(x.ext_id, v_ext) and q.end_date > current_date - interval '12 months' order by x.ext_id = v_ext desc, x.season_id = p_season desc, x.created_at desc limit 1;
        select * into p from public.people where id = sm.person_id;
        if lower(p.family_name) <> lower(v_family) and lower(p.given_name) <> lower(v_given) then
          raise exception 'Member number % belongs to % %. Check the number', v_ext, p.given_name, p.family_name using errcode = '22023';
        end if;
      end if;
      if sm.id is null then
        -- By ARYA number, by the answer the person gave, or by name when nothing else in the row says it is someone else.
        select array_agg(distinct s.id) into v_ids from public.memberships x join public.state_members s on s.id = x.state_member_id join public.people q on q.id = s.person_id join public.seasons z on z.id = x.season_id
        where x.club_id = p_club and z.end_date > current_date - interval '12 months' and lower(q.family_name) = lower(v_family)
          and case when v_person is not null then q.id = v_person and q.id in (select person_id from app.possible_people(p_club, v_given, v_family, v_dob, v_email))
                   when q.arya_no = v_no then true
                   else not coalesce((r ->> 'new')::boolean, false) and lower(q.given_name) = lower(v_given) and coalesce(q.dob = v_dob, true) and coalesce(q.arya_no = v_no, true)
                        and (q.dob = v_dob or coalesce(q.email = v_email, true)) and (v_ext is null or x.ext_id is null) end;
        if cardinality(v_ids) > 1 then raise exception 'More than one member has this name. Add the member number' using errcode = '22023'; end if;
        select * into sm from public.state_members where id = v_ids[1];
      end if;

      if sm.id is null then
        if app.clean(r, 'home_club') is not null then
          select o.id into v_home from public.orgs o where o.type = 'club' and o.state_id = v_state and o.status in ('active','lapsed') and lower(app.clean(r, 'home_club')) in (lower(o.name), lower(o.short_name), o.slug) limit 1;
          if v_home is null then v_warn := 'The home club is not a club in this State, so your club is the home club'; end if;
        end if;
        -- Relatives in the same file share an email. They are new too, so they are not a question.
        v_ids := array(select person_id from app.possible_people(p_club, v_given, v_family, v_dob, v_email) where person_id <> all (v_added));
        v_answer := public.add_member(p_club, p_season, r || jsonb_build_object('home_club_id', v_home), v_person, coalesce((r ->> 'new')::boolean, false) or cardinality(v_ids) = 0);
        if v_answer ->> 'status' = 'possible' then
          v_out := v_out || jsonb_build_object('line', r -> 'line', 'name', v_name, 'status', 'possible', 'matches', (select jsonb_agg(x) from jsonb_array_elements(v_answer -> 'matches') x where (x ->> 'person_id')::uuid = any (v_ids)));
          continue;
        end if;
        update public.memberships set source = 'csv', import_id = p_import where id = (v_answer ->> 'membership_id')::uuid returning * into m;
        select * into sm from public.state_members where id = m.state_member_id;
        if sm.id = any (v_seen) then raise exception 'This person is in the file twice' using errcode = '22023'; end if;
        v_seen := v_seen || sm.id; v_added := v_added || sm.person_id;
        if not app.club_sees(sm.id, p_club) then v_warn := (select name from public.orgs where id = sm.parent_club_id) || ' keeps this member''s details. You see them once the State approves the membership'; end if;
        v_out := v_out || jsonb_strip_nulls(jsonb_build_object('line', r -> 'line', 'name', v_name, 'status', 'created', 'warning', v_warn));
        continue;
      end if;

      if sm.id = any (v_seen) then raise exception 'This person is in the file twice' using errcode = '22023'; end if;
      v_seen := v_seen || sm.id;
      select * into p from public.people where id = sm.person_id; v_name := p.given_name || ' ' || p.family_name;
      select * into last from public.memberships where club_id = p_club and state_member_id = sm.id order by season_id = p_season desc, created_at desc limit 1;
      if app.same_no(last.ext_id, v_ext) then v_ext := last.ext_id; end if;
      if last.season_id = p_season then
        m := last; v_status := 'unchanged';
        if m.status = 'lapsed' then perform public.end_membership(m.id, false); v_status := 'back'; end if;
        v_now := jsonb_build_object('type', m.type, 'ext_id', m.ext_id, 'paid', m.paid, 'paid_on', m.paid_on);
      else
        insert into public.memberships (state_member_id, state_id, club_id, season_id, type, ext_id, paid, paid_on, source, import_id)
        values (sm.id, v_state, p_club, p_season, coalesce(app.clean(r, 'type'), last.type), coalesce(v_ext, last.ext_id), coalesce((r ->> 'paid')::boolean, false), app.clean(r, 'paid_on')::date, 'csv', p_import) returning * into m;
        v_status := 'renewed';
      end if;

      -- What the row would change. Capital letters in a name and spaces in a phone number are not a change.
      v_now := v_now || jsonb_build_object('given_name', p.given_name, 'family_name', p.family_name, 'dob', p.dob, 'arya_no', p.arya_no, 'email', p.email, 'phone', sm.phone, 'address', sm.address,
        'guardian_name', sm.guardian_name, 'guardian_email', sm.guardian_email, 'guardian_phone', sm.guardian_phone);
      select coalesce(jsonb_object_agg(k, v), '{}') into v_diff from (
        select k, case when k in ('email','guardian_email') then lower(app.clean(r, k)) when k = 'arya_no' then v_no when k = 'ext_id' then v_ext when k in ('dob','paid_on') then app.clean(r, k)::date::text when k = 'paid' then (r ->> k)::boolean::text else app.clean(r, k) end as v
        from unnest(c_who || c_contact || c_ours) k where v_now ? k) x
      where v is not null and case when k in ('given_name','family_name') then lower(v) <> lower(v_now ->> k)
        when k in ('phone','guardian_phone') then regexp_replace(v, '\D', '', 'g') is distinct from regexp_replace(v_now ->> k, '\D', '', 'g') else v is distinct from v_now ->> k end;

      if not v_state_role and not app.keeps_details(sm.id, p_club) then
        -- Says nothing about whether hidden details are the same as the file's.
        if (case when app.club_sees(sm.id, p_club) then v_diff ?| (c_who || c_contact) else r ?| (c_contact || array['dob']) end) then
          v_warn := (select name from public.orgs where id = sm.parent_club_id) || ' keeps this member''s details, so they stay as they are';
        end if;
        v_diff := v_diff - (c_who || c_contact);
      elsif not v_state_role and (p.confirmed_at is not null or app.in_two_states(p.id)) then
        if app.in_two_states(p.id) and v_diff ? 'email' then v_warn := 'This person is registered in two States, so ask the State registrar to change their email'; v_diff := v_diff - 'email'; end if;
        if v_diff ?| c_who then v_warn := 'The State has confirmed this person, so ask the State registrar to change their name, date of birth or ARYA number'; end if;
        v_diff := v_diff - c_who;
      end if;
      if v_diff <> '{}' then perform public.update_member(m.id, v_diff); if v_status = 'unchanged' then v_status := 'updated'; end if; end if;
      v_out := v_out || jsonb_strip_nulls(jsonb_build_object('line', r -> 'line', 'name', v_name, 'status', v_status, 'warning', v_warn,
        'changes', (select jsonb_agg(jsonb_build_object('field', key, 'old', coalesce(v_now ->> key, ''), 'new', value)) from jsonb_each_text(v_diff))));
    exception when sqlstate '22023' or insufficient_privilege or unique_violation or check_violation or invalid_datetime_format or datetime_field_overflow or invalid_text_representation then
      get stacked diagnostics v_con = constraint_name;
      v_out := v_out || jsonb_build_object('line', r -> 'line', 'name', v_name, 'status', 'rejected', 'reason', app.row_problem(sqlstate, sqlerrm, v_con));
    end;
  end loop;
  return jsonb_build_object('rows', v_out, 'absent', coalesce((select jsonb_agg(q.given_name || ' ' || q.family_name order by q.family_name, q.given_name)
    from public.memberships x join public.state_members s on s.id = x.state_member_id join public.people q on q.id = s.person_id
    where x.club_id = p_club and x.season_id = p_season and x.status <> 'lapsed' and s.id <> all (v_seen)
      and not exists (select 1 from jsonb_array_elements(v_out) o, jsonb_array_elements(o -> 'matches') t where (t ->> 'person_id')::uuid = q.id)), '[]'));
end $$;

-- ---------------------------------------------------------------- boats
-- Each row: line, the fields of save_boat, and the owner by member number (owner_no) or name (owner). A boat already on the list is found
-- by the club's number, then the hull number, then the sail number.
create function app.import_boats(p_club uuid, p_rows jsonb, p_import bigint) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  v_list jsonb := (select coalesce(jsonb_agg(to_jsonb(b)), '[]') from public.boat_list(p_club) b);
  r jsonb; b jsonb; v_out jsonb := '[]'; v_seen uuid[] := '{}'; v_ref uuid; v_ids uuid[]; v_owner uuid; v_diff jsonb; v_status text; v_warn text; v_name text; v_hrn text; v_sail text; v_con text; v_owned text;
begin
  for r in select jsonb_strip_nulls(value) from jsonb_array_elements(p_rows) loop
    b := null; v_ref := null; v_owner := null; v_warn := null; v_diff := '{}'; v_hrn := app.tidy_no(r ->> 'hrn'); v_sail := app.tidy_no(r ->> 'sail_no'); v_name := concat_ws(' ', upper(app.clean(r, 'class')), coalesce(v_sail, v_hrn));
    begin
      if app.clean(r, 'class') is null then raise exception 'Needs a class' using errcode = '22023'; end if;
      select x into b from jsonb_array_elements(v_list) x where app.same_no(x ->> 'ext_id', app.clean(r, 'ext_id')) order by x ->> 'ext_id' = app.clean(r, 'ext_id') desc limit 1;
      if b ->> 'hrn' <> v_hrn and not coalesce(app.same_no(b ->> 'sail_no', v_sail), false) then raise exception 'Boat number % is another boat on the list. Check the number', app.clean(r, 'ext_id') using errcode = '22023'; end if;
      if b is null and v_hrn is not null then select x into b from jsonb_array_elements(v_list) x where lower(x ->> 'class') = lower(app.clean(r, 'class')) and x ->> 'hrn' = v_hrn; end if;
      if b is null and v_sail is not null then
        select array_agg((x ->> 'club_boat_id')::uuid) into v_ids from jsonb_array_elements(v_list) x where lower(x ->> 'class') = lower(app.clean(r, 'class')) and app.same_no(x ->> 'sail_no', v_sail) and (v_hrn is null or x ->> 'hrn' is null)
          and (app.clean(r, 'ext_id') is null or x ->> 'ext_id' is null);
        if cardinality(v_ids) > 1 then raise exception 'More than one boat has this sail number. Add the hull number' using errcode = '22023'; end if;
        select x into b from jsonb_array_elements(v_list) x where (x ->> 'club_boat_id')::uuid = v_ids[1];
      end if;
      v_ref := (b ->> 'club_boat_id')::uuid;
      if v_ref = any (v_seen) then raise exception 'This boat is in the file twice' using errcode = '22023'; end if;
      if v_ref is not null then v_seen := v_seen || v_ref; end if;

      -- The owner is one of the club's members.
      if app.clean(r, 'owner_no') is not null or app.clean(r, 'owner') is not null then
        select array_agg(distinct s.id) into v_ids from public.memberships m join public.state_members s on s.id = m.state_member_id join public.people p on p.id = s.person_id
        where m.club_id = p_club and app.club_sees(s.id, p_club) and case when app.clean(r, 'owner_no') is not null then app.same_no(m.ext_id, app.clean(r, 'owner_no')) else lower(p.given_name || ' ' || p.family_name) = lower(app.clean(r, 'owner')) end;
        if cardinality(v_ids) = 1 then v_owner := v_ids[1];
        else v_warn := case when v_ids is null then 'The owner is not one of the club''s members, so the owner is not set' else 'More than one member matches the owner, so the owner is not set. Add the owner''s member number' end; end if;
      end if;

      if b is null then
        v_ref := public.save_boat(p_club, null, r - array['owner','owner_no','line'], v_owner, false);
        if v_ref = any (v_seen) then raise exception 'This boat is in the file twice' using errcode = '22023'; end if;
        v_seen := v_seen || v_ref; v_status := 'created';
        update public.club_boats set import_id = p_import where id = v_ref;
      else
        v_name := concat_ws(' ', b ->> 'class', coalesce(b ->> 'sail_no', b ->> 'hrn'));
        select coalesce(jsonb_object_agg(k, v), '{}') into v_diff from (
          select k, case k when 'hrn' then v_hrn when 'sail_no' then v_sail when 'class' then upper(app.clean(r, k)) when 'active' then (r ->> k)::boolean::text else app.clean(r, k) end as v from unnest(array['class','hrn','sail_no','sail_no_type','name','model','colour','ext_id','active']) k) x
        where v is not null and case when k = 'class' then lower(v) <> lower(b ->> k) when k in ('sail_no','ext_id') then app.same_no(v, b ->> k) is not true else v is distinct from b ->> k end;
        if not (b ->> 'may_change')::boolean then
          if v_diff - array['ext_id','active'] <> '{}' then v_warn := 'Another club''s member owns this boat, so its details stay as they are'; end if;
          v_diff := v_diff - array['class','hrn','sail_no','sail_no_type','name','model','colour'];
        end if;
        -- A number and who gave it go together.
        if v_diff ?| array['sail_no','sail_no_type'] then
          v_diff := v_diff || jsonb_strip_nulls(jsonb_build_object('sail_no', coalesce(v_diff ->> 'sail_no', b ->> 'sail_no'), 'sail_no_type', coalesce(app.clean(r, 'sail_no_type'), b ->> 'sail_no_type')));
          if not v_diff ? 'sail_no' then v_diff := v_diff - 'sail_no_type'; end if;
        end if;
        if v_owner = (b ->> 'owner_id')::uuid then v_owner := null; end if;
        v_status := case when (b ->> 'ended')::boolean then 'back' when v_diff <> '{}' or v_owner is not null then 'updated' else 'unchanged' end;
        if v_status <> 'unchanged' then perform public.save_boat(p_club, v_ref, v_diff || case when v_status = 'back' then '{"active":true}'::jsonb else '{}' end, v_owner, false); end if;
      end if;
      if v_owner is not null then
        v_owned := app.owner_status((select boat_id from public.club_boats where id = v_ref), p_club);
        if v_owned in ('waiting','refused') then v_warn := case v_owned when 'waiting' then 'The new owner waits for the current owner''s club or the class to agree' else 'The current owner''s club or the class refused this owner before' end; end if;
      end if;
      v_out := v_out || jsonb_strip_nulls(jsonb_build_object('line', r -> 'line', 'name', v_name, 'status', v_status, 'warning', v_warn,
        'changes', case when b is not null then (select jsonb_agg(x) from (select jsonb_build_object('field', key, 'old', coalesce(b ->> key, ''), 'new', value) as x from jsonb_each_text(v_diff) where value is distinct from b ->> key
          union all select jsonb_build_object('field', 'owner', 'old', coalesce(b ->> 'owner', ''), 'new', (select p.given_name || ' ' || p.family_name from public.state_members s join public.people p on p.id = s.person_id where s.id = v_owner)) where v_owner is not null) y) end));
    exception when sqlstate '22023' or insufficient_privilege or unique_violation or check_violation or invalid_datetime_format or invalid_text_representation then
      get stacked diagnostics v_con = constraint_name;
      v_out := v_out || jsonb_build_object('line', r -> 'line', 'name', v_name, 'status', 'rejected', 'reason', app.row_problem(sqlstate, sqlerrm, v_con));
    end;
  end loop;
  return jsonb_build_object('rows', v_out, 'absent', coalesce((select jsonb_agg(concat_ws(' ', x ->> 'class', coalesce(x ->> 'sail_no', x ->> 'hrn'))) from jsonb_array_elements(v_list) x
    where not (x ->> 'ended')::boolean and x ->> 'registration' <> 'retired' and (x ->> 'club_boat_id')::uuid <> all (v_seen)), '[]'));
end $$;

-- ---------------------------------------------------------------- check, then save
-- The check does the whole upload and rolls it back, so what it shows is what saving will do. p_mapping says which column of the club's own
-- file is which field, and is kept for next time.
create function public.import_list(p_club_id uuid, p_area text, p_season_id uuid, p_rows jsonb, p_save boolean default false, p_mapping jsonb default null) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare v_id bigint; v_out jsonb; v_match uuid;
begin
  if p_area is null or p_area not in ('memberships','boats') then raise exception 'Choose members or boats' using errcode = '22023'; end if;
  perform app.can_import(p_club_id, p_area, p_rows);
  if p_area = 'memberships' and not exists (select 1 from public.seasons s join public.orgs o on o.state_id = s.org_id where o.id = p_club_id and s.id = p_season_id and s.end_date >= current_date) then
    raise exception 'Choose a season of this State that has not ended' using errcode = '22023';
  end if;
  perform set_config('app.source', 'csv', true);
  begin
    insert into public.sync_log (club_id, area, source, season_id, by_user) values (p_club_id, p_area, 'csv', case when p_area = 'memberships' then p_season_id end, auth.uid()) returning id into v_id;
    v_out := case p_area when 'memberships' then app.import_members(p_club_id, p_season_id, p_rows, v_id) else app.import_boats(p_club_id, p_rows, v_id) end;
    if not coalesce(p_save, false) then raise exception 'only a check' using errcode = 'RYA00'; end if;
  exception when sqlstate 'RYA00' then
    -- The log of who was shown a match, and the limit on matches, were rolled back with the rest.
    for v_match in select (t ->> 'person_id')::uuid from jsonb_array_elements(v_out -> 'rows') o, jsonb_array_elements(o -> 'matches') t loop
      insert into public.sensitive_read_log (org_id, person_id, reason) values (p_club_id, v_match, 'possible match shown');
    end loop;
    for v_match in select p_club_id from jsonb_array_elements(v_out -> 'rows') o where o ? 'matches' loop
      if not app.within_rate('member_match:' || auth.uid(), 200, 3600) then raise exception 'Too many matches looked up. Try again in an hour' using errcode = '22023'; end if;
    end loop;
    return v_out || jsonb_build_object('saved', false);
  end;
  -- Counts only: the reasons can name people, and more people read this log than the list.
  update public.sync_log l set created = c.created, updated = c.updated, unchanged = c.unchanged, rejected = c.rejected from (
    select count(*) filter (where s in ('created','renewed')) as created, count(*) filter (where s in ('updated','back')) as updated, count(*) filter (where s = 'unchanged') as unchanged, count(*) filter (where s in ('rejected','possible')) as rejected
    from (select o ->> 'status' as s from jsonb_array_elements(v_out -> 'rows') o) x) c where l.id = v_id;
  if jsonb_typeof(p_mapping) = 'object' and length(p_mapping::text) < 8000 then
    insert into public.club_data_config as d (club_id, area, source, csv_mapping) values (p_club_id, p_area, 'portal', p_mapping)
    on conflict (club_id, area) do update set csv_mapping = excluded.csv_mapping where d.csv_mapping is distinct from excluded.csv_mapping;
  end if;
  return v_out || jsonb_build_object('saved', true);
end $$;

-- ---------------------------------------------------------------- undo
create function public.recent_imports(p_club_id uuid, p_area text)
returns table (id bigint, at timestamptz, season text, created int, updated int, undone boolean)
language sql stable security definer set search_path = '' as $$
  select l.id, l.at, s.label, l.created, l.updated, l.undone_at is not null
  from public.sync_log l left join public.seasons s on s.id = l.season_id
  where l.club_id = p_club_id and l.area = p_area and l.source = 'csv' and l.at > now() - interval '7 days' and l.created + l.updated > 0 and app.can_keep_members(p_club_id)
  order by l.id desc
$$;

-- Removes what an upload added. What the State has approved stays, and so does anything somebody has used since. Rows the upload
-- made have its time, because now() is the same all through one transaction.
create function public.undo_import(p_id bigint) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare l public.sync_log; m record; b record; v_gone int := 0; v_kept int := 0;
begin
  select * into l from public.sync_log where id = p_id and source = 'csv' for update;
  if l.id is null or not app.can_keep_members(l.club_id) then raise exception 'You cannot undo this upload' using errcode = '42501'; end if;
  if app.area_source(l.club_id, l.area) <> 'portal' then raise exception 'This club''s own system keeps this list, so change it there' using errcode = '42501'; end if;
  if l.undone_at is not null then raise exception 'This upload is already undone' using errcode = '22023'; end if;
  if l.at < now() - interval '7 days' then raise exception 'An upload can be undone for 7 days' using errcode = '22023'; end if;
  perform set_config('app.source', 'csv', true);

  for m in select x.*, s.person_id, s.created_at as sm_made, p.created_at as p_made, p.auth_user_id from public.memberships x join public.state_members s on s.id = x.state_member_id join public.people p on p.id = s.person_id
           where l.area = 'memberships' and x.import_id = l.id for update of x loop
    begin
      if m.status = 'active' or exists (select 1 from public.approvals where entity_id = m.id and process_code = 'MEMBER_REG' and decision = 'approved') then raise exception 'approved' using errcode = 'RYA01'; end if;
      delete from public.memberships where id = m.id;
      if m.sm_made = l.at and not exists (select 1 from public.memberships where state_member_id = m.state_member_id) then
        if m.auth_user_id is not null then raise exception 'in use' using errcode = 'RYA01'; end if;
        delete from public.state_members where id = m.state_member_id;
        if m.p_made = l.at and not exists (select 1 from public.state_members where person_id = m.person_id) then
          delete from public.sensitive_read_log where person_id = m.person_id;
          delete from public.people where id = m.person_id;
        end if;
      end if;
      v_gone := v_gone + 1;
    exception when sqlstate 'RYA01' or sqlstate '22023' or foreign_key_violation then v_kept := v_kept + 1; end;
  end loop;

  for b in select c.id, c.boat_id, x.created_at as made, x.class_checked_at, x.retired_at from public.club_boats c join public.boats x on x.id = c.boat_id where l.area = 'boats' and c.import_id = l.id for update of c loop
    delete from public.sail_numbers where club_id = l.club_id and created_at = l.at and (boat_id = b.boat_id or person_id = app.boat_owner(b.boat_id));
    delete from public.boat_owners where boat_id = b.boat_id and club_id = l.club_id and created_at = l.at and status in ('claimed','refused');
    delete from public.boat_owners o where o.boat_id = b.boat_id and o.club_id = l.club_id and o.created_at = l.at and o.status = 'current' and not exists (select 1 from public.boat_owners z where z.boat_id = o.boat_id and z.status = 'past');
    delete from public.club_boats where id = b.id;
    if b.made = l.at and b.class_checked_at is null and b.retired_at is null and not exists (select 1 from public.club_boats where boat_id = b.boat_id) then delete from public.boats where id = b.boat_id; end if;
    v_gone := v_gone + 1;
  end loop;

  update public.sync_log set undone_at = now() where id = l.id;
  return jsonb_build_object('removed', v_gone, 'kept', v_kept);
end $$;

-- ---------------------------------------------------------------- grants
revoke execute on function app.log_export(uuid, text, uuid, jsonb), app.wants_news(uuid), app.same_no(text, text), app.row_problem(text, text, text), app.can_import(uuid, text, jsonb),
  app.import_members(uuid, uuid, jsonb, bigint), app.import_boats(uuid, jsonb, bigint) from public, anon, authenticated;
revoke execute on function public.export_members(uuid, uuid), public.export_boats(uuid), public.export_list(uuid), public.import_list(uuid, text, uuid, jsonb, boolean, jsonb), public.recent_imports(uuid, text), public.undo_import(bigint) from public, anon;
grant execute on function public.export_members(uuid, uuid), public.export_boats(uuid), public.export_list(uuid), public.import_list(uuid, text, uuid, jsonb, boolean, jsonb), public.recent_imports(uuid, text), public.undo_import(bigint) to authenticated;
