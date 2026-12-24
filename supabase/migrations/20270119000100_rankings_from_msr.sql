-- Club rankings from results that stay on mySailingResults, as series standings do (John, 25 Dec).

-- Enters days read from another site, for a block that is undone. p_events: the ones that may be. Final after three days, as when they are copied. Returns those that could not be read.
create function app.enter_days(p_days jsonb, p_events uuid[]) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare e public.events; x jsonb; v_set uuid; v_failed jsonb := '[]';
begin
  for x in select * from jsonb_array_elements(p_days) loop
    select v.* into e from public.events v where v.id = any (p_events) and v.id::text = x ->> 'event';
    if e.id is null then continue; end if;
    begin
      -- As svc_msr_results does: the event's name says how the day was sailed.
      v_set := app.save_results(e.id, jsonb_build_object('entries', x -> 'entries', 'races', x -> 'races', 'format_id',
        (select f.id from public.racing_formats f where f.org_id is null and f.name = case when e.name ~* 'handicap' then 'Handicap' when e.name ~* 'hybrid' then 'Hybrid 2-5' when e.name ~* 'pursuit' then 'Pursuit' else 'Scratch' end)), 'msr');
      update public.result_sets set status = case when e.end_date <= current_date - 3 then 'published' else 'provisional' end where id = v_set;
    exception when sqlstate '22023' then v_failed := v_failed || jsonb_build_object('event', e.id, 'why', sqlerrm);
    end;
  end loop;
  return v_failed;
end $$;
create or replace function public.series_preview(p_id uuid, p_days jsonb) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare s public.series := (select x from public.series x where x.id = p_id); v_out jsonb; v_failed jsonb;
begin
  if s.id is null or not (app.can_run_series(s.org_id) or app.can_read_org(s.org_id)) then raise exception 'You cannot open this series' using errcode = '42501'; end if;
  if jsonb_typeof(p_days) is distinct from 'array' or jsonb_array_length(p_days) > 60 then raise exception 'These results cannot be read' using errcode = '22023'; end if;
  begin
    v_failed := app.enter_days(p_days, array(select d.event_id from app.series_days(s.id) d where d.set_id is null));
    perform app.score_series(s.id);
    v_out := app.series_json(s.id);
    raise exception 'undo' using errcode = 'RY001';
  exception when sqlstate 'RY001' then null;
  end;
  return v_out || jsonb_build_object('failed', v_failed);
end $$;

-- A club's race days this season in a class it ranks, whose results are only on mySailingResults.
create function app.ranking_away(p_org uuid, p_class uuid) returns jsonb
language sql stable security definer set search_path = '' as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', e.id, 'date', e.start_date, 'url', e.results_url) order by e.start_date, e.id), '[]')
  from public.orgs o join public.seasons n on n.org_id = o.state_id and current_date between n.start_date and n.end_date join public.events e on e.org_id = o.id and e.tier = 'club' and e.start_date between n.start_date and n.end_date
  where o.id = p_org and o.type = 'club' and app.ranking_best(o.id, p_class) > 0 and p_class = any (e.class_ids) and e.status <> 'withdrawn' and e.end_date <= current_date
    and e.results_url ~ '^https://mysailingresults\.com/results/[0-9]+$' and app.public_set(e.id) is null
$$;
create or replace function public.ranking_list(p_org_id uuid) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare o public.orgs;
begin
  if not app.can_run_series(p_org_id) then raise exception 'You cannot open these rankings' using errcode = '42501'; end if;
  select * into o from public.orgs where id = p_org_id;
  return jsonb_build_object('open', app.results_open(o.id), 'mine', (select coalesce(jsonb_agg(jsonb_build_object('level', r.level, 'class_id', r.class_id, 'best', r.best_n)), '[]') from public.ranking_rules r where r.org_id = o.id),
    'state', (select coalesce(jsonb_agg(jsonb_build_object('class_id', r.class_id, 'best', r.best_n)), '[]') from public.ranking_rules r where o.type = 'club' and r.org_id = o.state_id and r.level = 'club'),
    'sails', (select coalesce(jsonb_agg(c.class_id), '[]') from public.org_classes c where c.org_id = o.id),
    'rankings', (select coalesce(jsonb_agg(jsonb_build_object('class_id', k.id, 'code', k.code, 'at', s.computed_at, 'best', b.best, 'people', n.people, 'away', app.ranking_away(o.id, k.id),
        'lines', (select coalesce(jsonb_agg(jsonb_build_object('rank', l.rank, 'helm', l.helm, 'sail_no', l.sail_no, 'total', l.total) order by l.rank, l.family_name), '[]')
          from (select e.rank, p.given_name || ' ' || p.family_name as helm, p.family_name, e.sail_no, e.total from public.ranking_entries e join public.people p on p.id = e.person_id where e.snapshot_id = s.id order by e.rank, p.family_name limit 10) l)) order by k.sort, k.code), '[]')
      from public.classes k cross join lateral (select app.ranking_best(o.id, k.id) as best) b
      left join lateral (select x.id, x.computed_at from public.ranking_snapshots x left join public.seasons y on y.id = x.season_id where x.org_id = o.id and x.class_id = k.id and x.source = 'local' and (y.id is null or current_date between y.start_date and y.end_date) order by x.computed_at desc limit 1) s on true
      cross join lateral (select count(*) as people from public.ranking_entries e where e.snapshot_id = s.id) n
      where k.active and b.best > 0 and (n.people > 0 or (o.type = 'club' and exists (select 1 from public.org_classes c where c.org_id = o.id and c.class_id = k.id)))));
end $$;
-- One ranking as it is now, with the events that do not count and the helms who are left out, and why.
create or replace function public.ranking_sheet(p_org_id uuid, p_class_id uuid) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
begin
  if not app.can_run_series(p_org_id) then raise exception 'You cannot open these rankings' using errcode = '42501'; end if;
  return jsonb_build_object('best', app.ranking_best(p_org_id, p_class_id), 'away', app.ranking_away(p_org_id, p_class_id),
    'events', (select coalesce(jsonb_agg(jsonb_build_object('id', e.event_id, 'name', e.name, 'date', e.on_date, 'kind', e.kind, 'entries', e.entries, 'races', e.races, 'note', e.note) order by e.on_date, e.event_id), '[]') from app.ranking_events(p_org_id, p_class_id) e),
    'lines', (select coalesce(jsonb_agg(jsonb_build_object('rank', l.rank, 'helm', p.given_name || ' ' || p.family_name, 'sail_no', l.sail_no, 'total', l.total, 'scores', l.scores) order by l.rank, p.family_name), '[]') from app.ranking_lines(p_org_id, p_class_id) l join public.people p on p.id = l.person_id where app.ranking_best(p_org_id, p_class_id) > 0),
    'out', (select coalesce(jsonb_agg(jsonb_build_object('helm', x.helm, 'sail_no', x.sail_no, 'why', x.why, 'event', x.event_id, 'name', (select v.name from public.events v where v.id = x.event_id)) order by x.on_date desc, x.helm), '[]')
      from (select distinct s.helm, s.sail_no, s.why, s.event_id, s.on_date from app.ranking_scores(p_org_id, p_class_id) s where s.why is not null) x));
end $$;

-- The ranking of a class with race days whose results are on another site. p_days: as for series_preview. All of it is undone, and nothing is kept.
-- A ranking is of people, so while the club has no members in the Portal for the season, each helm is made a member for the sum.
create function public.ranking_preview(p_org_id uuid, p_class_id uuid, p_days jsonb) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare o public.orgs; n public.seasons; r record; v_person uuid; v_known boolean; v_out jsonb; v_failed jsonb;
begin
  if not app.can_run_series(p_org_id) then raise exception 'You cannot open these rankings' using errcode = '42501'; end if;
  select * into o from public.orgs where id = p_org_id;
  select * into n from public.seasons where org_id = o.state_id and current_date between start_date and end_date;
  if o.type <> 'club' or n.id is null or jsonb_typeof(p_days) is distinct from 'array' or jsonb_array_length(p_days) > 60 then raise exception 'These results cannot be read' using errcode = '22023'; end if;
  v_known := app.members_known(o.id, n.id);
  begin
    v_failed := app.enter_days(p_days, array(select (x ->> 'id')::uuid from jsonb_array_elements(app.ranking_away(o.id, p_class_id)) x));
    if not v_known then
      for r in select t.helm_key, t.person_id, min(btrim(t.helm)) as helm from public.result_entries t join public.result_sets s on s.id = t.set_id join public.events e on e.id = s.event_id
          where e.org_id = o.id and e.start_date between n.start_date and n.end_date and s.status = 'published' and t.class_id = p_class_id and not t.is_guest group by t.helm_key, t.person_id loop
        v_person := r.person_id;
        if v_person is null then
          insert into public.people (given_name, family_name) values (left(coalesce(nullif(regexp_replace(r.helm, '\s*\S+$', ''), ''), r.helm), 80), left(substring(r.helm from '\S+$'), 80)) returning id into v_person;
          update public.result_entries t set person_id = v_person from public.result_sets s, public.events e where s.id = t.set_id and e.id = s.event_id and e.org_id = o.id and t.helm_key = r.helm_key and t.person_id is null;
        end if;
        insert into public.state_members (person_id, state_id, parent_club_id) values (v_person, o.state_id, o.id) on conflict do nothing;
        insert into public.memberships (state_member_id, club_id, season_id, state_id, status) select m.id, o.id, n.id, o.state_id, 'active' from public.state_members m where m.person_id = v_person and m.state_id = o.state_id;
      end loop;
    end if;
    v_out := public.ranking_sheet(o.id, p_class_id);
    raise exception 'undo' using errcode = 'RY001';
  exception when sqlstate 'RY001' then null;
  end;
  return v_out || jsonb_build_object('failed', v_failed, 'members_known', v_known);
end $$;

revoke execute on function app.enter_days(jsonb, uuid[]), app.ranking_away(uuid, uuid), public.ranking_preview(uuid, uuid, jsonb) from public, anon, authenticated;
grant execute on function public.ranking_preview(uuid, uuid, jsonb) to authenticated;
