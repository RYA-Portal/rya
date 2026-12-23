-- Phase 2, step 4: My sailing record. Members, and parents for their children, see and change their own details and boats.
-- Design: club-website.md, Portal screens for clubs and members; security-privacy.md s1; roadmap.md, Phase 2 plan.
-- A club that keeps its members in the Portal: a member's change applies straight away, and the club can put the old details back.
-- A club that sends its members from its own system: the change is a request to the club, and arrives with the next sync.
-- Members never delete anything. Nobody writes to these tables directly.

-- ---------------------------------------------------------------- tables
-- Someone whose email did not lead to one record asks their club to say who they are.
create table public.record_requests (
  id uuid primary key default gen_random_uuid(),
  auth_user_id uuid not null references auth.users(id) on delete cascade,
  email text not null,
  club_id uuid not null references public.orgs(id),
  name text not null check (length(name) between 2 and 160),
  message text check (length(message) <= 500),
  status text not null default 'waiting' check (status in ('waiting','agreed','refused')),
  person_id uuid references public.people(id) on delete set null,
  decided_by uuid,
  decided_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create unique index record_requests_waiting on public.record_requests (auth_user_id) where status = 'waiting';
create index record_requests_club on public.record_requests (club_id, status);
create trigger touch before update on public.record_requests for each row execute function app.touch();

-- A change that somebody else has to make: the club in its own system, or the State for who a confirmed person is.
create table public.change_requests (
  id uuid primary key default gen_random_uuid(),
  state_member_id uuid not null references public.state_members(id) on delete cascade,
  org_id uuid not null references public.orgs(id),             -- who answers it
  kind text not null check (kind in ('details','boat')),
  club_boat_id uuid references public.club_boats(id) on delete cascade,   -- empty for a new boat
  changes jsonb not null check (jsonb_typeof(changes) = 'object' and changes <> '{}'),
  status text not null default 'waiting' check (status in ('waiting','done','refused')),
  note text check (length(note) <= 500),
  decided_by uuid,
  decided_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  created_by uuid default auth.uid()
);
create unique index change_requests_details on public.change_requests (state_member_id, org_id) where status = 'waiting' and kind = 'details';
create unique index change_requests_boat on public.change_requests (state_member_id, club_boat_id) where status = 'waiting' and club_boat_id is not null;
create index change_requests_org on public.change_requests (org_id, status);
create trigger touch before update on public.change_requests for each row execute function app.touch();
select app.audit(t, 'names') from unnest(array['record_requests','change_requests']) t;

-- Merging two records removes one of them, so a request on it is answered first.
create function app.keep_waiting_requests() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  if exists (select 1 from public.change_requests where state_member_id = old.id and status = 'waiting') then
    raise exception 'This member is waiting for an answer about a change. Answer it first' using errcode = '22023';
  end if;
  return old;
end $$;
create trigger waiting_requests before delete on public.state_members for each row execute function app.keep_waiting_requests();

insert into public.email_templates (code, subject, body) values
  ('RECORD_ASKED', 'Someone asks to see their sailing record', 'Someone who says they are a member of {{club}} asks to see their sailing record. Open Portal > Members to say who they are.'),
  ('RECORD_ANSWERED', 'Your sailing record: {{club}} has answered', '{{answer}} Open the Portal and choose My sailing record.'),
  ('MEMBER_CHANGED', 'Members of {{club}} changed their own details', 'One or more members of {{club}} changed their own details or boats today. Open Portal > Members and choose Changes to see them, or to put old details back.'),
  ('CHANGE_ASKED', 'A member asks for a change', 'A member of {{club}} asks for a change to their details or boats. Open Portal > Members to answer.'),
  ('CHANGE_ANSWERED', 'Your change: {{org}} has answered', '{{answer}} Open the Portal and choose My sailing record.'),
  ('BOAT_OWNER_ASKED', 'Has your {{class}} boat changed hands?', '{{club}} has recorded a new owner for your {{class}} boat, hull {{hrn}}. Open the Portal, choose My sailing record, and agree or refuse.');

-- ---------------------------------------------------------------- who speaks for a person
create function app.my_email() returns text
language sql stable security definer set search_path = '' as $$
  select lower(email) from auth.users where id = auth.uid() and email_confirmed_at is not null
$$;

-- Under 18 by date of birth, or a junior member when no date of birth is held.
create function app.is_minor(p_person uuid) returns boolean
language sql stable security definer set search_path = '' as $$
  select coalesce(p.dob > current_date - interval '18 years',
    exists (select 1 from public.state_members sm join public.memberships m on m.state_member_id = sm.id join public.seasons s on s.id = m.season_id
            where sm.person_id = p.id and m.type = 'junior' and m.status <> 'lapsed' and s.end_date >= current_date))
  from public.people p where p.id = p_person
$$;

-- 'self', or 'guardian' for the parent or guardian whose email the club holds for someone under 18. Juniors have no sign-in of their own.
create function app.speaks_for(p_person uuid) returns text
language sql stable security definer set search_path = '' as $$
  select case
    when exists (select 1 from public.people where id = p_person and auth_user_id = auth.uid()) then 'self'
    when app.is_minor(p_person) and exists (select 1 from public.state_members where person_id = p_person and guardian_email = app.my_email()) then 'guardian' end
$$;

-- The club that keeps someone's details: the parent club, or the club that added them when their parent club does not have them here.
create function app.keeper_club(p_state_member uuid) returns uuid
language sql stable security definer set search_path = '' as $$
  select case when exists (select 1 from public.memberships m where m.state_member_id = sm.id and m.club_id = sm.parent_club_id) then sm.parent_club_id
    else (select m.club_id from public.memberships m where m.state_member_id = sm.id order by m.created_at, m.id limit 1) end
  from public.state_members sm where sm.id = p_state_member
$$;

-- Where to write to the person: a junior's parent, or the address they sign in with. Nobody else is written to.
create function app.person_email(p_person uuid) returns text
language sql stable security definer set search_path = '' as $$
  select case when app.is_minor(p_person) then (select guardian_email from public.state_members where person_id = p_person and guardian_email is not null order by created_at limit 1)
    else (select u.email from public.people p join auth.users u on u.id = p.auth_user_id where p.id = p_person) end
$$;

-- May the signed-in person look after this member's record, as their club or their State?
create function app.looks_after(p_state_member uuid) returns boolean
language sql stable security definer set search_path = '' as $$
  select exists (select 1 from public.state_members where id = p_state_member and state_id in (select app.member_states()))
      or exists (select 1 from app.member_clubs() c where app.keeps_details(p_state_member, c))
$$;

create function app.tell_club(p_code text, p_org uuid, p_club uuid, p_entity text, p_id uuid, p_once text) returns void
language plpgsql security definer set search_path = '' as $$
declare v_to text;
begin
  for v_to in select * from app.org_recipients(p_org, case when (select type from public.orgs where id = p_org) = 'state' then array['registrar','state_admin'] else array['membership_secretary','club_admin'] end) loop
    perform app.queue_email(p_code, p_org, v_to, jsonb_build_object('club', (select name from public.orgs where id = p_club)), p_entity, p_id, p_once);
  end loop;
end $$;

alter table public.record_requests enable row level security;
alter table public.change_requests enable row level security;
create policy read on public.record_requests for select to authenticated
  using (auth_user_id = (select auth.uid()) or club_id in (select app.member_clubs()) or (select app.is_system_admin())
         or club_id in (select id from public.orgs where state_id in (select app.member_states())));
create policy read on public.change_requests for select to authenticated
  using (((org_id in (select app.member_clubs()) or org_id in (select app.member_states())) and state_member_id in (select app.visible_state_members()))
         or (select app.is_system_admin()) or state_member_id in (select sm.id from public.state_members sm join public.people p on p.id = sm.person_id where p.auth_user_id = (select auth.uid())));

-- ---------------------------------------------------------------- opening a record
-- One adult has this confirmed email and nobody signs in as them: that is them. A shared email never opens a record by itself.
create function app.match_my_record() returns void
language plpgsql security definer set search_path = '' as $$
declare v_email text := app.my_email(); v_ids uuid[];
begin
  if v_email is null or exists (select 1 from public.people where auth_user_id = auth.uid()) then return; end if;
  -- A junior's record often has the parent's email, and still does on the day they turn 18. That is not the parent's own record.
  select array_agg(id) into v_ids from public.people p where p.email = v_email and not app.is_minor(p.id)
    and not exists (select 1 from public.state_members where person_id = p.id and guardian_email = v_email);
  if cardinality(v_ids) is distinct from 1 then return; end if;
  update public.people set auth_user_id = auth.uid() where id = v_ids[1] and auth_user_id is null
    and exists (select 1 from public.state_members sm join public.memberships m on m.state_member_id = sm.id where sm.person_id = v_ids[1] and m.status <> 'lapsed' and app.flag('members', sm.state_id));
end $$;

create function public.ask_for_my_record(p_club_id uuid, p_name text, p_message text default null) returns void
language plpgsql security definer set search_path = '' as $$
declare v_email text := app.my_email(); v_id uuid;
begin
  if v_email is null then raise exception 'Confirm your email address first' using errcode = '42501'; end if;
  if not exists (select 1 from public.orgs where id = p_club_id and type = 'club' and status = 'active' and app.flag('members', state_id)) then
    raise exception 'This club''s member records are not open yet' using errcode = '22023';
  end if;
  if exists (select 1 from public.people where auth_user_id = auth.uid()) then raise exception 'You already see your sailing record' using errcode = '22023'; end if;
  if exists (select 1 from public.record_requests where auth_user_id = auth.uid() and status = 'waiting') then raise exception 'Your club has not answered your last request yet' using errcode = '22023'; end if;
  if coalesce(length(btrim(p_name)), 0) < 2 then raise exception 'Enter your full name' using errcode = '22023'; end if;
  if not app.within_rate('record_ask:' || auth.uid(), 5, 86400) then raise exception 'You have asked 5 times today. Try again tomorrow' using errcode = '22023'; end if;
  insert into public.record_requests (auth_user_id, email, club_id, name, message)
  values (auth.uid(), v_email, p_club_id, left(btrim(p_name), 160), left(nullif(btrim(p_message), ''), 500)) returning id into v_id;
  perform app.tell_club('RECORD_ASKED', p_club_id, p_club_id, 'org', p_club_id, current_date::text);
end $$;

-- The club chooses the member, or refuses by choosing nobody.
create function public.decide_record_request(p_id uuid, p_state_member_id uuid default null) returns void
language plpgsql security definer set search_path = '' as $$
declare r public.record_requests; p public.people;
begin
  select * into r from public.record_requests where id = p_id and status = 'waiting' for update;
  if r.id is null or not app.can_keep_members(r.club_id) then raise exception 'You cannot answer this request' using errcode = '42501'; end if;
  if p_state_member_id is not null then
    if not app.looks_after(p_state_member_id) then raise exception 'The member''s parent club or the State answers this' using errcode = '42501'; end if;
    select x.* into p from public.people x join public.state_members sm on sm.person_id = x.id where sm.id = p_state_member_id for update of x;
    if app.is_minor(p.id) then raise exception 'Someone under 18 has no sign-in. Put the parent''s email on the member''s record, and the parent sees it' using errcode = '22023'; end if;
    if p.auth_user_id is not null then raise exception 'Someone already signs in as this member' using errcode = '22023'; end if;
    if exists (select 1 from public.people where auth_user_id = r.auth_user_id) then raise exception 'This person already sees a sailing record' using errcode = '22023'; end if;
    update public.people set auth_user_id = r.auth_user_id where id = p.id;
  end if;
  update public.record_requests set status = case when p.id is null then 'refused' else 'agreed' end, person_id = p.id, decided_by = auth.uid(), decided_at = now() where id = r.id;
  perform app.queue_email('RECORD_ANSWERED', r.club_id, r.email, jsonb_build_object('club', (select name from public.orgs where id = r.club_id),
    'answer', case when p.id is null then 'The club could not match you to a member.' else 'You can now see your record.' end), 'record_request', r.id);
end $$;

-- Undoes a wrong match. The record stays, and the person can ask again.
create function public.disconnect_record(p_state_member_id uuid) returns void
language plpgsql security definer set search_path = '' as $$
begin
  if not app.looks_after(p_state_member_id) then raise exception 'You cannot change this member' using errcode = '42501'; end if;
  update public.people set auth_user_id = null where id = (select person_id from public.state_members where id = p_state_member_id) and auth_user_id is not null;
end $$;

-- ---------------------------------------------------------------- what I see
create function app.details_now(p_state_member uuid) returns jsonb
language sql stable security definer set search_path = '' as $$
  select jsonb_build_object('given_name', p.given_name, 'family_name', p.family_name, 'dob', p.dob, 'email', p.email, 'phone', sm.phone, 'address', sm.address,
    'guardian_name', sm.guardian_name, 'guardian_email', sm.guardian_email, 'guardian_phone', sm.guardian_phone)
  from public.state_members sm join public.people p on p.id = sm.person_id where sm.id = p_state_member
$$;

create function app.my_boats(p_state_member uuid) returns jsonb
language sql stable security definer set search_path = '' as $$
  select coalesce(jsonb_agg(jsonb_build_object('boat_id', b.id, 'club_boat_id', c.id, 'class', k.code, 'class_name', k.name, 'hrn', b.hrn, 'name', b.name, 'model', b.model, 'colour', b.colour, 'sail_no', app.sail_no(b.id),
      'personal_no', exists (select 1 from public.sail_numbers n where n.person_id = sm.person_id and n.to_date is null), 'checked', b.class_checked_at is not null, 'note', b.class_note,
      'registration', app.boat_registration(b.id, sm.state_id),
      'claims', (select coalesce(jsonb_agg(jsonb_build_object('claim_id', x.id, 'club', g.name) order by x.created_at), '[]') from public.boat_owners x join public.orgs g on g.id = x.club_id where x.boat_id = b.id and x.status = 'claimed'))
    order by k.sort, b.created_at), '[]')
  from public.state_members sm join public.boat_owners o on o.person_id = sm.person_id and o.status = 'current' join public.boats b on b.id = o.boat_id join public.classes k on k.id = b.class_id
  left join public.club_boats c on c.boat_id = b.id and c.club_id = app.keeper_club(sm.id) and c.ended_at is null
  where sm.id = p_state_member
$$;

-- Everything on the My sailing record screen, for the person and for the juniors they are a parent or guardian of.
create function public.my_record() returns jsonb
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
        'details', app.details_now(sm.id), 'arya_no', p.arya_no, 'confirmed', p.confirmed_at is not null or app.in_two_states(p.id), 'name_mode', p.public_name_mode,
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
create index state_members_guardian on public.state_members (guardian_email) where guardian_email is not null;

-- ---------------------------------------------------------------- what I change
-- The record, once it is certain that the signed-in person speaks for it and the State is open.
create function app.my_state_member(p_state_member uuid) returns public.state_members
language plpgsql security definer set search_path = '' as $$
declare sm public.state_members;
begin
  select * into sm from public.state_members where id = p_state_member for update;
  if sm.id is null or app.speaks_for(sm.person_id) is null then raise exception 'This is not your record' using errcode = '42501'; end if;
  if not app.flag('members', sm.state_id) then raise exception 'Member records are not open in this State yet' using errcode = '22023'; end if;
  if not app.within_rate('my_changes:' || auth.uid(), 60, 3600) then raise exception 'Too many changes. Try again in an hour' using errcode = '22023'; end if;
  perform set_config('app.source', 'member', true);
  return sm;
end $$;

-- Adds to the request that is already waiting, so the club has one thing to answer.
create function app.ask_for_change(p_state_member uuid, p_org uuid, p_kind text, p_club_boat uuid, p_changes jsonb) returns void
language plpgsql security definer set search_path = '' as $$
declare v_id uuid;
begin
  update public.change_requests set changes = changes || p_changes, created_at = now()
  where state_member_id = p_state_member and org_id = p_org and kind = p_kind and status = 'waiting' and (p_kind = 'details' or club_boat_id = p_club_boat) returning id into v_id;
  if v_id is null then
    insert into public.change_requests (state_member_id, org_id, kind, club_boat_id, changes) values (p_state_member, p_org, p_kind, p_club_boat, p_changes);
  end if;
  perform app.tell_club('CHANGE_ASKED', p_org, app.keeper_club(p_state_member), 'org', p_org, current_date::text);
end $$;

-- Answers 'saved', 'asked' (somebody else makes the change), 'both' or 'same'.
create function public.save_my_details(p_state_member_id uuid, p_details jsonb) returns text
language plpgsql security definer set search_path = '' as $$
declare sm public.state_members := app.my_state_member(p_state_member_id); v_now jsonb := app.details_now(p_state_member_id); v_new jsonb; v_who jsonb; v_rest jsonb; v_club uuid := app.keeper_club(p_state_member_id);
  c_who constant text[] := array['given_name','family_name','dob'];
begin
  perform 1 from public.people where id = sm.person_id for update;
  -- Only what changed, tidied. A field the screen does not have is left out.
  select coalesce(jsonb_object_agg(x.k, x.v), '{}') into v_new from (
    select k, case when k like '%email' then to_jsonb(lower(app.clean(p_details, k))) else to_jsonb(app.clean(p_details, k)) end as v from jsonb_object_keys(p_details) k where v_now ? k) x
  where coalesce(x.v, 'null') is distinct from v_now -> x.k;
  if v_new = '{}' then return 'same'; end if;
  if (v_new ? 'given_name' and app.clean(v_new, 'given_name') is null) or (v_new ? 'family_name' and app.clean(v_new, 'family_name') is null) then raise exception 'Enter a given name and a family name' using errcode = '22023'; end if;
  if (v_new ->> 'dob')::date not between '1900-01-02' and current_date then raise exception 'Check the date of birth' using errcode = '22023'; end if;
  if exists (select 1 from jsonb_each_text(v_new) e where e.key like '%email' and e.value !~ '^[^@\s]+@[^@\s]+\.[^@\s]+$') then raise exception 'Check the email address' using errcode = '22023'; end if;
  if exists (select 1 from jsonb_each_text(v_new) e where length(e.value) > case when e.key like '%phone' then 30 when e.key in ('given_name','family_name') then 80 when e.key = 'guardian_name' then 160 else 300 end
      or (e.key like '%phone' and length(e.value) < 6)) then raise exception 'One of the details is too long, or a phone number is too short' using errcode = '22023'; end if;
  if app.is_minor(sm.person_id) and v_new ? 'guardian_email' and app.clean(v_new, 'guardian_email') is null then raise exception 'A junior needs a parent or guardian''s email' using errcode = '22023'; end if;

  if app.area_source(v_club, 'memberships') = 'feed' then perform app.ask_for_change(sm.id, v_club, 'details', null, v_new); return 'asked'; end if;
  select coalesce(jsonb_object_agg(key, value) filter (where key = any (c_who)), '{}'), coalesce(jsonb_object_agg(key, value) filter (where key <> all (c_who)), '{}') into v_who, v_rest from jsonb_each(v_new);
  -- Once the State has confirmed who someone is, the State changes it.
  if v_who <> '{}' and ((select confirmed_at from public.people where id = sm.person_id) is not null or app.in_two_states(sm.person_id)) then
    perform app.ask_for_change(sm.id, sm.state_id, 'details', null, v_who);
  else v_rest := v_rest || v_who; v_who := '{}'; end if;
  if v_rest <> '{}' then
    perform app.write_details(sm.id, v_rest, true, true);
    perform app.tell_club('MEMBER_CHANGED', v_club, v_club, 'org', v_club, current_date::text);
  end if;
  return case when v_who = '{}' then 'saved' when v_rest = '{}' then 'asked' else 'both' end;
end $$;

-- How the name shows in public results. This choice is always the member's own, whoever keeps their details.
create function public.set_my_name_mode(p_state_member_id uuid, p_mode text) returns void
language plpgsql security definer set search_path = '' as $$
declare sm public.state_members := app.my_state_member(p_state_member_id);
begin
  if p_mode is null or p_mode not in ('full','initial','hidden') then raise exception 'Choose how the name shows' using errcode = '22023'; end if;
  update public.people set public_name_mode = p_mode where id = sm.person_id and public_name_mode is distinct from p_mode;
end $$;

-- As in 0700, and a parent answers for a junior.
create or replace function public.record_consent(p_state_member_id uuid, p_kind text, p_given boolean, p_given_by text default 'self') returns void
language plpgsql security definer set search_path = '' as $$
declare sm public.state_members; v_policy uuid; v_speaks text;
begin
  select * into sm from public.state_members where id = p_state_member_id;
  v_speaks := app.speaks_for(sm.person_id);
  if sm.id is null or (v_speaks is null and not app.looks_after(sm.id)) then raise exception 'You cannot record consent for this person' using errcode = '42501'; end if;
  p_given_by := coalesce(v_speaks, p_given_by);
  if app.is_minor(sm.person_id) and p_given_by <> 'guardian' then raise exception 'A parent or guardian answers for someone under 18' using errcode = '22023'; end if;
  select id into v_policy from public.privacy_policies where org_id = sm.state_id and status = 'published' and effective_from <= current_date order by effective_from desc, created_at desc limit 1;
  if v_policy is null then raise exception 'The State has not published a privacy policy yet' using errcode = '22023'; end if;
  insert into public.consents (person_id, kind, given, given_by, policy_id) values (sm.person_id, p_kind, p_given, p_given_by, v_policy);
end $$;

-- Adds or changes a boat on the list of the club that keeps the member. p_gone means it is no longer theirs.
-- Answers 'saved', 'asked', 'same', or 'waiting' when the hull belongs to someone else, who has to agree.
create function public.save_my_boat(p_state_member_id uuid, p_club_boat_id uuid, p_boat jsonb, p_gone boolean default false) returns text
language plpgsql security definer set search_path = '' as $$
declare sm public.state_members := app.my_state_member(p_state_member_id); v_club uuid := app.keeper_club(p_state_member_id); v_boat uuid; v_now jsonb := '{}'; v_new jsonb; v_ref uuid;
begin
  if p_club_boat_id is not null then
    select c.boat_id into v_boat from public.club_boats c where c.id = p_club_boat_id and c.club_id = v_club and c.ended_at is null;
    if v_boat is null or app.boat_owner(v_boat) is distinct from sm.person_id then raise exception 'This is not your boat' using errcode = '42501'; end if;
    select jsonb_build_object('class', k.code, 'hrn', b.hrn, 'sail_no', app.sail_no(b.id), 'name', b.name, 'model', b.model, 'colour', b.colour) into v_now from public.boats b join public.classes k on k.id = b.class_id where b.id = v_boat;
  elsif p_gone then raise exception 'Choose a boat' using errcode = '22023';
  end if;
  select coalesce(jsonb_object_agg(x.k, x.v), '{}') into v_new from (
    select k, case when k in ('hrn','sail_no') then to_jsonb(app.tidy_no(p_boat ->> k)) else to_jsonb(app.clean(p_boat, k)) end as v
    from jsonb_object_keys(p_boat) k where k in ('class','hrn','sail_no','name','model','colour')) x where coalesce(x.v, 'null') is distinct from coalesce(v_now -> x.k, 'null');
  if p_gone then v_new := '{"gone":true}'; end if;
  if v_new = '{}' then return 'same'; end if;
  if p_club_boat_id is null and app.clean(v_new, 'class') is null then raise exception 'Choose a class' using errcode = '22023'; end if;
  if v_new ? 'sail_no' and v_boat is not null and exists (select 1 from public.sail_numbers where person_id = sm.person_id and to_date is null) then
    raise exception 'You sail under your ARYA personal number. Ask your club to change it' using errcode = '22023';
  end if;

  if app.area_source(v_club, 'boats') = 'feed' then
    if exists (select 1 from jsonb_each_text(v_new) e where length(e.value) > 80) then raise exception 'One of the details is too long' using errcode = '22023'; end if;
    if p_club_boat_id is null and (select count(*) from public.change_requests where state_member_id = sm.id and kind = 'boat' and club_boat_id is null and status = 'waiting') >= 5 then
      raise exception 'Your club has 5 new boats of yours to answer first' using errcode = '22023';
    end if;
    perform app.ask_for_change(sm.id, v_club, 'boat', p_club_boat_id, v_new); return 'asked';
  end if;
  if p_gone then perform app.make_owner(v_boat, null, v_club);
  else
    v_ref := app.save_boat(v_club, p_club_boat_id, v_new, p_club_boat_id is null, sm.person_id, false, 'portal');
    select boat_id into v_boat from public.club_boats where id = v_ref;
  end if;
  perform app.tell_club('MEMBER_CHANGED', v_club, v_club, 'org', v_club, current_date::text);
  return case when p_gone or app.boat_owner(v_boat) = sm.person_id then 'saved' else 'waiting' end;
end $$;

-- As in 0900, and the owner answers for their own boat.
create or replace function public.decide_owner(p_claim_id uuid, p_agree boolean) returns void
language plpgsql security definer set search_path = '' as $$
declare c public.boat_owners;
begin
  select * into c from public.boat_owners where id = p_claim_id and status in ('claimed','refused') for update;
  if c.id is null or not (app.can_decide_boat(c.boat_id) or app.speaks_for(app.boat_owner(c.boat_id)) is not null) then raise exception 'You cannot decide who owns this boat' using errcode = '42501'; end if;
  if p_agree then perform app.make_owner(c.boat_id, c.person_id, c.club_id);
  else update public.boat_owners set status = 'refused', decided_by = auth.uid() where id = c.id; end if;
end $$;

create function app.ask_boat_owner() returns trigger
language plpgsql security definer set search_path = '' as $$
declare v_owner uuid := app.boat_owner(new.boat_id); v_club uuid;
begin
  select app.keeper_club(id) into v_club from public.state_members where person_id = v_owner order by created_at limit 1;
  perform app.queue_email('BOAT_OWNER_ASKED', v_club, app.person_email(v_owner), (select jsonb_build_object('class', k.code, 'hrn', coalesce(b.hrn, 'with no number'), 'club', g.name)
    from public.boats b join public.classes k on k.id = b.class_id join public.orgs g on g.id = new.club_id where b.id = new.boat_id), 'boat', new.boat_id, new.person_id::text);
  return null;
end $$;
create trigger ask_owner after insert on public.boat_owners for each row when (new.status = 'claimed') execute function app.ask_boat_owner();

-- ---------------------------------------------------------------- the club's and the State's side
-- Requests to answer, for a club or a State.
create function public.change_list(p_org_id uuid)
returns table (request_id uuid, kind text, member text, member_no text, club text, boat text, old jsonb, changes jsonb, asked_at timestamptz)
language sql stable security definer set search_path = '' as $$
  select r.id, r.kind, p.given_name || ' ' || p.family_name, (select m.ext_id from public.memberships m where m.state_member_id = sm.id and m.club_id = app.keeper_club(sm.id) order by m.created_at desc limit 1), g.name,
    case when r.kind = 'boat' then coalesce((select concat_ws(' ', k.code, app.sail_no(b.id)) from public.club_boats c join public.boats b on b.id = c.boat_id join public.classes k on k.id = b.class_id where c.id = r.club_boat_id), 'New boat') end,
    case when r.kind = 'details' then app.details_now(sm.id)
         else (select jsonb_build_object('class', k.code, 'hrn', b.hrn, 'sail_no', app.sail_no(b.id), 'name', b.name, 'model', b.model, 'colour', b.colour) from public.club_boats c join public.boats b on b.id = c.boat_id join public.classes k on k.id = b.class_id where c.id = r.club_boat_id) end,
    r.changes, r.created_at
  from public.change_requests r join public.state_members sm on sm.id = r.state_member_id join public.people p on p.id = sm.person_id left join public.orgs g on g.id = app.keeper_club(sm.id)
  where r.org_id = p_org_id and r.status = 'waiting' and (p_org_id in (select app.member_states()) or (app.can_keep_members(p_org_id) and app.looks_after(sm.id)))
  order by r.created_at
$$;

-- The State's yes writes the change. A club's yes says it made the change in its own system, which sends it here.
create function public.decide_change(p_id uuid, p_ok boolean, p_note text default null) returns void
language plpgsql security definer set search_path = '' as $$
declare r public.change_requests; sm public.state_members; v_state boolean;
begin
  select * into r from public.change_requests where id = p_id and status = 'waiting' for update;
  select * into sm from public.state_members where id = r.state_member_id;
  v_state := r.org_id = sm.state_id;
  if r.id is null or not (case when v_state then sm.state_id in (select app.member_states()) else app.can_keep_members(r.org_id) and app.looks_after(sm.id) end) then
    raise exception 'You cannot answer this request' using errcode = '42501';
  end if;
  if not p_ok and coalesce(btrim(p_note), '') = '' then raise exception 'Say why, so the member knows' using errcode = '22023'; end if;
  -- The answer first, so that the change below does not also close the request by itself.
  update public.change_requests set status = case when p_ok then 'done' else 'refused' end, note = left(nullif(btrim(p_note), ''), 500), decided_by = auth.uid(), decided_at = now() where id = r.id;
  if p_ok and v_state then
    perform app.write_details(sm.id, r.changes, true, true);
    update public.people set confirmed_at = now() where id = sm.person_id and confirmed_at is null;
  end if;
  perform app.queue_email('CHANGE_ANSWERED', r.org_id, app.person_email(sm.person_id), jsonb_build_object('org', (select name from public.orgs where id = r.org_id),
    'answer', case when p_ok then 'Your change has been made.' else 'Your change was not made: ' || btrim(p_note) end), 'change_request', r.id);
end $$;

-- When the club's system sends the new details, the request has been met and closes by itself.
create function app.close_met_requests() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  update public.change_requests r set status = 'done', decided_at = now()
  from public.state_members sm where sm.id = r.state_member_id and r.status = 'waiting' and r.kind = 'details'
    and case when tg_table_name = 'people' then sm.person_id = new.id else sm.id = new.id end and app.details_now(sm.id) @> r.changes;
  return null;
end $$;
create trigger met_requests after update on public.people for each row execute function app.close_met_requests();
create trigger met_requests after update on public.state_members for each row execute function app.close_met_requests();

-- What changed in a member's details, newest first, for those who look after the record. Reads the change log, which clubs cannot open.
create function public.member_history(p_membership_id uuid)
returns table (change_id bigint, at timestamptz, who text, old jsonb, new jsonb)
language sql stable security definer set search_path = '' as $$
  select l.id, l.at, case when l.source = 'member' then case when l.by_user = p.auth_user_id then 'The member' else 'A parent or guardian' end when l.source = 'feed' then 'The club''s own system'
      when l.by_user is null then 'The Portal' else 'The club or the State' end, o.v, n.v
  from public.memberships m join public.state_members sm on sm.id = m.state_member_id join public.people p on p.id = sm.person_id
  join public.audit_log l on l.action = 'update' and ((l.table_name = 'people' and l.row_id = p.id::text) or (l.table_name = 'state_members' and l.row_id = sm.id::text))
  cross join lateral (select jsonb_object_agg(key, value) as v from jsonb_each(l.old) where key = any (array['given_name','family_name','dob','email','arya_no','phone','address','guardian_name','guardian_email','guardian_phone'])) o
  cross join lateral (select jsonb_object_agg(key, value) as v from jsonb_each(l.new) where key = any (array['given_name','family_name','dob','email','arya_no','phone','address','guardian_name','guardian_email','guardian_phone'])) n
  where m.id = p_membership_id and app.can_keep_members(m.club_id) and app.looks_after(sm.id) and o.v is not null
  order by l.id desc limit 50
$$;

-- Puts the old details of one change back. update_member decides whether this person may.
create function public.restore_change(p_membership_id uuid, p_change_id bigint) returns void
language plpgsql security definer set search_path = '' as $$
declare v_old jsonb;
begin
  select old into v_old from public.member_history(p_membership_id) where change_id = p_change_id;
  if v_old is null then raise exception 'You cannot put this change back' using errcode = '42501'; end if;
  perform public.update_member(p_membership_id, v_old);
end $$;

-- Retention: a request goes 12 months after its answer.
create function app.clear_old_requests() returns void
language sql security definer set search_path = '' as $$
  delete from public.change_requests where decided_at < now() - interval '12 months';
  delete from public.record_requests where decided_at < now() - interval '12 months';
$$;
select cron.schedule('rya-requests', '20 16 * * *', 'select app.clear_old_requests()');

-- ---------------------------------------------------------------- grants
grant select on public.record_requests, public.change_requests to authenticated;
grant all on public.record_requests, public.change_requests to service_role;
revoke execute on function app.keep_waiting_requests(), app.my_email(), app.is_minor(uuid), app.speaks_for(uuid), app.keeper_club(uuid), app.person_email(uuid), app.looks_after(uuid), app.tell_club(text, uuid, uuid, text, uuid, text),
  app.match_my_record(), app.details_now(uuid), app.my_boats(uuid), app.my_state_member(uuid), app.ask_for_change(uuid, uuid, text, uuid, jsonb), app.ask_boat_owner(), app.close_met_requests(), app.clear_old_requests() from public, anon, authenticated;
revoke execute on function public.my_record(), public.ask_for_my_record(uuid, text, text), public.decide_record_request(uuid, uuid), public.disconnect_record(uuid), public.save_my_details(uuid, jsonb), public.set_my_name_mode(uuid, text),
  public.save_my_boat(uuid, uuid, jsonb, boolean), public.change_list(uuid), public.decide_change(uuid, boolean, text), public.member_history(uuid), public.restore_change(uuid, bigint) from public, anon;
grant execute on function public.my_record(), public.ask_for_my_record(uuid, text, text), public.decide_record_request(uuid, uuid), public.disconnect_record(uuid), public.save_my_details(uuid, jsonb), public.set_my_name_mode(uuid, text),
  public.save_my_boat(uuid, uuid, jsonb, boolean), public.change_list(uuid), public.decide_change(uuid, boolean, text), public.member_history(uuid), public.restore_change(uuid, bigint) to authenticated;
