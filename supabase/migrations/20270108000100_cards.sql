-- Phase 3, step 10: on-water cards. A judge's yellow flag or an umpire's penalty, on one list for each event.
-- Design: yellow-card.md. Conduct cards wait for the outside security review, and nothing here holds one.
-- A card says who, which race, and if the boat took its penalty. What it does to the score is worked out each time, from the rules and the boat's other cards that day.

-- What each card in a row means. Rules are rows, so a new rule book is a change of rows. The last row goes on for every card after it.
create table public.card_rules (
  kind text not null check (kind in ('rule42','umpire')),
  nth int not null check (nth > 0),                           -- the boat's 1st, 2nd, 3rd card of this kind at the event
  penalty text not null,                                      -- what the boat has to do
  taken_code text references public.scoring_codes(code),      -- its score in that race if it did
  missed_code text not null references public.scoring_codes(code),   -- and if it did not
  missed_all boolean not null default false,                  -- in every race of the event
  note text,                                                  -- for whoever finishes the results
  rrs_ref text not null,
  primary key (kind, nth)
);
insert into public.card_rules values
  ('rule42', 1, 'Take a turns penalty', null, 'DSQ', false, null, 'P2.1'),
  ('rule42', 2, 'Retire from the race', 'RET', 'DNE', false, null, 'P2.2'),
  ('rule42', 3, 'Retire from the race', 'DNE', 'DNE', true, 'The protest committee looks at a hearing under rule 69.2', 'P2.3'),
  ('umpire', 1, 'Take the penalty the umpire called', null, 'DSQ', false, null, 'Sailing instructions');

create table public.cards (
  id uuid primary key default gen_random_uuid(),
  event_id uuid not null references public.events(id) on delete cascade,
  fleet text not null default '' check (length(fleet) <= 40),
  race_no int not null check (race_no between 1 and 99),
  helm text not null check (length(helm) between 2 and 160),   -- as in the results. app.follow_entry keeps the two together
  sail_no text not null check (length(sail_no) between 1 and 20),
  person_id uuid references public.people(id) on delete set null,
  kind text not null default 'rule42' check (kind in ('rule42','umpire')),
  taken boolean,                                              -- did it take its penalty. Empty: nobody has said yet
  judge text check (length(judge) <= 160),
  note text check (length(note) <= 500),
  status text not null default 'issued' check (status in ('issued','contested','upheld','overturned')),
  reason text check (length(reason) <= 500),                  -- why it was overturned or upheld
  given_at timestamptz not null default now(),
  given_by uuid default auth.uid(),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create index cards_event on public.cards (event_id);
create index cards_person on public.cards (person_id);
create trigger touch before update on public.cards for each row execute function app.touch();
select app.audit(t) from unnest(array['cards','card_rules']) t;

-- What the cards did in one version of the results. A published version keeps its own, whatever happens to a card later.
create table public.result_cards (
  race_id uuid not null references public.races(id) on delete cascade,
  entry_id uuid not null references public.result_entries(id) on delete cascade,
  cards int not null default 0,                               -- given in this race
  code text references public.scoring_codes(code),            -- the score, when the card changes it
  points numeric,
  primary key (race_id, entry_id)
);
create index result_cards_entry on public.result_cards (entry_id);

-- ---------------------------------------------------------------- who
-- The host's race people, and the judges the host names under Access.
create function app.can_give_cards(p_event uuid) returns boolean
language sql stable security definer set search_path = '' as $$
  select app.can_write_results(p_event) or exists (select 1 from public.events e where e.id = p_event and app.has_role(e.org_id, array['judge']))
$$;
create function app.cards_ready(p_event uuid) returns public.events
language plpgsql security definer set search_path = '' as $$
declare e public.events;
begin
  select * into e from public.events where id = p_event for update;
  if not app.results_open(e.org_id) then raise exception 'Results are not open in this State yet' using errcode = '22023'; end if;
  if e.tier = 'club' and app.area_source(e.org_id, 'results') <> 'portal' then raise exception 'This club''s results come from its own system. Record cards there' using errcode = '22023'; end if;
  if exists (select 1 from public.result_sets where event_id = e.id and status = 'submitted') then raise exception 'These results are being checked. Take them back to change a card' using errcode = '22023'; end if;
  return e;
end $$;

-- ---------------------------------------------------------------- what they do
-- The results people work on now, or the ones that are out.
create function app.cards_set(p_event uuid) returns uuid
language sql stable security definer set search_path = '' as $$
  select id from public.result_sets where event_id = p_event and status in ('draft','provisional','submitted','published') order by version desc limit 1
$$;
-- Each card with its boat in this version, and which one in a row it is. One that was overturned does not count.
create function app.card_steps(p_set uuid) returns table (card_id uuid, entry_id uuid, nth int)
language sql stable security definer set search_path = '' as $$
  with c as (select distinct on (c.id) c.*, n.id as entry from public.result_sets s join public.cards c on c.event_id = s.event_id and c.status <> 'overturned'
    left join public.result_entries n on n.set_id = s.id and n.fleet = c.fleet and (n.person_id = c.person_id or app.plain_name(n.helm) = app.plain_name(c.helm)) where s.id = p_set order by c.id, coalesce(n.person_id = c.person_id, false) desc)
  select id, entry, (row_number() over (partition by kind, fleet, coalesce(entry::text, app.plain_name(helm)) order by race_no, given_at, id))::int from c
$$;
create function app.card_rule(p_kind text, p_nth int) returns public.card_rules
language sql stable security definer set search_path = '' as $$ select r from public.card_rules r where kind = p_kind and nth <= p_nth order by nth desc limit 1 $$;

-- Writes result_cards for one version. A card gives a worse score, never a better one: a boat that did not finish stays DNF when its card says it retired.
create function app.apply_cards(p_set uuid) returns void
language sql security definer set search_path = '' as $$
  delete from public.result_cards x using public.races c where c.id = x.race_id and c.set_id = p_set;
  insert into public.result_cards (race_id, entry_id, cards, code)
  select r.id, g.entry_id, count(*) filter (where g.race_no = r.race_no), case max(g.weight) when 1 then 'RET' when 2 then 'DSQ' when 3 then 'DNE' end
  from (select a.*, case a.code when 'RET' then 1 when 'DSQ' then 2 when 'DNE' then 3 end as weight from (
      select t.entry_id, c.fleet, c.race_no, case when c.taken then u.taken_code when not c.taken then u.missed_code end as code, coalesce(not c.taken and u.missed_all, false) as all_races
      from app.card_steps(p_set) t join public.cards c on c.id = t.card_id cross join lateral app.card_rule(c.kind, t.nth) u where t.entry_id is not null) a) g
    join public.races r on r.set_id = p_set and r.fleet = g.fleet and r.status = 'sailed' and (r.race_no = g.race_no or g.all_races)
  group by r.id, g.entry_id;
  update public.result_cards x set code = null from public.races c, public.results t left join public.scoring_codes k on k.code = t.code
  where c.id = x.race_id and c.set_id = p_set and t.race_id = x.race_id and t.entry_id = x.entry_id and case when t.code in ('DNE','DGM') then 3 when t.code = 'DSQ' then 2 when t.code is null or k.keeps_place then 0 else 1 end >= case x.code when 'RET' then 1 when 'DSQ' then 2 else 3 end;
$$;

-- The same as before, and a card's code counts instead of the place.
create or replace function app.score_races(p_set uuid, p_format jsonb, p_races text default 'all', p_entries uuid[] default null, p_starters int default null)
returns table (entry_id uuid, fleet text, race_id uuid, race_no int, code text, pos numeric, finishers int, boats int, weight numeric, points numeric, cost numeric, sailed boolean, can_drop boolean, dropped boolean)
language sql stable security definer set search_path = '' as $$
  with e as (select x.id, x.fleet from public.result_entries x where x.set_id = p_set and (p_entries is null or x.id = any (p_entries))),
  g as (  -- each boat in each race. Nothing entered means it did not come
    select e.id, e.fleet, r.id as race, r.race_no, r.weight, r.type, s.place, case when k.code is null then s.given_points end as given_points, s.penalty_pct, coalesce(s.code, case when s.place is null then 'DNC' end) as was, coalesce(k.code, s.code, case when s.place is null then 'DNC' end) as code
    from e join public.races r on r.set_id = p_set and r.fleet = e.fleet and r.status = 'sailed' left join public.results s on s.race_id = r.id and s.entry_id = e.id left join public.result_cards k on k.race_id = r.id and k.entry_id = e.id),
  c as (select g.*, c.rule, coalesce(c.keeps_place, true) and g.place is not null as placed, coalesce(w.raced, true) as raced, coalesce(w.sailed, true) as has_sailed, coalesce(c.discardable, true) as can_drop
    from g left join public.scoring_codes c on c.code = g.code left join public.scoring_codes w on w.code = g.was),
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

-- Scoring looks at the cards first.
alter function app.score_set(uuid) rename to score_places;
create function app.score_set(p_set uuid) returns void
language plpgsql security definer set search_path = '' as $$
begin
  if (select status from public.result_sets where id = p_set) in ('draft','provisional','submitted') then perform app.apply_cards(p_set); end if;
  perform app.score_places(p_set);
  update public.result_cards x set points = y.points from app.score_races(p_set, (select format from public.result_sets where id = p_set)) y where y.race_id = x.race_id and y.entry_id = x.entry_id;
end $$;

-- What stands in the way of final results.
alter function app.results_problems(uuid) rename to results_problems_places;
create function app.results_problems(p_set uuid) returns table (stop boolean, problem text)
language sql stable security definer set search_path = '' as $$
  with c as (select c.*, t.entry_id, t.nth, u.note as says, 'Card for ' || c.helm || ', race ' || c.race_no || ': ' as who from app.card_steps(p_set) t join public.cards c on c.id = t.card_id cross join lateral app.card_rule(c.kind, t.nth) u)
  select * from app.results_problems_places(p_set)
  union all select true, c.who || 'say if the boat took its penalty' from c where c.taken is null
  union all select true, c.who || 'it is contested. Say if it stands' from c where c.status = 'contested'
  union all select true, c.who || 'this helm is not in the results' from c where c.entry_id is null
  union all select true, c.who || 'the race is not in the results' from c where not exists (select 1 from public.races r where r.set_id = p_set and r.fleet = c.fleet and r.race_no = c.race_no)
  union all select false, c.who || lower(left(c.says, 1)) || substr(c.says, 2) from c where c.says is not null and not c.taken
$$;

-- Cards follow the helm: a corrected name, a member found, two records made one, or a name removed after 7 years.
create function app.follow_entry() returns trigger
language plpgsql security definer set search_path = '' as $$
declare v_helm text := app.plain_name(new.helm); v_person uuid := new.person_id;
begin
  if tg_op = 'UPDATE' then v_helm := app.plain_name(old.helm); v_person := coalesce(old.person_id, new.person_id); end if;
  update public.cards c set helm = new.helm, person_id = coalesce(new.person_id, c.person_id) from public.result_sets s
  where s.id = new.set_id and c.event_id = s.event_id and c.fleet = new.fleet and (c.person_id in (v_person, new.person_id) or (app.plain_name(c.helm) in (v_helm, app.plain_name(new.helm)) and (c.person_id is null or v_person is null)))
    and (c.helm, c.person_id) is distinct from (new.helm, coalesce(new.person_id, c.person_id));
  return null;
end $$;
create trigger follow_entry after insert or update of helm, person_id on public.result_entries for each row execute function app.follow_entry();
-- And the race, when one is put in before it or taken out.
create function app.follow_race() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  update public.cards c set race_no = new.race_no from public.result_sets s where s.id = new.set_id and s.status = 'draft' and c.event_id = s.event_id and c.fleet = new.fleet and c.race_no = old.race_no;
  return null;
end $$;
create trigger follow_race after update of race_no on public.races for each row when (old.race_no <> new.race_no) execute function app.follow_race();

-- ---------------------------------------------------------------- giving one
create function app.cards_changed(p_event uuid) returns void
language plpgsql security definer set search_path = '' as $$
declare s record;
begin
  for s in select id, status from public.result_sets where event_id = p_event and status in ('draft','provisional') order by version loop
    perform app.score_set(s.id); if s.status = 'provisional' then perform app.score_series_of(p_event); end if;
  end loop;
end $$;
-- p: {id, fleet, helm, race, kind, taken, judge, note, given_at, new}. The phone makes the id, so a card that is sent twice is there once.
create function public.save_card(p_event_id uuid, p jsonb) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare e public.events; n public.result_entries; c public.cards; v_id uuid := coalesce(nullif(p ->> 'id', '')::uuid, gen_random_uuid());
begin
  if not app.can_give_cards(p_event_id) then raise exception 'You cannot give cards at this event' using errcode = '42501'; end if;
  e := app.cards_ready(p_event_id);
  if e.status = 'withdrawn' then raise exception 'This event is cancelled' using errcode = '22023'; end if;
  select * into c from public.cards where id = v_id;
  if c.id is not null and c.event_id <> e.id then raise exception 'This card is for another event' using errcode = '42501'; end if;
  if c.id is not null and p ->> 'new' = 'true' then return app.card_list(e.id); end if;
  if c.status in ('upheld','overturned') then raise exception 'This card is decided' using errcode = '22023'; end if;
  if coalesce(p ->> 'kind', 'rule42') not in ('rule42','umpire') then raise exception 'Choose the kind of card' using errcode = '22023'; end if;
  if coalesce((p ->> 'race')::int, 0) not between 1 and 99 then raise exception 'Choose the race' using errcode = '22023'; end if;
  select * into n from public.result_entries where set_id = app.cards_set(e.id) and fleet = coalesce(app.clean(p, 'fleet'), '') and app.plain_name(helm) = app.plain_name(p ->> 'helm') limit 1;
  if n.id is null then raise exception '% is not in the entries of this event', coalesce(app.clean(p, 'helm'), 'This boat') using errcode = '22023'; end if;
  insert into public.cards as x (id, event_id, fleet, race_no, helm, sail_no, person_id, kind, taken, judge, note, given_at)
  values (v_id, e.id, n.fleet, (p ->> 'race')::int, n.helm, n.sail_no, n.person_id, coalesce(p ->> 'kind', 'rule42'), (p ->> 'taken')::boolean, left(app.clean(p, 'judge'), 160), left(app.clean(p, 'note'), 500), least(coalesce((p ->> 'given_at')::timestamptz, now()), now()))
  on conflict (id) do update set fleet = excluded.fleet, race_no = excluded.race_no, helm = excluded.helm, sail_no = excluded.sail_no, person_id = excluded.person_id, kind = excluded.kind, taken = excluded.taken, judge = excluded.judge, note = excluded.note;
  perform app.cards_changed(e.id);
  return app.card_list(e.id);
exception when invalid_text_representation or numeric_value_out_of_range or invalid_datetime_format or datetime_field_overflow then raise exception 'This card cannot be read' using errcode = '22023';
end $$;
-- contested: a hearing is asked for, and the results wait. upheld or overturned: what the hearing said. The judge can take back their own card.
create function public.decide_card(p_card_id uuid, p_status text, p_reason text default null) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare c public.cards; v_reason text := left(nullif(btrim(p_reason), ''), 500);
begin
  select * into c from public.cards where id = p_card_id;
  if c.id is null or not (app.can_write_results(c.event_id) or app.can_decide_results(c.event_id) or (p_status = 'overturned' and c.status = 'issued' and c.given_by = auth.uid() and app.can_give_cards(c.event_id))) then raise exception 'You cannot decide this card' using errcode = '42501'; end if;
  perform app.cards_ready(c.event_id); select * into c from public.cards where id = p_card_id for update;
  if not coalesce(case p_status when 'contested' then c.status <> 'contested' when 'upheld' then c.status = 'contested' when 'overturned' then c.status in ('issued','contested') end, false) then raise exception 'This card has changed. Look at it again' using errcode = '22023'; end if;
  if p_status = 'overturned' and v_reason is null then raise exception 'Say why' using errcode = '22023'; end if;
  update public.cards set status = p_status, reason = v_reason where id = c.id;
  perform app.cards_changed(c.event_id);
  return app.card_list(c.event_id);
end $$;

-- ---------------------------------------------------------------- what people see
create function app.card_list(p_event uuid) returns jsonb
language sql stable security definer set search_path = '' as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', c.id, 'fleet', c.fleet, 'race', c.race_no, 'helm', c.helm, 'sail_no', c.sail_no, 'kind', c.kind, 'taken', c.taken, 'judge', c.judge, 'note', c.note, 'status', c.status, 'reason', c.reason, 'given_at', c.given_at, 'mine', c.given_by = auth.uid(),
    'nth', t.nth, 'penalty', u.penalty, 'code', case when c.taken then u.taken_code when not c.taken then u.missed_code end, 'all', coalesce(not c.taken and u.missed_all, false)) order by c.race_no, c.given_at, c.id), '[]')
  from public.cards c left join app.card_steps(app.cards_set(p_event)) t on t.card_id = c.id left join lateral app.card_rule(c.kind, coalesce(t.nth, 1)) u on true where c.event_id = p_event
$$;
-- What to put in the table of scores: {entry, race, cards, code, points}.
create function app.card_marks(p_set uuid) returns jsonb
language sql stable security definer set search_path = '' as $$
  select coalesce(jsonb_agg(jsonb_strip_nulls(jsonb_build_object('entry', x.entry_id, 'race', c.race_no, 'cards', x.cards, 'code', x.code, 'points', x.points))), '[]') from public.result_cards x join public.races c on c.id = x.race_id where c.set_id = p_set
$$;
-- changed: a card is newer than the published results, so they need a new version.
create function public.event_cards(p_event_id uuid, p_set_id uuid default null) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare v_all boolean := app.can_give_cards(p_event_id) or app.can_decide_results(p_event_id);
begin
  if not app.can_read_results(p_event_id) then raise exception 'You cannot open these results' using errcode = '42501'; end if;
  return jsonb_build_object('give', app.can_give_cards(p_event_id), 'decide', app.can_write_results(p_event_id) or app.can_decide_results(p_event_id), 'cards', case when v_all then app.card_list(p_event_id) else '[]' end,
    'marks', (select app.card_marks(id) from public.result_sets where id = p_set_id and event_id = p_event_id),
    'changed', exists (select 1 from public.result_sets s join public.cards c on c.event_id = s.event_id and c.updated_at > s.published_at where s.event_id = p_event_id and s.status = 'published' and not exists (select 1 from public.result_sets o where o.event_id = s.event_id and o.version > s.version)));
end $$;
-- The last 12 months: a club's own events, every event in a State, and ARYA's national events.
create function public.card_register(p_org_id uuid) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
begin
  if not (app.can_run_series(p_org_id) or app.has_role(p_org_id, array['judge','results_approver','regatta_officer'])) then raise exception 'You cannot open these cards' using errcode = '42501'; end if;
  return (select coalesce(jsonb_agg(jsonb_build_object('event_id', e.id, 'event', e.name, 'date', e.start_date, 'host', h.name, 'race', c.race_no, 'helm', c.helm, 'sail_no', c.sail_no, 'kind', c.kind, 'status', c.status) order by e.start_date desc, c.race_no, c.given_at), '[]')
    from public.cards c join public.events e on e.id = c.event_id join public.orgs h on h.id = e.org_id where e.start_date > current_date - 365 and (e.org_id = p_org_id or e.state_id = p_org_id or (e.tier = 'national' and exists (select 1 from public.orgs o where o.id = p_org_id and o.type = 'national'))));
end $$;
-- Cards of the person who asks, or of someone they are the parent or guardian of.
create function public.my_cards() returns jsonb
language sql stable security definer set search_path = '' as $$
  select coalesce(jsonb_agg(jsonb_build_object('person_id', c.person_id, 'event', e.name, 'date', e.start_date, 'race', c.race_no, 'kind', c.kind, 'taken', c.taken, 'status', c.status, 'reason', c.reason) order by e.start_date desc, c.race_no), '[]')
  from public.cards c join public.events e on e.id = c.event_id where c.person_id is not null and app.speaks_for(c.person_id) is not null
$$;

-- On the results page anyone can see that a boat has a card in a race, and the code. Nothing else.
create or replace view public.result_lines_public with (security_barrier) as
  select n.id, n.set_id, n.fleet, n.rank, n.sail_no, w.name, k.code as class, n.club, n.gross, n.nett,
    (select jsonb_object_agg(c.race_no, jsonb_strip_nulls(jsonb_build_object('points', coalesce(t.points, x.points), 'code', coalesce(x.code, t.code), 'card', nullif(x.cards, 0), 'dropped', nullif(t.dropped, false))))
      from public.races c left join public.results t on t.race_id = c.id and t.entry_id = n.id left join public.result_cards x on x.race_id = c.id and x.entry_id = n.id where c.set_id = n.set_id and c.counted and (t.entry_id is not null or x.entry_id is not null)) as scores
  from public.result_entries n join public.results_public r on r.id = n.set_id and r.status <> 'withdrawn' join app.shown_names w on w.entry_id = n.id left join public.classes k on k.id = n.class_id;

-- ---------------------------------------------------------------- race day
alter function app.race_day(uuid) rename to race_day_places;
create function app.race_day(p_event uuid) returns jsonb
language sql stable security definer set search_path = '' as $$
  select app.race_day_places(p_event) || jsonb_build_object('give', app.can_give_cards(p_event), 'sails', app.sails_today(p_event), 'cards', case when app.can_give_cards(p_event) then app.card_list(p_event) else '[]' end, 'marks', app.card_marks(app.race_day_draft(p_event)))
$$;
create or replace function public.race_days() returns jsonb
language sql stable security definer set search_path = '' as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', e.id, 'name', e.name, 'start_date', e.start_date, 'end_date', e.end_date, 'start_time', e.start_time, 'venue', coalesce((select name from public.venues where id = e.venue_id), e.venue_text), 'host', o.name, 'officer', w.officer, 'judge', w.judge and not w.officer,
      'classes', (select coalesce(jsonb_agg(k.code order by k.sort), '[]') from public.classes k where k.id = any (e.class_ids)),
      'status', (select s.status from public.result_sets s where s.event_id = e.id and s.status <> 'replaced' order by s.version desc limit 1), 'races', (select count(distinct c.race_no) from public.races c where c.set_id = app.race_day_draft(e.id)),
      'entries', (select count(*) from public.result_entries n where n.set_id = app.race_day_draft(e.id))) order by e.start_date, e.start_time nulls first, e.name), '[]')
  from public.events e join public.orgs o on o.id = e.org_id cross join lateral (select app.can_write_results(e.id) as officer, app.can_give_cards(e.id) as judge) w
  where e.end_date >= current_date - 3 and e.start_date <= current_date + 8 and e.status <> 'withdrawn' and app.results_open(e.org_id) and (e.tier <> 'club' or app.area_source(e.org_id, 'results') = 'portal') and (w.officer or w.judge or app.sails_today(e.id))
$$;
create or replace function public.race_day(p_event_id uuid, p_race int default null) returns jsonb
language plpgsql security definer set search_path = '' as $$
begin
  if not (app.can_give_cards(p_event_id) or app.sails_today(p_event_id)) then raise exception 'You cannot open this race day' using errcode = '42501'; end if;
  if p_race is not null and app.race_day_draft(p_event_id) is not null then
    insert into public.race_day_people values (app.race_day_draft(p_event_id), auth.uid(), p_race, now()) on conflict (set_id, user_id) do update set race_no = excluded.race_no, seen_at = excluded.seen_at;
  end if;
  return app.race_day(p_event_id);
end $$;
create or replace function public.race_day_delete(p_event_id uuid, p_no int, p_version int, p_fleet text default '') returns jsonb
language plpgsql security definer set search_path = '' as $$
declare e public.events := app.race_day_ready(p_event_id, true); v_set uuid := app.race_day_draft(p_event_id); r record;
begin
  if exists (select 1 from public.cards where event_id = e.id and fleet = p_fleet and race_no = p_no and status <> 'overturned') then raise exception 'A boat has a card in this race. Take the card back first' using errcode = '22023'; end if;
  delete from public.races where set_id = v_set and fleet = p_fleet and race_no = p_no and version = p_version;
  if not found then return app.race_day(e.id) || jsonb_build_object('stale', true); end if;
  for r in select id from public.races where set_id = v_set and fleet = p_fleet and race_no > p_no order by race_no loop update public.races set race_no = race_no - 1, version = version + 1 where id = r.id; end loop;
  perform app.score_set(v_set);
  return app.race_day(e.id);
end $$;

-- ---------------------------------------------------------------- access
do $$
declare t text; r record;
begin
  foreach t in array array['card_rules','cards','result_cards'] loop
    execute format('alter table public.%I enable row level security', t); execute format('revoke all on public.%I from anon, authenticated', t); execute format('grant all on public.%I to service_role', t);
  end loop;
  for r in select p.oid::regprocedure as f, n.nspname from pg_proc p join pg_namespace n on n.oid = p.pronamespace
    where (n.nspname = 'public' and p.proname in ('save_card','decide_card','event_cards','card_register','my_cards')) or (n.nspname = 'app' and p.proname in ('can_give_cards','cards_ready','cards_set','card_steps','card_rule','apply_cards','score_places','score_set','results_problems_places','results_problems','follow_entry','follow_race','cards_changed','card_list','card_marks','race_day_places','race_day')) loop
    execute format('revoke execute on function %s from public, anon, authenticated', r.f);
    if r.nspname = 'public' then execute format('grant execute on function %s to authenticated', r.f); end if;
  end loop;
end $$;

insert into public.help_articles (org_id, slug, audience, category, title, body_md, status, sort)
select id, 'cards', 'public', 'Results', 'Yellow cards and umpire penalties', $md$Judges and race officers record these in the Portal, so the scores follow the rules without anyone working them out.

**Give a card:** on **Race day**, choose **Cards**, or hold a boat down and choose **Yellow card**. In the Portal, open the event under **Results** and look for **Cards**. Say which boat, which race, and if it took its penalty.

**Yellow flag for rule 42** (the sailing instructions have to say that Appendix P applies). The count starts again at each event.

- **1st:** the boat takes a turns penalty. If it does not, it scores DSQ in that race.
- **2nd:** it retires from the race and scores RET. If it does not, it scores DNE, which cannot be dropped.
- **3rd and later:** it retires and scores DNE. If it does not, it scores DNE in every race of the event.

**Umpire penalty:** the boat takes the penalty that was called. If it does not, it scores DSQ.

**If a card is contested**, choose **Contested**. The results cannot be final until someone says if the card stands.

**Who sees it:** the results page shows Y next to the race, and the code. A member sees their own cards in My sailing record. The judge's name and notes stay with the event's race officers and the State.

**Judges:** the host club gives a judge access under **Access**, with the role Judge.$md$, 'published', 90 from public.orgs where type = 'national';
