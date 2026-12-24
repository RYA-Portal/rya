-- Sending email, bounces and unsubscribes, help requests with no sign-in, late tickets and browser errors.
begin;
create extension if not exists pgtap with schema extensions;
select no_plan();
create temp table t (k text primary key, id uuid default gen_random_uuid());
create temp table kv (k text primary key, v jsonb);
grant select, insert on t, kv to authenticated;
create function pg_temp.t(text) returns uuid language sql as 'select id from pg_temp.t where k = $1';
create function pg_temp.v(text) returns jsonb language sql as 'select v from pg_temp.kv where k = $1';
insert into t (k) values ('sys'),('stateU'),('adminA'),('adminB');
insert into auth.users (id, instance_id, aud, role, email, email_confirmed_at) select id, '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', lower(k) || '@mail.example', now() from t;
insert into t select 'nsw', id from orgs where type = 'state' and slug = 'nsw';
insert into t select 'wa', id from orgs where type = 'state' and slug = 'wa';
insert into t select 'arya', id from orgs where type = 'national';
-- Only the people in this file, so the counts are known. Rolled back at the end.
delete from user_roles; delete from email_outbox; delete from tickets; delete from rate_limits;
update orgs set contact_email = null where type in ('state','national');
with x as (insert into orgs (type, name, slug, state_id, status) values ('club','Mail Club A','mail-a',pg_temp.t('nsw'),'active'), ('club','Mail Club B','mail-b',pg_temp.t('nsw'),'active'), ('club','Mail Club W','mail-w',pg_temp.t('wa'),'active') returning id, slug) insert into t select slug, id from x;
insert into user_roles (auth_user_id, org_id, role) values (pg_temp.t('sys'), pg_temp.t('arya'), 'system_admin'), (pg_temp.t('stateU'), pg_temp.t('nsw'), 'state_admin'), (pg_temp.t('adminA'), pg_temp.t('mail-a'), 'club_admin');
create function pg_temp.login(k text) returns void language plpgsql as $$
begin
  perform set_config('request.jwt.claims', json_build_object('sub', pg_temp.t(k), 'role', 'authenticated', 'aal', 'aal2')::text, true);
  perform set_config('role', 'authenticated', true);
end $$;
create function pg_temp.logout() returns void language plpgsql as $$
begin perform set_config('role', 'postgres', true); perform set_config('request.jwt.claims', '{}', true); end $$;
create function pg_temp.mail(p_to text, p_code text default 'TEST_EMAIL') returns uuid language plpgsql as $$
declare v uuid; begin
  perform app.queue_email(p_code, pg_temp.t('nsw'), p_to, '{}', 'test', null, clock_timestamp()::text);
  select id into v from public.email_outbox where recipient = lower(p_to) order by dedupe_key desc limit 1; return v;
end $$;
create function pg_temp.st(p uuid) returns text language sql as 'select status from public.email_outbox where id = $1';

-- ------------------------------------------------------------ switching on
insert into t values ('m0', pg_temp.mail('a@mail.example'));
select is(pg_temp.st(pg_temp.t('m0')), 'logged', 'with sending off, an email is only written down');
select is(svc_help_open(), false, 'and the public form is closed');
select is(svc_ticket_request(pg_temp.t('mail-a'), 'x@mail.example', 'other', 'Hello', 'Hi', 'ip') ->> 'error', 'CLOSED', 'even when called directly');
select pg_temp.login('stateU');
select throws_ok('select set_email_sending(true, ''n@mail.example'', ''https://site.example/'')', '42501', null, 'a State admin cannot turn it on');
select is((select count(*)::int from email_suppressions) + (select count(*)::int from client_errors), 0, 'nor read blocked addresses or browser errors');
select throws_ok('select 1 from ticket_requests', '42501', null, 'nobody reads unconfirmed requests');
select pg_temp.logout();
select pg_temp.login('sys');
select throws_ok('select set_email_sending(true, ''A <n@mail.example>'', ''https://site.example/'')', '22023', null, 'the address is checked');
select set_email_sending(true, 'Notify@mail.example', 'https://site.example/');
update feature_flags set enabled = true where key = 'email';
select is(send_test_email(), 'sys@mail.example', 'a test goes to the person who asked');
select pg_temp.logout();

-- ------------------------------------------------------------ sending
insert into kv values ('c1', svc_email_claim());
select is(jsonb_array_length(pg_temp.v('c1')), 1, 'only the new email is sent, not the old log');
select is(pg_temp.v('c1') -> 0 ->> 'from', 'notify@mail.example', 'from the chosen address');
select is(jsonb_array_length(svc_email_claim()), 0, 'a second sender does not take it too');
select is(svc_email_result((pg_temp.v('c1') #>> '{0,id}')::uuid, 200, null, null, 'r1'), 'sent', 'success is stored');
select is(svc_email_result((pg_temp.v('c1') #>> '{0,id}')::uuid, 500), 'ignored', 'a late second answer changes nothing');

insert into t values ('m1', pg_temp.mail('b@mail.example'));
insert into kv values ('c2', svc_email_claim());
select is(svc_email_result(pg_temp.t('m1'), 503, null, 'down for b@mail.example'), 'pending', 'a server error is retried');
select is((select last_error from email_outbox where id = pg_temp.t('m1')), 'down for [email]', 'with no address in the note');
select is(jsonb_array_length(svc_email_claim()), 0, 'after a wait');
update email_outbox set next_attempt_at = now() where id = pg_temp.t('m1');
insert into kv values ('c3', svc_email_claim());
select is(pg_temp.v('c3') #>> '{0,key}', pg_temp.v('c2') #>> '{0,key}', 'with the same key, so it cannot go twice');
select is(svc_email_result(pg_temp.t('m1'), 403, 'validation_error', 'domain not verified'), 'pending', 'a refused key or domain waits');
select is((select attempts from email_outbox where id = pg_temp.t('m1')), 1, 'and does not use up a try');
select is((select count(*)::int from fault_log where code = 'EMAIL_REFUSED'), 1, 'and shows as a fault');
update email_outbox set next_attempt_at = now() where id = pg_temp.t('m1'); select svc_email_claim();
select is(svc_email_result(pg_temp.t('m1'), 429, 'daily_quota_exceeded', 'x'), 'pending', 'a used-up limit waits');
select ok((select next_attempt_at > now() and extract(hour from next_attempt_at at time zone 'UTC') = 0 from email_outbox where id = pg_temp.t('m1')), 'until the next day starts in UTC');
update email_outbox set next_attempt_at = now() where id = pg_temp.t('m1'); select svc_email_claim();
select is(svc_email_result(pg_temp.t('m1'), 422, 'missing_required_field', 'bad'), 'failed', 'a bad email fails at once');
select pg_temp.login('adminA');
select throws_ok(format('select retry_email(%L)', pg_temp.t('m1')), '42501', null, 'a club cannot resend the State''s email');
select pg_temp.logout();
select pg_temp.login('stateU');
select lives_ok(format('select retry_email(%L)', pg_temp.t('m1')), 'the State can');
select pg_temp.logout();
insert into kv values ('c4', svc_email_claim());
select isnt(pg_temp.v('c4') #>> '{0,key}', pg_temp.v('c2') #>> '{0,key}', 'with a new key');
update email_outbox set claimed_at = now() - interval '11 minutes' where id = pg_temp.t('m1');
select is(jsonb_array_length(svc_email_claim()), 1, 'a sender that died gives its email back');
select svc_email_result(pg_temp.t('m1'), 200);

-- ------------------------------------------------------------ bounces, complaints, unsubscribes
select svc_email_event(pg_temp.t('m1'), 'email.delivered', array['b@mail.example']);
select is(pg_temp.st(pg_temp.t('m1')), 'delivered', 'delivered');
select svc_email_event(pg_temp.t('m1'), 'email.bounced', array['B <B@mail.example>'], 'Permanent', 'no such user');
select svc_email_event(pg_temp.t('m1'), 'email.delivered', array['b@mail.example']);
select is(pg_temp.st(pg_temp.t('m1')), 'bounced', 'a late "delivered" does not hide a bounce');
insert into t values ('m2', pg_temp.mail('b@mail.example'));
select is(jsonb_array_length(svc_email_claim()), 0, 'a bounced address gets nothing more');
select is(pg_temp.st(pg_temp.t('m2')), 'suppressed', 'and the log says why');
select svc_email_event(null, 'email.bounced', array['soft@mail.example'], 'Temporary');
select is(app.is_suppressed('soft@mail.example', 'transactional', null), false, 'one temporary bounce blocks nothing');
select is(svc_email_event(null, 'email.opened', array['c@mail.example']), 'ignored', 'opens are not kept');
select svc_email_event(null, 'email.complained', array['c@mail.example']);
select is(app.is_suppressed('c@mail.example', 'transactional', null)::text || app.is_suppressed('c@mail.example', 'notice', null), 'falsetrue', 'a complaint stops notices only');
insert into t values ('n1', pg_temp.mail('d@mail.example', 'EVENT_CHANGED'));
select is(svc_unsubscribe(pg_temp.t('n1')) ->> 'choice', 'none', 'looking changes nothing');
select is(svc_unsubscribe(pg_temp.t('n1'), 'org'), '{"org": "New South Wales", "choice": "org"}'::jsonb, 'stop notices from one sender');
select is(app.is_suppressed('d@mail.example', 'notice', pg_temp.t('nsw'))::text || app.is_suppressed('d@mail.example', 'notice', pg_temp.t('wa')) || app.is_suppressed('d@mail.example', 'transactional', pg_temp.t('nsw')), 'truefalsefalse', 'others and personal email still arrive');
select svc_unsubscribe(pg_temp.t('n1'), 'all');
select is(app.is_suppressed('d@mail.example', 'notice', pg_temp.t('wa')), true, 'stop every notice');
select is(svc_unsubscribe(pg_temp.t('n1'), 'none') ->> 'choice', 'none', 'and start again');
select is(svc_unsubscribe(pg_temp.t('m1'), 'all'), null, 'a personal email has no unsubscribe');
select svc_unsubscribe(pg_temp.t('n1'), 'all');
select pg_temp.login('sys');
delete from email_suppressions;
select is((select array_agg(reason order by reason) from email_suppressions), array['complaint','unsubscribed'], 'a system admin can clear a bounce, not a person''s own choice');
select pg_temp.logout();

-- ------------------------------------------------------------ help with no sign-in
delete from rate_limits; delete from email_outbox;
select is(svc_ticket_request(pg_temp.t('mail-a'), 'not an address', 'other', 'Hello', 'Hi', 'ip1') ->> 'error', 'EMAIL', 'a bad address is refused');
select is(svc_ticket_request(pg_temp.t('arya'), 'p@mail.example', 'other', 'Hello', 'Hi', 'ip1') ->> 'error', 'ORG', 'only a club or State can be chosen');
select is(svc_ticket_request(pg_temp.t('mail-a'), 'P@mail.example', 'other', 'When do you sail', 'Which days?', 'ip1'), '{"http": 202}'::jsonb, 'a question is taken');
insert into t select 'q1', id from ticket_requests;
select is((select count(*)::int from tickets), 0, 'but nobody sees it yet');
select is((select code || recipient from email_outbox), 'TICKET_CONFIRMp@mail.example', 'only the confirming email goes out');
select is(svc_email_claim() #>> '{0,public_ticket}', pg_temp.t('q1')::text, 'with a link for this question');
select is(svc_ticket_view(pg_temp.t('q1')) ->> 'state', 'unconfirmed', 'opening the link sends nothing by itself');
select is(svc_ticket_reply(pg_temp.t('q1'), 'Hi', false) ->> 'error', 'GONE', 'no replies before it is sent');
select is(svc_ticket_confirm(pg_temp.t('q1')) ->> 'with', 'Mail Club A', 'confirming sends it to the club');
select is(svc_ticket_confirm(pg_temp.t('q1')) ->> 'state', 'open', 'confirming twice is safe');
select is((select count(*)::int from tickets), 1, 'and makes one ticket');
select pg_temp.login('adminA');
select reply_ticket(pg_temp.t('q1'), 'Private thought', true);
select reply_ticket(pg_temp.t('q1'), 'Every Saturday');
select pg_temp.logout();
select is((select recipient from email_outbox where code = 'TICKET_REPLY_PUBLIC'), 'p@mail.example', 'the reply goes to the person by email');
select is(jsonb_path_query_array(svc_ticket_view(pg_temp.t('q1')), '$.messages[*].body'), '["Which days?", "Every Saturday"]'::jsonb, 'internal notes stay hidden');
select ok(svc_ticket_view(pg_temp.t('q1'))::text not like '%@%', 'and so do email addresses');
select is(svc_ticket_reply(pg_temp.t('q1'), 'Thanks. And Sundays?', false) ->> 'http', '200', 'the person answers');
select is((select status from tickets where id = pg_temp.t('q1')), 'open', 'which opens it again');
select is((select count(*)::int from email_outbox where code = 'TICKET_REPLY' and recipient = 'admina@mail.example'), 1, 'and tells the club');
select svc_ticket_reply(pg_temp.t('q1'), null, true);
select is(svc_ticket_view(pg_temp.t('q1')) ->> 'state', 'closed', 'the person closes it');
select is(svc_ticket_reply(pg_temp.t('q1'), 'More', false) ->> 'error', 'GONE', 'a closed question takes no more');
select svc_ticket_request(pg_temp.t('mail-a'), 'p@mail.example', 'other', 'Two', 'x', 'ip2'), svc_ticket_request(pg_temp.t('mail-a'), 'p@mail.example', 'other', 'Three', 'x', 'ip3');
select is(svc_ticket_request(pg_temp.t('mail-a'), 'p@mail.example', 'other', 'Four', 'x', 'ip4') ->> 'error', 'TOO_MANY', 'three a day for one address');
update ticket_requests set created_at = now() - interval '8 days';
select is(svc_ticket_confirm((select id from ticket_requests limit 1)), null, 'a link stops after 7 days');
select app.run_daily_jobs();
select is((select count(*)::int from ticket_requests), 0, 'and the text is deleted');

-- ------------------------------------------------------------ who answers, and what happens when nobody does
select is(app.ticket_assignee(pg_temp.t('mail-b'), 'other', false), pg_temp.t('nsw'), 'a club with no admin: the State answers');
select is(app.ticket_assignee(pg_temp.t('mail-w'), 'other', false), pg_temp.t('arya'), 'a State with no admin: ARYA answers');
select is(app.ticket_assignee(pg_temp.t('mail-a'), 'bug', false), pg_temp.t('arya'), 'a fault goes to the top');
delete from email_outbox;
insert into t select 'k1', app.new_ticket(pg_temp.t('mail-a'), null, 'q@mail.example', 'other', 'normal', 'Slow one', 'x', pg_temp.t('mail-a'));
select is(app.chase_tickets(), 0, 'nothing is late yet');
update tickets set sla_due_at = now() - interval '1 hour' where id = pg_temp.t('k1');
select is(app.chase_tickets(), 1, 'a late ticket moves');
select is((select assigned_org_id from tickets where id = pg_temp.t('k1')), pg_temp.t('nsw'), 'to the State');
select is((select count(*)::int from email_outbox where recipient = 'stateu@mail.example'), 1, 'which is told');
select is(app.chase_tickets(), 0, 'with a new due date');
update tickets set sla_due_at = now() - interval '1 hour' where id = pg_temp.t('k1'); select app.chase_tickets();
update tickets set sla_due_at = now() - interval '1 hour' where id = pg_temp.t('k1'); select app.chase_tickets(); select app.chase_tickets();
select is((select count(*)::int from email_outbox where code = 'TICKET_LATE' and recipient = 'sys@mail.example'), 1, 'at the top, one reminder and no more');
select pg_temp.login('sys');
select reply_ticket(pg_temp.t('k1'), 'Sorry for the wait');
select pg_temp.logout();
update tickets set sla_due_at = now() - interval '1 hour' where id = pg_temp.t('k1');
select is(app.chase_tickets(), 0, 'an answered ticket is left alone');

-- ------------------------------------------------------------ browser errors
select svc_client_error('/portal/#/org/11111111-2222-3333-4444-555555555555/event', 'Cannot read x of me@mail.example', 'at https://s.example/a.js?v=1:2', 'Chrome 140', 'ip'), svc_client_error('/portal/#/org/99999999-2222-3333-4444-555555555555/event', 'Cannot read x of you@mail.example', null, 'Safari 26', 'ip');
select is((select page || '|' || message || '|' || count from client_errors), '/portal/#/org/:id/event|Cannot read x of [email]|2', 'the same error is counted once, with ids and addresses taken out');
select is((select count(*)::int from client_errors where source like '%?%'), 0, 'and no query text');

-- ------------------------------------------------------------ schedules
select lives_ok('select app.run_senders(''email''), app.run_senders(''msr'')', 'with no address in Vault the schedules do nothing');
select is((select count(*)::int from cron.job where jobname in ('rya-email','rya-msr-push','rya-late-tickets') and active), 3, 'the three schedules are on');
select is((select schedule from cron.job where jobname = 'rya-site-build' and active), '12 * * * *', 'the site build is started every hour');
select app.run_site_build();
select is((select count(request_id)::int from app.site_build), 0, 'with no token in Vault no site build is asked for');
select vault.create_secret('https://build.example/dispatches', 'site_build_url'), vault.create_secret('test-token', 'site_build_token');
select app.run_site_build();
select is((select q.url || '|' || convert_from(q.body, 'utf8') || '|' || (q.headers->>'authorization') from net.http_request_queue q join app.site_build b on b.request_id = q.id),
  'https://build.example/dispatches|{"ref": "main"}|Bearer test-token', 'with a token it asks GitHub to build main');
insert into net._http_response (id, status_code, timed_out) select request_id, 200, false from app.site_build;
select app.run_site_build();
select is((select count(*)::int from fault_log where code = 'SITE_BUILD_REFUSED'), 0, 'a build that started is not a fault');
insert into net._http_response (id, status_code, timed_out) select request_id, 401, false from app.site_build;
select app.run_site_build();
select is((select source || '|' || (context->>'status') || '|' || (context::text || message like '%test-token%') from fault_log where code = 'SITE_BUILD_REFUSED'), 'build|401|false', 'a refusal is logged as a fault, without the token');
select is(has_table_privilege('authenticated', 'app.site_build', 'select') or has_function_privilege('authenticated', 'app.run_site_build()', 'execute'), false, 'people cannot see or start it');
select * from finish();
rollback;
