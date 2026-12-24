-- Club rankings by points for each round (John, 25 Dec): 100 x (boats - place + 1) / boats, and the best rounds count. A round is a race day.
-- The State ranking keeps its places: the State championship and the best others, lowest total first.

alter table public.ranking_rules add column weighted boolean not null default false, add column dnf_last boolean not null default false;
comment on column public.ranking_rules.weighted is 'Club: a round is worth the square root of its boats / the boats in the largest round';
comment on column public.ranking_rules.dnf_last is 'Club: a helm who came and finished no race has the points for last place, not 0';
alter table public.ranking_snapshots add column weighted boolean not null default false, add column dnf_last boolean not null default false;
-- The numbers so far counted races. Now they count rounds: the best 8 of a season of about 10.
update public.ranking_rules set best_n = 8 where level = 'club' and best_n > 0;

-- One of the two choices, from the same line as the number: app.ranking_best.
create function app.ranking_option(p_org uuid, p_class uuid, p_what text) returns boolean
language sql stable security definer set search_path = '' as $$
  select coalesce((select case p_what when 'weighted' then r.weighted when 'dnf_last' then r.dnf_last end from public.orgs o join public.ranking_rules r on r.org_id in (o.id, o.state_id) and r.level = 'club' and (r.class_id = p_class or r.class_id is null)
    where o.id = p_org and o.type = 'club' order by r.org_id = o.id desc, r.class_id nulls last limit 1), false)
$$;

-- Each helm's score at each event (State) or in each round (club), and what keeps them out of the ranking.
drop function app.ranking_scores(uuid, uuid, date);
create function app.ranking_scores(p_org uuid, p_class uuid, p_on date default current_date)
returns table (event_id uuid, on_date date, start_time time, kind text, entry_id uuid, person_id uuid, helm text, sail_no text, place numeric, field int, points numeric, why text)
language sql stable security definer set search_path = '' as $$
  with v as (select * from app.ranking_events(p_org, p_class, p_on) x where x.note is null),
  d as (  -- a club's round: the scratch races of the day, scored the day's own way. Boats of other classes are taken out
    select v.event_id, q.fleet, q.entry_id, sum(q.cost) filter (where not q.dropped) as cost, array_agg(q.cost order by q.cost) filter (where not q.dropped) as best, array_agg(q.cost order by q.race_no desc) as last,
      bool_or(q.pos is not null or c.rule = 'given') as finished, bool_or(coalesce(c.raced, true)) as came
    from v join public.result_sets r on r.id = v.set_id cross join lateral app.score_races(v.set_id, r.format, 'scratch', (select array_agg(n.id) from public.result_entries n where n.set_id = v.set_id and n.class_id = p_class)) q
    left join public.scoring_codes c on c.code = q.code where v.kind = 'club' group by v.event_id, q.fleet, q.entry_id),
  f as (  -- a tie shares the places: two in second place are both 2.5
    select d.*, count(*) over w as field, case when d.finished then rank() over (w order by d.finished desc, d.cost, d.best, d.last) + (count(*) over (partition by d.event_id, d.fleet, d.finished, d.cost, d.best, d.last) - 1) / 2.0 end as place
    from d where d.came window w as (partition by d.event_id, d.fleet)),
  p as (
    -- The place in the class at the event, as the event scored it.
    select v.event_id, n.id, rank() over (partition by v.event_id order by case when r.format ->> 'system' = 'low' then n.nett else -n.nett end, n.rank)::numeric as place, null::int as field, null::numeric as points
    from v join public.result_sets r on r.id = v.set_id join public.result_entries n on n.set_id = v.set_id and n.class_id = p_class and n.rank is not null where v.kind <> 'club'
    union all
    select f.event_id, f.entry_id, f.place, f.field::int, round((case when f.place is not null then 100 * (f.field - f.place + 1) / f.field when app.ranking_option(p_org, p_class, 'dnf_last') then 100.0 / f.field else 0 end
      * case when app.ranking_option(p_org, p_class, 'weighted') then sqrt(f.field::numeric / max(f.field) over ()) else 1 end)::numeric, 1) from f)
  select p.event_id, v.on_date, v.start_time, v.kind, n.id, n.person_id, n.helm, n.sail_no, p.place, p.field, p.points,
    case when n.person_id is null then 'Not matched to a member' when not app.member_on(n.person_id, p_org, p_on) then 'Not a member now' when not app.member_on(n.person_id, p_org, v.on_date) then 'Not a member on the day'
      when v.kind <> 'club' and not exists (select 1 from public.boats b where b.id = n.boat_id and b.hrn is not null) then 'Boat not registered' end
  from p join v on v.event_id = p.event_id join public.result_entries n on n.id = p.id
$$;
revoke execute on function app.ranking_option(uuid, uuid, text), app.ranking_scores(uuid, uuid, date) from public, anon, authenticated;

-- The ranking. State: the State championship and the best others, where a missing score is one more than the number of people ranked, and the lowest total is first.
-- Club: the best rounds, where a missed one is 0, and the highest total is first.
create or replace function app.ranking_lines(p_org uuid, p_class uuid, p_on date default current_date)
returns table (person_id uuid, rank int, total numeric, sail_no text, scores jsonb)
language sql stable security definer set search_path = '' as $$
  with s as (select x.*, case when x.kind = 'club' then -x.points else x.place end as cost from app.ranking_scores(p_org, p_class, p_on) x where x.why is null),
  z as (select app.ranking_best(p_org, p_class) as best, (select count(distinct s.person_id)::int from s) + 1 as dnc),
  a as (select distinct s.event_id, s.kind, s.on_date, s.start_time from s),
  slots as (select least(z.best, (select count(*) from a where a.kind <> 'champ'))::int as others from z),
  g as (  -- everyone at everything. A helm in two fleets has the better score
    select distinct on (h.person_id, a.event_id) h.person_id, a.*, s.place, s.field, s.points, coalesce(s.cost, case when a.kind = 'club' then 0 else z.dnc end) as cost
    from (select distinct s.person_id from s) h cross join a cross join z left join s on s.person_id = h.person_id and s.event_id = a.event_id order by h.person_id, a.event_id, s.cost),
  o as (select g.*, row_number() over (partition by g.person_id, g.kind = 'champ' order by g.cost, g.place nulls last, g.field desc nulls last, g.on_date desc, g.start_time desc nulls last, g.event_id) as nth from g),
  c as (select o.*, o.kind = 'champ' or o.nth <= slots.others as counted from o, slots),
  t as (select c.person_id, sum(c.cost) filter (where c.counted) as cost, array_agg(case when c.kind = 'club' then coalesce(floor(c.place), 100000) else c.cost end order by case when c.kind = 'club' then coalesce(floor(c.place), 100000) else c.cost end) filter (where c.counted) as best, array_agg(c.cost order by c.on_date desc, c.start_time desc nulls last, c.event_id) as last, bool_or(c.kind = 'club') as club,
      jsonb_agg(jsonb_strip_nulls(jsonb_build_object('field', c.field, 'points', trim_scale(c.points))) || jsonb_build_object('event', c.event_id, 'place', trim_scale(c.place), 'counted', c.counted) order by c.on_date, c.start_time nulls first, c.event_id) as scores from c group by c.person_id)
  select t.person_id, rank() over (order by t.cost, t.best, t.last)::int, case when t.club then -t.cost else t.cost end, (select s.sail_no from s where s.person_id = t.person_id order by s.on_date desc limit 1), t.scores
  from t where t.cost is not null
$$;

create or replace function app.rank_class(p_org uuid, p_class uuid) returns boolean
language plpgsql security definer set search_path = '' as $$
declare v_last public.ranking_snapshots; v_id uuid; v_season uuid; v_events jsonb; v_best int := app.ranking_best(p_org, p_class); v_hash text; v_lines jsonb; v_weighted boolean := app.ranking_option(p_org, p_class, 'weighted'); v_dnf boolean := app.ranking_option(p_org, p_class, 'dnf_last'); o public.orgs;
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
  v_hash := md5(v_best::text || v_weighted::text || v_dnf::text || coalesce(v_events::text, '') || coalesce(v_lines::text, ''));
  if v_hash = v_last.hash then return false; end if;
  insert into public.ranking_snapshots (org_id, class_id, season_id, best_n, weighted, dnf_last, events, hash) values (p_org, p_class, v_season, v_best, v_weighted, v_dnf, coalesce(v_events, '[]'), v_hash) returning id into v_id;
  insert into public.ranking_entries (snapshot_id, person_id, rank, was, total, sail_no, club_id, scores)
  select v_id, n.person_id, n.rank, w.rank, n.total, n.sail_no, (select sm.parent_club_id from public.state_members sm where sm.person_id = n.person_id and sm.state_id = coalesce(o.state_id, o.id)), n.scores
  from jsonb_to_recordset(v_lines) n(person_id uuid, rank int, total numeric, sail_no text, scores jsonb) left join public.ranking_entries w on w.snapshot_id = v_last.id and w.person_id = n.person_id;
  return true;
end $$;

create or replace function public.save_ranking_rules(p_org_id uuid, p_level text, p_rules jsonb) returns int
language plpgsql security definer set search_path = '' as $$
declare o public.orgs; c record;
begin
  if not app.can_run_series(p_org_id) then raise exception 'You cannot change these rankings' using errcode = '42501'; end if;
  select * into o from public.orgs where id = p_org_id;
  if not (o.type = 'state' and p_level in ('state','club')) and not (o.type = 'club' and p_level = 'club') then raise exception 'There is no such ranking here' using errcode = '22023'; end if;
  if jsonb_typeof(p_rules) is distinct from 'array' or jsonb_array_length(p_rules) > 100 then raise exception 'These rules cannot be read' using errcode = '22023'; end if;
  select k.name into c from jsonb_array_elements(p_rules) x join public.classes k on k.id = nullif(x ->> 'class_id', '')::uuid where not k.ranked limit 1;
  if found then raise exception '% has no ranking', c.name using errcode = '22023'; end if;
  delete from public.ranking_rules r where r.org_id = o.id and r.level = p_level and not exists (select 1 from jsonb_array_elements(p_rules) x where nullif(x ->> 'class_id', '')::uuid is not distinct from r.class_id);
  insert into public.ranking_rules (org_id, level, class_id, best_n, weighted, dnf_last) select o.id, p_level, nullif(x ->> 'class_id', '')::uuid, (x ->> 'best')::int,
    p_level = 'club' and coalesce((x ->> 'weighted')::boolean, false), p_level = 'club' and coalesce((x ->> 'dnf_last')::boolean, false) from jsonb_array_elements(p_rules) x
  on conflict (org_id, level, class_id) do update set best_n = excluded.best_n, weighted = excluded.weighted, dnf_last = excluded.dnf_last
    where (ranking_rules.best_n, ranking_rules.weighted, ranking_rules.dnf_last) <> (excluded.best_n, excluded.weighted, excluded.dnf_last);
  -- A State's rule for clubs reaches them at night. There can be many.
  return case when o.type = 'state' and p_level = 'club' then 0 else app.rank_org(o.id) end;
exception
  when check_violation or not_null_violation or invalid_text_representation or numeric_value_out_of_range or foreign_key_violation then raise exception 'Each number is from 0 to 200' using errcode = '22023';
end $$;

create or replace function public.ranking_list(p_org_id uuid) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare o public.orgs;
begin
  if not app.can_run_series(p_org_id) then raise exception 'You cannot open these rankings' using errcode = '42501'; end if;
  select * into o from public.orgs where id = p_org_id;
  return jsonb_build_object('open', app.results_open(o.id), 'mine', (select coalesce(jsonb_agg(jsonb_build_object('level', r.level, 'class_id', r.class_id, 'best', r.best_n, 'weighted', r.weighted, 'dnf_last', r.dnf_last)), '[]') from public.ranking_rules r where r.org_id = o.id),
    'state', (select coalesce(jsonb_agg(jsonb_build_object('class_id', r.class_id, 'best', r.best_n, 'weighted', r.weighted, 'dnf_last', r.dnf_last)), '[]') from public.ranking_rules r where o.type = 'club' and r.org_id = o.state_id and r.level = 'club'),
    'sails', (select coalesce(jsonb_agg(c.class_id), '[]') from public.org_classes c where c.org_id = o.id),
    'rankings', (select coalesce(jsonb_agg(jsonb_build_object('class_id', k.id, 'code', k.code, 'at', s.computed_at, 'best', b.best, 'people', n.people, 'away', app.ranking_away(o.id, k.id),
        'lines', (select coalesce(jsonb_agg(jsonb_build_object('rank', l.rank, 'helm', l.helm, 'sail_no', l.sail_no, 'total', l.total) order by l.rank, l.family_name), '[]')
          from (select e.rank, p.given_name || ' ' || p.family_name as helm, p.family_name, e.sail_no, e.total from public.ranking_entries e join public.people p on p.id = e.person_id where e.snapshot_id = s.id order by e.rank, p.family_name limit 10) l)) order by k.sort, k.code), '[]')
      from public.classes k cross join lateral (select app.ranking_best(o.id, k.id) as best) b
      left join lateral (select x.id, x.computed_at from public.ranking_snapshots x left join public.seasons y on y.id = x.season_id where x.org_id = o.id and x.class_id = k.id and x.source = 'local' and (y.id is null or current_date between y.start_date and y.end_date) order by x.computed_at desc limit 1) s on true
      cross join lateral (select count(*) as people from public.ranking_entries e where e.snapshot_id = s.id) n
      where k.active and b.best > 0 and (n.people > 0 or (o.type = 'club' and exists (select 1 from public.org_classes c where c.org_id = o.id and c.class_id = k.id)))));
end $$;

create or replace function public.ranking_sheet(p_org_id uuid, p_class_id uuid) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
begin
  if not app.can_run_series(p_org_id) then raise exception 'You cannot open these rankings' using errcode = '42501'; end if;
  return jsonb_build_object('best', app.ranking_best(p_org_id, p_class_id), 'weighted', app.ranking_option(p_org_id, p_class_id, 'weighted'), 'dnf_last', app.ranking_option(p_org_id, p_class_id, 'dnf_last'), 'away', app.ranking_away(p_org_id, p_class_id),
    'events', (select coalesce(jsonb_agg(jsonb_build_object('id', e.event_id, 'name', e.name, 'date', e.on_date, 'kind', e.kind, 'entries', e.entries, 'races', e.races, 'note', e.note) order by e.on_date, e.event_id), '[]') from app.ranking_events(p_org_id, p_class_id) e),
    'lines', (select coalesce(jsonb_agg(jsonb_build_object('rank', l.rank, 'helm', p.given_name || ' ' || p.family_name, 'sail_no', l.sail_no, 'total', l.total, 'scores', l.scores) order by l.rank, p.family_name), '[]') from app.ranking_lines(p_org_id, p_class_id) l join public.people p on p.id = l.person_id where app.ranking_best(p_org_id, p_class_id) > 0),
    'out', (select coalesce(jsonb_agg(jsonb_build_object('helm', x.helm, 'sail_no', x.sail_no, 'why', x.why, 'event', x.event_id, 'name', (select v.name from public.events v where v.id = x.event_id)) order by x.on_date desc, x.helm), '[]')
      from (select distinct s.helm, s.sail_no, s.why, s.event_id, s.on_date from app.ranking_scores(p_org_id, p_class_id) s where s.why is not null) x));
end $$;

create or replace view public.rankings_public with (security_barrier) as
  select s.id, s.org_id, o.type as level, k.code as class, n.label as season, s.best_n, s.events, s.computed_at, s.weighted, s.dnf_last from (
    select distinct on (x.org_id, x.class_id, x.season_id) x.* from public.ranking_snapshots x where x.source = 'local' order by x.org_id, x.class_id, x.season_id, x.computed_at desc) s
  join public.orgs o on o.id = s.org_id and o.status in ('active','lapsed') join public.classes k on k.id = s.class_id left join public.seasons n on n.id = s.season_id
  where exists (select 1 from public.feature_flags f where f.key = 'results' and f.enabled and f.scope_org_id = coalesce(o.state_id, o.id)) and exists (select 1 from public.ranking_entries e where e.snapshot_id = s.id);

update public.help_articles set body_md = replace(replace(replace(replace(body_md, 'only results that are final. The lowest total is first.', 'only results that are final.'),
    'Usually the best four count.', 'Usually the best four count. The lowest total is first, and a missing score is one more than the number of people in the ranking.'),
    '- Your best places in the club''s scratch races this season. Your club, or your State, says how many races count.', '- Each round, which is a race day, gives points for your place and the number of boats: 100 x (boats - place + 1) / boats. First is always 100. Last of 5 is 20, and last of 20 is 5.
- Your best rounds of the season are added up, and the highest total is first. Your club, or your State, says how many rounds count. A missed round is 0.
- A tie in a round shares the points. If you come and finish no race you have 0, or the points for last place if your club says so.
- A club can make big rounds worth more.'),
    E'**A missing score** is one more than the number of people in the ranking. **Ties**', '**Ties**')
  where slug = 'rankings' and body_md not like '%which is a race day%';
