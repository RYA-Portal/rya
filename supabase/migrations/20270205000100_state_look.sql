-- Each State has a colour scheme: on its public pages, on its Portal screens, and at its clubs that have not picked colours of their own (John, 3 Jan).
-- ARYA has one too, for the national pages and its own Portal screens. Admins of a State, or of ARYA, change theirs on the Website screen. site/assets/theme.js turns the two colours into shades that are always readable.
create table public.org_look (
  org_id uuid primary key references public.orgs(id) on delete cascade,
  appearance text not null default 'dark' check (appearance in ('dark','light')),
  font text not null default 'saira' check (font in ('kedebideri','saira','atkinson','serif')),   -- public pages only
  brand_colour text not null default '#0f3550' check (brand_colour ~ '^#[0-9a-fA-F]{6}$'),
  accent_colour text not null default '#5eead4' check (accent_colour ~ '^#[0-9a-fA-F]{6}$'),
  published jsonb,                        -- what the public site and the Portal show
  published_at timestamptz,
  updated_at timestamptz not null default now()
);
create trigger touch before update on public.org_look for each row execute function app.touch();
select app.audit('org_look');

create function app.guard_org_look() returns trigger
language plpgsql set search_path = '' as $$
begin
  if not exists (select 1 from public.orgs where id = new.org_id and type in ('state','national')) then raise exception 'Only a State or ARYA has colours here' using errcode = '42501'; end if;
  if auth.uid() is not null and not app.guarded() then
    if tg_op = 'INSERT' then new.published := null; new.published_at := null;
    else new.published := old.published; new.published_at := old.published_at; end if;
  end if;
  return new;
end $$;
create trigger guard before insert or update on public.org_look for each row execute function app.guard_org_look();
create trigger want_build after update of published on public.org_look for each row when (new.published is distinct from old.published) execute function app.want_site_build();

alter table public.org_look enable row level security;
create policy read on public.org_look for select to authenticated using (app.can_read_org(org_id));
create policy add on public.org_look for insert to authenticated with check (app.can_edit_org(org_id));
create policy edit on public.org_look for update to authenticated using (app.can_edit_org(org_id)) with check (app.can_edit_org(org_id));
grant select, insert, update on public.org_look to authenticated;
grant all on public.org_look to service_role;

create function public.publish_org_look(p_org_id uuid) returns timestamptz
language plpgsql security definer set search_path = '' as $$
declare v_at timestamptz;
begin
  if not app.can_edit_org(p_org_id) then raise exception 'You cannot publish these colours' using errcode = '42501'; end if;
  perform app.allow_guarded(true);
  update public.org_look s set published_at = now(),
    published = jsonb_build_object('appearance', s.appearance, 'font', s.font, 'brand_colour', s.brand_colour, 'accent_colour', s.accent_colour)
  where org_id = p_org_id returning published_at into v_at;
  perform app.allow_guarded(false);
  if v_at is null then raise exception 'Save the colours first' using errcode = '22023'; end if;
  return v_at;
end $$;
revoke execute on function public.publish_org_look(uuid), app.guard_org_look() from public, anon;
grant execute on function public.publish_org_look(uuid) to authenticated, service_role;

create view public.org_looks_public with (security_barrier) as
  select w.org_id, o.type, w.published, w.published_at from public.org_look w join public.orgs o on o.id = w.org_id
  where w.published is not null and o.status = 'active' and (o.type = 'national' or (o.type = 'state' and o.on_site));
revoke all on public.org_looks_public from public, anon, authenticated;
grant select on public.org_looks_public to anon, authenticated;
grant select on public.org_looks_public to service_role;

-- The start: green and gold for ARYA, and each State's traditional colours. The banner comes first, then the buttons.
insert into public.org_look (org_id, brand_colour, accent_colour) select id, '#00843d', '#ffcd00' from public.orgs where type = 'national';
insert into public.org_look (org_id, brand_colour, accent_colour)
select o.id, x.brand, x.accent from public.orgs o join (values
  ('NSW','#7cc4ec','#14275a'),   -- sky blue, navy
  ('QLD','#73182c','#f5b82e'),   -- maroon, gold
  ('SA', '#c8102e','#ffc72c'),   -- red, gold
  ('TAS','#004b36','#f4e58a'),   -- bottle green, primrose
  ('VIC','#12225a','#d5dbe6'),   -- navy, silver
  ('WA', '#1c1c1c','#ffd100')    -- black, gold
) x(code, brand, accent) on x.code = o.region_code where o.type = 'state';
update public.org_look s set published_at = now(), published = jsonb_build_object('appearance', s.appearance, 'font', s.font, 'brand_colour', s.brand_colour, 'accent_colour', s.accent_colour);

-- A club takes its State's two colours until it picks its own. A club that has changed either colour has picked.
alter table public.club_site add column state_colours boolean not null default true;
comment on column public.club_site.state_colours is 'The club shows its State''s two colours in place of brand_colour and accent_colour.';
update public.club_site set
  state_colours = lower(brand_colour) = '#0f3550' and lower(accent_colour) = '#5eead4',
  published = case when published is not null then published || jsonb_build_object('state_colours',
    lower(coalesce(published ->> 'brand_colour', '#0f3550')) = '#0f3550' and lower(coalesce(published ->> 'accent_colour', '#5eead4')) = '#5eead4') end;

update public.help_articles set body_md = replace(body_md, 'If a shade would make text hard to read, it is adjusted for you.',
  'Until you pick your own, your club has your State''s colours: take the tick off **Use our State''s colours** to choose. If a shade would make text hard to read, it is adjusted for you.')
where slug = 'club-look' and org_id = (select id from public.orgs where type = 'national');
insert into public.help_articles (org_id, slug, audience, category, title, body_md, status, sort)
select id, 'state-look', 'state_admin', 'State pages', 'Change your State''s colours',
$md$Open your State in the Portal and choose **Website**. Pick two colours, a dark or light background, and the lettering of your public pages. The style guide and the preview change as you choose. If a shade would make text hard to read, it is adjusted for you.

**Save draft** keeps your changes private. **Publish changes** puts them on your State's Portal screens at once, and on your public pages in a few minutes.

Clubs that have not picked colours of their own get your two colours too, on their pages and their Portal screens. A club that has picked its own keeps them. ARYA changes the colours of the national pages and its own Portal screens in the same way.$md$, 'published', 76
from public.orgs where type = 'national';
