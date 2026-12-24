-- Rankings only for the classes a club sails, and never for General: its boats differ, so a place in it compares nothing.
alter table public.classes add column ranked boolean not null default true;
update public.classes set ranked = false where code = 'GEN';
delete from public.ranking_rules r using public.classes k where k.id = r.class_id and not k.ranked;
delete from public.ranking_snapshots s using public.classes k where k.id = s.class_id and not k.ranked;

-- How many results count. 0: no ranking. A club that has not chosen its classes can have any of them.
create or replace function app.ranking_best(p_org uuid, p_class uuid) returns int
language sql stable security definer set search_path = '' as $$
  select case when not exists (select 1 from public.classes k where k.id = p_class and k.ranked) then 0
    when o.type = 'state' then coalesce((select r.best_n from public.ranking_rules r where r.org_id = o.id and r.level = 'state' and (r.class_id = p_class or r.class_id is null) order by r.class_id nulls last limit 1), 4)
    when o.type = 'club' and exists (select 1 from public.org_classes c where c.org_id = o.id) and not exists (select 1 from public.org_classes c where c.org_id = o.id and c.class_id = p_class) then 0
    when o.type = 'club' then coalesce((select r.best_n from public.ranking_rules r where r.org_id in (o.id, o.state_id) and r.level = 'club' and (r.class_id = p_class or r.class_id is null) order by r.org_id = o.id desc, r.class_id nulls last limit 1), 0) else 0 end
  from public.orgs o where o.id = p_org
$$;

-- Each class that has a ranking, with its first ten. A class the club sails is listed before anyone is in it.
create or replace function public.ranking_list(p_org_id uuid) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare o public.orgs;
begin
  if not app.can_run_series(p_org_id) then raise exception 'You cannot open these rankings' using errcode = '42501'; end if;
  select * into o from public.orgs where id = p_org_id;
  return jsonb_build_object('open', app.results_open(o.id), 'mine', (select coalesce(jsonb_agg(jsonb_build_object('level', r.level, 'class_id', r.class_id, 'best', r.best_n)), '[]') from public.ranking_rules r where r.org_id = o.id),
    'state', (select coalesce(jsonb_agg(jsonb_build_object('class_id', r.class_id, 'best', r.best_n)), '[]') from public.ranking_rules r where o.type = 'club' and r.org_id = o.state_id and r.level = 'club'),
    'sails', (select coalesce(jsonb_agg(c.class_id), '[]') from public.org_classes c where c.org_id = o.id),
    'rankings', (select coalesce(jsonb_agg(jsonb_build_object('class_id', k.id, 'code', k.code, 'at', s.computed_at, 'best', b.best, 'people', n.people,
        'lines', (select coalesce(jsonb_agg(jsonb_build_object('rank', l.rank, 'helm', l.helm, 'sail_no', l.sail_no, 'total', l.total) order by l.rank, l.family_name), '[]')
          from (select e.rank, p.given_name || ' ' || p.family_name as helm, p.family_name, e.sail_no, e.total from public.ranking_entries e join public.people p on p.id = e.person_id where e.snapshot_id = s.id order by e.rank, p.family_name limit 10) l)) order by k.sort, k.code), '[]')
      from public.classes k cross join lateral (select app.ranking_best(o.id, k.id) as best) b
      left join lateral (select x.id, x.computed_at from public.ranking_snapshots x left join public.seasons y on y.id = x.season_id where x.org_id = o.id and x.class_id = k.id and x.source = 'local' and (y.id is null or current_date between y.start_date and y.end_date) order by x.computed_at desc limit 1) s on true
      cross join lateral (select count(*) as people from public.ranking_entries e where e.snapshot_id = s.id) n
      where k.active and b.best > 0 and (n.people > 0 or (o.type = 'club' and exists (select 1 from public.org_classes c where c.org_id = o.id and c.class_id = k.id)))));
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
  insert into public.ranking_rules (org_id, level, class_id, best_n) select o.id, p_level, nullif(x ->> 'class_id', '')::uuid, (x ->> 'best')::int from jsonb_array_elements(p_rules) x
  on conflict (org_id, level, class_id) do update set best_n = excluded.best_n where ranking_rules.best_n <> excluded.best_n;
  -- A State's rule for clubs reaches them at night. There can be many.
  return case when o.type = 'state' and p_level = 'club' then 0 else app.rank_org(o.id) end;
exception
  when check_violation or not_null_violation or invalid_text_representation or numeric_value_out_of_range or foreign_key_violation then raise exception 'Each number is from 0 to 200' using errcode = '22023';
end $$;

update public.help_articles set body_md = replace(body_md, 'Your club, or your State, says how many races count.', 'Your club, or your State, says how many races count. There is one ranking for each class the club sails.') || E'\n\nThere is no ranking for General, because its boats are of different kinds.'
  where slug = 'rankings' and body_md not like '%no ranking for General%';
