-- Wind and weather is one more section a club can put on its home page. It is off until the club ticks it.
-- The forecast itself is made with each site build (scripts/lib/weather.mjs) and is not kept here.
-- The names are the same as in site/assets/theme.js.
alter table public.club_site
  drop constraint club_site_home_sections_check,
  add constraint club_site_home_sections_check check (app.one_of_each(home_sections, '{events,results,membership,weather,about,classes,venue,officials}'));

update public.help_articles set body_md = body_md || $md$

## Show the wind and weather

1. In **Details**, open your venue and fill in its latitude and longitude. The forecast is for that spot.
2. In **Website > Pages**, tick **Wind and weather**, save and publish.

It shows the wind, gusts, rain and temperature during your race days in the next 7 days. When there is no race that week, it shows the next three days from 10 am to 4 pm. It is updated about once an hour.

If your club has its own website, copy the line under **Show the weather on your own website** into your page. You need the latitude and longitude, and nothing else.$md$
where slug = 'club-look' and org_id = (select id from public.orgs where type = 'national');
