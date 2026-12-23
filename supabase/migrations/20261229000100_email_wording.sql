-- Phase 2, step 5c: a State or a club writes its own wording for the emails it sends.
-- Design: email-templates.md. The club's wording is used first, then its State's, then the standard one, which a system admin changes in Portal > System.
-- Only the words change. What an email is for, who gets it and when stay the same.

alter table public.email_templates
  add column name text, add column about text, add column area text,
  add column level text check (level in ('club','state')),      -- who may write their own: club means the State too. Empty = nobody
  add column fields text[] not null default '{}',               -- the {{words}} the Portal fills in for this email
  add column needs text[] not null default '{}';                -- those that have to stay, such as how to pay
update public.email_templates t set name = v.name, about = v.about, area = v.area, level = v.level, fields = string_to_array(v.fields, ' '), needs = string_to_array(v.needs, ' ')
from (values
  ('APP_SUBMITTED', 'Application received', 'The applicant, when they send their application.', 'Joining', 'club', 'club state season ref link', ''),
  ('APP_MORE_INFO', 'Question to the applicant', 'The applicant, when the club asks something.', 'Joining', 'club', 'club state season ref note link', 'note link'),
  ('APP_APPROVED_PAY', 'Approved, please pay', 'The applicant, when the club approves.', 'Joining', 'club', 'club state season ref amount due eft_name eft_bsb eft_account link', 'ref amount due eft_name eft_bsb eft_account'),
  ('APP_PAYMENT_REMINDER', 'Reminder to pay', 'The applicant, twice, while the payment has not arrived.', 'Joining', 'club', 'club state season ref amount due eft_name eft_bsb eft_account link', 'ref amount due eft_name eft_bsb eft_account'),
  ('APP_PAID', 'Payment received', 'The applicant, when the club marks the payment.', 'Joining', 'club', 'club state season ref amount link', ''),
  ('APP_APPROVED', 'Welcome', 'The new member, when the State approves.', 'Joining', 'club', 'club state season ref record', ''),
  ('APP_DECLINED', 'Not accepted', 'The applicant, or a member who asked to renew, when the club says no.', 'Joining', 'club', 'club state season ref note link', 'note'),
  ('APP_EXPIRED', 'Ended, not paid in time', 'The applicant, when the last day to pay has passed.', 'Joining', 'club', 'club state season ref due link', ''),
  ('RENEWAL_OPEN', 'Renewals are open', 'Members of last season, when renewals open.', 'Renewing', 'club', 'club season last link', 'link'),
  ('RENEWAL_REMINDER', 'Reminder to renew', 'Members who have not renewed, when the season starts and in the last week.', 'Renewing', 'club', 'club season last link', 'last link'),
  ('RENEWAL_PAY', 'Pay to renew', 'The member, when they renew.', 'Renewing', 'club', 'club state season ref amount due eft_name eft_bsb eft_account link', 'ref amount due eft_name eft_bsb eft_account'),
  ('RENEWAL_PAY_REMINDER', 'Reminder to pay for a renewal', 'The member, twice, while the payment has not arrived.', 'Renewing', 'club', 'club state season ref amount due eft_name eft_bsb eft_account link', 'ref amount due eft_name eft_bsb eft_account'),
  ('RENEWED', 'Renewed', 'The member, when the renewal is finished.', 'Renewing', 'club', 'club state season ref record', ''),
  ('RENEWAL_LAPSED', 'Membership has lapsed', 'Members who did not renew, the day after the last day.', 'Renewing', 'club', 'club season last link', ''),
  ('BOAT_UNREGISTERED', 'Boat without a hull number', 'The owner, once a season.', 'Boats', 'club', 'club boats record', 'boats record'),
  ('EVENT_CHANGED', 'Event changed', 'The club''s and the State''s calendar people.', 'Calendar', 'state', 'event host dates', 'event dates'),
  ('EVENT_POSTPONED', 'Event postponed', 'The club''s and the State''s calendar people.', 'Calendar', 'state', 'event host dates', 'event'),
  ('EVENT_WITHDRAWN', 'Event cancelled', 'The club''s and the State''s calendar people.', 'Calendar', 'state', 'event host dates', 'event'),
  ('SCHEDULE_PUBLISHED', 'Schedule published', 'The clubs, when the State publishes a schedule.', 'Calendar', 'state', 'org schedule count', 'schedule'),
  ('NEW_CLUB_DECISION', 'Answer to a new club', 'The person who asked to add a club.', 'Clubs', 'state', 'club decision note', 'decision note')
) v(code, name, about, area, level, fields, needs) where t.code = v.code;

create table public.email_wording (
  id uuid primary key default gen_random_uuid(),
  code text not null references public.email_templates(code) on delete cascade,
  org_id uuid not null references public.orgs(id) on delete cascade,
  subject text not null check (length(subject) between 1 and 200),
  body text not null check (length(body) between 1 and 5000),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (org_id, code)
);
create trigger touch before update on public.email_wording for each row execute function app.touch();
select app.audit('email_wording');
-- Read and written through the functions below only.
alter table public.email_wording enable row level security;
revoke all on public.email_wording from anon, authenticated;
grant all on public.email_wording to service_role;

-- ---------------------------------------------------------------- which wording an email gets
create function app.wording(p_code text, p_org uuid) returns table (subject text, body text, source text)
language sql stable security definer set search_path = '' as $$
  select x.subject, x.body, x.source from (
    select w.subject, w.body, o.type as source, case when o.id = p_org then 1 else 2 end as n from public.email_wording w join public.orgs o on o.id = w.org_id
    where w.code = p_code and (w.org_id = p_org or w.org_id = (select state_id from public.orgs where id = p_org))
    union all select t.subject, t.body, 'standard', 3 from public.email_templates t where t.code = p_code) x order by x.n limit 1
$$;
create function app.fill(p_text text, p_vars jsonb) returns text
language plpgsql immutable set search_path = '' as $$
declare v_key text; v_val text;
begin
  for v_key, v_val in select key, value from jsonb_each_text(p_vars) loop p_text := replace(p_text, '{{' || v_key || '}}', coalesce(v_val, '')); end loop;
  return p_text;
end $$;
create or replace function app.queue_email(p_code text, p_org uuid, p_to text, p_vars jsonb, p_entity_type text, p_entity_id uuid, p_once text default null)
returns void language plpgsql security definer set search_path = '' as $$
declare t record; w record;
begin
  if p_to is null then return; end if;
  select * into t from public.email_templates where code = p_code;
  if not found then
    perform app.log_fault('error', 'db', 'EMAIL_TEMPLATE_MISSING', 'No email template for ' || p_code, p_org);
    return;
  end if;
  select * into w from app.wording(p_code, p_org);
  insert into public.email_outbox (code, org_id, recipient, subject, body, entity_type, entity_id, dedupe_key, kind, status)
  values (p_code, p_org, lower(p_to), app.fill(w.subject, p_vars), app.fill(w.body, p_vars), p_entity_type, p_entity_id,
    concat_ws('|', p_code, p_entity_type, p_entity_id, lower(p_to), coalesce(p_once, '')), t.kind,
    case when app.setting('email_mode') = '"send"' then 'pending' else 'logged' end)
  on conflict (dedupe_key) do nothing;
end $$;

-- ---------------------------------------------------------------- writing it
-- Made-up details for the preview and the test. Nobody's real ones.
create function app.sample_fields(p_org uuid) returns jsonb
language sql stable security definer set search_path = '' as $$
  select jsonb_build_object('club', case when o.type = 'club' then o.name else 'Lakeside Radio Yacht Club' end, 'state', s.name, 'org', s.name, 'season', '2026-27', 'ref', 'RYA-1A2B3C4', 'note', 'Which class of boat do you sail?', 'amount', '145.00',
    'due', '31 July 2026', 'last', '31 July 2026', 'eft_name', 'Lakeside Radio Yacht Club', 'eft_bsb', '000-000', 'eft_account', '12345678', 'link', app.portal_link('join'), 'record', app.portal_link('record'), 'boats', 'IOM 42 (Swift)',
    'event', 'Lakeside Cup', 'host', 'Lakeside Radio Yacht Club', 'dates', '14 Mar 2027', 'schedule', 'IOM State series', 'count', '6', 'decision', 'approved')
  from public.orgs o join public.orgs s on s.id = o.state_id where o.id = p_org
$$;
-- The emails an organization may write for itself.
create function app.may_word(p_org uuid, p_code text) returns boolean
language sql stable security definer set search_path = '' as $$
  select app.can_edit_org(p_org) and exists (select 1 from public.orgs o join public.email_templates t on t.code = p_code
    where o.id = p_org and ((o.type = 'club' and t.level = 'club') or (o.type = 'state' and t.level is not null)))
$$;
create function app.check_wording(p_org uuid, p_code text, p_subject text, p_body text) returns void
language plpgsql stable security definer set search_path = '' as $$
declare t public.email_templates; v_rest text := p_subject || E'\n' || p_body; v_bad text; f text;
begin
  if not app.may_word(p_org, p_code) then raise exception 'You cannot change the wording of this email' using errcode = '42501'; end if;
  select * into t from public.email_templates where code = p_code;
  if p_subject = '' or p_body = '' then raise exception 'Enter a subject and a text' using errcode = '22023'; end if;
  if length(p_subject) > 200 or length(p_body) > 5000 then raise exception 'The subject has at most 200 characters, and the text 5,000' using errcode = '22023'; end if;
  foreach f in array t.fields loop v_rest := replace(v_rest, '{{' || f || '}}', ''); end loop;
  v_bad := substring(v_rest from '\{\{[^{}\n]{0,40}\}{0,2}|\}\}');
  if v_bad is not null then raise exception 'The Portal cannot fill in % in this email. Use the words listed under the text', v_bad using errcode = '22023'; end if;
  select string_agg('{{' || n || '}}', ', ' order by i) into v_bad from unnest(t.needs) with ordinality u(n, i) where position('{{' || n || '}}' in p_body) = 0;
  if v_bad is not null then raise exception 'Keep % in the text, because the person needs it', v_bad using errcode = '22023'; end if;
end $$;

create function public.email_wording_list(p_org_id uuid) returns jsonb
language sql stable security definer set search_path = '' as $$
  select jsonb_build_object('feed', o.type = 'club' and app.area_source(o.id, 'memberships') <> 'portal', 'sample', app.sample_fields(o.id), 'emails',
    (select coalesce(jsonb_agg(jsonb_build_object('code', t.code, 'name', t.name, 'about', t.about, 'area', t.area, 'fields', t.fields, 'needs', t.needs, 'own', w.id is not null, 'subject', u.subject, 'body', u.body, 'source', u.source,
        -- What the email goes back to without its own wording.
        'back', case when w.id is not null then (select jsonb_build_object('subject', b.subject, 'body', b.body) from app.wording(t.code, case when o.type = 'club' then o.state_id end) b) end,
        'clubs', case when o.type = 'state' then (select coalesce(jsonb_agg(c.name order by c.name), '[]') from public.email_wording x join public.orgs c on c.id = x.org_id and c.type = 'club' where x.code = t.code and c.state_id = o.id) end)
      order by array_position(array['Joining','Renewing','Boats','Calendar','Clubs'], t.area), array_position(array['APP_SUBMITTED','APP_MORE_INFO','APP_APPROVED_PAY','APP_PAYMENT_REMINDER','APP_PAID','APP_APPROVED','APP_DECLINED','APP_EXPIRED','RENEWAL_OPEN','RENEWAL_REMINDER','RENEWAL_PAY','RENEWAL_PAY_REMINDER','RENEWED','RENEWAL_LAPSED'], t.code), t.name), '[]')
     from public.email_templates t left join public.email_wording w on w.code = t.code and w.org_id = o.id cross join lateral app.wording(t.code, o.id) u where app.may_word(o.id, t.code)))
  from public.orgs o where o.id = p_org_id and o.type in ('club','state') and app.can_edit_org(o.id)
$$;
-- Saves the wording. An empty text goes back to the State's, or to the standard one.
create function public.save_email_wording(p_org_id uuid, p_code text, p_subject text default null, p_body text default null) returns void
language plpgsql security definer set search_path = '' as $$
declare v_subject text := btrim(regexp_replace(coalesce(p_subject, ''), '\s+', ' ', 'g')); v_body text := btrim(replace(coalesce(p_body, ''), E'\r', ''), E' \n\t');
begin
  if p_subject is null and p_body is null then
    if not app.may_word(p_org_id, p_code) then raise exception 'You cannot change the wording of this email' using errcode = '42501'; end if;
    delete from public.email_wording where org_id = p_org_id and code = p_code;
    return;
  end if;
  perform app.check_wording(p_org_id, p_code, v_subject, v_body);
  insert into public.email_wording (org_id, code, subject, body) values (p_org_id, p_code, v_subject, v_body) on conflict (org_id, code) do update set subject = excluded.subject, body = excluded.body;
end $$;
-- Sends the text to the person who writes it, and to nobody else.
create function public.test_email_wording(p_org_id uuid, p_code text, p_subject text, p_body text) returns text
language plpgsql security definer set search_path = '' as $$
declare v_to text := app.my_email(); v_on boolean := app.setting('email_mode') = '"send"'; v_vars jsonb := app.sample_fields(p_org_id);
begin
  perform app.check_wording(p_org_id, p_code, btrim(coalesce(p_subject, '')), btrim(coalesce(p_body, '')));
  if v_to is null then raise exception 'Confirm your email address first' using errcode = '42501'; end if;
  if not app.within_rate('wording_test:' || auth.uid(), 20, 3600) then raise exception 'You have sent 20 tests in an hour. Try again later' using errcode = '22023'; end if;
  insert into public.email_outbox (code, org_id, recipient, subject, body, entity_type, dedupe_key, status)
  values (p_code, p_org_id, v_to, 'Test: ' || app.fill(btrim(p_subject), v_vars), app.fill(btrim(p_body), v_vars), 'test', concat_ws('|', 'test', p_code, auth.uid(), clock_timestamp()), case when v_on then 'pending' else 'logged' end);
  return case when v_on then v_to end;
end $$;

revoke execute on function app.wording(text, uuid), app.fill(text, jsonb), app.sample_fields(uuid), app.may_word(uuid, text), app.check_wording(uuid, text, text, text) from public, anon, authenticated;
revoke execute on function public.email_wording_list(uuid), public.save_email_wording(uuid, text, text, text), public.test_email_wording(uuid, text, text, text) from public, anon;
grant execute on function public.email_wording_list(uuid), public.save_email_wording(uuid, text, text, text), public.test_email_wording(uuid, text, text, text) to authenticated;
