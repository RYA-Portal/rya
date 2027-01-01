-- The State's contacts of a club are the club's committee and roles (John, 2 Jan). A club enters each person once, on its committee page, with their phone number, and chooses the Primary Contact there.
-- org_contacts keeps the Primary Contact, a State's own contacts, and anyone for a club who is not on its committee.
-- Design: registers-and-updates.md s2.

-- Everyone who can open a club reads officials, and so does ARYA, so they cannot read this column. committee_list and contact_list give it to whoever may see contacts.
-- A new column on officials that the Portal needs is granted like this too.
alter table public.officials add column phone text check (length(phone) between 6 and 30);
do $$ declare v_cols text; begin
  select string_agg(quote_ident(attname), ', ' order by attnum) into v_cols from pg_attribute where attrelid = 'public.officials'::regclass and attnum > 0 and not attisdropped and attname <> 'phone';
  revoke select on public.officials from authenticated;
  execute format('grant select (%s) on public.officials to authenticated', v_cols);
end $$;

create function app.same_name(a text, b text) returns boolean language sql immutable set search_path = '' as $$ select lower(btrim(a)) = lower(btrim(b)) $$;
update public.officials f set phone = (select c.phone from public.org_contacts c where c.org_id = f.org_id and c.phone is not null and (app.same_name(c.name, f.person_name) or c.email = f.email)
  order by app.same_name(c.name, f.person_name) desc, c.created_at limit 1)
where exists (select 1 from public.orgs o where o.id = f.org_id and o.type = 'club');

-- ---------------------------------------------------------------- keeping the two in step
-- The first person with an email becomes the Primary Contact if the club has none. Later changes to someone follow to their contact, and a contact goes with the position.
create function app.official_to_contact() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  if not exists (select 1 from public.orgs where id = old.org_id and type = 'club') and tg_op <> 'INSERT' then return null; end if;
  if tg_op = 'DELETE' or (tg_op = 'UPDATE' and new.to_date is not null and old.to_date is null) then
    delete from public.org_contacts c where c.org_id = old.org_id and not c.is_primary and app.same_name(c.name, old.person_name) and c.position_code is not distinct from old.position_code;
    return null;
  end if;
  if tg_op = 'UPDATE' and (new.person_name, new.email, new.phone) is distinct from (old.person_name, old.email, old.phone) then
    update public.org_contacts c set name = new.person_name, email = coalesce(new.email, c.email), phone = case when coalesce(new.email, c.email) is null then coalesce(new.phone, c.phone) else new.phone end
    where c.org_id = new.org_id and app.same_name(c.name, old.person_name) and (c.name, c.email, c.phone) is distinct from (new.person_name, coalesce(new.email, c.email), new.phone);
  end if;
  if new.email is not null and new.from_date <= app.today() and (new.to_date is null or new.to_date >= app.today())
    and exists (select 1 from public.orgs where id = new.org_id and type = 'club') and not exists (select 1 from public.org_contacts where org_id = new.org_id and is_primary) then
    insert into public.org_contacts (org_id, name, email, phone, position_code) values (new.org_id, new.person_name, new.email, new.phone, new.position_code);
  end if;
  return null;
end $$;
create trigger to_contact after insert or update or delete on public.officials for each row execute function app.official_to_contact();

-- And the other way, for the State's contacts file. A club's own system keeps the names it sends.
create function app.contact_to_official() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  if not exists (select 1 from public.orgs where id = new.org_id and type = 'club') then return null; end if;
  if tg_op = 'INSERT' then
    update public.officials f set phone = new.phone where f.org_id = new.org_id and new.phone is not null and app.same_name(f.person_name, new.name) and f.phone is distinct from new.phone;
  else
    update public.officials f set person_name = case when f.source = 'feed' then f.person_name else left(new.name, 80) end, phone = case when new.phone is not null or f.phone = old.phone then new.phone else f.phone end
    where f.org_id = new.org_id and app.same_name(f.person_name, old.name) and ((f.source <> 'feed' and f.person_name <> left(new.name, 80)) or (new.phone is distinct from f.phone and (new.phone is not null or f.phone = old.phone)));
  end if;
  return null;
end $$;
create trigger to_official after insert or update of name, phone on public.org_contacts for each row execute function app.contact_to_official();

-- ---------------------------------------------------------------- the lists
-- Everyone to contact at one club: its committee and roles today, then anyone else. Who may ask is checked by the functions that use it.
create function app.club_contacts(p_org uuid)
returns table (id uuid, name text, email text, phone text, position_code text, title text, is_primary boolean, on_committee boolean)
language sql stable security definer set search_path = '' as $$
  with f as (select * from public.officials where org_id = p_org and from_date <= app.today() and (to_date is null or to_date >= app.today())),
  -- Main contact is an address that nobody has given a name, so it is whoever on the committee has that address.
  c as (select x.*, f.id as who from public.org_contacts x left join lateral (select f.id from f where app.same_name(x.name, f.person_name) or (x.name = 'Main contact' and x.email = f.email) limit 1) f on true where x.org_id = p_org),
  -- The one line of the Primary Contact, who may hold two positions.
  p as (select f.id from f join c on c.is_primary and (app.same_name(c.name, f.person_name) or (c.name = 'Main contact' and c.email = f.email)) left join public.positions n on n.code = f.position_code
    order by f.position_code is not distinct from c.position_code desc, n.sort nulls last, f.sort, f.id limit 1)
  select f.id, f.person_name, coalesce(f.email, m.email), coalesce(f.phone, m.phone), f.position_code, f.title, f.id in (select id from p), true
  from f left join lateral (select max(c.email) as email, max(c.phone) as phone from c where app.same_name(c.name, f.person_name)) m on true
  union all
  select c.id, c.name, c.email, c.phone, c.position_code, null, c.is_primary, false from c
  where c.who is null or not (c.is_primary or c.position_code is null or exists (select 1 from f where app.same_name(c.name, f.person_name) and f.position_code = c.position_code))
$$;

drop function public.contact_list(uuid);
-- A State's own contacts, then its clubs'. Each club is checked, because ARYA reads a State's own contacts and not its clubs'.
create function public.contact_list(p_org_id uuid)
returns table (id uuid, org_id uuid, org text, name text, email text, phone text, position_code text, title text, is_primary boolean, on_committee boolean)
language sql stable security definer set search_path = '' as $$
  select x.* from (
    select c.id, o.id as org_id, o.name as org, c.name, c.email, c.phone, c.position_code, null::text as title, c.is_primary, false as on_committee
    from public.orgs o join public.org_contacts c on c.org_id = o.id where o.id = p_org_id and o.type <> 'club' and app.can_read_contacts(o.id)
    union all
    select c.id, o.id, o.name, c.name, c.email, c.phone, c.position_code, c.title, c.is_primary, c.on_committee
    from public.orgs o cross join lateral app.club_contacts(o.id) c
    where o.type = 'club' and (o.id = p_org_id or (o.state_id = p_org_id and app.can_read_contacts(p_org_id))) and app.can_read_contacts(o.id)) x
  left join public.positions n on n.code = x.position_code
  order by x.org_id <> p_org_id, x.org, not x.is_primary, n.sort nulls last, x.name
$$;

create or replace function public.committee_list(p_org_id uuid)
returns table (id uuid, org_id uuid, org text, name text, title text, position_code text, email text, phone text, from_date date)
language sql stable security definer set search_path = '' as $$
  select f.id, o.id, o.name, f.person_name, f.title, f.position_code, f.email,
    coalesce(f.phone, (select c.phone from public.org_contacts c where c.org_id = o.id and (c.email = f.email or app.same_name(c.name, f.person_name)) and c.phone is not null order by app.same_name(c.name, f.person_name) desc, c.created_at limit 1)), f.from_date
  from public.orgs p join public.orgs o on o.id = p.id or (p.type = 'state' and o.type = 'club' and o.state_id = p.id) join public.officials f on f.org_id = o.id left join public.positions n on n.code = f.position_code
  where p.id = p_org_id and app.can_read_contacts(p.id) and app.can_read_contacts(o.id) and f.from_date <= app.today() and (f.to_date is null or f.to_date >= app.today()) order by o.id <> p.id, o.name, n.sort nulls last, f.sort, f.person_name
$$;

create or replace function public.club_register(p_state_id uuid)
returns table (club_id uuid, club text, status text, location text, website_url text, contact text, contact_email text, contact_phone text, contacts int, committee int, admins int, members int, boats int)
language plpgsql stable security definer set search_path = '' as $$
begin
  if not (app.has_state_role(p_state_id, array['state_admin','registrar','regatta_officer','viewer']) or app.is_system_admin()) then raise exception 'Your role does not open this list' using errcode = '42501'; end if;
  return query select o.id, o.name, o.status, o.location, o.website_url, c.name, c.email, c.phone,
      (select count(*)::int from app.club_contacts(o.id)),
      (select count(*)::int from public.officials f where f.org_id = o.id and (f.to_date is null or f.to_date >= app.today())),
      (select count(*)::int from public.user_roles r where r.org_id = o.id and r.role = 'club_admin' and (r.ends_at is null or r.ends_at > now())),
      (select count(*)::int from public.memberships m join public.seasons s on s.id = m.season_id where m.club_id = o.id and m.status = 'active' and app.today() between s.start_date and s.end_date),
      (select count(*)::int from public.club_boats b join public.boats k on k.id = b.boat_id where b.club_id = o.id and b.ended_at is null and b.active and k.retired_at is null)
    from public.orgs o left join public.org_contacts c on c.org_id = o.id and c.is_primary and app.can_read_contacts(o.id)
    where o.state_id = p_state_id and o.type = 'club' order by o.name;
end $$;

-- A club chooses its Primary Contact from its committee.
create function public.set_primary_official(p_id uuid) returns void
language plpgsql security definer set search_path = '' as $$
declare f public.officials; v_was uuid; v_id uuid;
begin
  select * into f from public.officials where id = p_id;
  if f.id is null or not app.can_edit_org(f.org_id) or not exists (select 1 from public.orgs where id = f.org_id and type = 'club') then raise exception 'You cannot change this contact' using errcode = '42501'; end if;
  if f.email is null then raise exception 'The Primary Contact needs an email address' using errcode = '22023'; end if;
  if f.to_date < app.today() then raise exception 'This person no longer holds the position' using errcode = '22023'; end if;
  perform 1 from public.orgs where id = f.org_id for update;
  select id into v_was from public.org_contacts where org_id = f.org_id and is_primary;
  select id into v_id from public.org_contacts c where c.org_id = f.org_id and c.email = f.email and app.same_name(c.name, f.person_name) order by c.position_code is not distinct from f.position_code desc, c.created_at limit 1;
  if v_id is null then insert into public.org_contacts (org_id, name, email, phone, position_code) values (f.org_id, f.person_name, f.email, f.phone, f.position_code) returning id into v_id; end if;
  perform public.set_primary_contact(v_id);
  -- Someone who stepped down stayed only because the club needed a Primary Contact.
  delete from public.org_contacts c where c.id = v_was and not c.is_primary and exists (select 1 from public.officials x where x.org_id = c.org_id and app.same_name(x.person_name, c.name) and x.to_date is not null)
    and not exists (select 1 from public.officials x where x.org_id = c.org_id and app.same_name(x.person_name, c.name) and x.to_date is null);
end $$;

revoke execute on function app.same_name(text, text), app.official_to_contact(), app.contact_to_official(), app.club_contacts(uuid), public.contact_list(uuid), public.set_primary_official(uuid) from public, anon, authenticated;
grant execute on function public.contact_list(uuid), public.set_primary_official(uuid) to authenticated;

update public.help_articles set title = 'Keep your committee and roles up to date', body_md = $md$
**Committee and roles** holds who does what in your club, such as the president, the treasurer and the measurer. These people are also the contacts your State has for your club, so you enter each person once.

Press **Add a person** and choose the member. Their name, email and phone number are filled in. Tick every position they hold. Someone who is not a member is typed in. Write your own title if your club uses another word, such as Commodore. Ask people before you add their details.

The **Primary Contact** gets the emails sent to your club. The first person with an email becomes the Primary Contact, and **Make primary** chooses another one.

Your club admins, your membership secretary and the State see the phone numbers. Email addresses and phone numbers are never public. Tick the box to show the name and title on the public site.

A position gives no access to the Portal by itself. If one has a matching role, such as treasurer, press **Give access** beside the name.

When someone steps down, set the **Until** date and add the new person. The history stays.
$md$ where slug = 'contacts-committee';
update public.help_articles set body_md = replace(replace(body_md, '**Contacts**, **Committee and roles**, **Access** and **Notices**', '**Committee and roles**, **Access** and **Notices**'),
  'open **Contacts**, add the right person, and press **Make primary**', 'open **Committee and roles**, add the right person, and press **Make primary**') where body_md like '%**Contacts**%';
