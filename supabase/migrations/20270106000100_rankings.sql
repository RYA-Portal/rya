-- Phase 3, step 8: class rankings of a State and of a club. ARYA works out the National one.
-- Design: class-rankings.md. Only published results and scratch races count, low point, for members only. Every sum is made here.

-- How many results count. 0: no ranking. A class of its own comes before the line for every class, and a club's own before its State's.
create table public.ranking_rules (
  id uuid primary key default gen_random_uuid(),
  org_id uuid not null references public.orgs(id) on delete cascade,
  level text not null check (level in ('state','club')),       -- a State can also hold the rule for clubs that have none
  class_id uuid references public.classes(id),                 -- none: every class
  best_n int not null check (best_n between 0 and 200),        -- State: events besides the State championship. Club: races of the season
  updated_at timestamptz not null default now(),
  unique nulls not distinct (org_id, level, class_id)
);
create trigger touch before update on public.ranking_rules for each row execute function app.touch();

-- A ranking as it was at one time. A new one is kept only when something in it has changed.
create table public.ranking_snapshots (
  id uuid primary key default gen_random_uuid(),
  org_id uuid not null references public.orgs(id) on delete cascade,
  class_id uuid not null references public.classes(id),
  season_id uuid references public.seasons(id),                -- a club's. A State's ranking rolls over 12 months
  source text not null default 'local' check (source in ('local','arya')),
  best_n int not null,
  events jsonb not null,                                       -- what was looked at: app.ranking_events
  hash text not null,
  computed_at timestamptz not null default clock_timestamp()
);
create index ranking_snapshots_last on public.ranking_snapshots (org_id, class_id, season_id, computed_at desc);
create table public.ranking_entries (
  snapshot_id uuid not null references public.ranking_snapshots(id) on delete cascade,
  person_id uuid not null references public.people(id) on delete cascade,
  rank int not null, was int,                                  -- was: the place in the one before
  total numeric not null, sail_no text, club_id uuid references public.orgs(id),
  scores jsonb not null,                                       -- State: [{event, place, counted}]. Club: {raced, best: [..]}
  primary key (snapshot_id, person_id)
);
create index ranking_entries_person on public.ranking_entries (person_id);

-- ---------------------------------------------------------------- who and what counts
-- A member of the State or club on a day. Before there were any member records for that season, everyone the results match is taken as one.
create function app.member_on(p_person uuid, p_org uuid, p_on date) returns boolean
language sql stable security definer set search_path = '' as $$
  select exists (select 1 from public.state_members sm join public.memberships m on m.state_member_id = sm.id and (m.state_id = p_org or m.club_id = p_org) join public.seasons s on s.id = m.season_id
      where sm.person_id = p_person and (m.status = 'active' or (m.status = 'lapsed' and p_on < current_date)) and p_on between s.start_date and app.covered_until(s.id))
    or (p_on < current_date and not exists (select 1 from public.memberships m join public.seasons s on s.id = m.season_id where (m.state_id = p_org or m.club_id = p_org) and m.status in ('active','lapsed') and p_on between s.start_date and s.end_date))
$$;
create function app.ranking_best(p_org uuid, p_class uuid) returns int
language sql stable security definer set search_path = '' as $$
  select case when o.type = 'state' then coalesce((select r.best_n from public.ranking_rules r where r.org_id = o.id and r.level = 'state' and (r.class_id = p_class or r.class_id is null) order by r.class_id nulls last limit 1), 4)
    when o.type = 'club' then coalesce((select r.best_n from public.ranking_rules r where r.org_id in (o.id, o.state_id) and r.level = 'club' and (r.class_id = p_class or r.class_id is null) order by r.org_id = o.id desc, r.class_id nulls last limit 1), 0) else 0 end
  from public.orgs o where o.id = p_org
$$;
-- The events a ranking looks at, and why one does not count. State: the last 12 months, and the State championship until the next one. Club: the season.
create function app.ranking_events(p_org uuid, p_class uuid, p_on date default current_date)
returns table (event_id uuid, set_id uuid, name text, on_date date, start_time time, kind text, entries int, races int, note text)
language sql stable security definer set search_path = '' as $$
  with o as (select g.id, g.type, coalesce(g.state_id, g.id) as state from public.orgs g where g.id = p_org),
  n as (select s.start_date, s.end_date from public.seasons s, o where o.type = 'club' and s.org_id = o.state and p_on between s.start_date and s.end_date),
  e as (
    select v.id, r.id as set_id, v.name, v.end_date, v.start_time, case when o.type = 'club' then 'club' when v.tier = 'state' and v.name ilike '%championship%' then 'champ' else 'other' end as kind,
      (select count(*)::int from public.result_entries x where x.set_id = r.id and x.class_id = p_class) as entries,
      (select count(distinct c.race_no)::int from public.races c where c.set_id = r.id and c.status = 'sailed' and c.counted and (o.type = 'state' or c.type = 'scratch') and exists (select 1 from public.result_entries x where x.set_id = r.id and x.fleet = c.fleet and x.class_id = p_class)) as races,
      exists (select 1 from public.races c where c.set_id = r.id and c.status = 'sailed' and c.type = 'handicap') as handicap
    from o join public.events v on case when o.type = 'club' then v.org_id = o.id and v.tier = 'club' and exists (select 1 from n where v.start_date between n.start_date and n.end_date) else v.state_id = o.id and v.tier in ('state','regional') end
    join public.result_sets r on r.event_id = v.id and r.status = 'published' join public.orgs h on h.id = v.org_id and h.status in ('active','lapsed')
    where v.status <> 'withdrawn' and v.end_date <= p_on),
  k as (select e.*, case when e.kind = 'club' then case when e.races = 0 then 'No scratch races that count' when e.entries < 4 then 'Fewer than 4 boats' end when e.handicap then 'Handicap races' when e.entries < 6 then 'Fewer than 6 boats' when e.races < 4 then 'Fewer than 4 races' end as note from e where e.entries > 0),
  c as (select k.*, case when k.kind = 'champ' and k.note is null then row_number() over (partition by k.kind, k.note order by k.end_date desc, k.id) end as nth from k)
  select c.id, c.set_id, c.name, c.end_date, c.start_time, c.kind, c.entries, c.races, case when c.nth > 1 then 'A later State championship counts' else c.note end from c
  where c.kind = 'club' or c.end_date > p_on - interval '12 months' or c.nth = 1
$$;

-- Each helm's score at each event (State) or in each race (club), and what keeps them out of the ranking.
create function app.ranking_scores(p_org uuid, p_class uuid, p_on date default current_date)
returns table (event_id uuid, race_no int, on_date date, start_time time, kind text, entry_id uuid, person_id uuid, helm text, sail_no text, place numeric, why text)
language sql stable security definer set search_path = '' as $$
  with v as (select * from app.ranking_events(p_org, p_class, p_on) x where x.note is null),
  p as (
    -- The place in the class at the event, as the event scored it.
    select v.event_id, null::int as race_no, v.on_date, v.start_time, v.kind, n.id, rank() over (partition by v.event_id order by case when r.format ->> 'system' = 'low' then n.nett else -n.nett end, n.rank)::numeric as place
    from v join public.result_sets r on r.id = v.set_id join public.result_entries n on n.set_id = v.set_id and n.class_id = p_class and n.rank is not null where v.kind <> 'club'
    union all
    -- The place in the class in each race. Boats of other classes in the race are taken out.
    select v.event_id, q.race_no, v.on_date, v.start_time, v.kind, q.entry_id, q.points / q.weight
    from v join public.result_sets r on r.id = v.set_id cross join lateral app.score_races(v.set_id, r.format || '{"system":"low","drop_after":"","turnout":false}', 'scratch', (select array_agg(n.id) from public.result_entries n where n.set_id = v.set_id and n.class_id = p_class)) q
    left join public.results t on t.race_id = q.race_id and t.entry_id = q.entry_id
    where v.kind = 'club' and q.code is distinct from 'DNC' and not (t.given_points is not null and r.format ->> 'system' = 'high')),   -- points given in another system are not a place
  m as (select n.id, n.person_id, n.helm, n.sail_no, n.boat_id, v.on_date from v join public.result_entries n on n.set_id = v.set_id and n.class_id = p_class)
  select p.event_id, p.race_no, p.on_date, p.start_time, p.kind, m.id, m.person_id, m.helm, m.sail_no, p.place,
    case when m.person_id is null then 'Not matched to a member' when not app.member_on(m.person_id, p_org, p_on) then 'Not a member now' when not app.member_on(m.person_id, p_org, m.on_date) then 'Not a member on the day'
      when p.kind <> 'club' and not exists (select 1 from public.boats b where b.id = m.boat_id and b.hrn is not null) then 'Boat not registered' end
  from p join m on m.id = p.id
$$;

-- The ranking. State: the State championship and the best others. Club: the best races. A missing score is one more than the number of people ranked.
create function app.ranking_lines(p_org uuid, p_class uuid, p_on date default current_date)
returns table (person_id uuid, rank int, total numeric, sail_no text, scores jsonb)
language sql stable security definer set search_path = '' as $$
  with s as (select * from app.ranking_scores(p_org, p_class, p_on) x where x.why is null),
  z as (select app.ranking_best(p_org, p_class) as best, (select count(distinct s.person_id)::int from s) + 1 as dnc),
  a as (select distinct s.event_id, s.race_no, s.kind, s.on_date, s.start_time from s),
  slots as (select exists (select 1 from a where a.kind = 'champ') as champ, least(z.best, (select count(*) from a where a.kind <> 'champ'))::int as others from z),
  g as (  -- everyone at everything. A helm in two fleets has the better score
    select h.person_id, a.event_id, a.race_no, a.kind, a.on_date, a.start_time, min(s.place) as place from (select distinct s.person_id from s) h cross join a
    left join s on s.person_id = h.person_id and s.event_id = a.event_id and s.race_no is not distinct from a.race_no group by h.person_id, a.event_id, a.race_no, a.kind, a.on_date, a.start_time),
  o as (select g.*, coalesce(g.place, z.dnc) as score, row_number() over (partition by g.person_id, g.kind = 'champ' order by g.place nulls last, g.on_date desc, g.start_time desc nulls last, g.race_no desc, g.event_id) as nth from g, z),
  c as (select o.*, o.kind = 'champ' or o.nth <= slots.others as counted from o, slots),
  t as (select c.person_id, sum(c.score) filter (where c.counted) as total, array_agg(c.score order by c.score) filter (where c.counted) as best, array_agg(c.score order by c.on_date desc, c.start_time desc nulls last, c.race_no desc, c.event_id) as last,
      case when bool_or(c.kind = 'club') then jsonb_build_object('raced', count(c.place), 'best', jsonb_agg(c.score order by c.score) filter (where c.counted))
        else jsonb_agg(jsonb_build_object('event', c.event_id, 'place', c.place, 'counted', c.counted) order by c.on_date, c.event_id) end as scores from c group by c.person_id)
  select t.person_id, rank() over (order by t.total, t.best, t.last)::int, t.total, (select s.sail_no from s where s.person_id = t.person_id order by s.on_date desc, s.race_no desc limit 1), t.scores
  from t where t.total is not null
$$;

-- ---------------------------------------------------------------- keeping them
create function app.rank_class(p_org uuid, p_class uuid) returns boolean
language plpgsql security definer set search_path = '' as $$
declare v_last public.ranking_snapshots; v_id uuid; v_season uuid; v_events jsonb; v_best int := app.ranking_best(p_org, p_class); v_hash text; v_lines jsonb; o public.orgs;
begin
  select * into o from public.orgs where id = p_org;
  if o.type = 'club' then
    select id into v_season from public.seasons where org_id = o.state_id and current_date between start_date and end_date;
    if v_season is null then return false; end if;
  end if;
  perform pg_advisory_xact_lock(hashtextextended(p_org::text || p_class::text, 0));
  select * into v_last from public.ranking_snapshots where org_id = p_org and class_id = p_class and season_id is not distinct from v_season and source = 'local' order by computed_at desc limit 1;
  if v_best > 0 then
    select jsonb_agg(to_jsonb(l) order by l.person_id) into v_lines from app.ranking_lines(p_org, p_class) l;
    select jsonb_agg(jsonb_build_object('id', e.event_id, 'name', e.name, 'date', e.on_date, 'kind', e.kind, 'entries', e.entries, 'races', e.races, 'note', e.note) order by e.on_date, e.event_id) into v_events from app.ranking_events(p_org, p_class) e;
  end if;
  if v_last.id is null and v_lines is null then return false; end if;
  v_hash := md5(v_best::text || coalesce(v_events::text, '') || coalesce(v_lines::text, ''));
  if v_hash = v_last.hash then return false; end if;
  insert into public.ranking_snapshots (org_id, class_id, season_id, best_n, events, hash) values (p_org, p_class, v_season, v_best, coalesce(v_events, '[]'), v_hash) returning id into v_id;
  insert into public.ranking_entries (snapshot_id, person_id, rank, was, total, sail_no, club_id, scores)
  select v_id, n.person_id, n.rank, w.rank, n.total, n.sail_no, (select sm.parent_club_id from public.state_members sm where sm.person_id = n.person_id and sm.state_id = coalesce(o.state_id, o.id)), n.scores
  from jsonb_to_recordset(v_lines) n(person_id uuid, rank int, total numeric, sail_no text, scores jsonb) left join public.ranking_entries w on w.snapshot_id = v_last.id and w.person_id = n.person_id;
  return true;
end $$;
-- A State or club: every class it has results in, or has had a ranking in.
create function app.rank_org(p_org uuid) returns int
language sql security definer set search_path = '' as $$
  select count(*) filter (where app.rank_class(p_org, c.id))::int from (
    select distinct n.class_id as id from public.events e join public.result_sets r on r.event_id = e.id and r.status = 'published' join public.result_entries n on n.set_id = r.id
      where n.class_id is not null and ((e.org_id = p_org and e.tier = 'club') or (e.state_id = p_org and e.tier in ('state','regional')))
    union select s.class_id from public.ranking_snapshots s where s.org_id = p_org) c where app.results_open(p_org)
$$;
-- Every hour the ones whose results have changed, and at night all of them, because memberships and the 12 months move too.
create function app.run_rankings(p_all boolean default false) returns int
language plpgsql security definer set search_path = '' as $$
declare r record; v_n int := 0;
begin
  for r in select o.id from public.orgs o where o.type in ('state','club') and o.status in ('active','lapsed') and app.results_open(o.id)
      and (p_all or exists (select 1 from public.result_sets s join public.events e on e.id = s.event_id where s.updated_at > now() - interval '65 minutes' and case when o.type = 'club' then e.org_id = o.id and e.tier = 'club' else e.state_id = o.id and e.tier in ('state','regional') end)) loop
    begin v_n := v_n + app.rank_org(r.id);
    exception when others then perform app.log_fault('error', 'rankings', 'RANKING_FAILED', 'A ranking could not be worked out.', r.id, jsonb_build_object('error', sqlerrm)); end;
  end loop;
  return v_n;
end $$;
select cron.schedule('rya-rankings', '10 * * * *', 'select app.run_rankings()');   -- before the site is built
select cron.schedule('rya-rankings-all', '58 16 * * *', 'select app.run_rankings(true)');   -- after the night's member and results jobs

-- ---------------------------------------------------------------- the Portal
create function public.ranking_list(p_org_id uuid) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare o public.orgs;
begin
  if not app.can_run_series(p_org_id) then raise exception 'You cannot open these rankings' using errcode = '42501'; end if;
  select * into o from public.orgs where id = p_org_id;
  return jsonb_build_object('open', app.results_open(o.id), 'mine', (select coalesce(jsonb_agg(jsonb_build_object('level', r.level, 'class_id', r.class_id, 'best', r.best_n)), '[]') from public.ranking_rules r where r.org_id = o.id),
    'state', (select coalesce(jsonb_agg(jsonb_build_object('class_id', r.class_id, 'best', r.best_n)), '[]') from public.ranking_rules r where o.type = 'club' and r.org_id = o.state_id and r.level = 'club'),
    'rankings', (select coalesce(jsonb_agg(jsonb_build_object('class_id', s.class_id, 'code', k.code, 'at', s.computed_at, 'best', s.best_n, 'people', (select count(*) from public.ranking_entries e where e.snapshot_id = s.id)) order by k.sort), '[]')
      from (select distinct on (x.class_id) x.* from public.ranking_snapshots x left join public.seasons n on n.id = x.season_id where x.org_id = o.id and x.source = 'local' and (n.id is null or current_date between n.start_date and n.end_date) order by x.class_id, x.computed_at desc) s join public.classes k on k.id = s.class_id));
end $$;
-- One ranking as it is now, with the events that do not count and the helms who are left out, and why.
create function public.ranking_sheet(p_org_id uuid, p_class_id uuid) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
begin
  if not app.can_run_series(p_org_id) then raise exception 'You cannot open these rankings' using errcode = '42501'; end if;
  return jsonb_build_object('best', app.ranking_best(p_org_id, p_class_id),
    'events', (select coalesce(jsonb_agg(jsonb_build_object('id', e.event_id, 'name', e.name, 'date', e.on_date, 'kind', e.kind, 'entries', e.entries, 'races', e.races, 'note', e.note) order by e.on_date, e.event_id), '[]') from app.ranking_events(p_org_id, p_class_id) e),
    'lines', (select coalesce(jsonb_agg(jsonb_build_object('rank', l.rank, 'helm', p.given_name || ' ' || p.family_name, 'sail_no', l.sail_no, 'total', l.total, 'scores', l.scores) order by l.rank, p.family_name), '[]') from app.ranking_lines(p_org_id, p_class_id) l join public.people p on p.id = l.person_id where app.ranking_best(p_org_id, p_class_id) > 0),
    'out', (select coalesce(jsonb_agg(jsonb_build_object('helm', x.helm, 'sail_no', x.sail_no, 'why', x.why, 'event', x.event_id, 'name', (select v.name from public.events v where v.id = x.event_id)) order by x.on_date desc, x.helm), '[]')
      from (select distinct s.helm, s.sail_no, s.why, s.event_id, s.on_date from app.ranking_scores(p_org_id, p_class_id) s where s.why is not null) x));
end $$;
-- p_rules: [{class_id, best}], all of them for that level. No class_id: every class.
create function public.save_ranking_rules(p_org_id uuid, p_level text, p_rules jsonb) returns int
language plpgsql security definer set search_path = '' as $$
declare o public.orgs; c record;
begin
  if not app.can_run_series(p_org_id) then raise exception 'You cannot change these rankings' using errcode = '42501'; end if;
  select * into o from public.orgs where id = p_org_id;
  if not (o.type = 'state' and p_level in ('state','club')) and not (o.type = 'club' and p_level = 'club') then raise exception 'There is no such ranking here' using errcode = '22023'; end if;
  if jsonb_typeof(p_rules) is distinct from 'array' or jsonb_array_length(p_rules) > 100 then raise exception 'These rules cannot be read' using errcode = '22023'; end if;
  delete from public.ranking_rules r where r.org_id = o.id and r.level = p_level and not exists (select 1 from jsonb_array_elements(p_rules) x where nullif(x ->> 'class_id', '')::uuid is not distinct from r.class_id);
  insert into public.ranking_rules (org_id, level, class_id, best_n) select o.id, p_level, nullif(x ->> 'class_id', '')::uuid, (x ->> 'best')::int from jsonb_array_elements(p_rules) x
  on conflict (org_id, level, class_id) do update set best_n = excluded.best_n where ranking_rules.best_n <> excluded.best_n;
  -- A State's rule for clubs reaches them at night. There can be many.
  return case when o.type = 'state' and p_level = 'club' then 0 else app.rank_org(o.id) end;
exception
  when check_violation or not_null_violation or invalid_text_representation or numeric_value_out_of_range or foreign_key_violation then raise exception 'Each number is from 0 to 200' using errcode = '22023';
end $$;
create function public.rank_now(p_org_id uuid) returns int
language plpgsql security definer set search_path = '' as $$
begin
  if not app.can_run_series(p_org_id) then raise exception 'You cannot change these rankings' using errcode = '42501'; end if;
  if not app.results_open(p_org_id) then raise exception 'Results are not open in this State yet' using errcode = '22023'; end if;
  return app.rank_org(p_org_id);
end $$;

-- ---------------------------------------------------------------- the public
-- The same rule for names as app.shown_names, for someone who is a member and not one line of a result.
create view app.shown_people as
  select p.id as person_id, case when p.anonymised_at is not null or p.public_name_mode = 'hidden' then 'Name withheld'
    when p.public_name_mode = 'full' or (p.public_name_mode is null and p.dob <= current_date - interval '18 years') then p.given_name || ' ' || p.family_name
    else left(p.given_name, 1) || '. ' || p.family_name end as name from public.people p;
revoke all on app.shown_people from public, anon, authenticated;
create view public.rankings_public with (security_barrier) as
  select s.id, s.org_id, o.type as level, k.code as class, n.label as season, s.best_n, s.events, s.computed_at from (
    select distinct on (x.org_id, x.class_id, x.season_id) x.* from public.ranking_snapshots x where x.source = 'local' order by x.org_id, x.class_id, x.season_id, x.computed_at desc) s
  join public.orgs o on o.id = s.org_id and o.status in ('active','lapsed') join public.classes k on k.id = s.class_id left join public.seasons n on n.id = s.season_id
  where exists (select 1 from public.feature_flags f where f.key = 'results' and f.enabled and f.scope_org_id = coalesce(o.state_id, o.id)) and exists (select 1 from public.ranking_entries e where e.snapshot_id = s.id);
create view public.ranking_lines_public with (security_barrier) as
  select e.snapshot_id as ranking_id, e.rank, e.was, w.name, coalesce(c.short_name, c.name) as club, e.sail_no, e.total, e.scores
  from public.ranking_entries e join public.rankings_public r on r.id = e.snapshot_id join app.shown_people w on w.person_id = e.person_id left join public.orgs c on c.id = e.club_id;
revoke all on public.rankings_public, public.ranking_lines_public from anon, authenticated;
grant select on public.rankings_public, public.ranking_lines_public to anon, authenticated, service_role;

-- ---------------------------------------------------------------- access
do $$
declare t text; r record;
begin
  foreach t in array array['ranking_rules','ranking_snapshots','ranking_entries'] loop
    execute format('alter table public.%I enable row level security', t);
    execute format('revoke all on public.%I from anon, authenticated', t);
    execute format('grant all on public.%I to service_role', t);
  end loop;
  for r in select p.oid::regprocedure as f, n.nspname from pg_proc p join pg_namespace n on n.oid = p.pronamespace
      where (n.nspname = 'public' and p.proname in ('ranking_list','ranking_sheet','save_ranking_rules','rank_now')) or (n.nspname = 'app' and p.proname in ('member_on','ranking_best','ranking_events','ranking_scores','ranking_lines','rank_class','rank_org','run_rankings')) loop
    execute format('revoke execute on function %s from public, anon, authenticated', r.f);
    if r.nspname = 'public' then execute format('grant execute on function %s to authenticated', r.f); end if;
  end loop;
end $$;
select app.audit('ranking_rules');

insert into public.help_articles (org_id, slug, audience, category, title, body_md, status, sort)
select id, 'rankings', 'public', 'Results', 'How class rankings work', $md$Rankings show who is sailing best in each class. They use scratch racing only, and only results that are final. The lowest total is first.

**State ranking**

- Your place at the State championship, and your best places at other State and Regional events held in the State in the last 12 months. Usually the best four count.
- A State championship counts until the next one.
- An event counts when at least 6 boats entered and at least 4 races were sailed in the class.

**Club ranking**

- Your best places in the club's scratch races this season. Your club, or your State, says how many races count.

**A missing score** is one more than the number of people in the ranking. **Ties** go to the person with more first places, then second places and so on, then to the better score at the latest event.

**Who is in it:** members of the State or club, now and on the day they sailed. For a State ranking the boat needs to be registered too. If you are missing, ask your club to check that the results have the right name and sail number.

ARYA works out the National ranking.$md$, 'published', 92 from public.orgs where type = 'national';
