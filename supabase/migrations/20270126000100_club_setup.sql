-- Registers, step 2: a State loads its clubs' contacts from one file, invites each club's first admin, and a club has a set-up list.
-- A new club starts with registers and email only. The State switches on racing, results, fees and the website for it.
-- Design: registers-and-updates.md s6.

-- ---------------------------------------------------------------- the short menu
create table public.org_modules (
  org_id uuid not null references public.orgs(id) on delete cascade,
  module text not null check (module in ('racing','results','fees','website')),
  created_at timestamptz not null default now(),
  primary key (org_id, module)
);
select app.audit('org_modules');
alter table public.org_modules enable row level security;
create policy read on public.org_modules for select to authenticated using (app.can_read_org(org_id));
revoke all on public.org_modules from anon, authenticated;
grant select on public.org_modules to authenticated;
grant all on public.org_modules to service_role;
-- A club that already works in the Portal keeps what it has: it has an admin, a website or events.
insert into public.org_modules (org_id, module)
select o.id, m from public.orgs o cross join unnest(array['racing','results','fees','website']) m
where o.type = 'club' and (exists (select 1 from public.user_roles r where r.org_id = o.id and r.role = 'club_admin')
  or exists (select 1 from public.club_site s where s.club_id = o.id) or exists (select 1 from public.events e where e.org_id = o.id));

-- The State's admin chooses which parts a club sees. This hides screens and changes no access rule.
create function public.set_club_modules(p_club_id uuid, p_modules text[]) returns void
language plpgsql security definer set search_path = '' as $$
declare v_state uuid := (select state_id from public.orgs where id = p_club_id and type = 'club');
begin
  if v_state is null or not (app.has_state_role(v_state, array['state_admin']) or app.is_system_admin()) then raise exception 'Your role cannot change this' using errcode = '42501'; end if;
  if exists (select 1 from unnest(p_modules) m where m not in ('racing','results','fees','website')) then raise exception 'Unknown part' using errcode = '22023'; end if;
  delete from public.org_modules where org_id = p_club_id and module <> all (coalesce(p_modules, '{}'));
  insert into public.org_modules (org_id, module) select p_club_id, m from unnest(coalesce(p_modules, '{}')) m on conflict do nothing;
end $$;

-- ---------------------------------------------------------------- the State's contacts file
-- Checks each row first, and saves only when asked. A contact is matched by its email, so a second upload changes nothing that is the same.
create function public.import_contacts(p_state_id uuid, p_rows jsonb, p_save boolean) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare r jsonb; v_out jsonb := '[]'; v_club uuid; v_n int; v_name text; v_email text; v_phone text; v_for text; c public.org_contacts; v_status text; v_why text;
begin
  if not exists (select 1 from public.orgs where id = p_state_id and type = 'state') or not (app.has_state_role(p_state_id, array['state_admin']) or app.is_system_admin()) then
    raise exception 'Your role cannot upload contacts here' using errcode = '42501'; end if;
  if jsonb_typeof(p_rows) is distinct from 'array' or jsonb_array_length(p_rows) not between 1 and 300 then raise exception 'A file has 1 to 300 rows. Split a longer one' using errcode = '22023'; end if;
  if p_save and not app.within_rate('contact_upload:' || auth.uid(), 30, 3600) then raise exception 'Too many uploads. Try again in an hour' using errcode = '22023'; end if;
  for r in select * from jsonb_array_elements(p_rows) loop
    v_status := null; v_why := null; c := null; v_club := null;
    v_name := nullif(btrim(r ->> 'name'), ''); v_email := nullif(lower(btrim(r ->> 'email')), ''); v_phone := nullif(btrim(r ->> 'phone'), ''); v_for := coalesce(nullif(lower(btrim(r ->> 'purpose')), ''), 'general');
    select count(*), min(o.id::text)::uuid into v_n, v_club from public.orgs o where o.type = 'club' and o.state_id = p_state_id
      and lower(btrim(r ->> 'club')) in (lower(o.name), lower(coalesce(o.short_name, '')), o.slug);
    if v_n = 0 then v_why := 'No club with this name in this State';
    elsif v_n > 1 then v_why := 'More than one club has this name. Use the short name';
    elsif v_name is null or length(v_name) not between 2 and 120 then v_why := 'The name must be 2 to 120 letters';
    elsif v_email is null and v_phone is null then v_why := 'Add an email or a phone number';
    elsif v_email is not null and v_email !~ '^[^@\s]+@[^@\s]+\.[^@\s]+$' then v_why := 'The email address is not complete';
    elsif v_phone is not null and length(v_phone) not between 6 and 30 then v_why := 'The phone number is not right';
    elsif v_for not in ('general','membership','racing','money','safety') then v_why := 'For must be general, membership, racing, money or safety'; end if;
    if v_why is not null then v_status := 'rejected';
    else
      select * into c from public.org_contacts where org_id = v_club and (email = v_email or (v_email is null and email is null and lower(name) = lower(v_name))) limit 1;
      if c.id is null then v_status := 'created';
      elsif c.name = v_name and c.phone is not distinct from coalesce(v_phone, c.phone) and c.purpose = v_for then v_status := 'unchanged';
      else v_status := 'updated'; end if;
      if p_save and v_status = 'created' then insert into public.org_contacts (org_id, name, email, phone, purpose) values (v_club, v_name, v_email, v_phone, v_for);
      elsif p_save and v_status = 'updated' then update public.org_contacts set name = v_name, phone = coalesce(v_phone, phone), purpose = v_for where id = c.id; end if;
    end if;
    v_out := v_out || jsonb_build_object('line', r -> 'line', 'club', (select name from public.orgs where id = v_club), 'name', v_name, 'status', v_status, 'reason', v_why);
  end loop;
  return jsonb_build_object('rows', v_out);
end $$;

-- ---------------------------------------------------------------- the first club admins
-- Invites the Primary Contact of each club with no admin yet. The role is given when they sign in with that address.
create function public.invite_first_admins(p_state_id uuid, p_club_ids uuid[]) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare k record; v_invited int := 0; v_skipped jsonb := '[]'; v_email text;
begin
  if not (app.has_state_role(p_state_id, array['state_admin']) or app.is_system_admin()) then raise exception 'Your role cannot invite club admins' using errcode = '42501'; end if;
  if coalesce(array_length(p_club_ids, 1), 0) not between 1 and 100 then raise exception 'Choose 1 to 100 clubs' using errcode = '22023'; end if;
  for k in select o.id, o.name, o.status from public.orgs o where o.type = 'club' and o.state_id = p_state_id and o.id = any (p_club_ids) order by o.name loop
    select email into v_email from public.org_contacts where org_id = k.id and is_primary;
    if k.status not in ('active','lapsed') then v_skipped := v_skipped || jsonb_build_object('club', k.name, 'reason', 'The club is not active');
    elsif exists (select 1 from public.user_roles x where x.org_id = k.id and x.role = 'club_admin' and (x.ends_at is null or x.ends_at > now())) then v_skipped := v_skipped || jsonb_build_object('club', k.name, 'reason', 'The club has an admin already');
    elsif v_email is null then v_skipped := v_skipped || jsonb_build_object('club', k.name, 'reason', 'There is no Primary Contact with an email');
    else perform public.grant_role(v_email, k.id, 'club_admin'); v_invited := v_invited + 1; end if;
  end loop;
  return jsonb_build_object('invited', v_invited, 'skipped', v_skipped);
end $$;

-- ---------------------------------------------------------------- the club's set-up list
create function public.club_setup(p_club_id uuid) returns table (step text, done boolean, detail text, sort int)
language plpgsql stable security definer set search_path = '' as $$
declare o public.orgs; v_open boolean;
begin
  select * into o from public.orgs where id = p_club_id and type = 'club';
  if o.id is null or not app.can_edit_org(p_club_id) then raise exception 'Your role cannot see this' using errcode = '42501'; end if;
  v_open := app.flag('members', o.state_id);
  return query select * from (values
    ('details', o.location is not null, 'Where you sail', 10),
    ('contact', exists (select 1 from public.org_contacts c where c.org_id = p_club_id and c.is_primary), 'A Primary Contact', 20),
    ('committee', (select count(distinct f.position_code) = 3 from public.officials f where f.org_id = p_club_id and f.position_code in ('president','secretary','treasurer') and f.from_date <= app.today() and (f.to_date is null or f.to_date >= app.today())), 'President, secretary and treasurer', 30),
    ('admins', (select count(*) >= 2 from public.user_roles r where r.org_id = p_club_id and r.role = 'club_admin' and (r.ends_at is null or r.ends_at > now())), 'A second club admin', 40)) x(step, done, detail, sort)
  union all select 'members', exists (select 1 from public.memberships m where m.club_id = p_club_id), 'Your members', 50 where v_open
  union all select 'boats', exists (select 1 from public.club_boats b where b.club_id = p_club_id and b.ended_at is null), 'Your boats', 60 where v_open
  order by 4;
end $$;

revoke execute on function public.set_club_modules(uuid, text[]), public.import_contacts(uuid, jsonb, boolean), public.invite_first_admins(uuid, uuid[]), public.club_setup(uuid) from public, anon, authenticated;
grant execute on function public.set_club_modules(uuid, text[]), public.import_contacts(uuid, jsonb, boolean), public.invite_first_admins(uuid, uuid[]), public.club_setup(uuid) to authenticated;

insert into public.help_articles (org_id, slug, audience, category, title, body_md, status, sort)
select id, 'club-setup', 'club_admin', 'Getting started', 'Set up your club', $md$
A new club starts with registers and email: **Contacts**, **Committee and roles**, **Access** and **Notices**. Your State switches on racing, results, fees and the website when you are ready for them, and you can ask it to.

The **Set up** list on Home shows what is left: where you sail, a Primary Contact, a president, secretary and treasurer, and a second club admin. Each step opens the screen where you do it.

Your State may already have your contacts. If your Primary Contact is right, nothing is needed. If it is not, open **Contacts**, add the right person, and press **Make primary**.

Keep at least two club admins, so the club is never locked out. Give the second one access under **Access**.
$md$, 'published', 10 from public.orgs where type = 'national';
