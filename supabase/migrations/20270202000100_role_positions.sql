-- How many people a role is for, such as three committee members (John, 2 Jan). The Portal compares it with how many have the role now.
-- It is a number to aim for and not a limit, so the old and the new secretary can both be there while they change over.
-- Design: registers-and-updates.md s13.

alter table public.org_roles add column positions int not null default 1 check (positions between 1 and 99);
grant insert (positions), update (positions) on public.org_roles to authenticated;
comment on column public.org_roles.positions is 'How many people the role is for. It means nothing for the Member role, which every current member has.';

-- A committee starts with three ordinary members. A role off the committee, such as Race officer, has room for everyone who has it today.
update public.org_roles r set positions = greatest(case when r.position_code = 'committee_member' then 3 else 1 end, x.n)
from (select o.id, count(f.id) as n from public.org_roles o left join public.officials f on f.role_id = o.id and f.from_date <= app.today() and (f.to_date is null or f.to_date >= app.today()) group by o.id) x
where x.id = r.id and (r.position_code = 'committee_member' or (not r.is_committee and x.n > 1));

-- As in 20270201000100_org_roles.sql, with the number.
create or replace function app.start_roles(p_org uuid) returns void
language sql security definer set search_path = '' as $$
  insert into public.org_roles (org_id, name, purpose, position_code, is_committee, is_exec, sort, positions)
  select o.id, p.label, p.purpose, p.code, p.kind = 'committee', p.is_exec, p.sort, case when p.code = 'committee_member' then 3 else 1 end from public.orgs o cross join public.positions p
  where o.id = p_org and ((o.type = 'club' and p.code <> 'regatta_officer') or (o.type in ('state','national') and p.code not in ('club_captain','class_captain')))
  on conflict do nothing
$$;

update public.help_articles set body_md = replace(replace(replace(body_md,
  '- **In use**: take the tick away', E'- **Positions** is how many people the role is for, such as 3 for Committee member. **Filled** shows a tick when they are all taken, and 2/3 when one is still open.\n- **In use**: take the tick away'),
  'Press **Add a person** and choose the member. Their name, email and phone number are filled in. Tick every role they have. Someone who is not a member is typed in.', 'Press **Add a person**, or **Fill this role** beside a vacant one, and choose the name from your list of members. Their email and phone number are filled in. Tick every role they have. Only members can be added, so add a new member in **Members** first.'),
  'and a committee role with nobody in it shows as vacant.', 'and a committee role with a position open shows as vacant.') where slug = 'contacts-committee';
