-- How a club's public pages and Portal screens look, and what its pages show.
-- The names are the same as in site/assets/theme.js, which turns them into colours that are always readable.
create function app.one_of_each(p text[], p_allowed text[]) returns boolean
language sql immutable set search_path = '' as $$
  select p <@ p_allowed and array_position(p, null) is null and cardinality(p) = (select count(distinct x) from unnest(p) x)
$$;
-- Signed-in users need it because the checks below run as the person who saves.
revoke execute on function app.one_of_each(text[], text[]) from public, anon;
grant execute on function app.one_of_each(text[], text[]) to authenticated, service_role;

alter table public.club_site
  add column theme text not null default 'harbour' check (theme in ('harbour','regatta','clubhouse')),
  add column appearance text not null default 'dark' check (appearance in ('dark','light')),
  add column font text not null default 'saira' check (font in ('saira','atkinson','serif')),
  add column home_sections text[] not null default '{events,results,membership}'
    check (app.one_of_each(home_sections, '{events,results,membership,about,classes,venue,officials}')),
  add column pages text[] not null default '{events,join,about}' check (app.one_of_each(pages, '{events,join,about}')),
  drop constraint club_site_home_layout_check,
  add constraint club_site_home_layout_check check (home_layout in ('a','b','c'));

-- A club that has already published keeps the look it has, with nothing new to publish.
update public.club_site s set published = jsonb_build_object('theme', s.theme, 'appearance', s.appearance, 'font', s.font, 'home_sections', s.home_sections, 'pages', s.pages) || s.published
where s.published is not null;

insert into public.help_articles (org_id, slug, audience, category, title, body_md, status, sort)
select id, 'club-look', 'club_admin', 'Club pages', 'Change how your club''s pages look',
$md$Open your club in the Portal and choose **Website**. The preview at the top changes as you choose.

- **Look**: pick a theme, a dark or light background, the lettering and your club's two colours. If a shade would make text hard to read, it is adjusted for you.
- **Pages and layout**: pick a home page layout, tick the sections to show, and use **Up** and **Down** to put them in order. You can also turn off the Calendar, Join and About pages.

**Save draft** keeps your changes private. **Publish changes** puts them on your Portal screens at once, and on your public pages within an hour.$md$, 'published', 75
from public.orgs where type = 'national';
