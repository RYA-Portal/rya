-- Phase 3, step 3: how races are scored.
-- Design: series-scoring.md, approval-results-publish.md, race-result-capture.md.
-- A result set is everything about one event's results: who sailed, the races, and each boat's place or code. A change after it is public is a new set.
-- Scores are always worked out again from the places. Nothing is added up along the way.

-- ---------------------------------------------------------------- codes
create table public.scoring_codes (
  code text primary key check (code ~ '^[A-Z]{3,4}$'),
  name text not null,
  rule text not null check (rule in ('boats','average','given','penalty')),   -- boats: event boats + 1. average: the boat's other races that day. given: points typed in, or the average. penalty: its place, and some more
  keeps_place boolean not null default false,                 -- its place still counts, so the boats behind do not move up
  raced boolean not null default true,                        -- it was in the race, for the smallest fleet
  sailed boolean not null default true,                       -- it counts as a race sailed, for the smallest number of races
  discardable boolean not null default true,
  sort int not null
);
insert into public.scoring_codes (code, name, rule, keeps_place, raced, sailed, discardable, sort) values
  ('DNC','Did not come to the start','boats',false,false,false,true,10), ('DNS','Did not start','boats',false,true,false,true,20), ('OCS','On the course side at the start','boats',false,true,true,true,30),
  ('UFD','Disqualified, U flag','boats',false,true,true,true,40), ('BFD','Disqualified, black flag','boats',false,true,true,true,50), ('NSC','Did not sail the course','boats',false,true,true,true,60),
  ('DNF','Did not finish','boats',false,true,true,true,70), ('RET','Retired','boats',false,true,true,true,80), ('DSQ','Disqualified','boats',false,true,true,true,90),
  ('DNE','Disqualified, cannot be dropped','boats',false,true,true,false,100), ('DGM','Disqualified for gross misconduct','boats',false,true,true,false,110),
  ('ZFP','20% penalty','penalty',true,true,true,true,120), ('SCP','Scoring penalty','penalty',true,true,true,true,130), ('DPI','Penalty set by the jury','penalty',true,true,true,true,140),
  ('RDG','Redress','given',true,true,true,true,150), ('DUTY','Race officer or scorer','average',false,false,false,true,160);

-- ---------------------------------------------------------------- formats
-- Drops as the clubs write them. 4,8,16 is one from the 4th race, two from the 8th, three from the 16th. +8 adds one more for every 8 after that.
create function app.valid_drops(p text) returns boolean
language sql immutable set search_path = '' as $$
  select p ~ '^([1-9][0-9]{0,2}(,[1-9][0-9]{0,2})*(,\+[1-9][0-9]{0,2})?)?$'
    and coalesce((select bool_and(a < b) from (select x::int as a, lead(x::int) over (order by i) as b from unnest(string_to_array(p, ',')) with ordinality u(x, i) where x !~ '\+') y), true)
$$;
create function app.drops(p text, p_n int) returns int
language sql immutable set search_path = '' as $$
  select (count(*) filter (where x !~ '\+' and x::int <= p_n)
    + coalesce(max(greatest(0, (p_n - last) / nullif(ltrim(x, '+')::int, 0))) filter (where x ~ '\+'), 0))::int
  from (select x, max(case when x !~ '\+' then x::int end) over () as last from unnest(string_to_array(p, ',')) x where x <> '') y
$$;

-- specs: the races in order, [{type, count, weight, config}]. The last one goes on for as long as the racing does.
-- config: {"positions":["1","2","n","L-1","L"],"brackets":{"<7":[10,5,0,-5,-10],"7+":[...]}}, seconds added to the next start by finishing place and fleet size.
create function app.valid_specs(p jsonb) returns boolean
language plpgsql immutable set search_path = '' as $$
declare s jsonb; b record;
begin
  if jsonb_typeof(p) <> 'array' or jsonb_array_length(p) not between 1 and 20 then return false; end if;
  for s in select * from jsonb_array_elements(p) loop
    if jsonb_typeof(s) <> 'object' or coalesce(s ->> 'type', '') not in ('scratch','handicap') or coalesce((s ->> 'count')::int, 0) not between 1 and 99 or coalesce((s ->> 'weight')::numeric, 1) not between 0.1 and 10 then return false; end if;
    if s ->> 'type' = 'handicap' then
      if jsonb_typeof(s -> 'config' -> 'positions') is distinct from 'array' or jsonb_typeof(s -> 'config' -> 'brackets') is distinct from 'object' then return false; end if;
      if exists (select 1 from jsonb_array_elements_text(s -> 'config' -> 'positions') x where x !~ '^([1-9][0-9]?|n|L(-[1-9][0-9]?)?)$') then return false; end if;
      if (select count(*) from jsonb_object_keys(s -> 'config' -> 'brackets') k where k ~ '^[1-9][0-9]*\+$') <> 1 then return false; end if;
      for b in select * from jsonb_each(s -> 'config' -> 'brackets') loop
        if b.key !~ '^(<[1-9][0-9]*|[1-9][0-9]*\+)$' or jsonb_typeof(b.value) <> 'array' or jsonb_array_length(b.value) <> jsonb_array_length(s -> 'config' -> 'positions')
          or exists (select 1 from jsonb_array_elements(b.value) x where jsonb_typeof(x) <> 'number' or abs(x::text::numeric) > 600) then return false; end if;
      end loop;
    end if;
  end loop;
  return true;
exception when invalid_text_representation or numeric_value_out_of_range then return false;
end $$;

create table public.racing_formats (
  id uuid primary key default gen_random_uuid(),
  org_id uuid references public.orgs(id) on delete cascade,    -- null = for everyone
  name text not null check (length(name) between 2 and 60),
  description text check (length(description) <= 500),
  system text not null default 'low' check (system in ('low','high')),
  drop_after text not null default '4,8,16,+8' check (app.valid_drops(drop_after)),
  turnout boolean not null default false,                     -- high point only: points follow how many of the entered boats came
  duty_average boolean not null default true,                 -- a race officer gets the average of their other races that day. Off: DNC
  min_boats int not null default 4 check (min_boats between 1 and 20),   -- a race with fewer has no result
  specs jsonb not null check (app.valid_specs(specs)),
  ext_ref text check (length(ext_ref) between 1 and 60),       -- the club's own name for it, in results files
  active boolean not null default true,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  check (not turnout or system = 'high'),
  unique nulls not distinct (org_id, name)
);
create trigger touch before update on public.racing_formats for each row execute function app.touch();
do $$
declare v jsonb := '{"positions":["1","2","3","4","n","L-3","L-2","L-1","L"],"brackets":{"<4":[0,0,0,0,0,0,0,0,0],"<7":[10,5,0,0,0,0,0,-5,-10],"<13":[15,10,5,0,0,0,-5,-10,-15],"13+":[20,15,10,5,0,-5,-10,-15,-20]}}';
begin
  insert into public.racing_formats (name, description, system, drop_after, specs) values
    ('Scratch', 'Everyone starts together. Low point.', 'low', '4,8,16,+8', '[{"type":"scratch","count":99,"weight":1}]'),
    ('Handicap', 'Each boat''s start is set by its last race. Low point.', 'low', '4,8,16,24', jsonb_build_array(jsonb_build_object('type','handicap','count',12,'weight',1,'config',v))),
    ('Hybrid 2-5', '2 scratch, then 5 handicap. Low point.', 'low', '4', jsonb_build_array('{"type":"scratch","count":2,"weight":1}'::jsonb, jsonb_build_object('type','handicap','count',5,'weight',1,'config',v))),
    ('Pursuit', 'Slower classes start first, each faster class 10 seconds later. High point.', 'high', '4,8', '[{"type":"scratch","count":12,"weight":1}]');
end $$;

-- The type, weight and start settings of the nth race.
create function app.race_spec(p_specs jsonb, p_no int) returns jsonb
language sql immutable set search_path = '' as $$
  select s from (select s, i, coalesce(sum((s ->> 'count')::int) over (order by i rows between unbounded preceding and 1 preceding), 0) as before from jsonb_array_elements(p_specs) with ordinality u(s, i)) x
  where before < greatest(p_no, 1) order by i desc limit 1
$$;
-- Seconds to add after finishing p_pos of p_n. In a small fleet a place can be two of the positions: the one that is not 0 counts.
create function app.offset_step(p_config jsonb, p_pos int, p_n int) returns numeric
language sql immutable set search_path = '' as $$
  with b as (select value from jsonb_each(p_config -> 'brackets') where key ~ '\+$' or p_n < ltrim(key, '<')::int order by key ~ '\+$', case when key ~ '^<' then ltrim(key, '<')::int end limit 1),
  hit as (select (b.value ->> (i - 1)::int)::numeric as v, p from b, jsonb_array_elements_text(p_config -> 'positions') with ordinality u(p, i)
    where p = p_pos::text or (p = 'L' and p_pos = p_n) or (p ~ '^L-' and p_pos = p_n - substr(p, 3)::int))
  select coalesce((select v from hit where v <> 0 limit 1), (select v from hit limit 1), (select (b.value ->> (i - 1)::int)::numeric from b, jsonb_array_elements_text(p_config -> 'positions') with ordinality u(p, i) where p = 'n'), 0)
$$;

-- ---------------------------------------------------------------- series
create table public.club_handicap_settings (
  club_id uuid primary key references public.orgs(id) on delete cascade,
  recalc text not null default 'per_race' check (recalc in ('per_race','per_event','medal_round')),
  carry text not null default 'series' check (carry in ('series','season','last_race')),
  updated_at timestamptz not null default now()
);
create trigger touch before update on public.club_handicap_settings for each row execute function app.touch();

-- One series in one season: when it is sailed (club_series, or events picked one by one), how it is scored, and who can be in it.
create table public.series (
  id uuid primary key default gen_random_uuid(),
  org_id uuid not null references public.orgs(id) on delete cascade,
  season_id uuid not null references public.seasons(id),
  club_series_id uuid references public.club_series(id) on delete set null,
  name text not null check (length(name) between 3 and 80),
  slug text not null check (slug ~ '^[a-z0-9]+(-[a-z0-9]+)*$'),
  format_id uuid not null references public.racing_formats(id),
  drop_after text not null default '4,8,16,+8' check (app.valid_drops(drop_after)),   -- whole race days
  min_races int not null default 4 check (min_races between 0 and 50),
  eligible_starters int check (eligible_starters between 1 and 500),   -- how many entered, for a format that follows turnout
  restrictions jsonb not null default '{}',                   -- see app.clean_restrictions
  recalc text check (recalc in ('per_race','per_event','medal_round')),   -- null = the club's
  carry text check (carry in ('series','season','last_race')),
  medal_round boolean not null default false,                 -- its last start times are the base for the club's handicap series
  status text not null default 'active' check (status in ('active','completed')),
  completed_at timestamptz,
  scored_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (org_id, season_id, slug),
  unique (season_id, club_series_id)
);
create trigger touch before update on public.series for each row execute function app.touch();
-- Events that count as well as those of its slot in the calendar. A race day can count for several series.
create table public.series_events (
  series_id uuid not null references public.series(id) on delete cascade,
  event_id uuid not null references public.events(id) on delete cascade,
  races text not null default 'all' check (races in ('all','scratch','handicap')),
  primary key (series_id, event_id)
);

-- ---------------------------------------------------------------- results
create table public.result_sets (
  id uuid primary key default gen_random_uuid(),
  event_id uuid not null references public.events(id) on delete cascade,
  version int not null check (version > 0),
  status text not null default 'draft' check (status in ('draft','provisional','submitted','published','replaced','withdrawn')),
  source text not null default 'typed' check (source in ('typed','file','feed','msr','capture')),
  format_id uuid references public.racing_formats(id),
  format jsonb not null,                                      -- the format as it was, so a later change to it does not change old results
  report text check (length(report) <= 4000),
  protest_until timestamptz,                                  -- no final results before this
  hearing_open boolean not null default false,
  reason_code text check (reason_code in ('scoring_error','protest_decision','redress','appeal_decision','data_fix')),
  reason text check (length(reason) <= 500),                  -- what changed since the published version, or why it was withdrawn
  comment text check (length(comment) <= 1000),               -- why it was sent back
  under_appeal boolean not null default false,
  external_ref text check (length(external_ref) <= 120),       -- the club's or mySailingResults' own id
  posted_at timestamptz,
  submitted_by uuid, submitted_at timestamptz,
  decided_by uuid, decided_at timestamptz,
  published_at timestamptz,
  scored_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  created_by uuid default auth.uid(),
  unique (event_id, version)
);
create unique index result_sets_draft on public.result_sets (event_id) where status = 'draft';
create unique index result_sets_waiting on public.result_sets (event_id) where status in ('provisional','submitted');
create unique index result_sets_published on public.result_sets (event_id) where status = 'published';
create trigger touch before update on public.result_sets for each row execute function app.touch();

-- One line for each helm. A person is linked when the club or the names say who it is. The name as it was entered always stays.
create table public.result_entries (
  id uuid primary key default gen_random_uuid(),
  set_id uuid not null references public.result_sets(id) on delete cascade,
  fleet text not null default '' check (length(fleet) <= 40),   -- classes or fleets that race apart
  sail_no text not null check (length(sail_no) between 1 and 20),
  helm text not null check (length(helm) between 2 and 160),
  crew text check (length(crew) <= 200),
  club text check (length(club) <= 120),
  class_id uuid references public.classes(id),
  person_id uuid references public.people(id) on delete set null,
  boat_id uuid references public.boats(id) on delete set null,
  is_guest boolean not null default false,                    -- the club has said this helm is not in the Portal
  ext_ref text check (length(ext_ref) <= 60),                  -- the club's own id for the boat
  helm_key text not null generated always as (coalesce(person_id::text, 'n:' || lower(regexp_replace(btrim(helm), '\s+', ' ', 'g')))) stored,
  start_offset numeric not null default 0,                    -- seconds, going into the first handicap race
  gross numeric, nett numeric, rank int, sailed int,           -- worked out: app.score_set
  unique (set_id, fleet, helm_key)
);
create index result_entries_person on public.result_entries (person_id);
create index result_entries_boat on public.result_entries (boat_id);

create table public.races (
  id uuid primary key default gen_random_uuid(),
  set_id uuid not null references public.result_sets(id) on delete cascade,
  race_no int not null check (race_no between 1 and 99),
  fleet text not null default '' check (length(fleet) <= 40),
  type text not null default 'scratch' check (type in ('scratch','handicap')),
  weight numeric not null default 1 check (weight between 0.1 and 10),
  status text not null default 'sailed' check (status in ('capturing','sailed','abandoned')),
  counted boolean,                                            -- worked out: false when too few boats raced
  version int not null default 1,
  updated_by uuid, updated_at timestamptz not null default now(),
  unique (set_id, fleet, race_no)
);
create table public.results (
  race_id uuid not null references public.races(id) on delete cascade,
  entry_id uuid not null references public.result_entries(id) on delete cascade,
  place int check (place between 1 and 500),
  code text references public.scoring_codes(code),
  given_points numeric check (given_points between 0 and 999),  -- the score itself: redress, or a penalty already worked out in a file
  penalty_pct numeric check (penalty_pct between 1 and 100),    -- of the boats that day. 20 when it is not said
  start_adjust numeric not null default 0,                    -- the race officer's change to this start only
  points numeric, dropped boolean,                            -- worked out
  offset_before numeric, offset_after numeric,
  primary key (race_id, entry_id),
  check (place is not null or code is not null)
);
create index results_entry on public.results (entry_id);

create table public.series_standings (
  series_id uuid not null references public.series(id) on delete cascade,
  helm_key text not null,
  entry_id uuid not null references public.result_entries(id) on delete cascade,   -- the last boat they sailed in it
  rank int,                                                   -- none: not enough races when the series ended
  gross numeric not null, nett numeric not null,
  sailed int not null, qualified boolean not null,
  days jsonb not null,                                        -- [{event, nett, dropped, absent, races:[{no, points, code, dropped}]}] in date order
  primary key (series_id, helm_key)
);

-- ---------------------------------------------------------------- scoring
-- Every boat in every race of a set, for the given boats only. Boats behind one that is left out, or disqualified, move up.
-- p_format: {system, drop_after, turnout, duty_average, min_boats}. p_starters: how many entered the series, for turnout.
create function app.score_races(p_set uuid, p_format jsonb, p_races text default 'all', p_entries uuid[] default null, p_starters int default null)
returns table (entry_id uuid, fleet text, race_id uuid, race_no int, code text, pos numeric, finishers int, boats int, weight numeric, points numeric, cost numeric, sailed boolean, can_drop boolean, dropped boolean)
language sql stable security definer set search_path = '' as $$
  with e as (select x.id, x.fleet from public.result_entries x where x.set_id = p_set and (p_entries is null or x.id = any (p_entries))),
  g as (  -- each boat in each race. Nothing entered means it did not come
    select e.id, e.fleet, r.id as race, r.race_no, r.weight, r.type, s.place, s.given_points, s.penalty_pct, coalesce(s.code, case when s.place is null then 'DNC' end) as code
    from e join public.races r on r.set_id = p_set and r.fleet = e.fleet and r.status = 'sailed' left join public.results s on s.race_id = r.id and s.entry_id = e.id),
  c as (select g.*, c.rule, coalesce(c.keeps_place, true) and g.place is not null as placed, coalesce(c.raced, true) as raced, coalesce(c.sailed, true) as has_sailed, coalesce(c.discardable, true) as can_drop
    from g left join public.scoring_codes c on c.code = g.code),
  b as (select c.fleet, count(distinct c.id) filter (where c.raced)::int as boats from c group by c.fleet),
  p as (select c.*, b.boats, case when c.placed then rank() over (partition by c.race, c.placed order by c.place) + (count(*) over (partition by c.race, c.placed, c.place) - 1) / 2.0 end as pos,
      (count(*) filter (where c.raced) over (partition by c.race))::int as raced_n, (count(*) filter (where c.placed) over (partition by c.race))::int as finishers, (count(*) filter (where c.code = 'DNS') over (partition by c.race))::int as dns
    from c join b on b.fleet = c.fleet where p_races = 'all' or c.type = p_races),
  s as (  -- points before the weight, where they do not depend on other races
    select p.*, case
      when p.given_points is not null then p.given_points / p.weight
      when p.rule = 'average' and (p_format ->> 'duty_average')::boolean or p.rule = 'given' then null
      when p_format ->> 'system' = 'low' then case
        when p.pos is null then p.boats + 1
        when p.rule = 'penalty' then least(p.pos + floor(p.boats * coalesce(p.penalty_pct, 20) / 100 + 0.5), greatest(p.boats + 1, p.pos)) else p.pos end
      when p.pos is null then 0
      when (p_format ->> 'turnout')::boolean then least(1, (p.finishers + p.dns)::numeric / coalesce(p_starters, p.boats)) * greatest(0, coalesce(p_starters, p.boats) - p.pos + 1)
      else greatest(0, p.boats - p.pos + 1 - case when p.rule = 'penalty' then floor(p.boats * coalesce(p.penalty_pct, 20) / 100 + 0.5) else 0 end) end as base
    from p where p.raced_n >= (p_format ->> 'min_boats')::int and p.boats >= (p_format ->> 'min_boats')::int),
  t as (  -- the average of its other races, to a tenth. A boat with no other race gets what an absent one does
    select s.*, round(coalesce(s.base, round(avg(s.base) over (partition by s.id), 1), case when p_format ->> 'system' = 'low' then s.boats + 1 else 0 end) * s.weight, 2) as points from s),
  o as (select t.*, case when p_format ->> 'system' = 'low' then t.points else -t.points end as cost, app.drops(p_format ->> 'drop_after', (count(*) over (partition by t.id))::int) as d from t),
  k as (select o.*, row_number() over (partition by o.id order by not o.can_drop, o.cost desc, o.race_no) as worst from o)
  select k.id, k.fleet, k.race, k.race_no, k.code, k.pos, k.finishers, k.boats, k.weight, k.points, k.cost, k.has_sailed, k.can_drop, k.can_drop and k.worst <= k.d from k
$$;

-- How the event's helm comes into its first handicap race: from its last one, as the series or the club wants it.
create function app.handicap_rules(p_event uuid) returns table (recalc text, carry text, series_id uuid, is_medal boolean)
language sql stable security definer set search_path = '' as $$
  select case when coalesce(s.medal_round, false) then 'per_race' else coalesce(s.recalc, h.recalc, 'per_race') end, coalesce(s.carry, h.carry, 'series'), s.id, coalesce(s.medal_round, false)
  from public.events e left join public.series s on s.org_id = e.org_id and s.club_series_id = e.series_id and exists (select 1 from public.seasons n where n.id = s.season_id and e.start_date between n.start_date and n.end_date)
  left join public.club_handicap_settings h on h.club_id = e.org_id where e.id = p_event
$$;
create function app.start_offset(p_event uuid, p_helm_key text, p_class uuid) returns numeric
language sql stable security definer set search_path = '' as $$
  select coalesce((
    select r.offset_after from public.events e cross join app.handicap_rules(e.id) h
    join public.events o on o.org_id = e.org_id and o.id <> e.id and (o.start_date, coalesce(o.start_time, '00:00')) < (e.start_date, coalesce(e.start_time, '00:00'))
    join public.result_sets t on t.event_id = o.id and t.status in ('provisional','submitted','published')
    join public.result_entries n on n.set_id = t.id and n.helm_key = p_helm_key and n.class_id is not distinct from p_class
    join public.results r on r.entry_id = n.id and r.offset_after is not null join public.races c on c.id = r.race_id
    cross join lateral app.handicap_rules(o.id) oh
    where e.id = p_event and case
      when h.recalc = 'medal_round' then oh.is_medal and (select s.status from public.series s where s.id = oh.series_id) = 'completed'
      when h.carry = 'series' then oh.series_id = h.series_id
      when h.carry = 'season' then exists (select 1 from public.seasons s join public.orgs g on g.id = e.org_id where s.org_id = coalesce(g.state_id, g.id) and e.start_date between s.start_date and s.end_date and o.start_date between s.start_date and s.end_date)
      else true end
    order by o.start_date desc, o.start_time desc nulls last, t.status = 'published' desc, c.race_no desc limit 1), 0)
$$;

-- Works a set out from its places: points, drops, start times, and the order for the day.
create function app.score_set(p_set uuid) returns void
language plpgsql security definer set search_path = '' as $$
declare s public.result_sets; r record; v_rule text;
begin
  select * into s from public.result_sets where id = p_set;
  update public.races c set counted = exists (select 1 from app.score_races(p_set, s.format) x where x.race_id = c.id) where c.set_id = p_set;
  update public.results t set points = null, dropped = null, offset_before = null, offset_after = null from public.races c where c.id = t.race_id and c.set_id = p_set;
  update public.results t set points = x.points, dropped = x.dropped from app.score_races(p_set, s.format) x where x.race_id = t.race_id and x.entry_id = t.entry_id;
  update public.result_entries e set gross = d.gross, nett = d.nett, rank = d.rank, sailed = d.sailed
  from public.result_entries n left join (
    select x.*, rank() over (partition by x.fleet order by x.cost, x.best, x.last) as rank from (
      select y.entry_id, y.fleet, sum(y.points) as gross, sum(y.points) filter (where not y.dropped) as nett, sum(y.cost) filter (where not y.dropped) as cost, count(*) filter (where y.sailed)::int as sailed,
        array_agg(y.cost order by y.cost) filter (where not y.dropped) as best, array_agg(y.cost order by y.race_no desc) as last
      from app.score_races(p_set, s.format) y group by y.entry_id, y.fleet) x) d on d.entry_id = n.id
  where n.set_id = p_set and e.id = n.id;
  -- Start times. Scores do not use them: the order over the line is the result.
  select h.recalc into v_rule from app.handicap_rules(s.event_id) h;
  for r in select c.* from public.races c where c.set_id = p_set and c.type = 'handicap' and c.status = 'sailed' order by c.fleet, c.race_no loop
    update public.results t set offset_before = b.v, offset_after = b.v + case when v_rule <> 'per_race' or b.config is null or not coalesce(r.counted, false) or x.pos is null then 0 else app.offset_step(b.config, floor(x.pos)::int, x.finishers) end
    from (select e.id, coalesce((select p.offset_after from public.results p join public.races q on q.id = p.race_id where p.entry_id = e.id and q.type = 'handicap' and q.race_no < r.race_no and p.offset_after is not null order by q.race_no desc limit 1), e.start_offset) as v,
        app.race_spec(s.format -> 'specs', r.race_no) -> 'config' as config from public.result_entries e where e.set_id = p_set) b
    left join app.score_races(p_set, s.format) x on x.entry_id = b.id and x.race_id = r.id
    where t.race_id = r.id and t.entry_id = b.id;
  end loop;
  -- Once a day: the day's own place moves the next day's start.
  if v_rule = 'per_event' then
    update public.results t set offset_after = t.offset_before + app.offset_step((select z -> 'config' from jsonb_array_elements(s.format -> 'specs') z where z ->> 'type' = 'handicap' limit 1), e.rank, (select count(*)::int from public.result_entries n where n.set_id = p_set and n.fleet = e.fleet and n.sailed > 0))
    from public.result_entries e where e.id = t.entry_id and e.set_id = p_set and e.sailed > 0
      and t.race_id = (select c.id from public.races c join public.results u on u.race_id = c.id and u.entry_id = e.id where c.set_id = p_set and c.type = 'handicap' and u.offset_after is not null order by c.race_no desc limit 1)
      and exists (select 1 from jsonb_array_elements(s.format -> 'specs') z where z ->> 'type' = 'handicap');
  end if;
  update public.result_sets set scored_at = clock_timestamp() where id = p_set;
end $$;

-- ---------------------------------------------------------------- series
-- The results everyone sees now: the published ones, or the provisional ones until there are any.
create function app.public_set(p_event uuid) returns uuid
language sql stable security definer set search_path = '' as $$
  select id from public.result_sets where event_id = p_event and status in ('provisional','submitted','published') order by status = 'published' desc limit 1
$$;
create function app.series_days(p_series uuid) returns table (event_id uuid, set_id uuid, races text, n int)
language sql stable security definer set search_path = '' as $$
  select x.id, app.public_set(x.id), x.races, row_number() over (order by x.start_date, x.start_time, x.id)::int from (
    select distinct on (e.id) e.id, e.start_date, e.start_time, coalesce(p.races, 'all') as races
    from public.series s join public.seasons n on n.id = s.season_id
    join public.events e on (s.club_series_id = e.series_id and e.start_date between n.start_date and n.end_date) or exists (select 1 from public.series_events p where p.series_id = s.id and p.event_id = e.id)
    left join public.series_events p on p.series_id = s.id and p.event_id = e.id where s.id = p_series and e.status <> 'withdrawn') x
$$;

-- class_ids, members_only (belongs to the series' club that day), junior (under 18 that day), registered (the boat has a hull number), sails (numbers and ranges, "1-99, 428"), helms (names, one on each line).
create function app.clean_restrictions(p jsonb) returns jsonb
language sql immutable set search_path = '' as $$
  select jsonb_strip_nulls(jsonb_build_object(
    'class_ids', case when jsonb_typeof(p -> 'class_ids') = 'array' and jsonb_array_length(p -> 'class_ids') > 0 then p -> 'class_ids' end,
    'members_only', case when p ->> 'members_only' = 'true' then true end, 'junior', case when p ->> 'junior' = 'true' then true end, 'registered', case when p ->> 'registered' = 'true' then true end,
    'sails', nullif(btrim(p ->> 'sails'), ''), 'helms', nullif(btrim(p ->> 'helms'), '')))
$$;
-- Why a boat is not in a series, or nothing.
create function app.not_eligible(p_series uuid, p_entry uuid) returns text
language sql stable security definer set search_path = '' as $$
  select case
    when r ? 'class_ids' and not coalesce(r -> 'class_ids' ? e.class_id::text, false) then 'Another class'
    when r ? 'members_only' and not exists (select 1 from public.memberships m join public.state_members sm on sm.id = m.state_member_id where sm.person_id = e.person_id and m.club_id = s.org_id and m.season_id = s.season_id and m.status = 'active') then 'Not a member of the club this season'
    when r ? 'junior' and not coalesce(p.dob > v.start_date - interval '18 years', false) then 'Not under 18'
    when r ? 'registered' and not exists (select 1 from public.boats b where b.id = e.boat_id and b.hrn is not null) then 'Boat not registered'
    when r ? 'sails' and not exists (select 1 from regexp_split_to_table(r ->> 'sails', '[,\s]+') x where upper(x) = upper(e.sail_no) or (x ~ '^\d{1,8}-\d{1,8}$' and e.sail_no ~ '^\d{1,8}$' and e.sail_no::int between split_part(x, '-', 1)::int and split_part(x, '-', 2)::int)) then 'Sail number not in this series'
    when r ? 'helms' and not exists (select 1 from regexp_split_to_table(r ->> 'helms', '\s*\n\s*') x where lower(regexp_replace(btrim(x), '\s+', ' ', 'g')) = lower(regexp_replace(btrim(e.helm), '\s+', ' ', 'g'))) then 'Not on the list for this series' end
  from public.series s cross join lateral (select s.restrictions as r) z join public.result_entries e on e.id = p_entry join public.result_sets t on t.id = e.set_id join public.events v on v.id = t.event_id left join public.people p on p.id = e.person_id
  where s.id = p_series
$$;

create function app.format_json(p_format uuid) returns jsonb
language sql stable security definer set search_path = '' as $$
  select jsonb_build_object('name', name, 'system', system, 'drop_after', drop_after, 'turnout', turnout, 'duty_average', duty_average, 'min_boats', min_boats, 'specs', specs) from public.racing_formats where id = p_format
$$;

-- One line for each helm. A race day they missed scores as if they were absent from each of its races, with that day's drops.
create function app.score_series(p_series uuid) returns void
language plpgsql security definer set search_path = '' as $$
declare s public.series; f jsonb;
begin
  select * into s from public.series where id = p_series for update;
  if s.id is null then return; end if;
  f := app.format_json(s.format_id);
  delete from public.series_standings where series_id = s.id;
  insert into public.series_standings (series_id, helm_key, entry_id, rank, gross, nett, sailed, qualified, days)
  with d as (select * from app.series_days(s.id) where set_id is not null),
  x as (  -- every race of every day, for the boats that can be in this series
    select d.n, d.event_id, e.helm_key, q.* from d
    cross join lateral app.score_races(d.set_id, f, d.races, (select array_agg(i.id) from public.result_entries i where i.set_id = d.set_id and app.not_eligible(s.id, i.id) is null), s.eligible_starters) q
    join public.result_entries e on e.id = q.entry_id
    -- With several fleets in a day, the series follows the biggest.
    where q.fleet = (select i.fleet from public.result_entries i where i.set_id = d.set_id and app.not_eligible(s.id, i.id) is null group by i.fleet order by count(*) desc, i.fleet limit 1)),
  r as (select distinct x.n, x.event_id, x.race_no, x.weight, x.boats from x),
  h as (select distinct x.helm_key from x),
  z as (  -- absent helms, race by race
    select h.helm_key, r.n, r.event_id, r.race_no, 'DNC' as code, a.points, case when f ->> 'system' = 'low' then a.points else 0 end as cost, false as sailed, true as can_drop, true as absent,
      row_number() over (partition by h.helm_key, r.n order by a.points desc, r.race_no) <= app.drops(f ->> 'drop_after', (count(*) over (partition by h.helm_key, r.n))::int) as dropped
    from h cross join r cross join lateral (select case when f ->> 'system' = 'low' then (r.boats + 1) * r.weight else 0 end as points) a
    where not exists (select 1 from x where x.helm_key = h.helm_key and x.n = r.n)
    union all select x.helm_key, x.n, x.event_id, x.race_no, x.code, x.points, x.cost, x.sailed, x.can_drop, false, x.dropped from x),
  day as (select z.helm_key, z.n, z.event_id, bool_and(z.absent) as absent, sum(z.cost) filter (where not z.dropped) as cost, sum(z.points) filter (where not z.dropped) as nett, count(*) filter (where z.sailed)::int as sailed, bool_and(z.can_drop) as can_drop,
      jsonb_agg(jsonb_strip_nulls(jsonb_build_object('no', z.race_no, 'points', z.points, 'code', z.code, 'dropped', case when z.dropped then true end)) order by z.race_no) as races from z group by z.helm_key, z.n, z.event_id),
  dd as (select day.*, day.can_drop and row_number() over (partition by day.helm_key order by not day.can_drop, day.cost desc, day.n) <= app.drops(s.drop_after, (count(*) over (partition by day.helm_key))::int) as dropped from day),
  line as (select dd.helm_key, sum(dd.nett) as gross, sum(dd.nett) filter (where not dd.dropped) as nett, sum(dd.cost) filter (where not dd.dropped) as cost, sum(dd.sailed)::int as sailed,
      jsonb_agg(jsonb_strip_nulls(jsonb_build_object('event', dd.event_id, 'nett', dd.nett, 'dropped', case when dd.dropped then true end, 'absent', case when dd.absent then true end, 'races', dd.races)) order by dd.n) as days from dd group by dd.helm_key),
  ties as (select z.helm_key, array_agg(z.cost order by z.cost) filter (where not z.dropped and not dd.dropped) as best, array_agg(z.cost order by z.n desc, z.race_no desc) as last from z join dd on dd.helm_key = z.helm_key and dd.n = z.n group by z.helm_key)
  select s.id, l.helm_key, (select e.id from public.result_entries e join d on d.set_id = e.set_id where e.helm_key = l.helm_key and exists (select 1 from x where x.entry_id = e.id) order by d.n desc limit 1),
    -- While the series is on, everyone has a place. At its end, those with too few races have none.
    case when s.status = 'active' or l.sailed >= s.min_races then rank() over (partition by s.status = 'active' or l.sailed >= s.min_races order by l.cost, t.best, t.last) end,
    l.gross, l.nett, l.sailed, l.sailed >= s.min_races, l.days
  from line l join ties t on t.helm_key = l.helm_key;
  update public.series set scored_at = clock_timestamp() where id = s.id;
end $$;
-- After an event's results change.
create function app.score_series_of(p_event uuid) returns void
language plpgsql security definer set search_path = '' as $$
declare v uuid;
begin
  for v in select s.id from public.series s where exists (select 1 from app.series_days(s.id) d where d.event_id = p_event) order by s.id loop perform app.score_series(v); end loop;
end $$;
