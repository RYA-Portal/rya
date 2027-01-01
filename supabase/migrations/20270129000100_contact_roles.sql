-- What a contact is for is now their role in the club, such as President or Race officer, from the same list as the committee (John, 2 Jan).
-- It replaces general, membership, racing, money and safety. Someone with two roles has a contact for each.
-- Design: registers-and-updates.md s2.

insert into public.positions (code, label, kind, suggested_access, sort) values ('club_captain', 'Club captain', 'committee', null, 25);
-- Written out again with the club captain.
create or replace function app.position_for(p_title text) returns text
language sql immutable set search_path = '' as $$
  select case
    when t ~ '^(vice|deputy|rear)[ -]*(president|commodore)$' then 'vice_president'
    when t in ('president','commodore') then 'president' when t in ('club captain','captain') then 'club_captain'
    when t ~ '^((club|honorary|hon\.?|general) )?secretary$' then 'secretary'
    when t ~ '^((club|honorary|hon\.?) )?treasurer$' then 'treasurer'
    when t ~ '^(general )?committee( member)?$' then 'committee_member'
    when t in ('membership officer','membership secretary','registrar') then 'membership_officer'
    when t = 'race officer' then 'race_officer' when t = 'results officer' then 'results_officer' when t = 'measurer' then 'measurer' when t = 'safety officer' then 'safety_officer'
    when t in ('member protection officer','member protection information officer') then 'member_protection' when t in ('website editor','webmaster') then 'website_editor' when t = 'class captain' then 'class_captain' when t = 'coach' then 'coach' end
  from (select regexp_replace(lower(btrim(p_title)), '\s+', ' ', 'g') as t) x
$$;
update public.officials set position_code = 'club_captain' where app.position_for(title) = 'club_captain';

-- Empty for an address that nobody has given a role yet.
alter table public.org_contacts add column position_code text references public.positions(code);
create index org_contacts_position on public.org_contacts (position_code);
-- Each contact takes the role they have on the committee list. For someone with two, the one that fits what the contact was for.
update public.org_contacts c set position_code = (
  select f.position_code from public.officials f join public.positions n on n.code = f.position_code
  where f.org_id = c.org_id and lower(btrim(f.person_name)) = lower(btrim(c.name)) and (f.to_date is null or f.to_date >= app.today())
  order by f.position_code is distinct from (case c.purpose when 'racing' then 'race_officer' when 'money' then 'treasurer' when 'membership' then 'membership_officer' when 'safety' then 'safety_officer' end), n.sort limit 1);

drop function public.contact_list(uuid);
alter table public.org_contacts drop column purpose;
grant insert (position_code), update (position_code) on public.org_contacts to authenticated;
create function public.contact_list(p_org_id uuid)
returns table (id uuid, org_id uuid, org text, name text, email text, phone text, position_code text, is_primary boolean)
language sql stable security definer set search_path = '' as $$
  select c.id, o.id, o.name, c.name, c.email, c.phone, c.position_code, c.is_primary
  from public.orgs p join public.orgs o on o.id = p.id or (p.type = 'state' and o.type = 'club' and o.state_id = p.id) join public.org_contacts c on c.org_id = o.id left join public.positions n on n.code = c.position_code
  where p.id = p_org_id and app.can_read_contacts(p.id) and app.can_read_contacts(o.id) order by o.id <> p.id, o.name, not c.is_primary, n.sort nulls last, c.name
$$;

-- The State's file. A role is written as in the list, or as a title that means the same, such as Commodore.
-- A contact is matched by email and role, so someone with two roles has two rows. A contact with no role yet takes the one in the file, and a row with no role changes no role.
create or replace function public.import_contacts(p_state_id uuid, p_rows jsonb, p_save boolean) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare r jsonb; v_out jsonb := '[]'; v_club uuid; v_n int; v_name text; v_email text; v_phone text; v_for text; v_role text; c public.org_contacts; v_status text; v_why text;
begin
  if not exists (select 1 from public.orgs where id = p_state_id and type = 'state') or not (app.has_state_role(p_state_id, array['state_admin']) or app.is_system_admin()) then
    raise exception 'Your role cannot upload contacts here' using errcode = '42501'; end if;
  if jsonb_typeof(p_rows) is distinct from 'array' or jsonb_array_length(p_rows) not between 1 and 300 then raise exception 'A file has 1 to 300 rows. Split a longer one' using errcode = '22023'; end if;
  if p_save and not app.within_rate('contact_upload:' || auth.uid(), 30, 3600) then raise exception 'Too many uploads. Try again in an hour' using errcode = '22023'; end if;
  for r in select * from jsonb_array_elements(p_rows) loop
    v_status := null; v_why := null; c := null; v_club := null; v_role := null;
    v_name := nullif(btrim(r ->> 'name'), ''); v_email := nullif(lower(btrim(r ->> 'email')), ''); v_phone := nullif(btrim(r ->> 'phone'), ''); v_for := nullif(lower(btrim(r ->> 'role')), '');
    if v_for is not null then v_role := coalesce((select code from public.positions where v_for in (code, lower(label))), app.position_for(v_for)); end if;
    select count(*), min(o.id::text)::uuid into v_n, v_club from public.orgs o where o.type = 'club' and o.state_id = p_state_id
      and lower(btrim(r ->> 'club')) in (lower(o.name), lower(coalesce(o.short_name, '')), o.slug);
    if v_n = 0 then v_why := 'No club with this name in this State';
    elsif v_n > 1 then v_why := 'More than one club has this name. Use the short name';
    elsif v_name is null or length(v_name) not between 2 and 120 then v_why := 'The name must be 2 to 120 letters';
    elsif v_email is null and v_phone is null then v_why := 'Add an email or a phone number';
    elsif v_email is not null and v_email !~ '^[^@\s]+@[^@\s]+\.[^@\s]+$' then v_why := 'The email address is not complete';
    elsif v_phone is not null and length(v_phone) not between 6 and 30 then v_why := 'The phone number is not right';
    elsif v_for is not null and v_role is null then v_why := 'For must be a role in the list, such as President, Secretary, Treasurer or Race officer'; end if;
    if v_why is not null then v_status := 'rejected';
    else
      select * into c from public.org_contacts x where x.org_id = v_club and (x.email = v_email or (v_email is null and x.email is null and lower(x.name) = lower(v_name)))
        and (v_role is null or x.position_code = v_role or x.position_code is null) order by x.position_code is null, x.created_at limit 1;
      if c.id is null then v_status := 'created';
      elsif c.name = v_name and c.phone is not distinct from coalesce(v_phone, c.phone) and c.position_code is not distinct from coalesce(v_role, c.position_code) then v_status := 'unchanged';
      else v_status := 'updated'; end if;
      if p_save and v_status = 'created' then insert into public.org_contacts (org_id, name, email, phone, position_code) values (v_club, v_name, v_email, v_phone, v_role);
      elsif p_save and v_status = 'updated' then update public.org_contacts set name = v_name, phone = coalesce(v_phone, phone), position_code = coalesce(v_role, position_code) where id = c.id; end if;
    end if;
    v_out := v_out || jsonb_build_object('line', r -> 'line', 'club', (select name from public.orgs where id = v_club), 'name', v_name, 'status', v_status, 'reason', v_why);
  end loop;
  return jsonb_build_object('rows', v_out);
end $$;

revoke execute on function public.contact_list(uuid) from public, anon, authenticated;
grant execute on function public.contact_list(uuid) to authenticated;

update public.help_articles set body_md = replace(body_md, 'Ask people before you add their details.', 'Under **For**, choose the role each one has in the club, such as Secretary or Race officer. Someone with two roles has a contact for each. Ask people before you add their details.') where slug = 'contacts-committee';
