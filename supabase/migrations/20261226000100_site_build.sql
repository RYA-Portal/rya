-- Starts the hourly site build from here, because GitHub skips most of its own timed runs.
-- The address and the token are in Vault, so nothing runs until setup.md s4 is done.
create table app.site_build (
  only_row boolean primary key default true check (only_row),
  request_id bigint not null,
  asked_at timestamptz not null default now()
);
alter table app.site_build enable row level security;
revoke all on app.site_build from public, anon, authenticated;

create function app.run_site_build() returns void
language plpgsql security definer set search_path = '' as $$
declare v_url text; v_token text; v_reply record; v_id bigint;
begin
  select decrypted_secret into v_url from vault.decrypted_secrets where name = 'site_build_url';
  select decrypted_secret into v_token from vault.decrypted_secrets where name = 'site_build_token';
  if v_url is null or v_token is null then return; end if;

  -- GitHub's answer to the last request is only there afterwards. A refusal usually means the token has expired.
  select r.status_code, r.error_msg into v_reply from app.site_build b join net._http_response r on r.id = b.request_id;
  if found and coalesce(v_reply.status_code, 0) not between 200 and 299 then
    perform app.log_fault('error', 'build', 'SITE_BUILD_REFUSED',
      case when v_reply.status_code in (401, 403, 404) then 'GitHub refused to start the site build. Check that the token has not expired (setup.md section 4).'
        else 'GitHub did not start the site build.' end,
      null, jsonb_build_object('status', v_reply.status_code, 'error', left(v_reply.error_msg, 200)));
  end if;

  v_id := net.http_post(url := v_url, body := '{"ref":"main"}'::jsonb,
    headers := jsonb_build_object('content-type', 'application/json', 'accept', 'application/vnd.github+json',
      'user-agent', 'rya-portal', 'authorization', 'Bearer ' || v_token), timeout_milliseconds := 30000);
  insert into app.site_build (request_id) values (v_id)
  on conflict (only_row) do update set request_id = excluded.request_id, asked_at = now();
end $$;
revoke execute on function app.run_site_build() from public, anon, authenticated;
-- After the mySailingResults read at 7 minutes past.
select cron.schedule('rya-site-build', '12 * * * *', 'select app.run_site_build()');
