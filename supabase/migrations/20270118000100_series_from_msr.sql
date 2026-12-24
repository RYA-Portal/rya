-- Series standings from results that stay on mySailingResults (John, 24 Dec): the overall standings count a race day wherever its results are.

-- Whether the Portal has any members of a club for a season. Until it does, "Members of this club only" cannot be checked, so it leaves nobody out. Rankings do the same.
create function app.members_known(p_club uuid, p_season uuid) returns boolean
language sql stable security definer set search_path = '' as $$
  select exists (select 1 from public.memberships m where m.club_id = p_club and m.season_id = p_season and m.status in ('active','lapsed'))
$$;
create or replace function app.not_eligible(p_series uuid, p_entry uuid) returns text
language sql stable security definer set search_path = '' as $$
  select case
    when r ? 'class_ids' and not coalesce(r -> 'class_ids' ? e.class_id::text, false) then 'Another class'
    when r ? 'members_only' and app.members_known(s.org_id, s.season_id) and not exists (select 1 from public.memberships m join public.state_members sm on sm.id = m.state_member_id where sm.person_id = e.person_id and m.club_id = s.org_id and m.season_id = s.season_id and m.status = 'active') then 'Not a member of the club this season'
    when r ? 'junior' and not coalesce(p.dob > v.start_date - interval '18 years', false) then 'Not under 18'
    when r ? 'registered' and not exists (select 1 from public.boats b where b.id = e.boat_id and b.hrn is not null) then 'Boat not registered'
    when r ? 'sails' and not exists (select 1 from regexp_split_to_table(r ->> 'sails', '[,\s]+') x where upper(x) = upper(e.sail_no) or (x ~ '^\d{1,8}-\d{1,8}$' and e.sail_no ~ '^\d{1,8}$' and e.sail_no::int between split_part(x, '-', 1)::int and split_part(x, '-', 2)::int)) then 'Sail number not in this series'
    when r ? 'helms' and not exists (select 1 from regexp_split_to_table(r ->> 'helms', '\s*\n\s*') x where lower(regexp_replace(btrim(x), '\s+', ' ', 'g')) = lower(regexp_replace(btrim(e.helm), '\s+', ' ', 'g'))) then 'Not on the list for this series' end
  from public.series s cross join lateral (select s.restrictions as r) z join public.result_entries e on e.id = p_entry join public.result_sets t on t.id = e.set_id join public.events v on v.id = t.event_id left join public.people p on p.id = e.person_id
  where s.id = p_series
$$;

-- A race day read from mySailingResults with the name and class of a slot in the calendar belongs to it, also when it was sailed before the slot was made.
create or replace function app.series_days(p_series uuid) returns table (event_id uuid, set_id uuid, races text, n int)
language sql stable security definer set search_path = '' as $$
  select x.id, app.public_set(x.id), x.races, row_number() over (order by x.start_date, x.start_time, x.id)::int from (
    select distinct on (e.id) e.id, e.start_date, e.start_time, coalesce(p.races, 'all') as races
    from public.series s join public.seasons n on n.id = s.season_id
    left join public.club_series c on c.id = s.club_series_id
    join public.events e on ((s.club_series_id = e.series_id or (e.series_id is null and e.source = 'msr' and e.org_id = c.club_id and lower(btrim(e.name)) = lower(btrim(c.name)) and (c.class_id is null or c.class_id = any (e.class_ids)))) and e.start_date between n.start_date and n.end_date) or exists (select 1 from public.series_events p where p.series_id = s.id and p.event_id = e.id)
    left join public.series_events p on p.series_id = s.id and p.event_id = e.id where s.id = p_series and e.status <> 'withdrawn') x
$$;

-- url: where the results of a day are, when they are not in the Portal.
create function app.series_json(p_id uuid) returns jsonb
language sql stable security definer set search_path = '' as $$
  select jsonb_build_object('days', (select coalesce(jsonb_agg(jsonb_build_object('id', e.id, 'name', e.name, 'date', e.start_date, 'status', r.status, 'url', case when r.id is null then e.results_url end, 'picked', exists (select 1 from public.series_events p where p.series_id = s.id and p.event_id = e.id), 'races', d.races) order by d.n), '[]') from app.series_days(s.id) d join public.events e on e.id = d.event_id left join public.result_sets r on r.id = d.set_id),
    'lines', (select coalesce(jsonb_agg(jsonb_build_object('rank', t.rank, 'helm', n.helm, 'sail_no', n.sail_no, 'club', n.club, 'gross', t.gross, 'nett', t.nett, 'sailed', t.sailed, 'qualified', t.qualified, 'days', t.days) order by t.rank nulls last, t.nett, n.helm), '[]') from public.series_standings t join public.result_entries n on n.id = t.entry_id where t.series_id = s.id),
    'members_known', app.members_known(s.org_id, s.season_id),
    'left_out', (select coalesce(jsonb_agg(distinct jsonb_build_object('helm', n.helm, 'why', app.not_eligible(s.id, n.id))), '[]') from app.series_days(s.id) d join public.result_entries n on n.set_id = d.set_id where app.not_eligible(s.id, n.id) is not null)) from public.series s where s.id = p_id
$$;
create or replace function public.series_table(p_id uuid) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare s public.series := (select x from public.series x where x.id = p_id);
begin
  if s.id is null or not (app.can_run_series(s.org_id) or app.can_read_org(s.org_id)) then raise exception 'You cannot open this series' using errcode = '42501'; end if;
  return app.series_json(s.id);
end $$;

-- The standings with race days whose results are on another site. p_days: [{event, entries, races}], as app.write_set takes them.
-- They are entered, scored like any others, and taken out again: the block ends in an error of its own, which undoes all of it. Nothing is kept, and no name is stored or public.
create function public.series_preview(p_id uuid, p_days jsonb) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare s public.series := (select x from public.series x where x.id = p_id); e public.events; x jsonb; v_set uuid; v_out jsonb; v_failed jsonb := '[]';
begin
  if s.id is null or not (app.can_run_series(s.org_id) or app.can_read_org(s.org_id)) then raise exception 'You cannot open this series' using errcode = '42501'; end if;
  if jsonb_typeof(p_days) is distinct from 'array' or jsonb_array_length(p_days) > 60 then raise exception 'These results cannot be read' using errcode = '22023'; end if;
  begin
    for x in select * from jsonb_array_elements(p_days) loop
      select v.* into e from app.series_days(s.id) d join public.events v on v.id = d.event_id where v.id::text = x ->> 'event' and d.set_id is null;
      if e.id is null then continue; end if;
      begin
        -- As svc_msr_results does: the event's name says how the day was sailed.
        v_set := app.save_results(e.id, jsonb_build_object('entries', x -> 'entries', 'races', x -> 'races', 'format_id',
          (select f.id from public.racing_formats f where f.org_id is null and f.name = case when e.name ~* 'handicap' then 'Handicap' when e.name ~* 'hybrid' then 'Hybrid 2-5' when e.name ~* 'pursuit' then 'Pursuit' else 'Scratch' end)), 'msr');
        update public.result_sets set status = 'provisional' where id = v_set;
      exception when sqlstate '22023' then v_failed := v_failed || jsonb_build_object('event', e.id, 'why', sqlerrm);
      end;
    end loop;
    perform app.score_series(s.id);
    v_out := app.series_json(s.id);
    raise exception 'undo' using errcode = 'RY001';
  exception when sqlstate 'RY001' then null;
  end;
  return v_out || jsonb_build_object('failed', v_failed);
end $$;

revoke execute on function app.members_known(uuid, uuid), app.series_json(uuid), public.series_preview(uuid, jsonb) from public, anon, authenticated;
grant execute on function public.series_preview(uuid, jsonb) to authenticated;
