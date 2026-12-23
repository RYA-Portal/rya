-- Phase 2, step 5b: renewing a membership, reminders and lapsing.
-- Design: membership-application.md, "Renewals"; roadmap.md, Phase 2 plan.
-- Renewals run between the State's opening date and its last day to renew (membership_dates, 1 June to 31 July unless the State changes it).
-- A renewal with the same kind of membership needs nobody's approval: it is done when the club marks the payment. A different kind goes to the club
-- and the State. Someone who has not renewed by the last day gets a lapsed membership in the new season, so last season stays as it was.

alter table public.applications add column auto boolean not null default false;   -- a renewal that nobody has to check
alter table public.applications alter column email drop not null;                 -- the club can renew someone who has no email

insert into public.email_templates (code, subject, body) values
  ('RENEWAL_OPEN', 'Renew your membership of {{club}} for {{season}}', 'You can now renew your membership of {{club}} for {{season}}. The last day is {{last}}. Open {{link}} and sign in with this email address.'),
  ('RENEWAL_REMINDER', 'Reminder: renew your membership of {{club}} by {{last}}', 'Your membership of {{club}} is not renewed for {{season}} yet. After {{last}} it lapses. Open {{link}} and sign in with this email address. If you have just paid, there is nothing more to do.'),
  ('RENEWAL_PAY', 'Pay ${{amount}} to renew your membership of {{club}}', 'To finish your renewal for {{season}}, {{ref}}, please pay ${{amount}} by EFT by {{due}}. Account name: {{eft_name}}. BSB: {{eft_bsb}}. Account number: {{eft_account}}. Reference: {{ref}}. The club marks your payment when it arrives.'),
  ('RENEWAL_PAY_REMINDER', 'Reminder: pay ${{amount}} to renew your membership of {{club}}', 'The payment for your renewal for {{season}}, {{ref}}, has not arrived yet. Please pay ${{amount}} by EFT by {{due}}. Account name: {{eft_name}}. BSB: {{eft_bsb}}. Account number: {{eft_account}}. Reference: {{ref}}. If you have just paid, there is nothing more to do.'),
  ('RENEWED', 'Your membership of {{club}} is renewed', 'Your membership of {{club}} is renewed for {{season}}. To see your details and boats, open {{record}}.'),
  ('RENEWAL_LAPSED', 'Your membership of {{club}} has lapsed', 'Your membership of {{club}} was not renewed for {{season}} by {{last}}, so it has lapsed. To come back, contact the club or apply at {{link}}.'),
  ('RENEWAL_SETUP', 'Get ready for renewals for {{season}}', '{{org}} is not ready for renewals for {{season}}, which open on {{opens}}. Open Portal > Fees and joining and enter the prices for {{season}}. You can copy them from the season before.');

-- ---------------------------------------------------------------- which season, and who
create function app.season_before(p_season uuid) returns uuid
language sql stable security definer set search_path = '' as $$
  select b.id from public.seasons s join public.seasons b on b.org_id = s.org_id and b.end_date < s.start_date where s.id = p_season order by b.end_date desc limit 1
$$;
-- The last day a membership of a season still counts: the last day to renew it, once the State has added the next season.
create function app.covered_until(p_season uuid) returns date
language sql stable security definer set search_path = '' as $$
  select greatest(s.end_date, (select d.lapses_on from public.seasons n cross join lateral app.season_dates(n.id) d where n.org_id = s.org_id and n.start_date > s.end_date order by n.start_date limit 1)) from public.seasons s where s.id = p_season
$$;
-- The season a club's members can renew for today. Empty when there is none, or the club has no prices or bank account.
create function app.renewal_season(p_club uuid) returns uuid
language sql stable security definer set search_path = '' as $$
  select y.id from public.orgs o join public.seasons y on y.org_id = o.state_id cross join lateral app.season_dates(y.id) d
  where o.id = p_club and o.type = 'club' and o.status = 'active' and app.flag('members', o.state_id) and app.area_source(o.id, 'memberships') = 'portal' and app.published_policy(o.state_id) is not null
    and current_date between d.opens_on and d.lapses_on and app.season_before(y.id) is not null and exists (select 1 from public.membership_settings where org_id = o.id and eft_account is not null)
    and exists (select 1 from public.membership_tiers t where t.club_id = o.id and t.season_id = y.id and t.active and app.quote(t.id, current_date, false) is not null)
  order by y.start_date desc limit 1
$$;
-- Members of the season before who have not renewed and have nothing under way.
create function app.renewable(p_club uuid, p_season uuid) returns table (membership_id uuid, person_id uuid, state_member_id uuid, type text)
language sql stable security definer set search_path = '' as $$
  select m.id, sm.person_id, sm.id, m.type from public.memberships m join public.state_members sm on sm.id = m.state_member_id
  where m.club_id = p_club and m.season_id = app.season_before(p_season) and m.status = 'active'
    and not exists (select 1 from public.memberships n where n.state_member_id = m.state_member_id and n.club_id = p_club and n.season_id = p_season and n.status <> 'lapsed')
    and not exists (select 1 from public.application_people p join public.applications a on a.id = p.application_id where p.person_id = sm.person_id and p.removed_at is null and a.club_id = p_club and a.season_id = p_season and a.status in ('submitted','more_info','awaiting_payment','state_review'))
$$;
-- Where to write about a renewal: a junior's parent, the address someone signs in with, or the one the club holds.
create function app.person_contact(p_person uuid) returns text
language sql stable security definer set search_path = '' as $$
  select case when app.is_minor(p_person) then app.person_email(p_person) else coalesce(app.person_email(p_person), (select email from public.people where id = p_person)) end
$$;

-- ---------------------------------------------------------------- as in 20261224000100, and for renewals
create or replace function app.tell_applicant(p_code text, p_id uuid, p_once text default null) returns void
language plpgsql security definer set search_path = '' as $$
declare a public.applications; s public.membership_settings; v_code text := p_code;
begin
  select * into a from public.applications where id = p_id; select * into s from public.membership_settings where org_id = a.club_id;
  -- A renewal has its own words. One that ends unpaid is told by run_renewal_jobs.
  if a.kind = 'renewal' then v_code := case p_code when 'APP_APPROVED_PAY' then 'RENEWAL_PAY' when 'APP_PAYMENT_REMINDER' then 'RENEWAL_PAY_REMINDER' when 'APP_APPROVED' then 'RENEWED' when 'APP_EXPIRED' then null else p_code end; end if;
  if v_code is null or a.email is null then return; end if;
  perform app.queue_email(v_code, a.club_id, a.email, jsonb_build_object('ref', a.ref, 'club', (select name from public.orgs where id = a.club_id), 'state', (select name from public.orgs where id = a.state_id),
    'note', a.note, 'amount', (select to_char(coalesce(sum(amount), 0), 'FM999990.00') from public.fees where application_id = a.id and line = 'member_club' and cancelled_at is null), 'season', (select label from public.seasons where id = a.season_id), 'due', to_char(a.due_on, 'FMDD FMMonth YYYY'),
    'eft_name', s.eft_name, 'eft_bsb', s.eft_bsb, 'eft_account', s.eft_account, 'link', app.portal_link('join'), 'record', app.portal_link('record')), 'application', a.id, p_once);
end $$;

create function app.charge(p_id uuid) returns void
language plpgsql security definer set search_path = '' as $$
declare a public.applications;
begin
  select * into a from public.applications where id = p_id;
  insert into public.fees (line, kind, state_id, club_id, season_id, application_id, amount)
  select 'member_club', k, a.state_id, a.club_id, a.season_id, a.id, (a.quote ->> k)::numeric from unnest(array['joining','club']) k where (a.quote ->> k)::numeric > 0;
  insert into public.fees (line, kind, state_id, club_id, season_id, application_id, amount)
  select 'member_club', 'state', a.state_id, a.club_id, a.season_id, a.id, (a.quote ->> 'state')::numeric from public.application_people p
  where p.application_id = a.id and p.removed_at is null and (a.quote ->> 'state')::numeric > 0 and not app.has_state_membership(p.person_id, a.state_id, a.season_id) order by p.position;
end $$;
create or replace function app.accept_application(p_id uuid) returns void
language plpgsql security definer set search_path = '' as $$
declare a public.applications; v_total numeric;
begin
  update public.applications set approved_at = now(), note = null,
    -- A renewal that nobody has to check is due on the last day to renew.
    due_on = case when auto then (select lapses_on from app.season_dates(season_id)) when kind = 'renewal' then (select greatest(lapses_on, current_date + pay_days) from app.season_dates(season_id)) else current_date + (select pay_days from app.season_dates(season_id)) end
  where id = p_id returning * into a;
  insert into public.application_events (application_id, action, by_user) values (a.id, 'accepted', null);
  perform app.charge(a.id);
  select coalesce(sum(amount), 0) into v_total from public.fees where application_id = a.id and cancelled_at is null;
  if v_total = 0 then perform app.enrol(a.id, current_date);
  else
    update public.applications set status = 'awaiting_payment' where id = a.id;
    perform app.tell_applicant('APP_APPROVED_PAY', a.id);
  end if;
end $$;
create or replace function app.enrol(p_id uuid, p_paid_on date) returns void
language plpgsql security definer set search_path = '' as $$
declare a public.applications; t public.membership_tiers; p public.application_people; v_person uuid; v_sm uuid; v_m uuid; v_minor boolean;
begin
  select * into a from public.applications where id = p_id; select * into t from public.membership_tiers where id = a.tier_id;
  update public.applications set status = 'state_review', paid_on = p_paid_on where id = a.id;
  update public.fees set paid_on = p_paid_on where application_id = a.id and line = 'member_club' and cancelled_at is null;
  for p in select * from public.application_people where application_id = a.id and removed_at is null order by position loop
    v_person := p.person_id; v_minor := p.dob > current_date - interval '18 years';
    if v_person is null then
      insert into public.people (given_name, family_name, dob, email, arya_no, created_by) values (p.given_name, p.family_name, p.dob, p.email, p.arya_no, a.auth_user_id) returning id into v_person;
      -- The applicant's email is confirmed and the club has said who they are, so this is their record.
      if not v_minor and p.email = a.email and a.auth_user_id is not null and not exists (select 1 from public.people where auth_user_id = a.auth_user_id) then update public.people set auth_user_id = a.auth_user_id where id = v_person; end if;
    end if;
    -- Someone already registered in this State keeps their parent club and that club's contact details.
    insert into public.state_members (person_id, state_id, parent_club_id, phone, address, guardian_name, guardian_email, guardian_phone)
    values (v_person, a.state_id, coalesce(p.home_club_id, a.club_id), p.phone, p.address, p.guardian_name, case when v_minor then a.email end, p.guardian_phone) on conflict (person_id, state_id) do nothing;
    select id into v_sm from public.state_members where person_id = v_person and state_id = a.state_id;
    insert into public.memberships (state_member_id, state_id, club_id, season_id, type, paid, paid_on, status, ext_id) values (v_sm, a.state_id, a.club_id, a.season_id, t.type, true, p_paid_on, case when a.auto then 'active' else 'pending' end,
      -- A renewed member keeps the club's number for them.
      (select m.ext_id from public.memberships m join public.seasons s on s.id = m.season_id where m.state_member_id = v_sm and m.club_id = a.club_id and m.season_id <> a.season_id order by s.start_date desc limit 1))
    on conflict (state_member_id, club_id, season_id) do update set type = excluded.type, paid = true, paid_on = excluded.paid_on, status = case when public.memberships.status = 'lapsed' then excluded.status else public.memberships.status end returning id into v_m;
    update public.application_people set person_id = v_person, membership_id = v_m where id = p.id;
    insert into public.consents (person_id, kind, given, given_by, policy_id, recorded_by, at)
    select v_person, k.key, k.value::boolean, case when v_minor then 'guardian' else 'self' end, a.policy_id, a.auth_user_id, a.submitted_at from jsonb_each_text(a.answers) k
    -- One adult cannot choose for another. The others choose in My sailing record.
    where p.position = 1 or v_minor or k.key in ('policy','club_rules','member_protection');
  end loop;
  -- Nothing changed since the State approved these members, so it does not check them again (agreed 14 Dec).
  if a.auto then perform app.finish_application(a.id); end if;
end $$;
create or replace function public.mark_application_paid(p_id uuid, p_paid_on date) returns void
language plpgsql security definer set search_path = '' as $$
declare a public.applications;
begin
  select * into a from public.applications where id = p_id for update;
  if a.id is null or not app.has_club_role(a.club_id, array['club_admin','membership_secretary','treasurer']) then raise exception 'You cannot mark this payment' using errcode = '42501'; end if;
  if a.status <> 'awaiting_payment' then raise exception 'This application is not waiting for a payment' using errcode = '22023'; end if;
  if not app.flag('members', a.state_id) then raise exception 'Member records are not open in this State yet' using errcode = '22023'; end if;
  if p_paid_on is null or p_paid_on > current_date + 1 or p_paid_on < a.approved_at::date - 60 then raise exception 'Check the date of the payment' using errcode = '22023'; end if;
  insert into public.application_events (application_id, action) values (a.id, 'paid');
  perform app.enrol(a.id, p_paid_on);
  if not a.auto then perform app.tell_applicant('APP_PAID', a.id); end if;
end $$;
create or replace function public.answer_application(p_id uuid, p_action text, p_note text default null, p_matches jsonb default '{}') returns text
language plpgsql security definer set search_path = '' as $$
declare a public.applications; p public.application_people; q public.people; v_pick text; v_ids uuid[]; v_note text := left(nullif(btrim(p_note), ''), 1000);
begin
  select * into a from public.applications where id = p_id for update;
  if a.id is null or not app.can_approve(a.club_id) then raise exception 'You cannot answer this application' using errcode = '42501'; end if;
  if a.status <> 'submitted' and not (p_action = 'decline' and a.status in ('more_info','awaiting_payment')) then raise exception 'This application is not waiting for the club' using errcode = '22023'; end if;
  if not app.flag('members', a.state_id) then raise exception 'Member records are not open in this State yet' using errcode = '22023'; end if;
  if p_action = 'ask' and a.kind = 'renewal' then raise exception 'A renewal has no form to change. Contact the member, then approve or decline' using errcode = '22023'; end if;
  if p_action in ('ask','decline') then
    if v_note is null then raise exception 'Say why, so the applicant knows' using errcode = '22023'; end if;
    update public.applications set status = case p_action when 'ask' then 'more_info' else 'declined' end, note = v_note, closed_at = case p_action when 'decline' then now() end where id = a.id;
    update public.fees set cancelled_at = now() where application_id = a.id and paid_on is null and cancelled_at is null;
    insert into public.application_events (application_id, action, note) values (a.id, case p_action when 'ask' then 'asked' else 'declined' end, v_note);
    perform app.tell_applicant(case p_action when 'ask' then 'APP_MORE_INFO' else 'APP_DECLINED' end, a.id, clock_timestamp()::text);
    return 'told';
  elsif p_action is distinct from 'approve' then raise exception 'Choose approve, ask or decline' using errcode = '22023';
  end if;

  for p in select * from public.application_people where application_id = a.id and removed_at is null order by position loop
    v_pick := p_matches ->> p.id::text; q := null;
    if p.person_id is null and p.arya_no is not null then
      select * into q from public.people where arya_no = p.arya_no;
      if q.id is not null and lower(q.family_name) <> lower(p.family_name) then raise exception 'ARYA number % belongs to someone with a different family name. Ask the applicant to check it', p.arya_no using errcode = '22023'; end if;
      if q.id is not null then update public.application_people set person_id = q.id, is_new = false where id = p.id; continue; end if;
    end if;
    if p.person_id is not null and v_pick is null then continue; end if;
    select array_agg(m.person_id) into v_ids from app.possible_people(a.club_id, p.given_name, p.family_name, p.dob, p.email) m;
    if v_pick = 'new' and p.person_id is null then update public.application_people set is_new = true where id = p.id;
    elsif v_pick is not null and p.person_id is null then
      if v_pick::uuid <> all (coalesce(v_ids, '{}')) then raise exception 'That person does not match these details' using errcode = '22023'; end if;
      update public.application_people set person_id = v_pick::uuid, is_new = false where id = p.id;
    elsif v_ids is not null and p.person_id is null and not p.is_new then raise exception 'Say first whether % is already recorded', p.given_name || ' ' || p.family_name using errcode = '22023';
    end if;
  end loop;
  if exists (select 1 from public.application_people where application_id = a.id and removed_at is null and person_id is not null group by person_id having count(*) > 1) then raise exception 'Two people on this application are the same person' using errcode = '22023'; end if;
  if exists (select 1 from public.application_people x join public.state_members sm on sm.person_id = x.person_id join public.memberships m on m.state_member_id = sm.id where x.application_id = a.id and x.removed_at is null and m.club_id = a.club_id and m.season_id = a.season_id and m.status <> 'lapsed') then
    raise exception 'One of these people is already a member of your club for the season' using errcode = '22023';
  end if;

  if not exists (select 1 from public.application_events where application_id = a.id and action = 'approved' and by_user = auth.uid() and at >= a.submitted_at) then insert into public.application_events (application_id, action, note) values (a.id, 'approved', v_note); end if;
  if (select count(distinct by_user) from public.application_events where application_id = a.id and action = 'approved' and at >= a.submitted_at) < app.approvals_needed(a.club_id) then return 'counted'; end if;
  perform app.accept_application(a.id);
  return 'accepted';
end $$;
create or replace function public.my_applications() returns jsonb
language sql stable security definer set search_path = '' as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', a.id, 'kind', a.kind, 'ref', a.ref, 'club_id', a.club_id, 'club', o.name, 'state', s.name, 'season', y.label, 'tier_id', a.tier_id, 'tier', t.name, 'type', t.type, 'status', a.status, 'note', a.note, 'message', a.message, 'answers', a.answers,
      'total', app.application_total(a.id), 'fees', app.application_fees(a.id), 'due_on', a.due_on, 'paid_on', a.paid_on, 'submitted_at', a.submitted_at, 'closed_at', a.closed_at,
      'returned', exists (select 1 from public.application_people p join public.memberships m on m.id = p.membership_id where p.application_id = a.id and m.status = 'returned'),
      'pay', case when a.status = 'awaiting_payment' then (select jsonb_build_object('name', eft_name, 'bsb', eft_bsb, 'account', eft_account) from public.membership_settings where org_id = a.club_id) end,
      'people', (select jsonb_agg(x - 'is_new') from jsonb_array_elements(app.application_people_json(a.id)) x)) order by a.created_at desc), '[]')
  from public.applications a join public.orgs o on o.id = a.club_id join public.orgs s on s.id = a.state_id join public.seasons y on y.id = a.season_id join public.membership_tiers t on t.id = a.tier_id
  where a.auth_user_id = auth.uid() and (a.closed_at is null or a.closed_at > now() - interval '12 months')
$$;
create or replace function public.application_list(p_org_id uuid) returns jsonb
language sql stable security definer set search_path = '' as $$
  with me as (select p_org_id in (select app.member_states()) as state, app.can_approve(p_org_id) as approve, app.has_club_role(p_org_id, array['club_admin','membership_secretary']) as sees, app.has_club_role(p_org_id, array['club_admin','membership_secretary','treasurer']) as money)
  select coalesce(jsonb_agg(jsonb_build_object('id', a.id, 'kind', a.kind, 'ref', a.ref, 'club_id', a.club_id, 'club', o.name, 'season', y.label, 'tier', t.name, 'type', t.type, 'status', a.status, 'submitted_at', a.submitted_at, 'due_on', a.due_on, 'paid_on', a.paid_on, 'closed_at', a.closed_at,
      'name', (select string_agg(p.given_name || ' ' || p.family_name, ', ' order by p.position) from public.application_people p where p.application_id = a.id and p.removed_at is null), 'total', app.application_total(a.id), 'fees', app.application_fees(a.id))
    || case when me.state or me.approve or me.sees then jsonb_build_object('email', a.email, 'message', a.message, 'note', a.note, 'people', app.application_people_json(a.id), 'answers', a.answers,
      'yes', v.yes, 'needed', app.approvals_needed(a.club_id), 'mine', v.mine,
      'events', (select jsonb_agg(jsonb_build_object('action', e.action, 'at', e.at, 'note', e.note, 'by', (select u.email from auth.users u where u.id = e.by_user)) order by e.id) from public.application_events e where e.application_id = a.id),
      'before', (select coalesce(jsonb_agg(jsonb_build_object('club', c.name, 'status', b.status, 'note', b.note, 'at', b.closed_at) order by b.closed_at desc), '[]') from public.applications b join public.orgs c on c.id = b.club_id
                 where b.id <> a.id and b.status in ('declined','withdrawn','expired') and b.closed_at > now() - interval '12 months' and exists (select 1 from public.application_people p join public.application_people z on lower(z.family_name) = lower(p.family_name) and lower(z.given_name) = lower(p.given_name) and z.dob = p.dob
                 where p.application_id = a.id and z.application_id = b.id))) else '{}' end order by a.submitted_at desc), '[]')
  from me, public.applications a join public.orgs o on o.id = a.club_id join public.seasons y on y.id = a.season_id join public.membership_tiers t on t.id = a.tier_id
  cross join lateral (select count(distinct e.by_user) as yes, coalesce(bool_or(e.by_user = auth.uid()), false) as mine from public.application_events e where e.application_id = a.id and e.action = 'approved' and e.at >= a.submitted_at) v
  where (a.club_id = p_org_id or a.state_id = p_org_id) and a.status <> 'draft' and (a.closed_at is null or a.closed_at > now() - interval '12 months')
    and (me.state or me.approve or me.sees or (me.money and a.status = 'awaiting_payment'))
$$;

-- ---------------------------------------------------------------- the member renews
create function app.start_renewal(p_club uuid, p_tier uuid, p_people uuid[], p_answers jsonb, p_user uuid, p_email text) returns public.applications
language plpgsql security definer set search_path = '' as $$
declare a public.applications; t public.membership_tiers; v_season uuid := app.renewal_season(p_club); v_name text; v_same boolean;
begin
  if v_season is null then raise exception 'Renewals are not open at this club' using errcode = '22023'; end if;
  select * into t from public.membership_tiers where id = p_tier and club_id = p_club and season_id = v_season and active;
  if t.id is null or app.quote(t.id, current_date, false) is null then raise exception 'Choose a membership' using errcode = '22023'; end if;
  p_people := array(select distinct x from unnest(p_people) x where x is not null);
  if t.type = 'family' and cardinality(p_people) not between 2 and 8 then raise exception 'A family membership is for 2 to 8 people' using errcode = '22023'; end if;
  if t.type <> 'family' and cardinality(p_people) <> 1 then raise exception 'Only a family membership has more than one person' using errcode = '22023'; end if;
  -- One at a time for each person, so that two renewals cannot start together.
  perform 1 from public.people where id = any (p_people) order by id for update;
  if (select count(*) from app.renewable(p_club, v_season) r where r.person_id = any (p_people)) <> cardinality(p_people) then raise exception 'Someone here was not a member last season, or has renewed already' using errcode = '22023'; end if;
  if t.type = 'junior' then
    select p.given_name into v_name from public.people p where p.id = any (p_people) and p.dob is not null and not app.is_junior(p.dob, v_season) limit 1;
    if v_name is not null then raise exception '% is 18 before the season starts, so choose another membership', v_name using errcode = '22023'; end if;
  end if;
  select bool_and(r.type = t.type) into v_same from app.renewable(p_club, v_season) r where r.person_id = any (p_people);
  insert into public.applications (kind, club_id, state_id, season_id, tier_id, auth_user_id, email, status, auto, quote, answers, policy_id, submitted_at)
  select 'renewal', o.id, o.state_id, v_season, t.id, p_user, p_email, 'submitted', v_same, app.quote(t.id, current_date, false), p_answers, app.published_policy(o.state_id), clock_timestamp() from public.orgs o where o.id = p_club returning * into a;
  insert into public.application_people (application_id, position, given_name, family_name, dob, email, arya_no, phone, address, guardian_name, guardian_phone, person_id)
  select a.id, row_number() over (order by p.dob nulls first, p.id), p.given_name, p.family_name, p.dob, p.email, p.arya_no, sm.phone, sm.address, sm.guardian_name, sm.guardian_phone, p.id
  from public.people p join public.state_members sm on sm.person_id = p.id and sm.state_id = a.state_id where p.id = any (p_people);
  insert into public.application_events (application_id, action) values (a.id, 'submitted');
  return a;
end $$;

-- The people someone may renew: themselves, a junior they speak for, and the family they applied with last season.
create function app.i_may_renew(p_person uuid) returns boolean
language sql stable security definer set search_path = '' as $$
  select app.speaks_for(p_person) is not null or exists (select 1 from public.application_people p join public.applications a on a.id = p.application_id join public.membership_tiers t on t.id = a.tier_id join public.seasons s on s.id = a.season_id
    where p.person_id = p_person and p.removed_at is null and a.auth_user_id = auth.uid() and a.status = 'approved' and t.type = 'family' and s.end_date > current_date - interval '6 months')
$$;
create function public.my_renewals() returns jsonb
language sql stable security definer set search_path = '' as $$
  with near as (select p.id from public.people p where p.auth_user_id = auth.uid() or p.id in (select person_id from public.state_members where guardian_email = app.my_email())
                or p.id in (select x.person_id from public.application_people x join public.applications a on a.id = x.application_id where a.auth_user_id = auth.uid())),
  clubs as (select c.club_id, app.renewal_season(c.club_id) as season_id from (select distinct m.club_id from public.memberships m join public.state_members sm on sm.id = m.state_member_id where sm.person_id in (select id from near)) c)
  select coalesce(jsonb_agg(jsonb_build_object('club_id', o.id, 'club', o.name, 'state', s.name, 'state_slug', s.slug, 'season', y.label, 'starts_on', y.start_date, 'lapses_on', (select lapses_on from app.season_dates(y.id)), 'rules_url', w.constitution_url,
      'protection_url', (select protection_url from public.membership_settings where org_id = o.state_id), 'people', r.people,
      'tiers', (select jsonb_agg(jsonb_build_object('id', t.id, 'name', t.name, 'type', t.type, 'description', t.description, 'quote', app.quote(t.id, current_date, false)) order by t.sort, t.name) from public.membership_tiers t
                where t.club_id = o.id and t.season_id = y.id and t.active and app.quote(t.id, current_date, false) is not null)) order by o.name), '[]')
  from clubs c join public.orgs o on o.id = c.club_id join public.orgs s on s.id = o.state_id join public.seasons y on y.id = c.season_id left join public.club_site w on w.club_id = o.id
  cross join lateral (select jsonb_agg(jsonb_build_object('person_id', p.id, 'name', p.given_name || ' ' || p.family_name, 'type', x.type, 'speaks', app.speaks_for(p.id), 'state_paid', app.has_state_membership(p.id, o.state_id, y.id)) order by p.dob nulls first, p.given_name) as people
                      from app.renewable(o.id, y.id) x join public.people p on p.id = x.person_id where x.person_id in (select id from near) and app.i_may_renew(x.person_id)) r
  where r.people is not null
$$;
create function public.renew_membership(p_club_id uuid, p_tier_id uuid, p_person_ids uuid[], p_answers jsonb) returns text
language plpgsql security definer set search_path = '' as $$
declare a public.applications; v_email text := app.my_email(); x uuid;
begin
  if v_email is null then raise exception 'Confirm your email address first' using errcode = '42501'; end if;
  if not app.within_rate('application_new:' || auth.uid(), 10, 86400) then raise exception 'You have started 10 applications today. Try again tomorrow' using errcode = '22023'; end if;
  foreach x in array coalesce(p_person_ids, '{}') loop if not app.i_may_renew(x) then raise exception 'This is not your record' using errcode = '42501'; end if; end loop;
  if (select count(*) from unnest(array['policy','club_rules','member_protection']) k where (p_answers ->> k)::boolean) < 3 then raise exception 'Agree to the privacy policy, the club''s rules and the member protection policy to renew' using errcode = '22023'; end if;
  -- The other choices stay as they are in My sailing record.
  a := app.start_renewal(p_club_id, p_tier_id, p_person_ids, '{"policy":true,"club_rules":true,"member_protection":true}', auth.uid(), v_email);
  if a.auto then perform app.accept_application(a.id);
  else perform app.tell_applicant('APP_SUBMITTED', a.id); perform app.tell_approvers(a.id, '1'); end if;
  return (select status from public.applications where id = a.id);
end $$;

-- ---------------------------------------------------------------- the club's side
create function public.renewal_list(p_club_id uuid) returns jsonb
language sql stable security definer set search_path = '' as $$
  select jsonb_build_object('season', y.label, 'starts_on', y.start_date, 'lapses_on', (select lapses_on from app.season_dates(y.id)),
    'renewed', (select count(*) from public.memberships n join public.memberships b on b.state_member_id = n.state_member_id and b.club_id = n.club_id and b.season_id = app.season_before(y.id) where n.club_id = p_club_id and n.season_id = y.id and n.status <> 'lapsed'),
    'tiers', (select coalesce(jsonb_agg(jsonb_build_object('id', t.id, 'name', t.name, 'type', t.type, 'quote', app.quote(t.id, current_date, false)) order by t.sort, t.name), '[]') from public.membership_tiers t where t.club_id = p_club_id and t.season_id = y.id and t.active and app.quote(t.id, current_date, false) is not null),
    'left', (select coalesce(jsonb_agg(jsonb_build_object('person_id', p.id, 'name', p.given_name || ' ' || p.family_name, 'family_name', p.family_name, 'type', r.type, 'state_paid', app.has_state_membership(p.id, y.org_id, y.id), 'told', app.person_contact(p.id) is not null) order by p.family_name, p.given_name), '[]') from app.renewable(p_club_id, y.id) r join public.people p on p.id = r.person_id))
  from public.seasons y where y.id = app.renewal_season(p_club_id) and app.has_club_role(p_club_id, array['club_admin','membership_secretary'])
$$;
-- For members who pay the club without signing in. The club has the money, so there is nothing left to mark.
create function public.renew_for_members(p_club_id uuid, p_tier_id uuid, p_person_ids uuid[], p_paid_on date) returns text
language plpgsql security definer set search_path = '' as $$
declare a public.applications;
begin
  if not app.has_club_role(p_club_id, array['club_admin','membership_secretary']) then raise exception 'Your role cannot renew members' using errcode = '42501'; end if;
  if p_paid_on is null or p_paid_on not between current_date - 180 and current_date + 1 then raise exception 'Check the date of the payment' using errcode = '22023'; end if;
  a := app.start_renewal(p_club_id, p_tier_id, p_person_ids, '{}', null, null);
  update public.applications set approved_at = now(), due_on = p_paid_on, email = (select app.person_contact(p.person_id) from public.application_people p where p.application_id = a.id order by p.position limit 1) where id = a.id;
  insert into public.application_events (application_id, action) values (a.id, 'approved'), (a.id, 'paid');
  perform app.charge(a.id);
  perform app.enrol(a.id, p_paid_on);
  return (select status from public.applications where id = a.id);
end $$;

-- ---------------------------------------------------------------- each night
create function app.tell_renewal(p_code text, p_club uuid, p_season uuid, p_person uuid, p_stage text) returns void
language sql security definer set search_path = '' as $$
  -- One email for each address and stage, so a family that shares an address gets one.
  select app.queue_email(p_code, p_club, app.person_contact(p_person), jsonb_build_object('club', (select name from public.orgs where id = p_club), 'season', (select label from public.seasons where id = p_season),
    'last', (select to_char(lapses_on, 'FMDD FMMonth YYYY') from app.season_dates(p_season)), 'link', app.portal_link('join')), 'renewal', p_club, p_season || p_stage)
$$;
create function app.run_renewal_jobs() returns void
language plpgsql security definer set search_path = '' as $$
declare c record; y record; r record; t record; v_to text; v_code text; v_stage text; a public.applications;
begin
  for y in select s.*, d.opens_on, d.lapses_on, o.name as state_name from public.seasons s join public.orgs o on o.id = s.org_id and o.type = 'state' cross join lateral app.season_dates(s.id) d
           where app.flag('members', s.org_id) and app.season_before(s.id) is not null and current_date between d.opens_on - 14 and s.end_date loop
    -- Two weeks ahead, those who have no prices yet hear about it once.
    if current_date <= y.start_date and not exists (select 1 from public.state_fees where season_id = y.id) then
      for v_to in select * from app.org_recipients(y.org_id, array['state_admin']) loop
        perform app.queue_email('RENEWAL_SETUP', y.org_id, v_to, jsonb_build_object('org', y.state_name, 'season', y.label, 'opens', to_char(y.opens_on, 'FMDD FMMonth YYYY')), 'org', y.org_id, y.id::text);
      end loop;
    end if;
    for c in select o.id, o.name from public.orgs o where o.type = 'club' and o.state_id = y.org_id and o.status = 'active' and app.area_source(o.id, 'memberships') = 'portal'
             and exists (select 1 from public.membership_settings where org_id = o.id and eft_account is not null) loop
      if current_date <= y.start_date and not exists (select 1 from public.membership_tiers where club_id = c.id and season_id = y.id and active) then
        for v_to in select * from app.org_recipients(c.id, array['club_admin','membership_secretary']) loop
          perform app.queue_email('RENEWAL_SETUP', c.id, v_to, jsonb_build_object('org', c.name, 'season', y.label, 'opens', to_char(y.opens_on, 'FMDD FMMonth YYYY')), 'org', c.id, y.id::text);
        end loop;
      end if;
      if app.renewal_season(c.id) = y.id then
        -- A life member with nothing to pay has nothing to do.
        select x.id into t from public.membership_tiers x where x.club_id = c.id and x.season_id = y.id and x.active and x.type = 'life' and (app.quote(x.id, current_date, false) ->> 'club')::numeric + (app.quote(x.id, current_date, false) ->> 'state')::numeric = 0 order by x.sort limit 1;
        if t.id is not null then
          for r in select * from app.renewable(c.id, y.id) where type = 'life' loop
            a := app.start_renewal(c.id, t.id, array[r.person_id], '{}', null, app.person_contact(r.person_id));
            perform app.accept_application(a.id);
          end loop;
        end if;
        v_stage := case when current_date >= y.lapses_on - 7 then 'last' when current_date >= y.start_date then 'start' else 'open' end;
        for r in select * from app.renewable(c.id, y.id) loop perform app.tell_renewal(case v_stage when 'open' then 'RENEWAL_OPEN' else 'RENEWAL_REMINDER' end, c.id, y.id, r.person_id, v_stage); end loop;
      -- Only where members could renew in time: a club that sets up its prices later has nobody lapse by surprise.
      elsif current_date > y.lapses_on and exists (select 1 from public.membership_tiers where club_id = c.id and season_id = y.id and created_at::date <= y.lapses_on) then
        for r in select x.* from app.renewable(c.id, y.id) x where not exists (select 1 from public.memberships n where n.state_member_id = x.state_member_id and n.club_id = c.id and n.season_id = y.id) loop
          insert into public.memberships (state_member_id, state_id, club_id, season_id, type, status) values (r.state_member_id, y.org_id, c.id, y.id, r.type, 'lapsed');
          perform app.tell_renewal('RENEWAL_LAPSED', c.id, y.id, r.person_id, 'lapsed');
        end loop;
      end if;
    end loop;
  end loop;
end $$;
select cron.schedule('rya-renewals', '35 16 * * *', 'select app.run_renewal_jobs()');   -- after rya-applications, which ends the unpaid ones

-- A boat stays registered while its owner can still renew.
create or replace function app.boat_registration(p_boat uuid, p_state uuid) returns text
language sql stable security definer set search_path = '' as $$
  select case when b.retired_at is not null then 'retired' when b.hrn is null then 'no_hull_number' when b.class_note is not null then 'sent_back'
    when app.boat_owner(b.id) is null then 'no_owner'
    when exists (select 1 from public.state_members sm join public.memberships m on m.state_member_id = sm.id join public.seasons s on s.id = m.season_id
                 where sm.person_id = app.boat_owner(b.id) and m.state_id = p_state and m.status = 'active' and current_date >= s.start_date and current_date <= app.covered_until(s.id)) then 'registered'
    else 'owner_not_approved' end
  from public.boats b where b.id = p_boat
$$;

-- ---------------------------------------------------------------- access
revoke execute on function app.season_before(uuid), app.covered_until(uuid), app.renewal_season(uuid), app.renewable(uuid, uuid), app.person_contact(uuid), app.charge(uuid), app.start_renewal(uuid, uuid, uuid[], jsonb, uuid, text), app.i_may_renew(uuid),
  app.tell_renewal(text, uuid, uuid, uuid, text), app.run_renewal_jobs() from public, anon, authenticated;
revoke execute on function public.my_renewals(), public.renew_membership(uuid, uuid, uuid[], jsonb), public.renewal_list(uuid), public.renew_for_members(uuid, uuid, uuid[], date) from public, anon;
grant execute on function public.my_renewals(), public.renew_membership(uuid, uuid, uuid[], jsonb), public.renewal_list(uuid), public.renew_for_members(uuid, uuid, uuid[], date) to authenticated;
