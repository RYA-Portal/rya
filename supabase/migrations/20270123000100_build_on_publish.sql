-- A club that publishes its website, or changes a venue, sees it on the public site in a few minutes, not at the next hourly build.
-- Asking only leaves a mark. A job looks for the mark each minute, so ten changes in a row make one build, not ten.
alter table app.site_build alter column request_id drop not null, add column wanted_at timestamptz;

create function app.want_site_build() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  insert into app.site_build (asked_at, wanted_at) values ('-infinity', clock_timestamp())
  on conflict (only_row) do update set wanted_at = excluded.wanted_at;
  return null;
end $$;
revoke execute on function app.want_site_build() from public, anon, authenticated;
create trigger want_build after update of published on public.club_site for each row when (new.published is distinct from old.published) execute function app.want_site_build();
create trigger want_build after insert or update on public.venues for each row execute function app.want_site_build();

-- Two builds are at least two minutes apart. A mark left during a build is newer than the build, so it gets one of its own.
create function app.site_build_due() returns boolean
language sql stable security definer set search_path = '' as $$
  select coalesce((select wanted_at > asked_at and asked_at < now() - interval '2 minutes' from app.site_build), false)
$$;
revoke execute on function app.site_build_due() from public, anon, authenticated;
select cron.schedule('rya-site-build-wanted', '* * * * *', 'select app.run_site_build() where app.site_build_due()');

update public.help_articles set body_md = replace(body_md,
  '**Save draft** keeps your changes private. **Publish changes** puts them on your Portal screens at once, and on your public pages within an hour.',
  '**Save draft** keeps your changes private. **Publish changes** saves what is on the screen and publishes it: on your Portal screens at once, and on your public pages in a few minutes. The line under the heading says when the live site has it.')
where slug = 'club-look' and org_id = (select id from public.orgs where type = 'national');
