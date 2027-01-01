-- Local development data. `supabase db reset` loads it after the migrations; it is never run on a hosted project.
-- Clubs and events: public listings copied from https://radiosailing.org.au on 22 December 2026.
-- The SMMC season uses the example pattern in design/state-calendar.md, so its dates are not real.
-- The hosted project got the clubs and events on 22 December 2026, without that season.

insert into public.orgs (type, name, short_name, slug, state_id, parent_id, status, source, time_zone, location, website_url)
select 'club', c.name, c.short, app.slugify(c.short), s.id, s.id, 'active', 'import', s.time_zone, c.location, c.website from (values
  ('Ballina RYC', 'BRYC', 'Prospect Lake, East Ballina', null),
  ('Brisbane Waters RYS', 'BWRYS', 'Wamberal Lagoon, Remembrance Drive, Wamberal', 'https://bwrys.weebly.com/'),
  ('Carss Park RSC', 'CPRSC', 'Carss Park', null),
  ('Dobroyd RC Laser Club', 'DAC', 'Rodd Point, Sydney', null),
  ('Forster Tuncurry RSC', 'FTRSC', 'Tuncurry', null),
  ('Horizons MYC', 'HMYC', 'Madden Park, Medowie', null),
  ('Illawarra RYC', 'IRYC', 'Illawarra Yacht Club', null),
  ('Kogarah Bay RYC', 'KBRYC', 'Kogarah Bay', null),
  ('Koonawarra Bay SC', 'KBSC', 'Kanahooka Point, Dapto', null),
  ('Lake Macquarie RYC', 'LMRYC', 'Lake Macquarie', null),
  ('Lake Macquarie West RSC', 'LMWRSC', 'Wangi RSL Jetty, Wangi Wangi', null),
  ('Lake Macquarie YC Wind Warriors', 'LMYCWW', 'Lake Macquarie Yacht Club, Ada Street, Belmont', null),
  ('Newcastle CYC', 'NCYC', 'Newcastle', null),
  ('Newcastle RYS', 'NRYS', 'Carrington', null),
  ('Northern Mariners', 'NMRS', 'Mount Penang Gardens, Kariong', null),
  ('Northlakes RSC', 'NRSC', 'Northlakes', null),
  ('Port Hunter SSC', 'PHSSC', 'Stockton', null),
  ('Royal Prince Alfred YC', 'RPAYC', 'Newport, Sydney', null),
  ('Royal Sydney YS', 'RSYS', 'Kirribilli', null),
  ('Southern Cross MYC', 'SCMYC', 'Walka Water Works, 55 Scobie Lane, Oakhampton', 'https://www.scmycinc.org.au/'),
  ('Sydney Maritime Modellers Club', 'SMMC', 'Norwest Lake, Solent Circuit, Bella Vista', null),
  ('Twin Towns RYC', 'TTRYC', 'Banora Point', null),
  ('Weekend Warriors RYC', 'WWRYC', 'Rowland Reserve, Bayview', 'https://rcyachts.net/clubs/weekend-warriors-radio-yacht-club/'),
  ('Wollongong MYC', 'WMYC', 'Wollongong', null),
  ('Workers Hubertus MBC', 'WHMBC', 'Luddenham', null)
) c(name, short, location, website), public.orgs s where s.type = 'state' and s.region_code = 'NSW';

insert into public.schedules (org_id, season_id, name, status, published_at) select o.id, n.id, 'NSW calendar 2026-27', 'published', now() from public.orgs o join public.seasons n on n.org_id = o.id where o.region_code = 'NSW' and o.type = 'state';
insert into public.schedules (org_id, season_id, name, status, published_at) select o.id, n.id, 'ARYA calendar 2026-27', 'published', now() from public.orgs o join public.seasons n on n.org_id = o.id where o.type = 'national';

insert into public.events (org_id, state_id, schedule_id, name, start_date, end_date, venue_text, class_ids, tier, status, arya_ref, source_url, source)
select o.id, o.state_id, (select s.id from public.schedules s join public.seasons n on n.id = s.season_id where s.org_id = o.id and e.start_date::date between n.start_date and n.end_date),
  e.name, e.start_date::date, e.end_date::date, e.venue, array[k.id], e.tier, 'sanctioned', 'msr:' || e.ref, 'https://radiosailing.org.au/events/' || e.ref, 'import' from (values
  ('NSW', '2027 NSW 10R GP1 The Ian Hayden Trophy', '2027-01-23', '2027-01-24', 'Kogarah Bay Sailing Club, NSW', '10R', 'regional', '22065'),
  ('NSW', '2027 NSW IOM GP1', '2027-02-06', '2027-02-06', 'Grahamstown Dam Aquatic Centre, NSW', 'IOM', 'regional', '22067'),
  ('ARYA', '2027 International One Metre Class Australian Championship', '2027-02-17', '2027-02-21', 'Eagleby, QLD', 'IOM', 'national', '21782'),
  ('ARYA', '2027 International A Class Australian Championship', '2027-03-08', '2027-03-09', 'Tiranna Way, West Lakes, SA', 'A', 'national', '22257'),
  ('NSW', '2027 NSW DF65 TT Round 1', '2027-03-11', '2027-03-11', 'Rowland Reserve, Bayview, NSW', 'DF65', 'regional', '22077'),
  ('ARYA', '2027 International Ten Rater Class Australian Championship', '2027-03-12', '2027-03-15', 'Yarrawonga Yacht Club, VIC', '10R', 'national', '21789'),
  ('ARYA', '2027 International Marblehead Class Australian Championship', '2027-03-16', '2027-03-19', 'Yarrawonga Yacht Club, VIC', 'RM', 'national', '21790'),
  ('NSW', '2027 NSW IOM GP2 Susan McAnna Memorial Trophy', '2027-03-21', '2027-03-22', 'Kogarah Bay Sailing Club, NSW', 'IOM', 'regional', '22079'),
  ('ARYA', '2027 DF65 Australian Championship', '2027-04-11', '2027-04-14', 'Montrose Bay, TAS', 'DF65', 'national', '21581'),
  ('ARYA', '2027 DF95 Australian Championship', '2027-04-15', '2027-04-18', 'Montrose Bay, TAS', 'DF95', 'national', '21582'),
  ('NSW', '2027 NSW IOM GP3', '2027-04-17', '2027-04-18', 'Illawara Yacht Club, NSW', 'IOM', 'regional', '22083'),
  ('NSW', '2027 NSW DF95 TT Rd 1', '2027-04-21', '2027-04-21', 'Luddenham, NSW', 'DF95', 'regional', '22084'),
  ('ARYA', '2027 RC Laser National Championships', '2027-05-01', '2027-05-02', 'Portland Yacht Club, VIC', 'RCL', 'national', '22222'),
  ('NSW', '2027 NSW M Marblehead State Championship', '2027-05-01', '2027-05-02', 'Edwards Park, Booragul, Lake Macquarie, NSW', 'RM', 'state', '22088'),
  ('NSW', '2027 NSW DF65 TT Rd 2', '2027-06-04', '2027-06-04', 'Edwards Park, Booragul, Lake Macquarie, NSW', 'DF65', 'regional', '22096'),
  ('NSW', '2027 NSW 10R GP2 Tyson Family Trophy', '2027-07-03', '2027-07-04', 'Grahamstown Dam Aquatic Centre, NSW', '10R', 'regional', '22101'),
  ('NSW', '2027 NSW DF95 TT Rd 2', '2027-07-07', '2027-07-07', 'Port Hunter 16ft SSC, NSW', 'DF95', 'regional', '22104'),
  ('NSW', '2027 NSW M Marblehead GP Rd1', '2027-07-17', '2027-07-18', 'Illawara Yacht Club, NSW', 'RM', 'regional', '22107'),
  ('NSW', '2027 NSW DF65 TT Rd 3', '2027-08-01', '2027-08-01', 'Royal Sydney Yacht Squadron, NSW', 'DF65', 'regional', '22111'),
  ('NSW', '2027 NSW DF95 TT Rd 3', '2027-08-08', '2027-08-08', 'Wangi RSL Jetty, Wangi Wangi, NSW', 'DF95', 'regional', '22116'),
  ('NSW', '2027 NSW IOM GP Rd4', '2027-08-15', '2027-08-15', 'Norwest Lake, Solent Circuit, Bella Vista, NSW', 'IOM', 'regional', '22117'),
  ('NSW', '2027 NSW DF95 State Championship', '2027-09-18', '2027-09-18', 'Grahamstown Dam Aquatic Centre, NSW', 'DF95', 'state', '22127'),
  ('NSW', '2027 NSW 10R GP3 The Ben Lexen Trophy', '2027-09-26', '2027-09-27', 'Mount Penang Gardens, Kariong, NSW', '10R', 'regional', '22132'),
  ('NSW', '2027 NSW DF65 State Championship', '2027-10-16', '2027-10-17', 'Royal Sydney Yacht Squadron, NSW', 'DF65', 'state', '22138'),
  ('NSW', '2027 NSW A Class State Championship', '2027-10-30', '2027-10-30', 'Kogarah Bay Sailing Club, NSW', 'A', 'state', '22140'),
  ('NSW', '2027 NSW Ten Rater State Championship', '2027-11-13', '2027-11-14', 'Edwards Park, Booragul, Lake Macquarie, NSW', '10R', 'state', '22144'),
  ('NSW', '2027 NSW IOM State Championship', '2027-11-20', '2027-11-21', 'Kogarah Bay Sailing Club, NSW', 'IOM', 'state', '22146')
) e(host, name, start_date, end_date, venue, class, tier, ref)
join public.orgs o on o.short_name = e.host and o.type in ('national','state') join public.classes k on k.code = e.class;

do $$
declare v_smmc uuid := (select id from public.orgs where type = 'club' and slug = 'smmc');
  v_venue uuid; v_pattern uuid; v_season uuid := (select n.id from public.seasons n join public.orgs o on o.id = n.org_id where o.region_code = 'NSW' and o.type = 'state');
begin
  insert into public.org_classes select v_smmc, id from public.classes where code in ('DF65','DF95','IOM','SOL');
  insert into public.club_msr_config (club_id, msr_club_id) values (v_smmc, 54);
  insert into public.venues (org_id, name, address, lat, lng, waterway) values (v_smmc, 'Norwest Lake', 'Solent Circuit, Bella Vista', null, null, 'Norwest Lake') returning id into v_venue;
  insert into public.club_schedules (club_id, name, weekday, week_of_month, months, time_slots, venue_id, show_on_state)
  values (v_smmc, 'Saturday club racing', 6, '{1,2,3,4,5}', '{7,8,9,10,11,2,3,4,5}', '[{"start":"11:00","end":"13:00"},{"start":"14:00","end":"16:00"}]', v_venue, true) returning id into v_pattern;
  insert into public.club_series (club_id, schedule_id, name, class_id, scoring, week_of_month, slot_start)
  select v_smmc, v_pattern, x.name, k.id, x.scoring, x.weeks::int[], x.slot::time
  from (values ('DF65 Scratch Series','DF65','scratch','{1}','14:00'), ('DF65 Handicap Series','DF65','handicap','{3}','14:00'), ('IOM Scratch Series','IOM','scratch','{2}','11:00')) x(name, class, scoring, weeks, slot)
  join public.classes k on k.code = x.class;
  perform set_config('request.jwt.claims', '{}', true);
  perform app.roll_season(v_pattern, v_season, '{}');
  insert into public.club_site (club_id, mode, logo_url, hero_url, eyebrow, headline, intro, about_md)
  values (v_smmc, 'full', '/assets/clubs/smmc-logo.png', null, 'Established 1998 · Norwest', 'Season 26/27', 'Radio controlled sailing, competitive yet social.',
    'Sydney Maritime Modellers Club races radio controlled yachts on Norwest Lake in Bella Vista.');
  update public.club_site s set published = to_jsonb(s) - 'published' - 'published_at' - 'updated_at' - 'club_id', published_at = now() where club_id = v_smmc;
  -- SMMC works in the Portal already, so it keeps every part. A new club starts with registers and email only.
  insert into public.org_modules (org_id, module) select v_smmc, m from unnest(array['racing','results','fees','website']) m;
end $$;
