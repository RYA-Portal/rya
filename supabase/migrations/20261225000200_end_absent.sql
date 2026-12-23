-- An upload can end the membership of everyone who is not in the file, and undo gives those memberships back (John, 24 Dec).
-- Design: portal-feed.md, Lists in and out. Follows 20261225000100_lists.sql.

-- The memberships an upload ended, with the status each had: [{"id", "status"}].
alter table public.sync_log add column ended jsonb not null default '[]';

-- As before, and those not in the file now come with their membership's id. Someone who joined online and waits for the State is not
-- among them: they are too new for the club's file, and ending them would tell them that they are declined.
create or replace function app.import_members(p_club uuid, p_season uuid, p_rows jsonb, p_import bigint) returns jsonb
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
  return jsonb_build_object('rows', v_out, 'absent', coalesce((select jsonb_agg(jsonb_build_object('id', x.id, 'name', q.given_name || ' ' || q.family_name) order by q.family_name, q.given_name)
    from public.memberships x join public.state_members s on s.id = x.state_member_id join public.people q on q.id = s.person_id
    where x.club_id = p_club and x.season_id = p_season and x.status <> 'lapsed' and s.id <> all (v_seen)
      and not exists (select 1 from public.application_people a join public.applications y on y.id = a.application_id where a.membership_id = x.id and y.status = 'state_review')
      and not exists (select 1 from jsonb_array_elements(v_out) o, jsonb_array_elements(o -> 'matches') t where (t ->> 'person_id')::uuid = q.id)), '[]'));
end $$;

-- p_end is the memberships to end because they are not in the file: the ones the person was shown, so nobody is ended whom they did
-- not see. It needs a file with no refused or unanswered row, because such a row may be one of them.
drop function public.import_list(uuid, text, uuid, jsonb, boolean, jsonb);
create function public.import_list(p_club_id uuid, p_area text, p_season_id uuid, p_rows jsonb, p_save boolean default false, p_mapping jsonb default null, p_end uuid[] default '{}') returns jsonb
language plpgsql security definer set search_path = '' as $$
declare v_id bigint; v_out jsonb; v_match uuid; v_ended jsonb := '[]';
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
  if p_area = 'memberships' and cardinality(p_end) > 0 then
    if exists (select 1 from jsonb_array_elements(v_out -> 'rows') o where o ->> 'status' in ('rejected','possible')) then
      raise exception 'Fix or answer every row first, so that nobody in the file loses their membership' using errcode = '22023';
    end if;
    with gone as (select m.id, m.status from public.memberships m where m.id = any (p_end) and m.id in (select (a ->> 'id')::uuid from jsonb_array_elements(v_out -> 'absent') a) for update),
      done as (update public.memberships m set status = 'lapsed' from gone where m.id = gone.id returning m.id)
    select coalesce(jsonb_agg(jsonb_build_object('id', gone.id, 'status', gone.status)), '[]') into v_ended from gone join done using (id);
  end if;
  -- Counts only: the reasons can name people, and more people read this log than the list.
  update public.sync_log l set created = c.created, updated = c.updated, unchanged = c.unchanged, rejected = c.rejected, ended = v_ended from (
    select count(*) filter (where s in ('created','renewed')) as created, count(*) filter (where s in ('updated','back')) as updated, count(*) filter (where s = 'unchanged') as unchanged, count(*) filter (where s in ('rejected','possible')) as rejected
    from (select o ->> 'status' as s from jsonb_array_elements(v_out -> 'rows') o) x) c where l.id = v_id;
  if jsonb_typeof(p_mapping) = 'object' and length(p_mapping::text) < 8000 then
    insert into public.club_data_config as d (club_id, area, source, csv_mapping) values (p_club_id, p_area, 'portal', p_mapping)
    on conflict (club_id, area) do update set csv_mapping = excluded.csv_mapping where d.csv_mapping is distinct from excluded.csv_mapping;
  end if;
  return v_out || jsonb_build_object('saved', true, 'ended', jsonb_array_length(v_ended));
end $$;

drop function public.recent_imports(uuid, text);
create function public.recent_imports(p_club_id uuid, p_area text)
returns table (id bigint, at timestamptz, season text, created int, updated int, ended int, undone boolean)
language sql stable security definer set search_path = '' as $$
  select l.id, l.at, s.label, l.created, l.updated, jsonb_array_length(l.ended), l.undone_at is not null
  from public.sync_log l left join public.seasons s on s.id = l.season_id
  where l.club_id = p_club_id and l.area = p_area and l.source = 'csv' and l.at > now() - interval '7 days' and l.created + l.updated + jsonb_array_length(l.ended) > 0 and app.can_keep_members(p_club_id)
  order by l.id desc
$$;

-- Removes what an upload added, and gives back the memberships it ended, as they were. What the State has approved stays, and so does
-- anything somebody has used since.
create or replace function public.undo_import(p_id bigint) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare l public.sync_log; m record; b record; v_gone int := 0; v_kept int := 0; v_back int := 0;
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
      if m.status = 'active' or exists (select 1 from public.approvals where entity_id = m.id and process_code = 'MEMBER_REG' and decision = 'approved')
        or exists (select 1 from public.application_people where membership_id = m.id) then raise exception 'approved or joined online' using errcode = 'RYA01'; end if;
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

  update public.memberships x set status = e ->> 'status' from jsonb_array_elements(l.ended) e where x.id = (e ->> 'id')::uuid and x.club_id = l.club_id and x.status = 'lapsed';
  get diagnostics v_back = row_count;

  update public.sync_log set undone_at = now() where id = l.id;
  return jsonb_build_object('removed', v_gone, 'kept', v_kept, 'back', v_back);
end $$;

revoke execute on function public.import_list(uuid, text, uuid, jsonb, boolean, jsonb, uuid[]), public.recent_imports(uuid, text) from public, anon;
grant execute on function public.import_list(uuid, text, uuid, jsonb, boolean, jsonb, uuid[]), public.recent_imports(uuid, text) to authenticated;
