-- The classes each person on a club's committee list looks after, and three more classes (John, 2 Jan).
-- Any position can have them. A club chooses from the classes it sails. Only the Portal shows them.
-- Design: registers-and-updates.md s12.

-- None of the three has a row in msr_class_map, so their events stay out of mySailingResults until it gives them a class number.
insert into public.classes (code, name, slug, sort) values ('EC12', 'East Coast 12 Metre', 'ec12', 82), ('WW', 'Wind Warrior', 'wind-warrior', 84), ('1.5M', '1.5 Metre', '1-5-metre', 86);

-- ---------------------------------------------------------------- on each position
-- officials_public names its columns, so this one stays out of it.
alter table public.officials add column class_ids uuid[] not null default '{}';

create function app.check_official_classes() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  new.class_ids := coalesce((select array_agg(k.id order by k.sort) from public.classes k where k.id = any (new.class_ids)), '{}');
  if exists (select 1 from unnest(new.class_ids) c(id) where not exists (select 1 from public.org_classes s where s.org_id = new.org_id and s.class_id = c.id)) then
    raise exception 'Choose from the classes the club sails. Add a class under Details first' using errcode = '22023'; end if;
  return new;
end $$;
create trigger check_classes before insert or update of class_ids, org_id on public.officials for each row execute function app.check_official_classes();

-- A class the club no longer sails comes off its people too.
create function app.drop_official_class() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  update public.officials set class_ids = array_remove(class_ids, old.class_id) where org_id = old.org_id and old.class_id = any (class_ids);
  return null;
end $$;
create trigger off_people after delete on public.org_classes for each row execute function app.drop_official_class();

revoke execute on function app.check_official_classes(), app.drop_official_class() from public, anon, authenticated;
grant select (class_ids) on public.officials to authenticated;

-- ---------------------------------------------------------------- in the State's contacts
drop function public.contact_list(uuid);
-- As in 20270130000100_committee_contacts.sql, with the codes of the classes. Someone who is not on a committee has none.
create function public.contact_list(p_org_id uuid)
returns table (id uuid, org_id uuid, org text, name text, email text, phone text, position_code text, title text, is_primary boolean, on_committee boolean, classes text[])
language sql stable security definer set search_path = '' as $$
  select x.*, coalesce((select array_agg(k.code order by k.sort) from public.officials f join public.classes k on k.id = any (f.class_ids) where x.on_committee and f.id = x.id), '{}') from (
    select c.id, o.id as org_id, o.name as org, c.name, c.email, c.phone, c.position_code, null::text as title, c.is_primary, false as on_committee
    from public.orgs o join public.org_contacts c on c.org_id = o.id where o.id = p_org_id and o.type <> 'club' and app.can_read_contacts(o.id)
    union all
    select c.id, o.id, o.name, c.name, c.email, c.phone, c.position_code, c.title, c.is_primary, c.on_committee
    from public.orgs o cross join lateral app.club_contacts(o.id) c
    where o.type = 'club' and (o.id = p_org_id or (o.state_id = p_org_id and app.can_read_contacts(p_org_id))) and app.can_read_contacts(o.id)) x
  left join public.positions n on n.code = x.position_code
  order by x.org_id <> p_org_id, x.org, not x.is_primary, n.sort nulls last, x.name
$$;
revoke execute on function public.contact_list(uuid) from public, anon, authenticated;
grant execute on function public.contact_list(uuid) to authenticated;

update public.help_articles set body_md = replace(body_md, 'Ask people before you add their details.', 'Under **Classes they look after**, tick any of the classes your club sails. Your State can then find the right person for a class. Only the Portal shows them. Ask people before you add their details.')
where slug = 'contacts-committee';
update public.help_articles set body_md = replace(body_md, 'RCL, SOL or GEN (General, for mixed fleets).', 'RCL, SOL, EC12, WW (Wind Warrior), 1.5M or GEN (General, for mixed fleets).') where body_md like '%RCL, SOL or GEN (General%';
