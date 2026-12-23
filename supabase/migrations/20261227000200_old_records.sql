-- Phase 2, step 5b: the email about a boat without a hull number, and the removal of old records.
-- Design: portal-feed.md, "Boats from feeder clubs"; security-privacy.md s7, the retention schedule.

-- ---------------------------------------------------------------- boats without a hull number
insert into public.email_templates (code, subject, body) values
  ('BOAT_UNREGISTERED', 'Add the hull number of your boat', 'A boat is not registered until the Portal has its hull number. These boats at {{club}} have none: {{boats}}. Open {{record}}, sign in with this email address and add the number. If a boat has no number yet, ask the class association. You get this email once a season.');

create function app.run_boat_emails() returns void
language plpgsql security definer set search_path = '' as $$
declare r record;
begin
  -- Only boats that a club keeps in the Portal: elsewhere the owner cannot change them here. A week gives the club time to finish the record.
  for r in select o.id as club_id, o.name as club, w.person_id, y.id as season_id, string_agg(concat_ws(' ', k.name, app.sail_no(b.id), nullif('(' || b.name || ')', '()')), ', ' order by k.name, b.created_at) as boats
           from public.club_boats c join public.boats b on b.id = c.boat_id join public.classes k on k.id = b.class_id join public.boat_owners w on w.boat_id = b.id and w.status = 'current'
           join public.orgs o on o.id = c.club_id and o.status = 'active' join public.seasons y on y.org_id = c.state_id and current_date between y.start_date and y.end_date
           where c.ended_at is null and c.active and b.hrn is null and b.retired_at is null and c.created_at < now() - interval '7 days' and app.flag('members', c.state_id)
             and app.area_source(c.club_id, 'boats') = 'portal' and app.area_source(c.club_id, 'memberships') = 'portal'
             and exists (select 1 from public.state_members sm join public.memberships m on m.state_member_id = sm.id where sm.person_id = w.person_id and m.club_id = c.club_id and m.season_id = y.id and m.status = 'active')
           group by o.id, o.name, w.person_id, y.id loop
    perform app.queue_email('BOAT_UNREGISTERED', r.club_id, app.person_contact(r.person_id), jsonb_build_object('club', r.club, 'boats', r.boats, 'record', app.portal_link('record')), 'person', r.person_id, r.season_id::text);
  end loop;
end $$;
select cron.schedule('rya-boat-emails', '45 16 * * *', 'select app.run_boat_emails()');

-- ---------------------------------------------------------------- old records
alter table public.people add column anonymised_at timestamptz;

-- When someone was last a member anywhere. Somebody who never was counts from the day they were recorded.
create function app.last_member_on(p_person uuid) returns date
language sql stable security definer set search_path = '' as $$
  select coalesce((select max(s.end_date) from public.state_members sm join public.memberships m on m.state_member_id = sm.id join public.seasons s on s.id = m.season_id where sm.person_id = p.id), p.created_at::date) from public.people p where p.id = p_person
$$;

-- Runs each week. It cannot be undone, so it takes only what the schedule names, and writes what it did to the fault log.
create function app.remove_old_records() returns jsonb
language plpgsql security definer set search_path = '' as $$
declare v_ids uuid[]; v_sm text[]; v jsonb := '{}'; n int; v_table text;
begin
  -- People: 7 years after their last membership. The row stays, so that counts, boats and results still add up, without saying who it was.
  -- A record that came in with a club's old list is kept for a year first, so that nobody loses one they have just added.
  select array_agg(id) into v_ids from public.people p where anonymised_at is null and created_at < now() - interval '1 year' and app.last_member_on(id) < current_date - interval '7 years';
  if v_ids is not null then
    select array_agg(id::text) into v_sm from public.state_members where person_id = any (v_ids);
    delete from public.change_requests r using public.state_members s where s.id = r.state_member_id and s.person_id = any (v_ids);
    update public.record_requests set person_id = null where person_id = any (v_ids);
    -- Two of these are never taken for one person, because the family name is their own.
    update public.people set given_name = 'Former', family_name = 'member ' || left(id::text, 8), dob = null, email = null, arya_no = null, tidyhq_contact_id = null, auth_user_id = null, created_by = null, public_name_mode = default, anonymised_at = now() where id = any (v_ids);
    update public.state_members set phone = null, address = null, guardian_name = null, guardian_email = null, guardian_phone = null where person_id = any (v_ids);
    update public.memberships m set ext_id = null from public.state_members s where s.id = m.state_member_id and s.person_id = any (v_ids) and m.ext_id is not null;
    update public.application_people set given_name = null, family_name = null, dob = null, email = null, arya_no = null, phone = null, address = null, guardian_name = null, guardian_phone = null where person_id = any (v_ids);
    -- The change log holds the old details, and has just copied them again.
    update public.audit_log set old = null, new = null where (table_name = 'people' and row_id = any (array(select x::text from unnest(v_ids) x))) or (table_name = 'state_members' and row_id = any (v_sm));
    v := v || jsonb_build_object('people', cardinality(v_ids));
  end if;

  -- Logs and approvals: 7 years. Deleting an approval writes it to the change log again, so that line goes too.
  delete from public.approvals where updated_at < now() - interval '7 years'; get diagnostics n = row_count;
  if n > 0 then v := v || jsonb_build_object('approvals', n); delete from public.audit_log where table_name = 'approvals' and action = 'delete' and at >= now(); end if;
  foreach v_table in array array['audit_log','event_audit','sensitive_read_log','export_log'] loop
    -- export_log comes with the exports, which may arrive later.
    continue when to_regclass('public.' || v_table) is null;
    execute format('delete from public.%I where at < now() - interval ''7 years''', v_table); get diagnostics n = row_count;
    if n > 0 then v := v || jsonb_build_object(v_table, n); end if;
  end loop;

  -- Requests for help: 3 years after they were closed.
  select array_agg(id) into v_ids from public.tickets where status in ('resolved','closed') and updated_at < now() - interval '3 years';
  if v_ids is not null then
    delete from public.access_requests where ticket_id = any (v_ids) and status not in ('pending','cooling_off');
    update public.access_requests set ticket_id = null where ticket_id = any (v_ids);
    update public.fault_log set ticket_id = null where ticket_id = any (v_ids);
    delete from public.tickets where id = any (v_ids);
    v := v || jsonb_build_object('tickets', cardinality(v_ids));
  end if;
  if v <> '{}' then perform app.log_fault('info', 'db', 'OLD_RECORDS_REMOVED', 'Old records removed: ' || (select string_agg(value || ' ' || replace(key, '_', ' '), ', ' order by key) from jsonb_each_text(v)), null, v); end if;
  return v;
end $$;
select cron.schedule('rya-old-records', '55 16 * * 6', 'select app.remove_old_records()');   -- Sunday, 2.55 or 3.55 am in Sydney

revoke execute on function app.run_boat_emails(), app.last_member_on(uuid), app.remove_old_records() from public, anon, authenticated;
