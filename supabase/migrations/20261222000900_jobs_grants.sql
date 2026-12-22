-- Scheduled jobs, then the grants. Grants come last so they cover every object above.

create function app.run_daily_jobs() returns jsonb
language plpgsql security definer set search_path = '' as $$
declare v jsonb;
begin
  v := jsonb_build_object('reschedules_accepted', app.auto_accept_reschedules());
  -- An event is over the day after it ends, unless it was cancelled.
  perform app.allow_guarded(true);
  update public.events set status = 'completed' where status = 'sanctioned' and end_date < (now() at time zone time_zone)::date;
  perform app.allow_guarded(false);
  -- Retention: security-privacy.md s7.
  delete from public.rate_limits where window_start < now() - interval '2 days';
  delete from public.integration_log where at < now() - interval '12 months';
  delete from public.sync_log where at < now() - interval '12 months';
  delete from public.msr_inbound_log where received_at < now() - interval '12 months';
  delete from public.fault_log where last_seen < now() - interval '90 days' and ticket_id is null;
  delete from public.email_outbox where created_at < now() - interval '2 years';
  delete from public.msr_sync_queue where status = 'done' and updated_at < now() - interval '90 days';
  return v;
end $$;

create extension if not exists pg_cron;
select cron.schedule('rya-daily', '15 16 * * *', 'select app.run_daily_jobs()');           -- 02:15 or 03:15 in Sydney
select cron.schedule('rya-access-requests', '*/15 * * * *', 'select app.finish_access_requests()');

-- ---------------------------------------------------------------- grants
-- Start from nothing. Hosted projects may grant new objects to the API roles by default.
revoke all on all tables in schema public from anon, authenticated;
revoke all on all sequences in schema public from anon, authenticated;
revoke execute on all functions in schema public from public, anon, authenticated;
revoke execute on all functions in schema app from public, anon, authenticated;
alter default privileges in schema public revoke all on tables from anon, authenticated;
alter default privileges in schema public revoke all on sequences from anon, authenticated;
alter default privileges in schema public revoke execute on functions from public, anon, authenticated;
alter default privileges in schema app revoke execute on functions from public;

grant usage on schema public to anon, authenticated, service_role;
grant all on all tables in schema public to service_role;
grant usage on all sequences in schema public to service_role;
grant execute on all functions in schema public to service_role;
grant execute on all functions in schema app to service_role;

grant select on public.states_public, public.classes_public, public.clubs_public, public.venues_public, public.officials_public,
  public.calendar_public, public.key_dates_public, public.club_sites_public, public.help_public, public.privacy_public to anon, authenticated;

grant select on public.orgs, public.seasons, public.classes, public.org_classes, public.venues, public.roles, public.role_grants,
  public.user_roles, public.role_invites, public.app_settings, public.feature_flags, public.privacy_policies,
  public.audit_log, public.integration_log, public.sync_log, public.fault_log, public.email_templates, public.email_outbox,
  public.club_data_config, public.schedules, public.club_schedules, public.club_series, public.club_schedule_seasons, public.events,
  public.event_reschedules, public.event_audit, public.state_key_dates, public.state_calendar_settings,
  public.officials, public.club_site, public.approval_processes, public.approval_steps, public.approvals,
  public.help_articles, public.tickets, public.ticket_messages, public.access_requests,
  public.club_msr_config, public.msr_class_map, public.msr_event_type_map, public.msr_inbound_log, public.msr_event_links, public.msr_sync_queue
  to authenticated;
-- The hashes stay out of reach even for the people who manage the keys.
grant select (id, club_id, label, prefix, scopes, last_used_at, expires_at, revoked_at, created_at, created_by) on public.sync_keys to authenticated;
grant select (id, scope, label, last_used_at, revoked_at, created_at) on public.inbound_tokens to authenticated;

grant update on public.orgs, public.app_settings, public.email_templates, public.state_calendar_settings to authenticated;
grant update (status) on public.fault_log to authenticated;
grant insert, update on public.seasons, public.classes, public.venues, public.feature_flags, public.privacy_policies, public.club_data_config, public.events, public.club_site to authenticated;
grant insert, update (name) on public.schedules to authenticated;
grant insert, delete on public.org_classes to authenticated;
grant insert, update, delete on public.club_schedules, public.club_series, public.state_key_dates, public.officials, public.help_articles to authenticated;

grant usage on schema app to authenticated;
-- Only the read-only checks that RLS policies and column rules call.
grant execute on function app.effective_roles(), app.has_role(uuid, text[]), app.is_system_admin(), app.is_national(text[]), app.has_state_role(uuid, text[]),
  app.can_read_org(uuid), app.can_edit_org(uuid), app.can_grant(uuid, text), app.setting(text), app.guarded(), app.area_source(uuid, text), app.valid_slots(jsonb), app.valid_tiers(jsonb),
  app.can_write_event(uuid, uuid, text), app.can_read_event(uuid), app.can_edit_officials(uuid), app.can_edit_help(uuid), app.can_handle_ticket(uuid), app.can_read_ticket(uuid)
  to authenticated;

grant execute on function
  public.check_clashes(date, date, uuid[], uuid, text, uuid, uuid, uuid), public.state_clashes(uuid, date, date),
  public.propose_reschedule(uuid, date, date, text), public.decide_reschedule(uuid, boolean, text), public.publish_schedule(uuid),
  public.preview_season(uuid, uuid), public.roll_forward_season(uuid, uuid, date[]), public.publish_club_site(uuid),
  public.grant_role(text, uuid, text), public.accept_my_invites(), public.end_role(uuid), public.revoke_invite(uuid), public.org_access(uuid),
  public.grantable_roles(uuid), public.my_roles(), public.apply_new_club(uuid, text, text, text, text), public.decide_new_club(uuid, boolean, text),
  public.issue_sync_key(uuid, text, text[], int), public.regenerate_sync_key(uuid), public.revoke_sync_key(uuid),
  public.raise_ticket(uuid, text, text, text, text), public.reply_ticket(uuid, text, boolean, text), public.escalate_ticket(uuid, text),
  public.request_club_access(uuid, text), public.decide_access_request(uuid, text, text),
  public.issue_inbound_token(text), public.revoke_inbound_token(uuid), public.msr_push_season(uuid), public.set_msr_config(uuid, boolean, int, text, boolean),
  public.my_club_faults(uuid)
  to authenticated;
