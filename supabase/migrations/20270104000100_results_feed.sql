-- Results from a club's own system through the Feed, or read from mySailingResults, for clubs that do not type them in the Portal (John, 23 Dec).

alter table public.club_data_config drop constraint club_data_config_source_check;
alter table public.club_data_config add constraint club_data_config_source_check check (source in ('portal','feed') or (source = 'msr' and area in ('events','results')));
alter table public.sync_keys drop constraint sync_keys_scopes_check;
alter table public.sync_keys add constraint sync_keys_scopes_check check (scopes <@ array['club','officials','events','status','memberships','boats','results'] and cardinality(scopes) > 0);
alter table public.result_sets add column source_hash text, add column source_note text check (length(source_note) <= 300);   -- what was sent, to know when it is the same again; and what to look at

-- When each event was last read from mySailingResults. Only the service uses it.
create table public.msr_result_reads (event_id uuid primary key references public.events(id) on delete cascade, read_at timestamptz not null default now());
alter table public.msr_result_reads enable row level security;
revoke all on public.msr_result_reads from anon, authenticated;
grant all on public.msr_result_reads to service_role;

-- ---------------------------------------------------------------- one event's results, whoever sent them
-- p: what app.write_set takes, and check: the nett scores the sender has, in the order of the entries.
-- The same results again change nothing. Nobody is asked about a helm we do not know: they are a guest until a member with that name is found.
create function app.take_results(p_event uuid, p jsonb, p_source text, p_final boolean) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare e public.events; l public.result_sets; v_id uuid; v_live boolean; v_first boolean; v_hash text := md5((p - array['reason','reason_code','check'])::text); v_warning text; v_n int;
begin
  select * into e from public.events where id = p_event for update;
  if e.status = 'withdrawn' then raise exception 'This event is cancelled' using errcode = '22023'; end if;
  if e.start_date > (now() at time zone e.time_zone)::date then raise exception 'This event has not started' using errcode = '22023'; end if;
  select * into l from public.result_sets where event_id = e.id and status <> 'replaced' order by version desc limit 1;
  v_first := l.id is null;
  if l.source_hash = v_hash and l.status <> 'draft' and not (l.status = 'provisional' and p_final and l.comment is null) then
    return jsonb_build_object('status', 'unchanged', 'results_status', l.status, 'version', l.version);
  end if;
  if l.source_hash = v_hash and l.status = 'provisional' then v_id := l.id;
  else
    if l.status = 'submitted' then perform app.back_to_host(l.id, null); end if;
    v_live := exists (select 1 from public.result_sets where event_id = e.id and status = 'published');
    if v_live and not p_final then raise exception 'These results are final already. To correct them, send them as final and say what changed' using errcode = '22023'; end if;
    v_id := app.save_results(e.id, p || case when v_live then jsonb_build_object('reason_code', coalesce(nullif(p ->> 'reason_code', ''), 'data_fix'), 'reason', coalesce(nullif(btrim(p ->> 'reason'), ''), 'Corrected by the club')) else '{}'::jsonb end, p_source);
    update public.result_entries set is_guest = true where set_id = v_id and person_id is null;
    select count(*) into v_n from jsonb_array_elements(p -> 'entries') with ordinality x(v, i) join public.result_entries n on n.set_id = v_id and n.sail_no = upper(app.clean(x.v, 'sail_no')) and app.plain_name(n.helm) = app.plain_name(x.v ->> 'helm') and n.fleet = coalesce(app.clean(x.v, 'fleet'), '')
      where jsonb_typeof(p -> 'check' -> (x.i::int - 1)) = 'number' and abs((p -> 'check' ->> (x.i::int - 1))::numeric - coalesce(n.nett, 0)) > 0.06;
    update public.result_sets set source_hash = v_hash, source_note = case when v_n > 0 then v_n || case when v_n = 1 then ' boat has' else ' boats have' end || ' another nett score where these results come from. Check the format' end where id = v_id;
  end if;
  if p_final then
    begin perform app.finish_results(v_id);
    exception when sqlstate '22023' then
      v_warning := sqlerrm;
      if not coalesce(v_live, false) and (select status from public.result_sets where id = v_id) = 'draft' then
        begin perform app.post_results(v_id); exception when sqlstate '22023' then null; end;
      end if;
    end;
  else perform app.post_results(v_id); end if;
  select * into l from public.result_sets where id = v_id;
  return jsonb_strip_nulls(jsonb_build_object('status', case when v_first then 'created' else 'updated' end, 'results_status', l.status, 'version', l.version, 'not_matched', (select count(*) from public.result_entries where set_id = v_id and person_id is null), 'warning', coalesce(v_warning, l.source_note)));
end $$;

-- ---------------------------------------------------------------- the Feed
-- A row is one event: {ext_id or event_id, final, format, report, protest_until, hearing_open, reason, reason_code, deleted,
--   entries: [{ref, sail_no, helm, class, club, fleet, crew, arya_no}], races: [{no, fleet, type, weight, status, order: [ref], results: [{ref, place, code, points}]}]}.
-- ref is any short name for the boat in this row. Left out, it is the sail number.
create function app.feed_races(p jsonb) returns jsonb
language plpgsql immutable set search_path = '' as $$
declare v_refs text[]; v_races jsonb := '[]'; c jsonb; x jsonb; v_list jsonb; v_place jsonb; v_ref text; v_at int; i int;
begin
  if jsonb_typeof(p -> 'entries') is distinct from 'array' or jsonb_typeof(p -> 'races') is distinct from 'array' then raise exception 'Send entries and races, each one a list' using errcode = '22023'; end if;
  select array_agg(coalesce(nullif(v ->> 'ref', ''), v ->> 'sail_no', '') order by o) into v_refs from jsonb_array_elements(p -> 'entries') with ordinality a(v, o);
  if (select count(distinct r) from unnest(v_refs) r) < cardinality(v_refs) then raise exception 'Two entries have the same ref, or the same sail number and no ref' using errcode = '22023'; end if;
  for c in select * from jsonb_array_elements(p -> 'races') loop
    v_list := '[]'; v_place := '{}'; i := 0;
    for v_ref in select jsonb_array_elements_text(coalesce(c -> 'order', '[]')) loop
      i := i + 1; v_at := array_position(v_refs, v_ref);
      if v_at is null then raise exception 'Race %: % is not in the entries', c ->> 'no', v_ref using errcode = '22023'; end if;
      v_place := v_place || jsonb_build_object(v_at::text, i);
    end loop;
    for x in select * from jsonb_array_elements(coalesce(c -> 'results', '[]')) loop
      v_ref := coalesce(x ->> 'ref', x ->> 'sail_no', ''); v_at := array_position(v_refs, v_ref);
      if v_at is null then raise exception 'Race %: % is not in the entries', c ->> 'no', v_ref using errcode = '22023'; end if;
      if v_place ? v_at::text and upper(coalesce(x ->> 'code', '')) not in ('SCP','ZFP','DPI','RDG','') then raise exception 'Race %: % is in order and has the code %. Leave it out of order', c ->> 'no', v_ref, x ->> 'code' using errcode = '22023'; end if;
      v_list := v_list || jsonb_strip_nulls(jsonb_build_object('e', v_at - 1, 'place', coalesce(x -> 'place', v_place -> v_at::text), 'code', x -> 'code', 'points', x -> 'points'));
      v_place := v_place - v_at::text;
    end loop;
    v_list := v_list || coalesce((select jsonb_agg(jsonb_build_object('e', k::int - 1, 'place', v)) from jsonb_each(v_place) u(k, v)), '[]');
    v_races := v_races || jsonb_build_array(jsonb_strip_nulls(jsonb_build_object('no', c -> 'no', 'fleet', c -> 'fleet', 'type', c -> 'type', 'weight', c -> 'weight', 'status', c -> 'status')) || jsonb_build_object('results', v_list));
  end loop;
  return v_races;
end $$;

create function public.svc_feed_results(p_club uuid, p_rows jsonb) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare r jsonb; e public.events; s public.result_sets; v_out jsonb := '[]'; v_ext text; v_format uuid;
begin
  if not app.results_open(p_club) then return jsonb_build_object('error', 'RESULTS_CLOSED'); end if;
  perform set_config('app.source', 'feed', true);
  for r in select * from jsonb_array_elements(p_rows) loop
    v_ext := coalesce(r ->> 'ext_id', r ->> 'event_id'); e := null; v_format := null;
    begin
      if coalesce(v_ext, '') = '' then v_out := v_out || app.reject(null, 'EXT_ID_MISSING', 'Every row needs the event''s ext_id, or the event_id that GET /status gives'); continue; end if;
      select * into e from public.events where org_id = p_club and case when r ? 'event_id' then id = (r ->> 'event_id')::uuid else ext_id = v_ext end;
      if e.id is null then v_out := v_out || app.reject(v_ext, 'UNKNOWN_EVENT', 'Your club has no event with this id. Send it to /events first'); continue; end if;
      if r ->> 'deleted' = 'true' then
        select * into s from public.result_sets where event_id = e.id and status not in ('replaced','draft') order by version desc limit 1;
        if s.id is null or s.status = 'withdrawn' then v_out := v_out || jsonb_build_object('ext_id', v_ext, 'id', e.id, 'status', 'unchanged'); continue; end if;
        if e.tier <> 'club' and s.status <> 'provisional' then v_out := v_out || app.reject(v_ext, 'TIER_NOT_ALLOWED', 'Ask your State to take down the results of this event'); continue; end if;
        update public.result_sets set status = 'withdrawn', reason = coalesce(left(nullif(btrim(r ->> 'reason'), ''), 500), 'Taken down by the club') where event_id = e.id and status in ('provisional','published');
        perform app.results_note(s.id, 'results_withdrawn', r ->> 'reason'); perform app.score_series_of(e.id);
        v_out := v_out || jsonb_build_object('ext_id', v_ext, 'id', e.id, 'status', 'updated', 'results_status', 'withdrawn'); continue;
      end if;
      if nullif(r ->> 'format', '') is not null then
        select id into v_format from public.racing_formats where active and (org_id = p_club or org_id is null) and lower(r ->> 'format') in (lower(name), lower(ext_ref)) order by org_id nulls last limit 1;
        if v_format is null then v_out := v_out || app.reject(v_ext, 'UNKNOWN_FORMAT', 'Unknown format: ' || (r ->> 'format') || '. Use the name of a format in Portal > Results, or its name in your own system'); continue; end if;
      end if;
      v_out := v_out || (jsonb_build_object('ext_id', v_ext, 'id', e.id) || app.take_results(e.id, jsonb_strip_nulls(jsonb_build_object('format_id', v_format, 'report', r -> 'report', 'protest_until', r -> 'protest_until', 'hearing_open', r -> 'hearing_open', 'reason', r -> 'reason', 'reason_code', r -> 'reason_code',
        'external_ref', r -> 'ext_id')) || jsonb_build_object('entries', r -> 'entries', 'races', app.feed_races(r)), 'feed', coalesce(r ->> 'final' = 'true', false)));
    exception
      when sqlstate '22023' then v_out := v_out || app.reject(v_ext, 'INVALID_FIELD', sqlerrm);
      when check_violation then v_out := v_out || app.reject(v_ext, 'INVALID_FIELD', 'reason_code is scoring_error, protest_decision, redress, appeal_decision or data_fix');
      when invalid_datetime_format or datetime_field_overflow or invalid_text_representation or numeric_value_out_of_range then v_out := v_out || app.reject(v_ext, 'INVALID_FORMAT', 'Check the numbers, true or false values, and that times are such as 2027-01-31T17:00:00+11:00');
    end;
  end loop;
  return app.feed_summary(p_club, 'results', v_out);
end $$;

-- The same as before, and results: a club's system hears when the State approves them or sends them back.
drop function public.svc_feed_status(uuid, timestamptz, boolean, boolean);
create function public.svc_feed_status(p_club uuid, p_since timestamptz, p_members boolean default false, p_boats boolean default false, p_results boolean default false) returns jsonb
language sql stable security definer set search_path = '' as $$
  select jsonb_build_object('as_of', now(),
    'events', coalesce((select jsonb_agg(jsonb_build_object('ext_id', e.ext_id, 'id', e.id, 'name', e.name, 'tier', e.tier, 'status', e.status,
        'start_date', e.start_date, 'end_date', e.end_date, 'updated_at', e.updated_at) order by e.updated_at)
      from public.events e left join public.schedules s on s.id = e.schedule_id
      where e.org_id = p_club and e.updated_at > p_since and (s.id is null or s.status = 'published')), '[]'),
    'rejected', coalesce((select jsonb_agg(jsonb_build_object('at', l.at, 'area', l.area, 'rows', l.reasons) order by l.at)
      from public.sync_log l where l.club_id = p_club and l.at > p_since and l.rejected > 0), '[]'))
  || case when p_members then jsonb_build_object('memberships', coalesce((
      select jsonb_agg(jsonb_build_object('ext_id', m.ext_id, 'id', m.id, 'season', s.label, 'membership_status', m.status, 'arya_no', p.arya_no,
          'note', case when m.status = 'returned' then (select a.comment from public.approvals a where a.entity_id = m.id and a.process_code = 'MEMBER_REG' order by a.decided_at desc limit 1) end,
          'updated_at', greatest(m.updated_at, p.updated_at)) order by m.updated_at)
      from public.memberships m join public.seasons s on s.id = m.season_id join public.state_members sm on sm.id = m.state_member_id join public.people p on p.id = sm.person_id
      where m.club_id = p_club and s.end_date > current_date - interval '12 months' and greatest(m.updated_at, p.updated_at) > p_since), '[]')) else '{}'::jsonb end
  || case when p_boats then jsonb_build_object('boats', coalesce((
      select jsonb_agg(jsonb_build_object('ext_id', c.ext_id, 'id', c.boat_id, 'registration', app.boat_registration(c.boat_id, c.state_id), 'sail_no', app.sail_no(c.boat_id),
          'owner_status', app.owner_status(c.boat_id, c.club_id), 'note', b.class_note, 'updated_at', app.boat_changed(c.boat_id, c.club_id)) order by c.created_at)
      from public.club_boats c join public.boats b on b.id = c.boat_id
      where c.club_id = p_club and c.ended_at is null and app.boat_changed(c.boat_id, c.club_id) > p_since), '[]')) else '{}'::jsonb end
  || case when p_results then jsonb_build_object('results', coalesce((
      select jsonb_agg(jsonb_build_object('ext_id', e.ext_id, 'id', e.id, 'version', t.version, 'results_status', t.status, 'note', t.comment, 'updated_at', t.updated_at) order by t.updated_at)
      from public.events e cross join lateral (select * from public.result_sets x where x.event_id = e.id and x.status not in ('replaced','draft') order by x.version desc limit 1) t
      where e.org_id = p_club and t.updated_at > p_since), '[]')) else '{}'::jsonb end
$$;

-- ---------------------------------------------------------------- mySailingResults
-- Club events whose results are kept there: every hour for two weeks after the event, because corrections come then, and once a week for a year.
create function public.svc_msr_results_due(p_limit int default 25) returns jsonb
language sql stable security definer set search_path = '' as $$
  select coalesce(jsonb_agg(jsonb_build_object('event', id, 'msr_event_id', msr) order by at nulls first, end_date desc), '[]') from (
    select e.id, e.end_date, substring(e.results_url from '^https://mysailingresults\.com/results/([0-9]+)$')::bigint as msr, d.read_at as at
    from public.events e join public.orgs o on o.id = e.org_id left join public.msr_result_reads d on d.event_id = e.id
    where e.tier = 'club' and e.status <> 'withdrawn' and e.end_date between current_date - 365 and current_date + 1 and e.results_url ~ '^https://mysailingresults\.com/results/[0-9]+$'
      and o.status = 'active' and app.area_source(e.org_id, 'results') = 'msr' and app.results_open(e.org_id)
      and (d.read_at is null or d.read_at < now() - case when e.end_date > current_date - 14 then interval '50 minutes' else interval '7 days' end)
    order by d.read_at nulls first, e.end_date desc limit p_limit) x
$$;
-- p: {entries, races, check}, or null when it could not be read. Provisional for the first three days.
create function public.svc_msr_results(p_event uuid, p jsonb) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare e public.events; v_out jsonb; v_format uuid;
begin
  select * into e from public.events where id = p_event;
  if e.id is null or app.area_source(e.org_id, 'results') <> 'msr' or not app.results_open(e.org_id) then return jsonb_build_object('status', 'rejected'); end if;
  insert into public.msr_result_reads values (e.id, clock_timestamp()) on conflict (event_id) do update set read_at = excluded.read_at;
  if p is null then return jsonb_build_object('status', 'rejected'); end if;
  perform set_config('app.source', 'msr', true);
  -- They do not say how the day was sailed. The series says it, or else the event's name.
  if not exists (select 1 from app.handicap_rules(e.id) h where h.series_id is not null) then
    select id into v_format from public.racing_formats where org_id is null and name = case when e.name ~* 'handicap' then 'Handicap' when e.name ~* 'hybrid' then 'Hybrid 2-5' when e.name ~* 'pursuit' then 'Pursuit' else 'Scratch' end;
  end if;
  begin
    v_out := app.take_results(e.id, p || jsonb_strip_nulls(jsonb_build_object('format_id', v_format, 'external_ref', substring(e.results_url from '[0-9]+$'), 'reason', 'Corrected on mySailingResults')), 'msr', e.end_date <= current_date - 3);
  exception when sqlstate '22023' then v_out := app.reject(coalesce(e.ext_id, e.id::text), 'INVALID_FIELD', e.name || ': ' || sqlerrm);
  end;
  if v_out ->> 'status' <> 'unchanged' then
    insert into public.sync_log (club_id, area, source, created, updated, unchanged, rejected, reasons) values (e.org_id, 'results', 'msr', (v_out ->> 'status' = 'created')::int, (v_out ->> 'status' = 'updated')::int, 0, (v_out ->> 'status' = 'rejected')::int, case when v_out ->> 'status' = 'rejected' then jsonb_build_array(v_out - 'status' - 'help') else '[]' end);
  end if;
  return v_out;
end $$;
create or replace function app.run_msr_read() returns void
language plpgsql security definer set search_path = '' as $$
begin
  if jsonb_array_length(public.svc_msr_read_clubs()) > 0 or jsonb_array_length(public.svc_msr_results_due(1)) > 0 then perform app.call_function('msr-read'); end if;
end $$;

-- ---------------------------------------------------------------- members who are added after their results
-- Only for results that nobody checks by hand. A match changes no score, and the name then shows as that person chose.
create function app.rematch_results() returns int
language plpgsql security definer set search_path = '' as $$
declare n record; v_person uuid; v_events uuid[] := '{}'; v_n int := 0; v_event uuid;
begin
  for n in select t.id, t.helm, t.sail_no, t.class_id, t.club, s.event_id, e.org_id from public.result_entries t join public.result_sets s on s.id = t.set_id join public.events e on e.id = s.event_id
    where t.person_id is null and t.helm <> 'Name withheld' and s.source in ('feed','msr') and s.status in ('provisional','submitted','published') and e.end_date > current_date - 400 loop
    v_person := app.match_helm(n.event_id, n.helm, null, n.sail_no, n.class_id, n.club);
    if v_person is null then continue; end if;
    begin
      update public.result_entries set person_id = v_person, is_guest = false, boat_id = app.match_boat(v_person, n.class_id, n.sail_no, n.org_id) where id = n.id;
      v_n := v_n + 1; v_events := v_events || n.event_id;
    exception when unique_violation then null; end;   -- someone else in these results is that person
  end loop;
  for v_event in select distinct unnest(v_events) loop perform app.score_series_of(v_event); end loop;
  return v_n;
end $$;
select cron.schedule('rya-match-results', '50 16 * * *', 'select app.rematch_results()');

revoke execute on function app.take_results(uuid, jsonb, text, boolean), app.feed_races(jsonb), app.rematch_results(), app.run_msr_read(), public.svc_feed_results(uuid, jsonb), public.svc_feed_status(uuid, timestamptz, boolean, boolean, boolean), public.svc_msr_results_due(int), public.svc_msr_results(uuid, jsonb) from public, anon, authenticated;
grant execute on function public.svc_feed_results(uuid, jsonb), public.svc_feed_status(uuid, timestamptz, boolean, boolean, boolean), public.svc_msr_results_due(int), public.svc_msr_results(uuid, jsonb) to service_role;

update public.help_articles set body_md = body_md || $md$

**Clubs with their own system** can send results through the Feed, or have them read from mySailingResults. A State admin switches it on in the club's **Data and keys**. Those results are changed where they come from.$md$ where slug = 'race-results';
update public.help_articles set body_md = body_md || $md$

### Results closed
Your State has not opened results yet. Nothing you send is kept until it does.

### Unknown event
Your club has no event with this `ext_id`. Send the event to `/events` first. For an event your State entered, use the `event_id` that `/status` gives.

### Unknown format
Use the name of a format in **Portal > Results**, or the name you gave it there for your own system.$md$ where slug = 'feed-errors';
