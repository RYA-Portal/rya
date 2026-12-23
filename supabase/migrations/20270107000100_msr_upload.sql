-- Phase 3, step 9: a club's published results go on to mySailingResults, for clubs whose events the Portal sends there.
-- Design: mysailingresults-integration.md, "Results upload". Each upload is the full table for one class and replaces the one before.
alter table public.msr_event_links
  add column results_set_id uuid references public.result_sets(id) on delete set null,   -- the version last looked at
  add column results_state text check (results_state in ('working','waiting','sent','needs_review','failed')),
  add column results_hash text, add column results_url text, add column results_synced_at timestamptz, add column results_error text,
  add column results_attempts int not null default 0, add column results_next_at timestamptz,
  add column results_unsure boolean not null default false;     -- no clear answer last time: look before sending again

-- What to send, or why it cannot go. Names as each person chose, as on our own pages.
create function app.msr_results_body(p_set uuid, p_class uuid) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare s public.result_sets; e public.events; v_link public.msr_event_links; v_ids uuid[]; v_races int; v_boats jsonb; v_type int;
begin
  select * into s from public.result_sets where id = p_set; select * into e from public.events where id = s.event_id; select * into v_link from public.msr_event_links where event_id = e.id and class_id = p_class;
  if s.format ->> 'system' <> 'low' then return jsonb_build_object('problem', 'mySailingResults takes low point results only. Upload these there by hand'); end if;
  if (select count(distinct fleet) from public.result_entries where set_id = s.id and class_id = p_class) > 1 then return jsonb_build_object('problem', 'mySailingResults takes one fleet for each class. Upload these there by hand'); end if;
  if exists (select 1 from public.result_entries where set_id = s.id and class_id is null) then return jsonb_build_object('problem', 'A boat has no class. Correct the results'); end if;
  select array_agg(id) into v_ids from public.result_entries where set_id = s.id and class_id = p_class;
  if coalesce(cardinality(v_ids), 0) = 0 then return '{}'; end if;   -- nobody sailed this class
  if cardinality(v_ids) < 2 then return jsonb_build_object('problem', 'mySailingResults needs at least 2 boats'); end if;
  with q as (select x.*, dense_rank() over (order by x.race_no) as no from app.score_races(s.id, s.format, 'all', v_ids) x),
  b as (select q.entry_id, sum(q.points) filter (where not q.dropped) as nett, jsonb_object_agg('r' || q.no, trim_scale(q.points)) as races, jsonb_agg(q.no order by q.no) filter (where q.dropped) as dropped,
      jsonb_object_agg('r' || q.no, case q.code when 'DUTY' then 'RDGa' when 'RDG' then 'RDGf' when 'DGM' then 'DNE' else q.code end) filter (where q.code is not null) as codes from q group by q.entry_id),
  -- With other classes in the races, the class is scored and ordered on its own.
  r as (select b.*, n.sail_no, w.name, n.club, n.person_id, k.code as class, row_number() over (order by b.nett, n.rank, n.sail_no) as nth, rank() over (order by b.nett, n.rank) as place from b join public.result_entries n on n.id = b.entry_id join app.shown_names w on w.entry_id = n.id join public.classes k on k.id = n.class_id)
  select (select max(q.no) from q), jsonb_agg(jsonb_strip_nulls(jsonb_build_object('position', r.place, 'name', r.name, 'sail_number', r.sail_no, 'country', case when r.person_id is not null then 'AUS' end, 'club', r.club, 'boat_design', r.class, 'races', r.races, 'race_codes', r.codes, 'discarded_races', coalesce(r.dropped, '[]'))) order by r.nth)
    into v_races, v_boats from r;
  if v_races is null then return jsonb_build_object('problem', 'No race counts'); end if;
  select t.msr_event_type_id into v_type from public.msr_event_type_map t left join public.club_series c on c.id = e.series_id where t.scoring = coalesce(c.scoring, 'none') and t.is_championship = coalesce(c.is_championship, false);
  return jsonb_build_object('body', jsonb_build_object('event_id', v_link.msr_event_id, 'result_date', e.end_date, 'race_count', v_races, 'competitors', v_boats) || case when v_type in (5, 11) then '{"scoring_system":"single_fleet_handicap"}'::jsonb else '{}'::jsonb end);
end $$;

-- Published results of a club's own events that mySailingResults does not have yet.
create function app.msr_uploads() returns table (event_id uuid, class_id uuid, club_id uuid, set_id uuid, key_ref text)
language sql stable security definer set search_path = '' as $$
  select l.event_id, l.class_id, e.org_id, r.id, c.api_key_ref
  from public.msr_event_links l join public.events e on e.id = l.event_id and e.tier = 'club' and e.status <> 'withdrawn' join public.result_sets r on r.event_id = e.id and r.status = 'published'
  join public.club_msr_config c on c.club_id = e.org_id and c.enabled and c.key_status <> 'rejected' and c.api_key_ref is not null
  where l.msr_event_id is not null and l.msr_status = 'published' and app.area_source(e.org_id, 'events') = 'portal' and app.area_source(e.org_id, 'results') <> 'msr' and app.results_open(e.org_id)
    and (l.results_set_id is distinct from r.id or (l.results_state = 'waiting' and l.results_next_at <= now()) or (l.results_state = 'working' and l.results_next_at < now() - interval '10 minutes'))
$$;

create function public.svc_msr_upload_claim(p_limit int default 10) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare u record; l public.msr_event_links; v jsonb; v_hash text; v_out jsonb := '[]';
begin
  for u in select * from app.msr_uploads() x order by x.event_id limit p_limit loop
    select * into l from public.msr_event_links where event_id = u.event_id and class_id = u.class_id for update skip locked;
    if l.event_id is null then continue; end if;
    v := app.msr_results_body(u.set_id, u.class_id); v_hash := md5((v -> 'body')::text);
    if v ? 'problem' then
      update public.msr_event_links set results_set_id = u.set_id, results_state = 'needs_review', results_error = v ->> 'problem', results_attempts = 0 where event_id = u.event_id and class_id = u.class_id; continue;
    elsif not v ? 'body' then
      update public.msr_event_links set results_set_id = u.set_id, results_state = null, results_error = null where event_id = u.event_id and class_id = u.class_id; continue;
    elsif v_hash = l.results_hash and not l.results_unsure then
      update public.msr_event_links set results_set_id = u.set_id, results_state = 'sent', results_error = null where event_id = u.event_id and class_id = u.class_id; continue;
    end if;
    update public.msr_event_links set results_state = 'working', results_next_at = now(), results_attempts = case when results_set_id is not distinct from u.set_id then results_attempts + 1 else 1 end,
      results_unsure = results_unsure or results_state is not distinct from 'working', results_set_id = u.set_id
    where event_id = u.event_id and class_id = u.class_id returning * into l;
    v_out := v_out || jsonb_build_object('event', u.event_id, 'class', u.class_id, 'set', u.set_id, 'key_ref', u.key_ref, 'hash', v_hash, 'look_first', l.results_unsure, 'body', v -> 'body');
  end loop;
  return v_out;
end $$;

create function public.svc_msr_upload_result(p_event uuid, p_class uuid, p_set uuid, p_http int, p_hash text, p_body jsonb) returns text
language plpgsql security definer set search_path = '' as $$
declare l public.msr_event_links; v_club uuid; v_ref text; v_next text; v_wait interval; v_err text; v_to text; v_org uuid;
begin
  select * into l from public.msr_event_links where event_id = p_event and class_id = p_class and results_state = 'working' and results_set_id = p_set for update;
  if l.event_id is null then return 'ignored'; end if;
  select e.org_id, c.api_key_ref into v_club, v_ref from public.events e join public.club_msr_config c on c.club_id = e.org_id where e.id = p_event;
  insert into public.integration_log (direction, system, endpoint, entity, entity_id, status, payload_hash) values ('out', 'msr', 'results-upload', 'event', p_event::text, p_http, p_hash);
  v_err := left(coalesce(p_body ->> 'error', p_body ->> 'message', case when p_http = 0 then 'No answer' else 'HTTP ' || p_http end) || coalesce(' ' || coalesce(p_body -> 'errors', p_body -> 'fields')::text, ''), 500);
  if p_http in (200, 201) then
    v_next := 'sent'; v_err := null;
    update public.club_msr_config set last_ok_at = now(), key_status = 'ok' where club_id = v_club;
  elsif p_http = 401 then
    -- The key is wrong for everything. It waits until the settings are saved again: see svc_msr_result.
    v_next := 'waiting';
    update public.club_msr_config set key_status = 'rejected' where key_status <> 'rejected' and (club_id = v_club or api_key_ref = v_ref);
    if found then
      select case when v_ref = 'MSR_API_KEY_PORTAL' then n.id else v_club end into v_org from public.orgs n where n.type = 'national';
      for v_to in select u.* from app.org_recipients(v_org, array[case when v_ref = 'MSR_API_KEY_PORTAL' then 'system_admin' else 'club_admin' end]) u loop
        perform app.queue_email('MSR_KEY_REJECTED', v_org, v_to, jsonb_build_object('club', case when v_ref = 'MSR_API_KEY_PORTAL' then 'every club' else (select name from public.orgs where id = v_club) end), 'org', v_club, now()::date::text);
      end loop;
    end if;
  elsif p_http = 0 or p_http >= 500 or p_http = 429 then
    v_wait := case l.results_attempts when 1 then interval '5 minutes' when 2 then interval '15 minutes' when 3 then interval '1 hour' else interval '6 hours' end;
    v_next := case when l.results_attempts >= 8 then 'failed' else 'waiting' end;
  else v_next := 'needs_review'; end if;   -- 403: the key may not upload results. 404, 409, 413 and 422: something about this event
  update public.msr_event_links set results_state = v_next, results_error = v_err, results_next_at = now() + coalesce(v_wait, interval '0'), results_unsure = p_http = 0 or p_http >= 500,
    results_hash = case when v_next = 'sent' then p_hash else results_hash end, results_synced_at = case when v_next = 'sent' then now() else results_synced_at end,
    results_url = case when v_next = 'sent' then coalesce(case when p_body ->> 'results_url' ~ '^/' then 'https://mysailingresults.com' || (p_body ->> 'results_url') when p_body ->> 'results_url' ~ '^https://' then p_body ->> 'results_url' end, results_url) else results_url end
  where event_id = p_event and class_id = p_class;
  if v_next in ('failed','needs_review') then perform app.log_fault(case v_next when 'failed' then 'error' else 'warn' end, 'integration', 'MSR_RESULTS_' || p_http, 'mySailingResults, results: ' || v_err, v_club); end if;
  return v_next;
end $$;

-- After someone has put right what stopped it.
create function public.msr_results_again(p_event_id uuid) returns void
language plpgsql security definer set search_path = '' as $$
begin
  if not app.can_write_results(p_event_id) then raise exception 'You cannot send these results' using errcode = '42501'; end if;
  update public.msr_event_links set results_set_id = null, results_hash = null, results_state = null, results_error = null, results_attempts = 0, results_unsure = false where event_id = p_event_id and results_state is distinct from 'working';
end $$;
-- Every night: someone changed how their name shows, or a helm was matched to a member, so the table is sent again.
create function app.recheck_msr_results() returns int
language sql security definer set search_path = '' as $$
  with c as (update public.msr_event_links l set results_set_id = null from public.result_sets r
    where r.id = l.results_set_id and r.status = 'published' and l.results_state = 'sent' and md5((app.msr_results_body(r.id, l.class_id) -> 'body')::text) is distinct from l.results_hash returning 1)
  select count(*)::int from c
$$;
select cron.schedule('rya-msr-results', '56 16 * * *', 'select app.recheck_msr_results()');

create or replace function app.run_senders(p_what text) returns void
language plpgsql security definer set search_path = '' as $$
begin
  if p_what = 'email' and app.setting('email_mode') = '"send"' and exists (select 1 from public.email_outbox
    where (status = 'pending' and next_attempt_at <= now()) or (status = 'sending' and claimed_at < now() - interval '10 minutes')) then
    perform app.call_function('send-email');
  elsif p_what = 'msr' and (exists (select 1 from public.msr_sync_queue
    where (status = 'pending' and next_attempt_at <= now()) or (status = 'working' and updated_at < now() - interval '10 minutes')) or exists (select 1 from app.msr_uploads())) then
    perform app.call_function('msr-push');
  end if;
end $$;

revoke execute on function app.msr_results_body(uuid, uuid), app.msr_uploads(), app.recheck_msr_results(), app.run_senders(text), public.svc_msr_upload_claim(int), public.svc_msr_upload_result(uuid, uuid, uuid, int, text, jsonb), public.msr_results_again(uuid) from public, anon, authenticated;
grant execute on function public.svc_msr_upload_claim(int), public.svc_msr_upload_result(uuid, uuid, uuid, int, text, jsonb) to service_role;
grant execute on function public.msr_results_again(uuid) to authenticated;
