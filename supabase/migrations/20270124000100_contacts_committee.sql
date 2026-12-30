-- Registers, step 1: contacts with one Primary Contact, fixed positions for the committee and for jobs in the club, and the State's combined lists.
-- Design: registers-and-updates.md s2, s3. Contacts are never public, and ARYA does not see a club's contacts until ARYA-04 is signed.

-- ---------------------------------------------------------------- positions
-- The club keeps its own title beside the position, such as Commodore for the president. A position gives no access to the Portal.
create table public.positions (
  code text primary key check (code ~ '^[a-z_]+$'),
  label text not null,
  kind text not null check (kind in ('committee','role')),
  suggested_access text references public.roles(code),         -- the Portal offers this role to whoever holds the position in a club
  sort int not null default 100
);
alter table public.positions enable row level security;
create policy read on public.positions for select to authenticated using (true);
revoke all on public.positions from anon, authenticated;
grant select on public.positions to authenticated;
grant all on public.positions to service_role;
insert into public.positions (code, label, kind, suggested_access, sort) values
  ('president','President or commodore','committee','club_admin',10), ('vice_president','Vice president or vice commodore','committee',null,20), ('secretary','Secretary','committee','club_admin',30),
  ('treasurer','Treasurer','committee','treasurer',40), ('committee_member','Committee member','committee',null,50),
  ('membership_officer','Membership officer','role','membership_secretary',110), ('race_officer','Race officer','role','race_officer',120), ('results_officer','Results officer','role','results_officer',130),
  ('measurer','Measurer','role',null,140), ('safety_officer','Safety officer','role',null,150), ('member_protection','Member protection officer','role',null,160),
  ('website_editor','Website editor','role',null,170), ('class_captain','Class captain','role',null,180), ('coach','Coach','role',null,190);

alter table public.officials add column position_code text references public.positions(code);
create index officials_position on public.officials (position_code);

create function app.position_for(p_title text) returns text
language sql immutable set search_path = '' as $$
  select case
    when t ~ '^(vice|deputy|rear)[ -]*(president|commodore)$' then 'vice_president'
    when t in ('president','commodore') then 'president'
    when t ~ '^((club|honorary|hon\.?|general) )?secretary$' then 'secretary'
    when t ~ '^((club|honorary|hon\.?) )?treasurer$' then 'treasurer'
    when t ~ '^(general )?committee( member)?$' then 'committee_member'
    when t in ('membership officer','membership secretary','registrar') then 'membership_officer'
    when t = 'race officer' then 'race_officer' when t = 'results officer' then 'results_officer' when t = 'measurer' then 'measurer' when t = 'safety officer' then 'safety_officer'
    when t in ('member protection officer','member protection information officer') then 'member_protection' when t in ('website editor','webmaster') then 'website_editor' when t = 'class captain' then 'class_captain' when t = 'coach' then 'coach' end
  from (select regexp_replace(lower(btrim(p_title)), '\s+', ' ', 'g') as t) x
$$;
-- A club's own system sends a title and no position, so the position follows the title there. In the Portal a person chooses it.
create function app.fill_position() returns trigger
language plpgsql set search_path = '' as $$
begin
  if new.source = 'feed' and (tg_op = 'INSERT' or new.title is distinct from old.title) then new.position_code := app.position_for(new.title); end if;
  return new;
end $$;
create trigger fill_position before insert or update on public.officials for each row execute function app.fill_position();
update public.officials set position_code = app.position_for(title) where app.position_for(title) is not null;

-- ---------------------------------------------------------------- contacts
create table public.org_contacts (
  id uuid primary key default gen_random_uuid(),
  org_id uuid not null references public.orgs(id) on delete cascade,
  name text not null check (length(name) between 2 and 120),
  email text check (email = lower(email) and email ~ '^[^@\s]+@[^@\s]+\.[^@\s]+$'),
  phone text check (length(phone) between 6 and 30),
  purpose text not null default 'general' check (purpose in ('general','membership','racing','money','safety')),
  is_primary boolean not null default false,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  created_by uuid default auth.uid(),
  constraint contact_reachable check (email is not null or phone is not null),
  constraint primary_has_email check (not is_primary or email is not null)
);
create unique index org_contacts_primary on public.org_contacts (org_id) where is_primary;
create index org_contacts_org on public.org_contacts (org_id);
create trigger touch before update on public.org_contacts for each row execute function app.touch();
select app.audit('org_contacts');

-- Narrower than app.can_read_org: a race officer, a viewer and ARYA do not see them.
create function app.can_read_contacts(p_org uuid) returns boolean
language sql stable security definer set search_path = '' as $$
  select app.can_edit_org(p_org) or app.has_role(p_org, array['membership_secretary'])
      or app.has_state_role((select state_id from public.orgs where id = p_org and type in ('club','state')), array['registrar','regatta_officer'])
$$;
alter table public.org_contacts enable row level security;
create policy read on public.org_contacts for select to authenticated using (app.can_read_contacts(org_id));
create policy add on public.org_contacts for insert to authenticated with check (app.can_edit_org(org_id));
create policy edit on public.org_contacts for update to authenticated using (app.can_edit_org(org_id)) with check (app.can_edit_org(org_id));
create policy remove on public.org_contacts for delete to authenticated using (app.can_edit_org(org_id));
revoke all on public.org_contacts from anon, authenticated;
grant select, delete on public.org_contacts to authenticated;
grant insert (org_id, name, email, phone, purpose), update (name, email, phone, purpose) on public.org_contacts to authenticated;
grant all on public.org_contacts to service_role;

-- The first contact with an email is the Primary Contact. After that, someone else has to be chosen before the Primary Contact can go.
create function app.guard_contact() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  if tg_op = 'DELETE' then
    if old.is_primary and exists (select 1 from public.orgs where id = old.org_id) then raise exception 'Choose another Primary Contact first' using errcode = '22023'; end if;
    return old;
  end if;
  if tg_op = 'UPDATE' and new.is_primary and new.email is null then raise exception 'The Primary Contact needs an email address' using errcode = '22023'; end if;
  if not new.is_primary and new.email is not null and (tg_op = 'INSERT' or old.email is null) then
    perform 1 from public.orgs where id = new.org_id for update;   -- two people adding a contact at once
    new.is_primary := not exists (select 1 from public.org_contacts where org_id = new.org_id and is_primary);
  end if;
  return new;
end $$;
create trigger guard before insert or update or delete on public.org_contacts for each row execute function app.guard_contact();

-- orgs.contact_email stays as it is used by statements, Notices of Race, approvals and Reply-To, and is always the Primary Contact's.
create function app.contact_to_org() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  if new.is_primary then update public.orgs set contact_email = new.email where id = new.org_id and lower(contact_email) is distinct from new.email; end if;
  return null;
end $$;
create trigger to_org after insert or update on public.org_contacts for each row execute function app.contact_to_org();

-- And the other way, for what writes the address straight to the club: the Feed, an application for a new club, and mySailingResults.
create function app.org_to_contact() returns trigger
language plpgsql security definer set search_path = '' as $$
declare v_email text := lower(new.contact_email); p public.org_contacts; v_id uuid;
begin
  select * into p from public.org_contacts where org_id = new.id and is_primary;
  if p.email is not distinct from v_email then return null; end if;
  select id into v_id from public.org_contacts where org_id = new.id and email = v_email order by created_at limit 1;
  -- Nobody has given this contact a name yet, so it is only an address and follows the new one.
  if v_id is null and v_email is not null and p.name = 'Main contact' then update public.org_contacts set email = v_email where id = p.id; return null; end if;
  update public.org_contacts set is_primary = false where id = p.id;
  if v_id is not null then update public.org_contacts set is_primary = true where id = v_id;
  elsif v_email is not null then insert into public.org_contacts (org_id, name, email, is_primary) values (new.id, 'Main contact', v_email, true); end if;
  return null;
end $$;
create trigger to_contact after insert or update of contact_email on public.orgs for each row execute function app.org_to_contact();
insert into public.org_contacts (org_id, name, email, is_primary) select id, 'Main contact', lower(contact_email), true from public.orgs where contact_email is not null;

-- Everyone who can open a club could read this column, and so could ARYA. The Portal reads org_contacts instead. A new column on orgs that the Portal needs is granted like this too.
do $$ declare v_cols text; begin
  select string_agg(quote_ident(attname), ', ' order by attnum) into v_cols from pg_attribute where attrelid = 'public.orgs'::regclass and attnum > 0 and not attisdropped and attname <> 'contact_email';
  revoke select, update on public.orgs from authenticated;
  execute format('grant select (%1$s), update (%1$s) on public.orgs to authenticated', v_cols);
end $$;

create function public.set_primary_contact(p_id uuid) returns void
language plpgsql security definer set search_path = '' as $$
declare c public.org_contacts;
begin
  select * into c from public.org_contacts where id = p_id;
  if c.id is null or not app.can_edit_org(c.org_id) then raise exception 'You cannot change this contact' using errcode = '42501'; end if;
  if c.email is null then raise exception 'The Primary Contact needs an email address' using errcode = '22023'; end if;
  perform 1 from public.orgs where id = c.org_id for update;
  update public.org_contacts set is_primary = false where org_id = c.org_id and is_primary and id <> p_id;
  update public.org_contacts set is_primary = true where id = p_id and not is_primary;
end $$;

-- ---------------------------------------------------------------- the State's lists
-- The day in Sydney, as the Portal has it. current_date is still yesterday there until the late morning.
create function app.today() returns date language sql stable set search_path = '' as $$ select (now() at time zone 'Australia/Sydney')::date $$;
-- Every club of a State with its Primary Contact and what it has filled in. Numbers only, apart from the contact.
create function public.club_register(p_state_id uuid)
returns table (club_id uuid, club text, status text, location text, website_url text, contact text, contact_email text, contact_phone text, contacts int, committee int, admins int, members int, boats int)
language plpgsql stable security definer set search_path = '' as $$
begin
  if not (app.has_state_role(p_state_id, array['state_admin','registrar','regatta_officer','viewer']) or app.is_system_admin()) then raise exception 'Your role does not open this list' using errcode = '42501'; end if;
  return query select o.id, o.name, o.status, o.location, o.website_url, c.name, c.email, c.phone,
      (select count(*)::int from public.org_contacts x where x.org_id = o.id),
      (select count(*)::int from public.officials f where f.org_id = o.id and (f.to_date is null or f.to_date >= app.today())),
      (select count(*)::int from public.user_roles r where r.org_id = o.id and r.role = 'club_admin' and (r.ends_at is null or r.ends_at > now())),
      (select count(*)::int from public.memberships m join public.seasons s on s.id = m.season_id where m.club_id = o.id and m.status = 'active' and app.today() between s.start_date and s.end_date),
      (select count(*)::int from public.club_boats b join public.boats k on k.id = b.boat_id where b.club_id = o.id and b.ended_at is null and b.active and k.retired_at is null)
    from public.orgs o left join public.org_contacts c on c.org_id = o.id and c.is_primary and app.can_read_contacts(o.id)
    where o.state_id = p_state_id and o.type = 'club' order by o.name;
end $$;
-- For a club its own, and for a State its own and its clubs'. Each one is checked, because ARYA reads a State's own contacts and not its clubs'.
create function public.contact_list(p_org_id uuid)
returns table (id uuid, org_id uuid, org text, name text, email text, phone text, purpose text, is_primary boolean)
language sql stable security definer set search_path = '' as $$
  select c.id, o.id, o.name, c.name, c.email, c.phone, c.purpose, c.is_primary
  from public.orgs p join public.orgs o on o.id = p.id or (p.type = 'state' and o.type = 'club' and o.state_id = p.id) join public.org_contacts c on c.org_id = o.id
  where p.id = p_org_id and app.can_read_contacts(p.id) and app.can_read_contacts(o.id) order by o.id <> p.id, o.name, not c.is_primary, c.name
$$;
-- The phone number is the one on the contact with the same email, so it is kept once.
create function public.committee_list(p_org_id uuid)
returns table (id uuid, org_id uuid, org text, name text, title text, position_code text, email text, phone text, from_date date)
language sql stable security definer set search_path = '' as $$
  select f.id, o.id, o.name, f.person_name, f.title, f.position_code, f.email, (select c.phone from public.org_contacts c where c.org_id = o.id and c.email = f.email and c.phone is not null order by c.created_at limit 1), f.from_date
  from public.orgs p join public.orgs o on o.id = p.id or (p.type = 'state' and o.type = 'club' and o.state_id = p.id) join public.officials f on f.org_id = o.id left join public.positions n on n.code = f.position_code
  where p.id = p_org_id and app.can_read_contacts(p.id) and app.can_read_contacts(o.id) and f.from_date <= app.today() and (f.to_date is null or f.to_date >= app.today()) order by o.id <> p.id, o.name, n.sort nulls last, f.sort, f.person_name
$$;

alter table public.export_log drop constraint export_log_list_check;
alter table public.export_log add constraint export_log_list_check check (list in ('members','boats','clubs','contacts','committee'));
create function public.export_register(p_org_id uuid, p_list text) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare v_rows jsonb;
begin
  -- As for members, a system admin can look but not download.
  if p_list is null or p_list not in ('clubs','contacts','committee') then raise exception 'Unknown list' using errcode = '22023'; end if;
  if not (app.has_role(p_org_id, array['club_admin','membership_secretary','state_admin','registrar']) or app.has_state_role((select state_id from public.orgs where id = p_org_id), array['state_admin','registrar'])) then
    raise exception 'Your role cannot download this list' using errcode = '42501'; end if;
  if p_list = 'clubs' then select jsonb_agg(to_jsonb(x)) into v_rows from public.club_register(p_org_id) x;
  elsif p_list = 'contacts' then select jsonb_agg(to_jsonb(x)) into v_rows from public.contact_list(p_org_id) x;
  else select jsonb_agg(to_jsonb(x)) into v_rows from public.committee_list(p_org_id) x; end if;
  v_rows := coalesce(v_rows, '[]');
  perform app.log_export(p_org_id, p_list, null, v_rows);
  return v_rows;
end $$;

revoke execute on function app.today(), app.position_for(text), app.fill_position(), app.can_read_contacts(uuid), app.guard_contact(), app.contact_to_org(), app.org_to_contact(),
  public.set_primary_contact(uuid), public.club_register(uuid), public.contact_list(uuid), public.committee_list(uuid), public.export_register(uuid, text) from public, anon, authenticated;
grant execute on function app.can_read_contacts(uuid), public.set_primary_contact(uuid), public.club_register(uuid), public.contact_list(uuid), public.committee_list(uuid), public.export_register(uuid, text) to authenticated;

insert into public.help_articles (org_id, slug, audience, category, title, body_md, status, sort)
select id, 'contacts-committee', 'club_admin', 'Club pages', 'Keep your contacts and committee up to date', $md$
**Contacts** holds the people your State can call or write to. The **Primary Contact** gets the emails sent to your club. The first contact with an email becomes the Primary Contact, and **Make primary** chooses another one. Ask people before you add their details. Your club admins, your membership secretary and the State see this list. It is never public.

**Committee and roles** holds who does what, such as the president, the treasurer and the measurer. Choose the position, and write your own title if your club uses another word, such as Commodore. Tick the box to show the name and title on the public site.

A position gives no access to the Portal by itself. If one has a matching role, such as treasurer, press **Give access** beside the name.

When someone steps down, set the **Until** date and add the new person. The history stays.
$md$, 'published', 20 from public.orgs where type = 'national';
