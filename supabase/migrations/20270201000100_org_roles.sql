-- Roles on their own, with nobody in them yet (John, 2 Jan). Each club, State and ARYA keeps its own list: a name, a purpose, a tick for the committee and one for the executive,
-- and the standard position it stands for. The person on the committee list then holds a role. Commodore is a role that stands for President, so the State still finds every president.
-- A role gives no access to the Portal. What someone can do there is called access, in user_roles and roles.
-- Design: registers-and-updates.md s13.

-- ---------------------------------------------------------------- standard positions
-- The same for everyone. kind and is_exec are the ticks a new role starts with, and each club changes them on its own role.
alter table public.positions add column is_exec boolean not null default false, add column purpose text;
insert into public.positions (code, label, kind, suggested_access, sort) values ('regatta_officer', 'Regatta officer', 'role', null, 125), ('publicity_officer', 'Publicity officer', 'role', null, 175), ('member', 'Member', 'role', null, 900);
update public.positions set label = 'President' where code = 'president';
update public.positions set label = 'Vice president' where code = 'vice_president';
update public.positions set is_exec = true where code in ('president','vice_president','secretary','treasurer');
update public.positions p set purpose = x.purpose from (values
  ('president', 'Leads the organisation and chairs its meetings.'), ('vice_president', 'Stands in for the president.'), ('club_captain', 'Looks after the sailing and the sailors on the water.'),
  ('secretary', 'Handles letters, meetings and records.'), ('treasurer', 'Looks after the money and the accounts.'), ('committee_member', 'Helps to run the organisation and votes at committee meetings.'),
  ('membership_officer', 'Looks after joining, renewals and the member list.'), ('race_officer', 'Runs race days.'), ('regatta_officer', 'Plans and runs regattas and championships.'), ('results_officer', 'Scores the races and posts the results.'),
  ('measurer', 'Checks that boats meet their class rules.'), ('safety_officer', 'Looks after safety at the venue and on the water.'), ('member_protection', 'Is the person to talk to about behaviour and the safety of members.'),
  ('website_editor', 'Keeps the website up to date.'), ('publicity_officer', 'Tells people about the organisation and its events.'), ('class_captain', 'Looks after one class of boat.'), ('coach', 'Helps sailors to improve.'),
  ('member', 'Everyone with a current membership.')) x(code, purpose) where x.code = p.code;
alter table public.positions alter column purpose set not null;

-- Written out again with the two new positions.
create or replace function app.position_for(p_title text) returns text
language sql immutable set search_path = '' as $$
  select case
    when t ~ '^(vice|deputy|rear)[ -]*(president|commodore)$' then 'vice_president'
    when t in ('president','commodore') then 'president' when t in ('club captain','captain') then 'club_captain'
    when t ~ '^((club|honorary|hon\.?|general) )?secretary$' then 'secretary'
    when t ~ '^((club|honorary|hon\.?) )?treasurer$' then 'treasurer'
    when t ~ '^(general )?committee( member)?$' then 'committee_member'
    when t in ('membership officer','membership secretary','registrar') then 'membership_officer' when t = 'regatta officer' then 'regatta_officer' when t = 'publicity officer' then 'publicity_officer'
    when t = 'race officer' then 'race_officer' when t = 'results officer' then 'results_officer' when t = 'measurer' then 'measurer' when t = 'safety officer' then 'safety_officer'
    when t in ('member protection officer','member protection information officer') then 'member_protection' when t in ('website editor','webmaster') then 'website_editor' when t = 'class captain' then 'class_captain' when t = 'coach' then 'coach' end
  from (select regexp_replace(lower(btrim(p_title)), '\s+', ' ', 'g') as t) x
$$;

-- ---------------------------------------------------------------- the roles of one club, State or ARYA
create table public.org_roles (
  id uuid primary key default gen_random_uuid(),
  org_id uuid not null references public.orgs(id) on delete cascade,
  name text not null check (length(name) between 2 and 60),
  purpose text check (length(purpose) <= 500),
  position_code text references public.positions(code),        -- empty for a role that only this club has
  is_committee boolean not null default false,
  is_exec boolean not null default false,
  active boolean not null default true,                         -- off for one that is kept for its history only
  sort int not null default 100,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  created_by uuid default auth.uid(),
  constraint member_is_plain check (position_code is distinct from 'member' or (active and not is_committee and not is_exec))
);
create unique index org_roles_name on public.org_roles (org_id, lower(name));
create unique index org_roles_member on public.org_roles (org_id) where position_code = 'member';
create index org_roles_position on public.org_roles (position_code);
create trigger touch before update on public.org_roles for each row execute function app.touch();
alter table public.org_roles enable row level security;
create policy read on public.org_roles for select to authenticated using (app.can_read_org(org_id));
create policy add on public.org_roles for insert to authenticated with check (app.can_edit_org(org_id));
create policy edit on public.org_roles for update to authenticated using (app.can_edit_org(org_id)) with check (app.can_edit_org(org_id));
create policy remove on public.org_roles for delete to authenticated using (app.can_edit_org(org_id));
revoke all on public.org_roles from anon, authenticated;
grant select, delete on public.org_roles to authenticated;
grant insert (org_id, name, purpose, position_code, is_committee, is_exec, active, sort), update (name, purpose, position_code, is_committee, is_exec, active, sort) on public.org_roles to authenticated;
grant all on public.org_roles to service_role;

-- Everyone starts with the standard list and changes it from there.
create function app.start_roles(p_org uuid) returns void
language sql security definer set search_path = '' as $$
  insert into public.org_roles (org_id, name, purpose, position_code, is_committee, is_exec, sort)
  select o.id, p.label, p.purpose, p.code, p.kind = 'committee', p.is_exec, p.sort from public.orgs o cross join public.positions p
  where o.id = p_org and ((o.type = 'club' and p.code <> 'regatta_officer') or (o.type in ('state','national') and p.code not in ('club_captain','class_captain')))
  on conflict do nothing
$$;
create function app.start_roles() returns trigger language plpgsql security definer set search_path = '' as $$ begin perform app.start_roles(new.id); return null; end $$;
create trigger start_roles after insert on public.orgs for each row execute function app.start_roles();
select app.start_roles(id) from public.orgs;

-- ---------------------------------------------------------------- the people on the committee list hold them
-- title, position_code and sort stay on officials as copies of the role, for the public site, the lists and the contacts. This trigger keeps them right.
-- So the public site lists people in the order of the roles.
alter table public.officials add column role_id uuid references public.org_roles(id);
create index officials_role on public.officials (role_id);
grant select (role_id) on public.officials to authenticated;

-- The role with this name, which is added if there is none. For a club's own system, which sends a title, and for anything else that writes a title.
create function app.role_named(p_org uuid, p_title text, p_position text) returns uuid
language plpgsql security definer set search_path = '' as $$
declare v_id uuid; v_name text := regexp_replace(btrim(p_title), '\s+', ' ', 'g');
begin
  select id into v_id from public.org_roles where org_id = p_org and lower(name) = lower(v_name);
  if v_id is null then
    insert into public.org_roles (org_id, name, position_code, purpose, is_committee, is_exec, sort)
    select p_org, v_name, p.code, p.purpose, coalesce(p.kind = 'committee', false), coalesce(p.is_exec, false), coalesce(p.sort, 200) from (select 1) one left join public.positions p on p.code = p_position
    on conflict do nothing returning id into v_id;
    if v_id is null then select id into v_id from public.org_roles where org_id = p_org and lower(name) = lower(v_name); end if;   -- two at once
  end if;
  return v_id;
end $$;

create function app.fill_role() returns trigger
language plpgsql security definer set search_path = '' as $$
declare r public.org_roles;
begin
  if new.role_id is null or (tg_op = 'UPDATE' and new.role_id is not distinct from old.role_id and new.title is distinct from old.title) then
    if new.title is null then return new; end if;
    new.role_id := app.role_named(new.org_id, new.title, case when new.source = 'feed' then app.position_for(new.title) else coalesce(new.position_code, app.position_for(new.title)) end);
  end if;
  select * into r from public.org_roles where id = new.role_id and org_id = new.org_id;
  if r.id is null then raise exception 'Choose one of the roles in the list' using errcode = '22023'; end if;
  -- check_violation, so that a club's own system gets an answer for this row and the others are kept.
  if r.position_code = 'member' then raise exception 'Everyone with a current membership has this role, so nobody is added to it' using errcode = '23514'; end if;
  new.title := r.name; new.position_code := r.position_code; new.sort := r.sort;
  return new;
end $$;
drop trigger fill_position on public.officials;
drop function app.fill_position();

-- What is on the lists now. A title that is not in the standard list becomes a role of that club, such as Commodore. It takes the place of the standard role if nobody has that one.
update public.officials f set position_code = app.position_for(title) where position_code is null and app.position_for(title) is not null;
insert into public.org_roles (org_id, name, position_code, purpose, is_committee, is_exec, active, sort)
select x.org_id, x.name, p.code, p.purpose, coalesce(p.kind = 'committee', false), coalesce(p.is_exec, false), x.active, coalesce(p.sort, 200)
from (select f.org_id, min(regexp_replace(btrim(f.title), '\s+', ' ', 'g')) as name, mode() within group (order by f.position_code) as position_code, bool_or(f.to_date is null or f.to_date >= app.today()) as active
  from public.officials f group by f.org_id, lower(regexp_replace(btrim(f.title), '\s+', ' ', 'g'))) x left join public.positions p on p.code = x.position_code
on conflict do nothing;
update public.officials f set role_id = r.id from public.org_roles r where r.org_id = f.org_id and lower(r.name) = lower(regexp_replace(btrim(f.title), '\s+', ' ', 'g'));
update public.org_roles r set active = false from public.positions p where p.code = r.position_code and p.is_exec and r.name = p.label
  and not exists (select 1 from public.officials f where f.role_id = r.id and (f.to_date is null or f.to_date >= app.today()))
  and exists (select 1 from public.org_roles x join public.officials f on f.role_id = x.id where x.org_id = r.org_id and x.position_code = r.position_code and x.id <> r.id and (f.to_date is null or f.to_date >= app.today()));
delete from public.org_roles r where not r.active and not exists (select 1 from public.officials f where f.role_id = r.id);

create trigger fill_role before insert or update on public.officials for each row execute function app.fill_role();
update public.officials f set title = r.name, position_code = r.position_code, sort = r.sort from public.org_roles r where r.id = f.role_id and (f.title, f.position_code, f.sort) is distinct from (r.name, r.position_code, r.sort);
alter table public.officials alter column role_id set not null;

-- ---------------------------------------------------------------- changing a role
create function app.guard_role() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  if tg_op = 'DELETE' then
    if not exists (select 1 from public.orgs where id = old.org_id) then return old; end if;
    if old.position_code = 'member' then raise exception 'Every member has this role, so it stays' using errcode = '22023'; end if;
    if exists (select 1 from public.officials where role_id = old.id) then raise exception 'Someone has this role, or had it before. Take away the tick at In use instead' using errcode = '22023'; end if;
    return old;
  end if;
  new.name := regexp_replace(btrim(new.name), '\s+', ' ', 'g');
  if tg_op = 'INSERT' then return new; end if;
  if (old.position_code = 'member') is distinct from (new.position_code = 'member') and 'member' in (coalesce(old.position_code, ''), coalesce(new.position_code, '')) then
    raise exception 'The standard position Member belongs to one role, which every member has' using errcode = '22023'; end if;
  if old.active and not new.active and exists (select 1 from public.officials where role_id = old.id and (to_date is null or to_date >= app.today())) then
    raise exception 'Someone has this role now. Set their Until date first' using errcode = '22023'; end if;
  if new.name <> old.name and exists (select 1 from public.officials where role_id = old.id and source = 'feed') then
    raise exception 'Your club''s own system sends the name of this role. Change it there' using errcode = '22023'; end if;
  return new;
end $$;
create trigger guard before insert or update or delete on public.org_roles for each row execute function app.guard_role();

-- A new name, order or standard position reaches everyone who has the role, and the contact that stands for them.
create function app.role_to_people() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  if new.position_code is distinct from old.position_code then
    update public.org_contacts c set position_code = new.position_code where c.org_id = new.org_id and c.position_code is not distinct from old.position_code
      and exists (select 1 from public.officials f where f.role_id = new.id and app.same_name(f.person_name, c.name));
  end if;
  update public.officials set title = new.name, position_code = new.position_code, sort = new.sort where role_id = new.id;
  return null;
end $$;
create trigger to_people after update of name, position_code, sort on public.org_roles for each row when ((old.name, old.position_code, old.sort) is distinct from (new.name, new.position_code, new.sort)) execute function app.role_to_people();
-- As app.audit does, but not for the list a new club starts with, or a role that comes with a person: those are written inside another trigger.
create trigger audit after insert or update or delete on public.org_roles for each row when (pg_trigger_depth() = 0) execute function app.write_audit();

-- ---------------------------------------------------------------- the lists
drop function public.committee_list(uuid);
-- As in 20270130000100_committee_contacts.sql, with the two ticks, in the order of each list of roles.
create function public.committee_list(p_org_id uuid)
returns table (id uuid, org_id uuid, org text, name text, title text, position_code text, is_committee boolean, is_exec boolean, email text, phone text, from_date date)
language sql stable security definer set search_path = '' as $$
  select f.id, o.id, o.name, f.person_name, r.name, r.position_code, r.is_committee, r.is_exec, f.email,
    coalesce(f.phone, (select c.phone from public.org_contacts c where c.org_id = o.id and (c.email = f.email or app.same_name(c.name, f.person_name)) and c.phone is not null order by app.same_name(c.name, f.person_name) desc, c.created_at limit 1)), f.from_date
  from public.orgs p join public.orgs o on o.id = p.id or (p.type = 'state' and o.type = 'club' and o.state_id = p.id) join public.officials f on f.org_id = o.id join public.org_roles r on r.id = f.role_id
  where p.id = p_org_id and app.can_read_contacts(p.id) and app.can_read_contacts(o.id) and f.from_date <= app.today() and (f.to_date is null or f.to_date >= app.today()) order by o.id <> p.id, o.name, r.sort, r.name, f.person_name
$$;

revoke execute on function app.start_roles(uuid), app.start_roles(), app.role_named(uuid, text, text), app.fill_role(), app.guard_role(), app.role_to_people(), public.committee_list(uuid) from public, anon, authenticated;
grant execute on function public.committee_list(uuid) to authenticated;

-- ---------------------------------------------------------------- "role" now means only this, so messages about the Portal say access
do $$ declare f record; begin
  for f in select pg_get_functiondef(p.oid) as def from pg_proc p join pg_namespace n on n.oid = p.pronamespace where n.nspname in ('public','app') and p.prokind = 'f' and p.prosrc ~ '''(Your role |You cannot end this role|That role has already ended)' loop
    execute replace(replace(replace(replace(f.def, '''Your role cannot ', '''You cannot '), '''Your role does not open ', '''Your access does not open '), '''You cannot end this role''', '''You cannot end this access'''), '''That role has already ended''', '''That access has already ended''');
  end loop;
end $$;
update public.email_templates set body = 'You have been given the access "{{role}}" for {{org}} in the RYA Portal. Sign in with this email address to use it.'
where code = 'ROLE_GRANTED' and body = 'You have been given the role "{{role}}" for {{org}} in the RYA Portal. Sign in with this email address to use it.';
update public.help_articles set body_md = replace(body_md, 'If you were invited to a role, sign in', 'If you were given access, sign in') where slug = 'signing-in';

update public.help_articles set body_md = $md$
**Committee and roles** holds the roles in your club and who has each one. These people are also the contacts your State has for your club, so you enter each person once.

**Roles** is your club's own list. It starts with the usual ones, such as President, Secretary and Race officer. Press **Add a role** to add one, or **Change** to edit it:

- **Purpose** says what the role is for.
- **Standard position** links your name for a role to the usual one. A club with a Commodore chooses President, so the State can still find every president.
- **Committee** and **Executive** say where the role belongs.
- **In use**: take the tick away from a role you no longer need. One that nobody ever had can be deleted.

Every current member has the role **Member**, so you add nobody to it.

Press **Add a person** and choose the member. Their name, email and phone number are filled in. Tick every role they have. Someone who is not a member is typed in. Under **Classes they look after**, tick any of the classes your club sails. Your State can then find the right person for a class. Only the Portal shows them. Ask people before you add their details.

The **Primary Contact** gets the emails sent to your club. The first person with an email becomes the Primary Contact, and **Make primary** chooses another one.

Your club admins, your membership secretary and the State see the phone numbers. Email addresses and phone numbers are never public. Tick the box to show their name and role on the public site. People are listed there in the order of the roles.

A role gives no access to the Portal by itself. If it has matching access, such as Treasurer, press **Give access** beside the name.

When someone steps down, set the **Until** date and add the new person. The history stays, and a committee role with nobody in it shows as vacant.
$md$ where slug = 'contacts-committee';
