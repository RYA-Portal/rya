-- The condensed Portal look: a new standard lettering, and how a club spaces its Portal screens and draws its icons.
-- The names are the same as in site/assets/theme.js.
alter table public.club_site
  drop constraint club_site_font_check,
  add constraint club_site_font_check check (font in ('kedebideri','saira','atkinson','serif')),
  alter column font set default 'kedebideri',
  add column spacing text not null default 'compact' check (spacing in ('compact','roomy')),
  add column icons text not null default 'filled' check (icons in ('filled','outline'));

-- Clubs on the old standard lettering move to the new one. A club that picked another one keeps it.
-- The published copy changes with the draft, so a club has nothing new to publish.
update public.club_site set
  font = case when font = 'saira' then 'kedebideri' else font end,
  published = case when published is not null then published || jsonb_build_object('spacing', spacing, 'icons', icons,
    'font', case when coalesce(published ->> 'font', 'saira') = 'saira' then 'kedebideri' else published ->> 'font' end) end;

update public.help_articles set title = 'Change how your club''s pages look', body_md =
$md$Open your club in the Portal and choose **Website**.

- **Look and style guide**: pick a theme, a dark or light background, the lettering and your club's two colours. If a shade would make text hard to read, it is adjusted for you. Spacing and icons change your Portal screens only. The style guide beside the settings changes as you choose, and **Your website** shows your public pages.
- **Pages**: pick a home page layout, tick the sections to show, and use **Up** and **Down** to put them in order. You can also turn off the Calendar, Join and About pages.
- **Words** and **Membership**: what your pages say.

**Save draft** keeps your changes private. **Publish changes** puts them on your Portal screens at once, and on your public pages within an hour.

A value in typewriter lettering, such as a count or the time something was sent, comes from the Portal. Nobody typed it, and nobody can change it. This is the same at every club.$md$
where slug = 'club-look' and org_id = (select id from public.orgs where type = 'national');
