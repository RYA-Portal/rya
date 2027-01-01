-- State membership numbers, one file for all clubs that knows who is in more than one, and parent clubs that the State can change (John, 2 Jan).
-- Design: portal-feed.md, Lists in and out, and data-model.md.

-- ---------------------------------------------------------------- the State's number
-- One for each person in a State, such as NSW-0001. A person gets it when the State first approves one of their memberships, keeps it for good, and every club they are in sees it.
alter table public.state_members add column member_no text check (member_no ~ '^[A-Z]{2,3}-[0-9]{4,}$');
create unique index state_members_no on public.state_members (state_id, member_no);

-- The last number given out, so that a number is never used twice, even after a record is removed.
create table public.state_member_counters (
  state_id uuid primary key references public.orgs(id) on delete cascade,
  last_no int not null default 0
);
alter table public.state_member_counters enable row level security;   -- no policy: only the function below uses it
revoke all on public.state_member_counters from anon, authenticated;
grant all on public.state_member_counters to service_role;

create function app.give_member_no(p_state_member uuid) returns void
language plpgsql security definer set search_path = '' as $$
declare sm public.state_members; v_no int;
begin
  select * into sm from public.state_members where id = p_state_member for update;
  if sm.id is null or sm.member_no is not null then return; end if;
  insert into public.state_member_counters as c (state_id, last_no) values (sm.state_id, 1) on conflict (state_id) do update set last_no = c.last_no + 1 returning last_no into v_no;
  update public.state_members set member_no = (select region_code from public.orgs where id = sm.state_id) || '-' || lpad(v_no::text, greatest(4, length(v_no::text)), '0') where id = sm.id;
end $$;
create function app.number_member() returns trigger
language plpgsql security definer set search_path = '' as $$ begin perform app.give_member_no(new.state_member_id); return null; end $$;
create trigger number_member after insert or update of status, state_member_id on public.memberships for each row when (new.status = 'active') execute function app.number_member();
select app.give_member_no(x.id) from (select distinct on (sm.id) sm.id, sm.created_at from public.state_members sm join public.memberships m on m.state_member_id = sm.id where m.status = 'active') x;

-- ---------------------------------------------------------------- parent clubs
-- Full memberships at other clubs than the parent, for the season. Names, in order. Null when there are none. An affiliate belongs to the State through a home club, so it does not count.
create function app.full_at(p_state_member uuid, p_season uuid) returns text
language sql stable security definer set search_path = '' as $$
  select string_agg(o.name, ', ' order by o.name) from public.memberships m join public.orgs o on o.id = m.club_id join public.state_members sm on sm.id = m.state_member_id
  where m.state_member_id = p_state_member and m.season_id = p_season and m.type <> 'affiliate' and m.status <> 'lapsed' and m.club_id <> sm.parent_club_id
    and exists (select 1 from public.memberships x where x.state_member_id = sm.id and x.season_id = p_season and x.club_id = sm.parent_club_id and x.type <> 'affiliate' and x.status <> 'lapsed')
$$;

-- The parent club keeps the person's contact details, so the State decides which one it is.
create function public.set_parent_club(p_state_member_id uuid, p_club_id uuid) returns void
language plpgsql security definer set search_path = '' as $$
declare sm public.state_members;
begin
  select * into sm from public.state_members where id = p_state_member_id for update;
  if sm.id is null or sm.state_id not in (select app.member_states()) then raise exception 'Only the State can change a parent club' using errcode = '42501'; end if;
  if not exists (select 1 from public.orgs where id = p_club_id and type = 'club' and state_id = sm.state_id and status = 'active') then raise exception 'Choose an active club in this State' using errcode = '22023'; end if;
  update public.state_members set parent_club_id = p_club_id where id = sm.id and parent_club_id <> p_club_id;
end $$;

-- The State's people for a season: one row for each, with the clubs they are in.
create function public.state_member_list(p_state_id uuid, p_season_id uuid) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
begin
  if p_state_id not in (select app.member_states()) then raise exception 'Your role cannot see this list' using errcode = '42501'; end if;
  return coalesce((select jsonb_agg(jsonb_build_object('state_member_id', sm.id, 'person_id', p.id, 'state_no', sm.member_no, 'name', p.given_name || ' ' || p.family_name, 'given_name', p.given_name, 'family_name', p.family_name,
      'dob', p.dob, 'arya_no', p.arya_no, 'email', p.email, 'phone', sm.phone, 'address', sm.address, 'guardian_name', sm.guardian_name, 'guardian_email', sm.guardian_email, 'guardian_phone', sm.guardian_phone,
      'parent_club_id', sm.parent_club_id, 'parent_club', o.name, 'full_at', app.full_at(sm.id, p_season_id), 'memberships', x.list) order by p.family_name, p.given_name, sm.id)
    from public.state_members sm join public.people p on p.id = sm.person_id join public.orgs o on o.id = sm.parent_club_id
    cross join lateral (select jsonb_agg(jsonb_build_object('id', m.id, 'club_id', m.club_id, 'club', g.name, 'type', m.type, 'status', m.status, 'source', app.area_source(m.club_id, 'memberships')) order by m.type = 'affiliate', g.name) as list
      from public.memberships m join public.orgs g on g.id = m.club_id where m.state_member_id = sm.id and m.season_id = p_season_id) x
    where sm.state_id = p_state_id and x.list is not null), '[]');
end $$;

-- ---------------------------------------------------------------- one file for all clubs
-- As before, and the State may say who someone is when the details differ.
create or replace function public.add_member(p_club_id uuid, p_season_id uuid, p_member jsonb, p_person_id uuid default null, p_new boolean default false)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_state uuid := (select state_id from public.orgs where id = p_club_id and type = 'club' and status = 'active');
  v_given text := app.clean(p_member, 'given_name'); v_family text := app.clean(p_member, 'family_name');
  v_dob date := app.clean(p_member, 'dob')::date; v_email text := lower(app.clean(p_member, 'email'));
  v_no text := upper(app.clean(p_member, 'arya_no'));
  v_person public.people; v_ids uuid[]; v_matches jsonb; v_sm uuid; v_id uuid; v_parent uuid := coalesce(app.clean(p_member, 'home_club_id')::uuid, p_club_id);
begin
  if not app.can_keep_members(p_club_id) then raise exception 'Your role cannot add members here' using errcode = '42501'; end if;
  if v_state is null then raise exception 'This club is not active' using errcode = '22023'; end if;
  if not app.flag('members', v_state) then raise exception 'Member records are not open in this State yet' using errcode = '22023'; end if;
  if app.area_source(p_club_id, 'memberships') <> 'portal' then
    raise exception 'This club''s own system keeps its members, so change them there' using errcode = '42501';
  end if;
  if not exists (select 1 from public.seasons where id = p_season_id and org_id = v_state) then raise exception 'Choose a season of this State' using errcode = '22023'; end if;
  if not exists (select 1 from public.orgs where id = v_parent and type = 'club' and state_id = v_state) then raise exception 'Choose a home club in this State' using errcode = '22023'; end if;
  if v_given is null or v_family is null then raise exception 'Enter the member''s given name and family name' using errcode = '22023'; end if;
  if v_dob > current_date then raise exception 'The date of birth is in the future' using errcode = '22023'; end if;

  if v_no is not null then
    select * into v_person from public.people where arya_no = v_no;
    if v_person.id is not null and lower(v_person.family_name) <> lower(v_family) then
      raise exception 'ARYA number % belongs to someone with a different family name. Check the number', v_no using errcode = '22023';
    end if;
  end if;
  if v_person.id is null then
    select array_agg(person_id) into v_ids from app.possible_people(p_club_id, v_given, v_family, v_dob, v_email);
    if p_person_id is not null then
      -- The State sees all its people, so it may say who someone is when their email or the spelling of their name differs.
      if p_person_id <> all (coalesce(v_ids, '{}')) and not (v_state in (select app.member_states()) and exists (select 1 from public.state_members where person_id = p_person_id and state_id = v_state)) then raise exception 'That person does not match these details' using errcode = '22023'; end if;
      select * into v_person from public.people where id = p_person_id;
      if v_person.arya_no <> v_no then raise exception 'That person has a different ARYA number. Check the number' using errcode = '22023'; end if;
    elsif v_ids is not null and not p_new then
      if not app.within_rate('member_match:' || auth.uid(), 200, 3600) then raise exception 'Too many matches looked up. Try again in an hour' using errcode = '22023'; end if;
      insert into public.sensitive_read_log (org_id, person_id, reason) select p_club_id, x, 'possible match shown' from unnest(v_ids) x;
      -- Name, ARYA number and parent club only.
      select jsonb_agg(jsonb_build_object('person_id', p.id, 'name', p.given_name || ' ' || p.family_name, 'arya_no', p.arya_no, 'why', m.why,
               'clubs', (select jsonb_agg(o.name order by o.name) from public.state_members sm join public.orgs o on o.id = sm.parent_club_id where sm.person_id = p.id)) order by p.family_name, p.given_name)
        into v_matches from app.possible_people(p_club_id, v_given, v_family, v_dob, v_email) m join public.people p on p.id = m.person_id;
      return jsonb_build_object('status', 'possible', 'matches', v_matches);
    end if;
  end if;

  if v_person.id is null then
    insert into public.people (given_name, family_name, dob, email, arya_no) values (v_given, v_family, v_dob, v_email, v_no) returning * into v_person;
  end if;
  -- Someone already registered in this State keeps their parent club and that club's contact details.
  insert into public.state_members (person_id, state_id, parent_club_id, phone, address, guardian_name, guardian_email, guardian_phone)
  values (v_person.id, v_state, v_parent, app.clean(p_member, 'phone'), app.clean(p_member, 'address'), app.clean(p_member, 'guardian_name'),
          lower(app.clean(p_member, 'guardian_email')), app.clean(p_member, 'guardian_phone'))
  on conflict (person_id, state_id) do nothing;
  select id into v_sm from public.state_members where person_id = v_person.id and state_id = v_state;
  if exists (select 1 from public.memberships where state_member_id = v_sm and club_id = p_club_id and season_id = p_season_id) then
    raise exception 'This person is already on the club''s list for the season' using errcode = '22023';
  end if;
  insert into public.memberships (state_member_id, state_id, club_id, season_id, type, ext_id, paid, paid_on)
  values (v_sm, v_state, p_club_id, p_season_id, coalesce(app.clean(p_member, 'type'), 'senior'), app.clean(p_member, 'ext_id'), coalesce((p_member ->> 'paid')::boolean, false), app.clean(p_member, 'paid_on')::date)
  returning id into v_id;
  return jsonb_build_object('status', 'added', 'membership_id', v_id);
end $$;

-- As before, and each answer carries the person, so that a State file can follow someone from club to club.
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
        where x.club_id = p_club and z.end_date > current_date - interval '12 months' and (lower(q.family_name) = lower(v_family) or (v_state_role and q.id = v_person))
          and case when v_person is not null then q.id = v_person and (v_state_role or q.id in (select person_id from app.possible_people(p_club, v_given, v_family, v_dob, v_email)))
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
        v_out := v_out || jsonb_strip_nulls(jsonb_build_object('line', r -> 'line', 'name', v_name, 'status', 'created', 'person_id', sm.person_id, 'warning', v_warn));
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
      v_out := v_out || jsonb_strip_nulls(jsonb_build_object('line', r -> 'line', 'name', v_name, 'status', v_status, 'person_id', sm.person_id, 'warning', v_warn,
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

-- All clubs of a State in one go: each club's rows go through import_list, so the rules, the log and the undo are the club's own. Rows with the same
-- "person_key" (the Person column) are one person, whatever the email or spelling on each row. p_rows: as import_list takes, with club_id and person_key.
create function public.import_state_members(p_state_id uuid, p_season_id uuid, p_rows jsonb, p_save boolean default false) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare g record; r jsonb; v_rows jsonb; v_ans jsonb; v_out jsonb := '[]'; v_who jsonb := '{}'; v_here jsonb; v_key text; v_ids uuid[]; v_before uuid[]; v_new uuid[] := '{}'; v_match uuid; v_near text;
begin
  if p_state_id not in (select app.member_states()) then raise exception 'Your role cannot upload a list here' using errcode = '42501'; end if;
  if jsonb_typeof(p_rows) is distinct from 'array' or jsonb_array_length(p_rows) not between 1 and 3000 then raise exception 'A file has 1 to 3000 rows. Split a longer one' using errcode = '22023'; end if;
  if exists (select 1 from jsonb_array_elements(p_rows) x where not exists (select 1 from public.orgs o where o.id::text = x ->> 'club_id' and o.type = 'club' and o.state_id = p_state_id)) then raise exception 'Every row needs a club in this State' using errcode = '22023'; end if;
  if not app.within_rate('state_upload:' || auth.uid(), 60, 3600) then raise exception 'Too many uploads. Try again in an hour' using errcode = '22023'; end if;
  v_before := array(select person_id from public.state_members where state_id = p_state_id);
  begin
    for g in select x ->> 'club_id' as club, jsonb_agg(x order by n) as list from jsonb_array_elements(p_rows) with ordinality t(x, n) group by 1 order by min(n) loop
      v_rows := '[]'; v_here := '{}';
      for r in select * from jsonb_array_elements(g.list) loop
        v_key := lower(app.clean(r, 'person_key'));
        if v_key is not null and v_here ? v_key then v_out := v_out || jsonb_build_object('line', r -> 'line', 'name', concat_ws(' ', r ->> 'given_name', r ->> 'family_name'), 'status', 'rejected', 'reason', 'This person is in the file twice for this club'); continue; end if;
        if v_key is not null then
          v_here := v_here || jsonb_build_object(v_key, true);
          if v_who ? v_key then r := r || jsonb_build_object('person_id', v_who ->> v_key);
          elsif app.clean(r, 'person_id') is null and not (r ? 'new') then
            -- Another key is another person, so someone this file has just added is not a question.
            v_ids := array(select person_id from app.possible_people(g.club::uuid, app.clean(r, 'given_name'), app.clean(r, 'family_name'), case when r ->> 'dob' ~ '^\d{4}-\d\d-\d\d$' then (r ->> 'dob')::date end, app.clean(r, 'email')));
            if cardinality(v_ids) > 0 and v_ids <@ v_new then r := r || '{"new":true}'; end if;
          end if;
        end if;
        v_rows := v_rows || jsonb_build_array(r - 'club_id' - 'person_key');
      end loop;
      if v_rows = '[]' then continue; end if;
      begin
        v_ans := public.import_list(g.club::uuid, 'memberships', p_season_id, v_rows, true) -> 'rows';
      exception when sqlstate '22023' or insufficient_privilege then
        v_ans := (select jsonb_agg(jsonb_build_object('line', x -> 'line', 'name', concat_ws(' ', x ->> 'given_name', x ->> 'family_name'), 'status', 'rejected', 'reason', sqlerrm)) from jsonb_array_elements(v_rows) x);
      end;
      for r in select * from jsonb_array_elements(v_ans) loop
        if r ? 'person_id' then
          if r ->> 'status' = 'created' and not (r ->> 'person_id')::uuid = any (v_before) then v_new := v_new || (r ->> 'person_id')::uuid; end if;
          select lower(app.clean(x, 'person_key')) into v_key from jsonb_array_elements(g.list) x where x -> 'line' = r -> 'line' limit 1;
          if v_key is not null then v_who := v_who || jsonb_build_object(v_key, r ->> 'person_id'); end if;
        elsif r ->> 'status' = 'possible' then
          -- Someone this file has just added cannot be chosen, because a check saves nobody.
          select string_agg(x ->> 'name', ', ') into v_near from jsonb_array_elements(r -> 'matches') x where (x ->> 'person_id')::uuid = any (v_new);
          if v_near is not null then r := (r - 'matches') || jsonb_build_object('status', 'rejected', 'reason', 'May be ' || v_near || ', who is also in this file. In the Person column, give both rows the same number if it is one person, or different numbers if not'); end if;
        end if;
        v_out := v_out || jsonb_build_array(r - 'person_id');
      end loop;
    end loop;
    if not coalesce(p_save, false) then raise exception 'only a check' using errcode = 'RYA00'; end if;
  exception when sqlstate 'RYA00' then
    -- The log of who was shown a match was rolled back with the rest.
    insert into public.sensitive_read_log (org_id, person_id, reason)
    select p_state_id, p.id, 'possible match shown' from jsonb_array_elements(v_out) o, jsonb_array_elements(o -> 'matches') t join public.people p on p.id = (t ->> 'person_id')::uuid;
  end;
  return jsonb_build_object('rows', v_out, 'absent', '[]'::jsonb, 'saved', coalesce(p_save, false));
end $$;

-- ---------------------------------------------------------------- where the number shows
-- As before, and with the State number, the parent club's id, and other clubs with a full membership.
drop function public.club_members(uuid, uuid);
create function public.club_members(p_club_id uuid, p_season_id uuid)
returns table (membership_id uuid, state_member_id uuid, name text, given_name text, family_name text, arya_no text, type text, status text, ext_id text, paid boolean, paid_on date,
  parent_club text, keeps_details boolean, confirmed boolean, dob date, email text, phone text, address text, guardian_name text, guardian_email text, guardian_phone text, details_hidden boolean,
  state_no text, parent_club_id uuid, full_at text)
language sql stable security definer set search_path = '' as $$
  select m.id, sm.id, p.given_name || ' ' || p.family_name, p.given_name, p.family_name, p.arya_no, m.type, m.status, m.ext_id, m.paid, m.paid_on,
    o.name, app.keeps_details(sm.id, m.club_id), p.confirmed_at is not null,
    case when v.ok then p.dob end, case when v.ok then p.email end, case when v.ok then sm.phone end, case when v.ok then sm.address end,
    case when v.ok then sm.guardian_name end, case when v.ok then sm.guardian_email end, case when v.ok then sm.guardian_phone end, not v.ok,
    case when v.ok then sm.member_no end, o.id, case when v.ok then app.full_at(sm.id, m.season_id) end
  from public.memberships m
  join public.state_members sm on sm.id = m.state_member_id
  join public.people p on p.id = sm.person_id
  join public.orgs o on o.id = sm.parent_club_id
  cross join lateral (select sm.id in (select app.visible_state_members()) as ok) v
  where m.club_id = p_club_id and m.season_id = p_season_id
    and (app.can_keep_members(p_club_id) or app.is_system_admin())
    and ((select s.end_date from public.seasons s where s.id = p_season_id) > current_date - interval '12 months' or m.state_id in (select app.member_states()))
  order by p.family_name, p.given_name
$$;

-- As before, and with the State number.
create or replace function public.export_members(p_org_id uuid, p_season_id uuid) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare v_type text := (select type from public.orgs where id = p_org_id); v_rows jsonb;
begin
  if v_type = 'club' and app.can_keep_members(p_org_id) then
    select jsonb_agg(to_jsonb(c) - array['membership_id','state_member_id','name','keeps_details','confirmed','parent_club','parent_club_id','full_at','state_no']
        || jsonb_build_object('state_no', c.state_no, 'home_club', c.parent_club, 'news', case when not c.details_hidden then app.wants_news(c.state_member_id) end))
      into v_rows from public.club_members(p_org_id, p_season_id) c;
  elsif v_type = 'state' and p_org_id in (select app.member_states()) then
    select jsonb_agg(jsonb_build_object('club', g.name, 'ext_id', m.ext_id, 'given_name', p.given_name, 'family_name', p.family_name, 'type', m.type, 'status', m.status, 'paid', m.paid, 'paid_on', m.paid_on,
        'arya_no', p.arya_no, 'dob', p.dob, 'email', p.email, 'phone', sm.phone, 'address', sm.address, 'guardian_name', sm.guardian_name, 'guardian_email', sm.guardian_email, 'guardian_phone', sm.guardian_phone,
        'home_club', h.name, 'state_no', sm.member_no, 'full_at', app.full_at(sm.id, m.season_id), 'news', app.wants_news(sm.id)) order by g.name, p.family_name, p.given_name)
      into v_rows from public.memberships m join public.state_members sm on sm.id = m.state_member_id join public.people p on p.id = sm.person_id
      join public.orgs g on g.id = m.club_id join public.orgs h on h.id = sm.parent_club_id where m.state_id = p_org_id and m.season_id = p_season_id;
  else raise exception 'Your role cannot download this list' using errcode = '42501'; end if;
  v_rows := coalesce(v_rows, '[]');
  perform app.log_export(p_org_id, 'members', p_season_id, v_rows);
  return v_rows;
end $$;

create or replace function public.svc_feed_status(p_club uuid, p_since timestamptz, p_members boolean default false, p_boats boolean default false, p_results boolean default false) returns jsonb
language sql stable security definer set search_path = '' as $$
  select jsonb_build_object('as_of', now(),
    'events', coalesce((select jsonb_agg(jsonb_build_object('ext_id', e.ext_id, 'id', e.id, 'name', e.name, 'tier', e.tier, 'status', e.status,
        'start_date', e.start_date, 'end_date', e.end_date, 'updated_at', e.updated_at) order by e.updated_at)
      from public.events e left join public.schedules s on s.id = e.schedule_id
      where e.org_id = p_club and e.updated_at > p_since and (s.id is null or s.status = 'published')), '[]'),
    'rejected', coalesce((select jsonb_agg(jsonb_build_object('at', l.at, 'area', l.area, 'rows', l.reasons) order by l.at)
      from public.sync_log l where l.club_id = p_club and l.at > p_since and l.rejected > 0), '[]'))
  || case when p_members then jsonb_build_object('memberships', coalesce((
      select jsonb_agg(jsonb_build_object('ext_id', m.ext_id, 'id', m.id, 'season', s.label, 'membership_status', m.status, 'arya_no', p.arya_no, 'state_no', case when m.status = 'active' then sm.member_no end,
          'note', case when m.status = 'returned' then (select a.comment from public.approvals a where a.entity_id = m.id and a.process_code = 'MEMBER_REG' order by a.decided_at desc limit 1) end,
          'updated_at', greatest(m.updated_at, p.updated_at)) order by m.updated_at)
      from public.memberships m join public.seasons s on s.id = m.season_id join public.state_members sm on sm.id = m.state_member_id join public.people p on p.id = sm.person_id
      where m.club_id = p_club and s.end_date > current_date - interval '12 months' and greatest(m.updated_at, p.updated_at) > p_since), '[]')) else '{}'::jsonb end
  || case when p_boats then jsonb_build_object('boats', coalesce((
      select jsonb_agg(jsonb_build_object('ext_id', c.ext_id, 'id', c.boat_id, 'registration', app.boat_registration(c.boat_id, c.state_id), 'sail_no', app.sail_no(c.boat_id),
          'owner_status', app.owner_status(c.boat_id, c.club_id), 'note', b.class_note, 'updated_at', app.boat_changed(c.boat_id, c.club_id)) order by c.created_at)
      from public.club_boats c join public.boats b on b.id = c.boat_id
      where c.club_id = p_club and c.ended_at is null and app.boat_changed(c.boat_id, c.club_id) > p_since), '[]')) else '{}'::jsonb end
  || case when p_results then jsonb_build_object('results', coalesce((
      select jsonb_agg(jsonb_build_object('ext_id', e.ext_id, 'id', e.id, 'version', t.version, 'results_status', t.status, 'note', t.comment, 'updated_at', t.updated_at) order by t.updated_at)
      from public.events e cross join lateral (select * from public.result_sets x where x.event_id = e.id and x.status not in ('replaced','draft') order by x.version desc limit 1) t
      where e.org_id = p_club and t.updated_at > p_since), '[]')) else '{}'::jsonb end
$$;

create or replace function public.my_record() returns jsonb
language plpgsql security definer set search_path = '' as $$
begin
  perform app.match_my_record();
  return jsonb_build_object(
    'email', app.my_email(),
    'has_own', exists (select 1 from public.people where auth_user_id = auth.uid()),
    'asked', (select jsonb_build_object('club', o.name, 'status', r.status, 'at', r.created_at) from public.record_requests r join public.orgs o on o.id = r.club_id where r.auth_user_id = auth.uid() order by r.created_at desc limit 1),
    'clubs', (select coalesce(jsonb_agg(jsonb_build_array(o.id, o.name) order by o.name), '[]') from public.orgs o where o.type = 'club' and o.status = 'active' and app.flag('members', o.state_id)),
    'records', (select coalesce(jsonb_agg(jsonb_build_object(
        'state_member_id', sm.id, 'person_id', p.id, 'speaks', w.speaks, 'minor', app.is_minor(p.id), 'state', s.name, 'state_slug', s.slug, 'club', c.name,
        'details', app.details_now(sm.id), 'arya_no', p.arya_no, 'state_no', sm.member_no, 'confirmed', p.confirmed_at is not null or app.in_two_states(p.id), 'name_mode', p.public_name_mode,
        'members_in', app.area_source(c.id, 'memberships'), 'boats_in', app.area_source(c.id, 'boats'),
        'memberships', (select coalesce(jsonb_agg(jsonb_build_object('club', g.name, 'season', y.label, 'type', m.type, 'status', m.status, 'paid', m.paid) order by y.start_date desc, g.name), '[]')
                        from public.memberships m join public.orgs g on g.id = m.club_id join public.seasons y on y.id = m.season_id where m.state_member_id = sm.id),
        'policy', exists (select 1 from public.privacy_policies v where v.org_id = sm.state_id and v.status = 'published' and v.effective_from <= current_date),
        'consents', (select coalesce(jsonb_object_agg(q.kind, jsonb_build_object('given', q.given, 'at', q.at)), '{}') from (select distinct on (kind) kind, given, at from public.consents where person_id = p.id order by kind, id desc) q),
        'boats', app.my_boats(sm.id),
        'requests', (select coalesce(jsonb_agg(jsonb_build_object('kind', r.kind, 'org', g.name, 'changes', r.changes, 'status', r.status, 'note', r.note, 'at', r.created_at) order by r.created_at desc), '[]')
                     from public.change_requests r join public.orgs g on g.id = r.org_id where r.state_member_id = sm.id and (r.status = 'waiting' or r.decided_at > now() - interval '30 days')))
      order by w.speaks desc, p.given_name, s.name), '[]')
      from public.people p cross join lateral (select app.speaks_for(p.id) as speaks) w
      join public.state_members sm on sm.person_id = p.id join public.orgs s on s.id = sm.state_id left join public.orgs c on c.id = app.keeper_club(sm.id)
      where (p.auth_user_id = auth.uid() or p.id in (select person_id from public.state_members where guardian_email = app.my_email())) and w.speaks is not null and app.flag('members', sm.state_id)));
end $$;

-- As before, and a merge keeps the State number.
create or replace function public.merge_people(p_keep uuid, p_drop uuid) returns void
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
    -- The kept record keeps its State number. If it has none yet, it takes the other one's.
    if s.member_no is not null and exists (select 1 from public.state_members where id = v_sm and member_no is null) then
      update public.state_members set member_no = null where id = s.id; update public.state_members set member_no = s.member_no where id = v_sm;
    end if;
    update public.memberships set state_member_id = v_sm where state_member_id = s.id;
    update public.state_members t set phone = coalesce(t.phone, o.phone), address = coalesce(t.address, o.address), guardian_name = coalesce(t.guardian_name, o.guardian_name),
      guardian_email = coalesce(t.guardian_email, o.guardian_email), guardian_phone = coalesce(t.guardian_phone, o.guardian_phone) from public.state_members o where t.id = v_sm and o.id = s.id;
    delete from public.state_members where id = s.id;
  end loop;
  -- Boats: one claim for each boat, and one current personal sail number.
  delete from public.boat_owners g where g.person_id = p_drop and g.status in ('claimed','refused')
    and exists (select 1 from public.boat_owners z where z.boat_id = g.boat_id and z.person_id = p_keep and z.status in ('current','claimed','refused'));
  delete from public.boat_owners g where g.person_id = p_keep and g.status in ('claimed','refused')
    and exists (select 1 from public.boat_owners z where z.boat_id = g.boat_id and z.person_id = p_drop and z.status = 'current');
  update public.boat_owners set person_id = p_keep where person_id = p_drop;
  update public.sail_numbers set to_date = current_date where person_id = p_drop and to_date is null
    and exists (select 1 from public.sail_numbers z where z.person_id = p_keep and z.to_date is null);
  update public.sail_numbers set person_id = p_keep where person_id = p_drop;
  update public.consents set person_id = p_keep where person_id = p_drop;
  update public.sensitive_read_log set person_id = p_keep where person_id = p_drop;
  -- Results: both in one event stays as it was entered, because a helm has one line.
  update public.result_entries r set person_id = p_keep where person_id = p_drop and not exists (select 1 from public.result_entries o where o.set_id = r.set_id and o.fleet = r.fleet and o.person_id = p_keep);
  delete from public.people where id = p_drop;
  update public.people set arya_no = coalesce(arya_no, d.arya_no), dob = coalesce(dob, d.dob), email = coalesce(email, d.email), auth_user_id = coalesce(auth_user_id, d.auth_user_id),
    public_name_mode = coalesce(public_name_mode, d.public_name_mode), confirmed_at = coalesce(confirmed_at, d.confirmed_at) where id = p_keep;
end $$;

revoke execute on function app.give_member_no(uuid), app.number_member(), app.full_at(uuid, uuid) from public, anon, authenticated;
revoke execute on function public.club_members(uuid, uuid), public.set_parent_club(uuid, uuid), public.state_member_list(uuid, uuid), public.import_state_members(uuid, uuid, jsonb, boolean) from public, anon;
grant execute on function public.club_members(uuid, uuid), public.set_parent_club(uuid, uuid), public.state_member_list(uuid, uuid), public.import_state_members(uuid, uuid, jsonb, boolean) to authenticated;

-- ---------------------------------------------------------------- NSW clubs that the public list of 22 December left out
-- From NSWRYA's own list of its clubs (John, 2 Jan).
select app.load_club('NSW', n, a, l, w, null, false) from (values
  ('Basin RYC', 'BasinRYC', 'St Georges Basin and Shoalhaven Heads', 'https://www.facebook.com/basinradioyachtclub/'),
  ('East Coast Sailing Association', 'ECSA', 'Carss Park, Kogarah Bay', null),
  ('Harrington Park RYC', 'HPRYC', 'Floyds Bay Beach, Hollywood Drive', null),
  ('Tabourie Lake RYC', 'TLRYC', 'Tabourie Lake', null),
  ('Wagga Wagga Sailing Club', 'WWSC', 'Lake Albert, Wagga Wagga', 'https://www.waggawaggasailingclub.com.au/home/')) x(n, a, l, w);
