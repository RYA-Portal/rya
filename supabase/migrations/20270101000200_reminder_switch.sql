-- One switch for the event reminders: the Notice of Race and sailing instructions emails. Off until a system admin turns it on in Portal > System (John, 24 Dec).
insert into public.app_settings (key, value, note) values ('event_reminders', 'false', 'true = email hosts, States and ARYA about a missing Notice of Race or sailing instructions. false = send none.');

-- The same as before, behind the switch. Nothing is marked as sent while it is off, so each event gets only its latest reminder once it is on.
create or replace function app.send_reminders() returns int
language plpgsql security definer set search_path = '' as $$
declare e record; v_code text; v_n int := 0; v_mail text; v_waiting boolean; v_left int; v_arya uuid := (select id from public.orgs where type = 'national');
begin
  if app.setting('event_reminders') is distinct from 'true' then return 0; end if;
  for e in
    select ev.*, h.name as host, (now() at time zone ev.time_zone)::date as today,
      ev.nor_url is not null or exists (select 1 from public.nors n where n.event_id = ev.id and n.status = 'published') as has_nor
    from public.events ev join public.orgs h on h.id = ev.org_id left join public.schedules sc on sc.id = ev.schedule_id
    where ev.tier <> 'club' and ev.status in ('provisional','sanctioned') and h.status in ('active','lapsed') and (sc.id is null or sc.status = 'published')
      and ev.start_date > (now() at time zone ev.time_zone)::date
  loop
    v_left := e.start_date - e.today;
    if e.has_nor then
      v_code := case when e.si_url is null and v_left <= app.trigger_days(e.state_id, 'SI_DUE') then 'SI_DUE' end;
    else
      select c into v_code from unnest(array['NOR_EARLY','NOR_REQUEST','NOR_WARNING','NOR_OVERDUE']) c where v_left <= app.trigger_days(e.state_id, c) order by app.trigger_days(e.state_id, c) limit 1;
    end if;
    if v_code is null then continue; end if;
    insert into public.event_reminders (event_id, trigger_code, start_date) values (e.id, v_code, e.start_date) on conflict do nothing;
    if not found then continue; end if;
    v_n := v_n + 1;
    -- While it waits for approval, the ones to remind are those who approve it.
    v_waiting := v_code <> 'SI_DUE' and exists (select 1 from public.nors n where n.event_id = e.id and n.status = 'submitted');
    for v_mail in
      select * from app.host_people(e.id) where not v_waiting
      union select * from app.org_recipients(app.nor_approver(e.id), array['state_admin','regatta_officer','arya_admin','arya_events']) where v_waiting or v_code in ('NOR_EARLY','NOR_WARNING','NOR_OVERDUE')
      union select * from app.org_recipients(v_arya, array['arya_events']) where v_code = 'NOR_OVERDUE'
    loop
      perform app.queue_email(case when v_code = 'SI_DUE' then 'SI_REMINDER' else 'NOR_REMINDER' end, coalesce(e.state_id, e.org_id), v_mail,
        jsonb_build_object('event', e.name, 'host', e.host, 'dates', app.event_dates(e.id), 'days', v_left || case when v_left = 1 then ' day' else ' days' end,
          'note', case when v_waiting then 'It has been written and is waiting to be approved.' else '' end), 'event', e.id, v_code || e.start_date);
    end loop;
  end loop;
  return v_n;
end $$;
