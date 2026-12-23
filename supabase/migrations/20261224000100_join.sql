-- Phase 2, step 5: joining a club online. Fees, applications, the club's approval, EFT, and what the club owes the State.
-- Design: membership-application.md; security-privacy.md s7; roadmap.md, Phase 2 plan.
-- For clubs that keep their members in the Portal. A club with its own system keeps its own form.
-- A paid application becomes a membership that waits for the State, so the State approves it as it does any other (see 0700).
-- Nobody reads or writes the application tables directly. Every read and change goes through the functions below.

-- ---------------------------------------------------------------- fees
-- What a member pays the State for a season, for each kind of membership. The State sets it once and every Portal club uses it.
create table public.state_fees (
  id uuid primary key default gen_random_uuid(),
  org_id uuid not null references public.orgs(id),
  season_id uuid not null references public.seasons(id),
  type text not null check (type in ('senior','junior','family','social','life','affiliate')),
  amount numeric(8,2) not null check (amount >= 0),                    -- for each person
  arya_amount numeric(8,2) not null default 0 check (arya_amount >= 0),   -- the part the State passes on to ARYA
  part_amount numeric(8,2) check (part_amount >= 0),                   -- for someone who joins on or after part_from
  part_from date,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  created_by uuid default auth.uid(),
  unique (season_id, type),
  check (arya_amount <= amount),
  check ((part_amount is null) = (part_from is null))
);
create trigger touch before update on public.state_fees for each row execute function app.touch();

-- The memberships a club offers in a season. The State's fee is added to each.
create table public.membership_tiers (
  id uuid primary key default gen_random_uuid(),
  club_id uuid not null references public.orgs(id),
  season_id uuid not null references public.seasons(id),
  name text not null check (length(name) between 1 and 60),
  description text check (length(description) <= 300),
  type text not null default 'senior' check (type in ('senior','junior','family','social','life','affiliate')),
  club_fee numeric(8,2) not null default 0 check (club_fee >= 0),      -- once for the application, so once for a family
  joining_fee numeric(8,2) not null default 0 check (joining_fee >= 0),   -- once for the application, new members only
  part_fee numeric(8,2) check (part_fee >= 0),                         -- in place of club_fee, on or after part_from
  part_from date,
  active boolean not null default true,
  sort int not null default 100,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  created_by uuid default auth.uid(),
  unique (club_id, season_id, name),
  check ((part_fee is null) = (part_from is null))
);
create trigger touch before update on public.membership_tiers for each row execute function app.touch();

create table public.membership_settings (
  org_id uuid primary key references public.orgs(id),
  is_open boolean not null default false,                              -- the club takes applications online
  approvals_needed smallint not null default 1 check (approvals_needed between 0 and 2),   -- 0 = everyone who can approve
  eft_name text check (length(eft_name) between 2 and 80),
  eft_bsb text check (eft_bsb ~ '^\d{3}-\d{3}$'),
  eft_account text check (eft_account ~ '^\d{4,10}$'),
  protection_url text check (protection_url ~ '^https://'),            -- a State's member protection policy
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  check (not is_open or (eft_name is not null and eft_bsb is not null and eft_account is not null))
);
create trigger touch before update on public.membership_settings for each row execute function app.touch();

-- When memberships for a season open, and how long the State waits for the money (John, 23 Dec). Without a row, a season follows the dates
-- of the State's season before it, and the first one opens a month before it starts and lapses a month after.
create table public.membership_dates (
  season_id uuid primary key references public.seasons(id),
  org_id uuid not null references public.orgs(id),
  opens_on date not null,                                              -- renewals and applications for the season open
  lapses_on date not null,                                             -- last day to renew: an unpaid membership lapses the day after
  pay_days smallint not null default 30 check (pay_days between 7 and 120),   -- days to pay once the club approves an application
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  created_by uuid default auth.uid(),
  check (opens_on <= lapses_on)
);
create trigger touch before update on public.membership_dates for each row execute function app.touch();

create function app.season_dates(p_season uuid) returns table (opens_on date, lapses_on date, pay_days int)
language sql stable security definer set search_path = '' as $$
  select coalesce((d.opens_on + y.gap)::date, (s.start_date - interval '1 month')::date), coalesce((d.lapses_on + y.gap)::date, (s.start_date + interval '1 month')::date - 1), coalesce(d.pay_days, 30)::int
  from public.seasons s
  left join lateral (select m.*, x.start_date from public.membership_dates m join public.seasons x on x.id = m.season_id where x.org_id = s.org_id and x.start_date <= s.start_date order by x.start_date desc limit 1) d on true
  cross join lateral (select make_interval(years => coalesce(extract(year from s.start_date) - extract(year from d.start_date), 0)::int) as gap) y where s.id = p_season
$$;

-- Who is told about an application, and who may approve one. Empty means the usual for the role: club admins and membership secretaries.
alter table public.user_roles add column app_inform boolean, add column app_approve boolean;

create function app.check_fee_season() returns trigger
language plpgsql security definer set search_path = '' as $$
declare v_org uuid := (to_jsonb(new) ->> case when tg_table_name = 'state_fees' then 'org_id' else 'club_id' end)::uuid; s public.seasons;
begin
  select * into s from public.seasons where id = new.season_id;
  if s.org_id is distinct from (select state_id from public.orgs where id = v_org and type = case when tg_table_name = 'state_fees' then 'state' else 'club' end) then
    raise exception 'Choose a season of this State' using errcode = '22023';
  end if;
  if new.part_from not between s.start_date and s.end_date then raise exception 'The part-season date must be inside the season' using errcode = '22023'; end if;
  return new;
end $$;
create trigger season before insert or update on public.state_fees for each row execute function app.check_fee_season();
create trigger season before insert or update on public.membership_tiers for each row execute function app.check_fee_season();

create function app.check_dates() returns trigger
language plpgsql security definer set search_path = '' as $$
declare s public.seasons;
begin
  select * into s from public.seasons where id = new.season_id;
  if s.org_id <> new.org_id then raise exception 'Choose a season of this State' using errcode = '22023'; end if;
  if new.opens_on not between s.start_date - 183 and s.start_date then raise exception 'Renewals open in the 6 months before the season starts, or on its first day' using errcode = '22023'; end if;
  if new.lapses_on not between s.start_date - 1 and s.end_date then raise exception 'The last day to renew is between the day before the season starts and its last day' using errcode = '22023'; end if;
  return new;
end $$;
create trigger season before insert or update on public.membership_dates for each row execute function app.check_dates();

-- ---------------------------------------------------------------- applications
create table public.applications (
  id uuid primary key default gen_random_uuid(),
  ref text not null unique default 'RYA-' || upper(substr(md5(gen_random_uuid()::text), 1, 7)),   -- goes on the EFT payment
  kind text not null default 'new' check (kind in ('new','renewal')),
  club_id uuid not null references public.orgs(id),
  state_id uuid not null references public.orgs(id),
  season_id uuid not null references public.seasons(id),
  tier_id uuid not null references public.membership_tiers(id),
  auth_user_id uuid references auth.users(id) on delete set null,
  email text not null,                                                 -- the applicant's confirmed sign-in address
  status text not null default 'draft' check (status in ('draft','submitted','more_info','awaiting_payment','state_review','approved','declined','withdrawn','expired')),
  quote jsonb not null default '{}',                                   -- the fees shown when it was sent: joining, club, state, arya
  answers jsonb not null default '{}',                                 -- consent and declarations
  policy_id uuid references public.privacy_policies(id),
  message text check (length(message) <= 1000),
  note text check (length(note) <= 1000),                              -- the club's last question or reason
  submitted_at timestamptz,
  approved_at timestamptz,
  due_on date,
  paid_on date,
  closed_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create index applications_club on public.applications (club_id, status);
create index applications_state on public.applications (state_id, status);
create index applications_user on public.applications (auth_user_id);
create trigger touch before update on public.applications for each row execute function app.touch();

-- One row for each person. Only a family application has more than one.
create table public.application_people (
  id uuid primary key default gen_random_uuid(),
  application_id uuid not null references public.applications(id) on delete cascade,
  position smallint not null,
  given_name text check (length(given_name) <= 80),
  family_name text check (length(family_name) <= 80),
  dob date,
  email text check (email = lower(email) and email ~ '^[^@\s]+@[^@\s]+\.[^@\s]+$'),
  phone text check (length(phone) between 6 and 30),
  address text check (length(address) between 3 and 300),
  arya_no text check (arya_no ~ '^[A-Z0-9-]{1,20}$'),
  guardian_name text check (length(guardian_name) between 2 and 160),
  guardian_phone text check (length(guardian_phone) between 6 and 30),
  home_club_id uuid references public.orgs(id),                        -- an affiliate's own club
  person_id uuid references public.people(id) on delete set null,      -- their own record, or the one the club chose
  is_new boolean not null default false,                               -- the club says this is nobody who is already recorded
  removed_at timestamptz,
  removed_note text check (length(removed_note) <= 1000),
  membership_id uuid references public.memberships(id) on delete set null,
  unique (application_id, position)
);
create index application_people_membership on public.application_people (membership_id);
create index application_people_person on public.application_people (person_id);

-- The timeline, and each approver's yes.
create table public.application_events (
  id bigint generated always as identity primary key,
  application_id uuid not null references public.applications(id) on delete cascade,
  action text not null check (action in ('submitted','approved','asked','removed','declined','withdrawn','accepted','paid','state_approved','expired','ended')),
  by_user uuid default auth.uid(),
  note text,
  at timestamptz not null default clock_timestamp()
);
create index application_events_application on public.application_events (application_id, id);

-- Who owes whom. A member owes the club, the club owes the State its part, and the State owes ARYA.
create table public.fees (
  id bigint generated always as identity primary key,
  line text not null check (line in ('member_club','club_state','state_arya')),
  kind text not null check (kind in ('joining','club','state','arya')),
  state_id uuid not null references public.orgs(id),
  club_id uuid not null references public.orgs(id),
  season_id uuid not null references public.seasons(id),
  application_id uuid references public.applications(id) on delete set null,
  membership_id uuid references public.memberships(id) on delete set null,
  amount numeric(8,2) not null check (amount >= 0),
  paid_on date,
  cancelled_at timestamptz,
  created_at timestamptz not null default now()
);
create index fees_club on public.fees (club_id, season_id);
create index fees_state on public.fees (state_id, season_id);
create index fees_application on public.fees (application_id);
create index fees_membership on public.fees (membership_id);

select app.audit(t) from unnest(array['state_fees','membership_tiers','membership_settings','membership_dates']) t;
select app.audit(t, 'names') from unnest(array['applications']) t;

alter table public.consents drop constraint consents_kind_check;
alter table public.consents add constraint consents_kind_check check (kind in ('policy','results','boat_owner','photos','marketing','share_arya','sms_urgent','club_rules','member_protection'));

insert into public.email_templates (code, subject, body) values
  ('APP_SUBMITTED', 'Your application to {{club}}', '{{club}} has your membership application, {{ref}}. The club looks at it next, and you get an email when it answers. You pay nothing yet. To see or change it, open {{link}}.'),
  ('APP_RECEIVED', 'New membership application at {{club}}', 'A new membership application, {{ref}}, is waiting at {{club}}. Open Portal > Applications to answer it.'),
  ('APP_MORE_INFO', 'Your application to {{club}}: a question', '{{club}} asks about your application, {{ref}}: {{note}} To answer, change your application at {{link}} and send it again.'),
  ('APP_APPROVED_PAY', '{{club}} has approved your application. Please pay ${{amount}}', '{{club}} has approved your application, {{ref}}. Please pay ${{amount}} by EFT by {{due}}. Account name: {{eft_name}}. BSB: {{eft_bsb}}. Account number: {{eft_account}}. Reference: {{ref}}. The club marks your payment when it arrives. An application that is not paid by {{due}} ends.'),
  ('APP_PAYMENT_REMINDER', 'Reminder: pay ${{amount}} to join {{club}}', 'Your application to {{club}}, {{ref}}, is approved, and the payment has not arrived yet. Please pay ${{amount}} by EFT by {{due}}. Account name: {{eft_name}}. BSB: {{eft_bsb}}. Account number: {{eft_account}}. Reference: {{ref}}. If you have just paid, there is nothing more to do.'),
  ('APP_PAID', '{{club}} has your payment', '{{club}} has your payment for application {{ref}}. {{state}} checks it next, and you get an email when it is approved.'),
  ('APP_APPROVED', 'Welcome to {{club}}', '{{state}} has approved your membership of {{club}}. To see your details, add your boats and set your privacy choices, open {{record}}.'),
  ('APP_DECLINED', 'Your application to {{club}}', '{{club}} did not accept your application, {{ref}}: {{note}}'),
  ('APP_EXPIRED', 'Your application to {{club}} has ended', 'Your application to {{club}}, {{ref}}, has ended because the payment did not arrive by {{due}}. You can apply again at {{link}}. If you did pay, contact the club.'),
  ('EFT_CHANGED', 'The bank account for {{club}} has changed', 'Someone changed the bank account that new members of {{club}} pay into. If you did not expect this, open Portal > Fees and joining and check it now.');

-- ---------------------------------------------------------------- who may do what
create function app.has_club_role(p_club uuid, p_roles text[]) returns boolean
language sql stable security definer set search_path = '' as $$
  select exists (select 1 from app.effective_roles() where org_type = 'club' and org_id = p_club and role = any (p_roles))
$$;
create function app.told(r public.user_roles) returns boolean language sql immutable set search_path = '' as $$ select coalesce(r.app_inform, r.role in ('club_admin','membership_secretary')) $$;
create function app.approves(r public.user_roles) returns boolean language sql immutable set search_path = '' as $$ select coalesce(r.app_approve, r.role in ('club_admin','membership_secretary')) $$;
create function app.can_approve(p_club uuid) returns boolean
language sql stable security definer set search_path = '' as $$
  select exists (select 1 from app.effective_roles() e join public.user_roles r on r.org_id = e.org_id and r.role = e.role and r.auth_user_id = auth.uid() and r.ends_at is null
                 where e.org_type = 'club' and e.org_id = p_club and app.approves(r))
$$;
-- How many yeses an application needs. Never more than the number of people who can give one.
create function app.approvals_needed(p_club uuid) returns int
language sql stable security definer set search_path = '' as $$
  select greatest(1, case (select approvals_needed from public.membership_settings where org_id = p_club) when 0 then n when 2 then least(2, n) else 1 end)
  from (select count(distinct r.auth_user_id)::int as n from public.user_roles r where r.org_id = p_club and (r.ends_at is null or r.ends_at > now()) and app.approves(r)) x
$$;

create function app.published_policy(p_state uuid) returns uuid
language sql stable security definer set search_path = '' as $$
  select id from public.privacy_policies where org_id = p_state and status = 'published' and effective_from <= current_date order by effective_from desc, created_at desc limit 1
$$;
-- Why a club cannot take an application now. Empty when it can.
create function app.joining_closed(p_club uuid) returns text
language sql stable security definer set search_path = '' as $$
  select case
    when o.id is null or o.type <> 'club' or o.status <> 'active' then 'This club is not active'
    when not app.flag('members', o.state_id) then 'Member records are not open in this State yet'
    when app.area_source(o.id, 'memberships') <> 'portal' then 'This club takes applications in its own system'
    when app.published_policy(o.state_id) is null then 'The State has not published a privacy policy yet'
    when not coalesce((select is_open from public.membership_settings where org_id = o.id), false) then 'This club is not taking applications online' end
  from (select p_club as want) w left join public.orgs o on o.id = w.want
$$;

-- What one person, or the application, costs on a day. Empty while the State has not set its fee.
create function app.quote(p_tier uuid, p_on date, p_new boolean) returns jsonb
language sql stable security definer set search_path = '' as $$
  select jsonb_build_object('joining', case when p_new then t.joining_fee else 0 end, 'club', case when p_new and p_on >= t.part_from then t.part_fee else t.club_fee end,
    'state', case when p_new and p_on >= f.part_from then f.part_amount else f.amount end, 'part', p_new and (coalesce(p_on >= t.part_from, false) or coalesce(p_on >= f.part_from, false)))
  from public.membership_tiers t join public.state_fees f on f.season_id = t.season_id and f.type = t.type where t.id = p_tier
$$;
-- Already registered in the State this season through any club, so the State's fee is not charged again.
create function app.has_state_membership(p_person uuid, p_state uuid, p_season uuid, p_except uuid default null) returns boolean
language sql stable security definer set search_path = '' as $$
  select p_person is not null and exists (select 1 from public.memberships m join public.state_members sm on sm.id = m.state_member_id
    where sm.person_id = p_person and m.state_id = p_state and m.season_id = p_season and m.status in ('pending','returned','active') and m.id is distinct from p_except)
$$;
create function app.application_total(p_id uuid) returns numeric
language sql stable security definer set search_path = '' as $$
  select coalesce((a.quote ->> 'joining')::numeric, 0) + coalesce((a.quote ->> 'club')::numeric, 0) + coalesce((a.quote ->> 'state')::numeric, 0)
    * (select count(*) from public.application_people p where p.application_id = a.id and p.removed_at is null and not app.has_state_membership(p.person_id, a.state_id, a.season_id))
  from public.applications a where a.id = p_id
$$;

create function app.portal_link(p_path text) returns text
language sql stable security definer set search_path = '' as $$ select coalesce(app.setting('site_url') #>> '{}', '') || 'portal/#/' || p_path $$;
create function app.tell_applicant(p_code text, p_id uuid, p_once text default null) returns void
language plpgsql security definer set search_path = '' as $$
declare a public.applications; s public.membership_settings;
begin
  select * into a from public.applications where id = p_id; select * into s from public.membership_settings where org_id = a.club_id;
  perform app.queue_email(p_code, a.club_id, a.email, jsonb_build_object('ref', a.ref, 'club', (select name from public.orgs where id = a.club_id), 'state', (select name from public.orgs where id = a.state_id),
    'note', a.note, 'amount', (select to_char(coalesce(sum(amount), 0), 'FM999990.00') from public.fees where application_id = a.id and line = 'member_club' and cancelled_at is null), 'due', to_char(a.due_on, 'FMDD FMMonth YYYY'),
    'eft_name', s.eft_name, 'eft_bsb', s.eft_bsb, 'eft_account', s.eft_account, 'link', app.portal_link('join'), 'record', app.portal_link('record')), 'application', a.id, p_once);
end $$;
create function app.tell_approvers(p_id uuid, p_once text) returns void
language plpgsql security definer set search_path = '' as $$
declare a public.applications; v_to text;
begin
  select * into a from public.applications where id = p_id;
  for v_to in select distinct lower(u.email) from public.user_roles r join auth.users u on u.id = r.auth_user_id where r.org_id = a.club_id and (r.ends_at is null or r.ends_at > now()) and app.told(r) and u.email is not null loop
    perform app.queue_email('APP_RECEIVED', a.club_id, v_to, jsonb_build_object('ref', a.ref, 'club', (select name from public.orgs where id = a.club_id)), 'application', a.id, p_once);
  end loop;
end $$;

create function app.tell_eft_changed() returns trigger
language plpgsql security definer set search_path = '' as $$
declare v_to text;
begin
  for v_to in select * from app.org_recipients(new.org_id, array['club_admin','treasurer']) loop
    perform app.queue_email('EFT_CHANGED', new.org_id, v_to, jsonb_build_object('club', (select name from public.orgs where id = new.org_id)), 'org', new.org_id, clock_timestamp()::text);
  end loop;
  return null;
end $$;
create trigger eft_changed after update on public.membership_settings for each row
  when (old.eft_account is not null and (old.eft_name, old.eft_bsb, old.eft_account) is distinct from (new.eft_name, new.eft_bsb, new.eft_account)) execute function app.tell_eft_changed();

-- ---------------------------------------------------------------- settings
create function public.save_membership_settings(p_org_id uuid, p_settings jsonb) returns void
language plpgsql security definer set search_path = '' as $$
declare v_type text := (select type from public.orgs where id = p_org_id); v_money boolean := p_settings ?| array['eft_name','eft_bsb','eft_account'];
  v_bsb text := regexp_replace(coalesce(p_settings ->> 'eft_bsb', ''), '\D', '', 'g'); v_acc text := regexp_replace(coalesce(p_settings ->> 'eft_account', ''), '\s|-', '', 'g');
begin
  if not (case v_type when 'club' then app.has_club_role(p_org_id, (case when v_money then array['club_admin','treasurer'] else array['club_admin'] end)) when 'state' then app.has_state_role(p_org_id, array['state_admin']) else false end) then
    raise exception 'Your role cannot change these settings' using errcode = '42501';
  end if;
  if v_money and (v_bsb !~ '^\d{6}$' or v_acc !~ '^\d{4,10}$' or app.clean(p_settings, 'eft_name') is null) then
    raise exception 'Enter the account name, a BSB of 6 digits, and an account number of 4 to 10 digits' using errcode = '22023';
  end if;
  insert into public.membership_settings (org_id) values (p_org_id) on conflict do nothing;
  update public.membership_settings set
    eft_name = case when v_money then app.clean(p_settings, 'eft_name') else eft_name end, eft_bsb = case when v_money then left(v_bsb, 3) || '-' || right(v_bsb, 3) else eft_bsb end, eft_account = case when v_money then v_acc else eft_account end,
    approvals_needed = coalesce((p_settings ->> 'approvals_needed')::smallint, approvals_needed),
    protection_url = case when p_settings ? 'protection_url' then app.clean(p_settings, 'protection_url') else protection_url end
  where org_id = p_org_id;
  if p_settings ? 'is_open' then
    if v_type = 'club' and (p_settings ->> 'is_open')::boolean then
      if (select eft_account from public.membership_settings where org_id = p_org_id) is null then raise exception 'Enter the bank account that new members pay into first' using errcode = '22023'; end if;
      if not exists (select 1 from public.membership_tiers t join public.seasons s on s.id = t.season_id where t.club_id = p_org_id and t.active and s.end_date >= current_date) then raise exception 'Add a membership for this season first' using errcode = '22023'; end if;
    end if;
    update public.membership_settings set is_open = (p_settings ->> 'is_open')::boolean where org_id = p_org_id;
  end if;
end $$;

-- The people with a role at the club, and what each does with applications.
create function public.application_roles(p_club_id uuid) returns table (role_id uuid, email text, label text, inform boolean, approve boolean)
language sql stable security definer set search_path = '' as $$
  select r.id, u.email::text, x.label, app.told(r), app.approves(r) from public.user_roles r join auth.users u on u.id = r.auth_user_id join public.roles x on x.code = r.role
  where r.org_id = p_club_id and (r.ends_at is null or r.ends_at > now()) and app.has_club_role(p_club_id, array['club_admin']) order by x.sort, u.email
$$;
create function public.set_application_role(p_role_id uuid, p_inform boolean, p_approve boolean) returns void
language plpgsql security definer set search_path = '' as $$
declare v_club uuid := (select org_id from public.user_roles where id = p_role_id and ends_at is null);
begin
  if v_club is null or not app.has_club_role(v_club, array['club_admin']) then raise exception 'A club admin chooses who approves' using errcode = '42501'; end if;
  update public.user_roles set app_inform = p_inform, app_approve = p_approve where id = p_role_id;
  if not exists (select 1 from public.user_roles r where r.org_id = v_club and (r.ends_at is null or r.ends_at > now()) and app.approves(r)) then raise exception 'Keep at least one person who can approve' using errcode = '22023'; end if;
end $$;

-- The dates a season uses, set by the State or worked out.
create function public.season_dates(p_season_id uuid) returns table (opens_on date, lapses_on date, pay_days int, is_set boolean)
language sql stable security definer set search_path = '' as $$ select d.*, exists (select 1 from public.membership_dates where season_id = p_season_id) from app.season_dates(p_season_id) d $$;

-- Starts a season with the memberships, or the State fees, of the season before.
create function public.copy_fees(p_org_id uuid, p_from uuid, p_to uuid) returns int
language plpgsql security definer set search_path = '' as $$
declare n int; v_years int := (select extract(year from b.start_date) - extract(year from a.start_date) from public.seasons a, public.seasons b where a.id = p_from and b.id = p_to);
begin
  if (select type from public.orgs where id = p_org_id) = 'state' then
    if not app.has_state_role(p_org_id, array['state_admin']) then raise exception 'Your role cannot change these fees' using errcode = '42501'; end if;
    insert into public.state_fees (org_id, season_id, type, amount, arya_amount, part_amount, part_from)
    select org_id, p_to, type, amount, arya_amount, part_amount, part_from + make_interval(years => v_years) from public.state_fees where org_id = p_org_id and season_id = p_from on conflict do nothing;
  else
    if not app.has_club_role(p_org_id, array['club_admin','membership_secretary','treasurer']) then raise exception 'Your role cannot change these fees' using errcode = '42501'; end if;
    insert into public.membership_tiers (club_id, season_id, name, description, type, club_fee, joining_fee, part_fee, part_from, active, sort)
    select club_id, p_to, name, description, type, club_fee, joining_fee, part_fee, part_from + make_interval(years => v_years), active, sort from public.membership_tiers where club_id = p_org_id and season_id = p_from on conflict do nothing;
  end if;
  get diagnostics n = row_count; return n;
end $$;

-- ---------------------------------------------------------------- the applicant
-- What a club offers now. The next season opens on the State's opening date, once the club has set it up.
create function public.join_info(p_club_id uuid) returns jsonb
language sql stable security definer set search_path = '' as $$
  select jsonb_build_object('club', o.name, 'state', s.name, 'state_slug', s.slug, 'closed', app.joining_closed(o.id), 'rules_url', w.constitution_url,
    'protection_url', (select protection_url from public.membership_settings where org_id = o.state_id),
    'clubs', (select coalesce(jsonb_agg(jsonb_build_array(c.id, c.name) order by c.name), '[]') from public.orgs c where c.type = 'club' and c.state_id = o.state_id and c.status in ('active','lapsed') and c.id <> o.id),
    'tiers', (select coalesce(jsonb_agg(jsonb_build_object('id', t.id, 'season', y.label, 'name', t.name, 'description', t.description, 'type', t.type, 'quote', q.quote) order by y.start_date, t.sort, t.name), '[]')
              from public.membership_tiers t join public.seasons y on y.id = t.season_id cross join lateral (select app.quote(t.id, current_date, true) as quote) q
              where t.club_id = o.id and t.active and q.quote is not null and y.end_date >= current_date and (select opens_on from app.season_dates(y.id)) <= current_date),
    'mine', (select coalesce(jsonb_agg(jsonb_build_object('person_id', p.id, 'speaks', app.speaks_for(p.id), 'arya_no', p.arya_no) || app.details_now(sm.id) order by p.given_name), '[]')
             from public.people p join lateral (select id from public.state_members where person_id = p.id order by (state_id = o.state_id) desc, created_at limit 1) sm on true
             where (p.auth_user_id = auth.uid() or p.id in (select person_id from public.state_members where guardian_email = app.my_email())) and app.speaks_for(p.id) is not null))
  from public.orgs o join public.orgs s on s.id = o.state_id left join public.club_site w on w.club_id = o.id where o.id = p_club_id and o.type = 'club' and auth.uid() is not null
$$;
create function public.clubs_to_join() returns table (club_id uuid, name text, state text)
language sql stable security definer set search_path = '' as $$
  select o.id, o.name, s.name from public.membership_settings m join public.orgs o on o.id = m.org_id join public.orgs s on s.id = o.state_id where m.is_open and app.joining_closed(o.id) is null order by s.name, o.name
$$;

-- Saves a draft, or sends the application. p_application: tier_id, message, answers {policy, club_rules, member_protection, photos, boat_owner, marketing, sms_urgent},
-- people [{given_name, family_name, dob, email, phone, address, arya_no, guardian_name, guardian_phone, home_club_id, person_id}].
create function public.save_application(p_id uuid, p_club_id uuid, p_application jsonb, p_submit boolean) returns uuid
language plpgsql security definer set search_path = '' as $$
declare a public.applications; t public.membership_tiers; v_email text := app.my_email(); v_closed text; p jsonb; r public.application_people; q public.people; i int := 0; v_first public.application_people; v_minor boolean;
  v_people jsonb := coalesce(p_application -> 'people', '[]'); v_answers jsonb;
begin
  if v_email is null then raise exception 'Confirm your email address first' using errcode = '42501'; end if;
  if not app.within_rate('application:' || auth.uid(), 60, 3600) then raise exception 'Too many changes. Try again in an hour' using errcode = '22023'; end if;
  if p_id is not null then
    select * into a from public.applications where id = p_id and auth_user_id = auth.uid() for update;
    if a.id is null then raise exception 'This is not your application' using errcode = '42501'; end if;
    if a.kind <> 'new' or a.status not in ('draft','submitted','more_info') then raise exception 'This application can no longer be changed' using errcode = '22023'; end if;
    if not p_submit and a.status <> 'draft' then raise exception 'Send the application again to save your changes' using errcode = '22023'; end if;
    p_club_id := a.club_id;
  end if;
  v_closed := app.joining_closed(p_club_id);
  if v_closed is not null then raise exception '%', v_closed using errcode = '22023'; end if;
  select x.* into t from public.membership_tiers x join public.seasons y on y.id = x.season_id where x.id = (p_application ->> 'tier_id')::uuid and x.club_id = p_club_id and x.active and y.end_date >= current_date and (select opens_on from app.season_dates(y.id)) <= current_date;
  if t.id is null then raise exception 'Choose a membership' using errcode = '22023'; end if;
  if jsonb_typeof(v_people) <> 'array' or jsonb_array_length(v_people) not between 1 and 8 then raise exception 'Enter between 1 and 8 people' using errcode = '22023'; end if;
  select coalesce(jsonb_object_agg(k, coalesce((p_application -> 'answers' ->> k)::boolean, false)), '{}') into v_answers from unnest(array['policy','club_rules','member_protection','photos','boat_owner','marketing','sms_urgent']) k;

  if a.id is null then
    if not app.within_rate('application_new:' || auth.uid(), 10, 86400) then raise exception 'You have started 10 applications today. Try again tomorrow' using errcode = '22023'; end if;
    insert into public.applications (club_id, state_id, season_id, tier_id, auth_user_id, email) values (p_club_id, (select state_id from public.orgs where id = p_club_id), t.season_id, t.id, auth.uid(), v_email) returning * into a;
  end if;
  update public.applications set tier_id = t.id, season_id = t.season_id, email = v_email, answers = v_answers, message = left(app.clean(p_application, 'message'), 1000) where id = a.id;

  -- The club chooses again who each person is, because the names may have changed.
  delete from public.application_people where application_id = a.id;
  for p in select * from jsonb_array_elements(v_people) loop
    i := i + 1; r := null; q := null;
    r.application_id := a.id; r.position := i; r.id := gen_random_uuid(); r.is_new := false;
    r.given_name := app.clean(p, 'given_name'); r.family_name := app.clean(p, 'family_name'); r.dob := app.clean(p, 'dob')::date; r.email := lower(app.clean(p, 'email')); r.phone := app.clean(p, 'phone'); r.address := app.clean(p, 'address');
    r.arya_no := upper(app.clean(p, 'arya_no')); r.guardian_name := app.clean(p, 'guardian_name'); r.guardian_phone := app.clean(p, 'guardian_phone'); r.home_club_id := case when t.type = 'affiliate' then app.clean(p, 'home_club_id')::uuid end;
    if app.clean(p, 'person_id') is not null then
      -- Their own record, so who they are comes from it.
      if app.speaks_for((p ->> 'person_id')::uuid) is null then raise exception 'This is not your record' using errcode = '42501'; end if;
      select * into q from public.people where id = (p ->> 'person_id')::uuid;
      r.person_id := q.id; r.given_name := q.given_name; r.family_name := q.family_name; r.dob := coalesce(q.dob, r.dob); r.arya_no := coalesce(q.arya_no, r.arya_no);
    end if;
    if p_submit then
      if r.given_name is null or r.family_name is null or r.dob is null then raise exception 'Enter a given name, family name and date of birth for each person' using errcode = '22023'; end if;
      if r.dob not between '1900-01-02' and current_date then raise exception 'Check the date of birth of %', r.given_name using errcode = '22023'; end if;
      v_minor := r.dob > current_date - interval '18 years';
      r.phone := coalesce(r.phone, v_first.phone); r.address := coalesce(r.address, v_first.address);
      if r.address is null or (r.phone is null and not (v_minor and r.guardian_phone is not null)) then raise exception 'Enter a phone number and an address' using errcode = '22023'; end if;
      if v_minor then
        r.email := null; r.guardian_name := coalesce(r.guardian_name, case when v_first.dob <= current_date - interval '18 years' then v_first.given_name || ' ' || v_first.family_name end);
        r.guardian_phone := coalesce(r.guardian_phone, v_first.phone);
        if r.guardian_name is null then raise exception '% is under 18, so enter a parent or guardian''s name', r.given_name using errcode = '22023'; end if;
      else r.guardian_name := null; r.guardian_phone := null; r.email := coalesce(r.email, v_email);
      end if;
      if t.type = 'junior' and not app.is_junior(r.dob, t.season_id) then raise exception 'A junior is under 18 on the first day of the season' using errcode = '22023'; end if;
      if t.type = 'affiliate' and not exists (select 1 from public.orgs where id = r.home_club_id and type = 'club' and state_id = a.state_id and id <> a.club_id) then raise exception 'Choose your home club' using errcode = '22023'; end if;
      if exists (select 1 from public.application_people o where o.application_id = a.id and lower(o.given_name) = lower(r.given_name) and lower(o.family_name) = lower(r.family_name) and o.dob = r.dob) then raise exception '% is on the application twice', r.given_name using errcode = '22023'; end if;
      if exists (select 1 from public.application_people o join public.applications b on b.id = o.application_id where b.auth_user_id = auth.uid() and b.id <> a.id and b.club_id = a.club_id and b.season_id = t.season_id and o.removed_at is null
                   and b.status in ('submitted','more_info','awaiting_payment','state_review') and lower(o.given_name) = lower(r.given_name) and lower(o.family_name) = lower(r.family_name) and o.dob = r.dob) then
        raise exception 'You already have an application for % at this club', r.given_name using errcode = '22023';
      end if;
      if r.person_id is not null and exists (select 1 from public.memberships m join public.state_members sm on sm.id = m.state_member_id where sm.person_id = r.person_id and m.club_id = a.club_id and m.season_id = t.season_id and m.status <> 'lapsed') then
        raise exception '% is already a member of this club for the season', r.given_name using errcode = '22023';
      end if;
    end if;
    insert into public.application_people select r.*;
    if i = 1 then v_first := r; end if;
  end loop;
  if not p_submit then return a.id; end if;

  if t.type = 'family' and i < 2 then raise exception 'Add the other members of the family' using errcode = '22023'; end if;
  if t.type <> 'family' and i > 1 then raise exception 'Only a family membership has more than one person' using errcode = '22023'; end if;
  if not ((v_answers ->> 'policy')::boolean and (v_answers ->> 'club_rules')::boolean and (v_answers ->> 'member_protection')::boolean) then raise exception 'Agree to the privacy policy, the club''s rules and the member protection policy to send your application' using errcode = '22023'; end if;
  if app.quote(t.id, current_date, true) is null then raise exception 'The State has not set its fee for this membership yet' using errcode = '22023'; end if;
  update public.applications set status = 'submitted', submitted_at = clock_timestamp(), policy_id = app.published_policy(a.state_id), quote = app.quote(t.id, current_date, true), note = null where id = a.id;
  insert into public.application_events (application_id, action) values (a.id, 'submitted');
  perform app.tell_applicant('APP_SUBMITTED', a.id);
  perform app.tell_approvers(a.id, (select count(*)::text from public.application_events where application_id = a.id and action = 'submitted'));
  return a.id;
end $$;

-- A draft is deleted. Anything the club has seen is kept as withdrawn.
create function public.withdraw_application(p_id uuid) returns void
language plpgsql security definer set search_path = '' as $$
declare a public.applications;
begin
  select * into a from public.applications where id = p_id and auth_user_id = auth.uid() for update;
  if a.id is null then raise exception 'This is not your application' using errcode = '42501'; end if;
  if a.status = 'draft' then delete from public.applications where id = a.id; return; end if;
  if a.status not in ('submitted','more_info','awaiting_payment') then raise exception 'This application can no longer be withdrawn. Contact the club' using errcode = '22023'; end if;
  update public.applications set status = 'withdrawn', closed_at = now() where id = a.id;
  update public.fees set cancelled_at = now() where application_id = a.id and paid_on is null;
  insert into public.application_events (application_id, action) values (a.id, 'withdrawn');
end $$;

create function app.application_people_json(p_id uuid) returns jsonb
language sql stable security definer set search_path = '' as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', p.id, 'given_name', p.given_name, 'family_name', p.family_name, 'dob', p.dob, 'email', p.email, 'phone', p.phone, 'address', p.address, 'arya_no', p.arya_no, 'guardian_name', p.guardian_name, 'guardian_phone', p.guardian_phone,
    'home_club_id', p.home_club_id, 'home_club', (select name from public.orgs where id = p.home_club_id), 'person_id', p.person_id, 'is_new', p.is_new, 'removed', p.removed_note, 'membership', (select status from public.memberships where id = p.membership_id)) order by p.position), '[]')
  from public.application_people p where p.application_id = p_id
$$;
create function app.application_fees(p_id uuid) returns jsonb
language sql stable security definer set search_path = '' as $$
  select coalesce(jsonb_agg(jsonb_build_object('kind', kind, 'amount', amount) order by id), '[]') from public.fees where application_id = p_id and line = 'member_club' and cancelled_at is null
$$;

-- The bank account shows only while there is something to pay.
create function public.my_applications() returns jsonb
language sql stable security definer set search_path = '' as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', a.id, 'ref', a.ref, 'club_id', a.club_id, 'club', o.name, 'state', s.name, 'season', y.label, 'tier_id', a.tier_id, 'tier', t.name, 'type', t.type, 'status', a.status, 'note', a.note, 'message', a.message, 'answers', a.answers,
      'total', app.application_total(a.id), 'fees', app.application_fees(a.id), 'due_on', a.due_on, 'paid_on', a.paid_on, 'submitted_at', a.submitted_at, 'closed_at', a.closed_at,
      'returned', exists (select 1 from public.application_people p join public.memberships m on m.id = p.membership_id where p.application_id = a.id and m.status = 'returned'),
      'pay', case when a.status = 'awaiting_payment' then (select jsonb_build_object('name', eft_name, 'bsb', eft_bsb, 'account', eft_account) from public.membership_settings where org_id = a.club_id) end,
      'people', (select jsonb_agg(x - 'is_new') from jsonb_array_elements(app.application_people_json(a.id)) x)) order by a.created_at desc), '[]')
  from public.applications a join public.orgs o on o.id = a.club_id join public.orgs s on s.id = a.state_id join public.seasons y on y.id = a.season_id join public.membership_tiers t on t.id = a.tier_id
  where a.auth_user_id = auth.uid() and (a.closed_at is null or a.closed_at > now() - interval '12 months')
$$;

-- ---------------------------------------------------------------- the club
-- Applications a club or a State may see, newest first. A treasurer who does not approve gets only what the payment needs.
create function public.application_list(p_org_id uuid) returns jsonb
language sql stable security definer set search_path = '' as $$
  with me as (select p_org_id in (select app.member_states()) as state, app.can_approve(p_org_id) as approve, app.has_club_role(p_org_id, array['club_admin','membership_secretary']) as sees, app.has_club_role(p_org_id, array['club_admin','membership_secretary','treasurer']) as money)
  select coalesce(jsonb_agg(jsonb_build_object('id', a.id, 'ref', a.ref, 'club_id', a.club_id, 'club', o.name, 'season', y.label, 'tier', t.name, 'type', t.type, 'status', a.status, 'submitted_at', a.submitted_at, 'due_on', a.due_on, 'paid_on', a.paid_on, 'closed_at', a.closed_at,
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
-- For the first screen: what waits for the signed-in person.
create function public.application_counts() returns table (org_id uuid, to_answer int, to_pay int)
language sql stable security definer set search_path = '' as $$
  select o.org_id, (count(*) filter (where a.status = 'submitted' and app.can_approve(o.org_id) and not exists (select 1 from public.application_events e where e.application_id = a.id and e.action = 'approved' and e.at >= a.submitted_at and e.by_user = auth.uid())))::int,
    (count(*) filter (where a.status = 'awaiting_payment' and app.has_club_role(o.org_id, array['club_admin','treasurer'])))::int
  from (select distinct e.org_id from app.effective_roles() e where e.org_type = 'club') o join public.applications a on a.club_id = o.org_id where a.status in ('submitted','awaiting_payment') group by 1
$$;

-- People already recorded who may be the same as someone on the application. The club settles this before it approves.
create function public.application_matches(p_id uuid) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare a public.applications; v jsonb;
begin
  select * into a from public.applications where id = p_id;
  if a.id is null or not app.can_approve(a.club_id) then raise exception 'You cannot answer this application' using errcode = '42501'; end if;
  if not app.within_rate('member_match:' || auth.uid(), 200, 3600) then raise exception 'Too many matches looked up. Try again in an hour' using errcode = '22023'; end if;
  insert into public.sensitive_read_log (org_id, person_id, reason) select distinct a.club_id, m.person_id, 'possible match shown' from public.application_people p cross join lateral app.possible_people(a.club_id, p.given_name, p.family_name, p.dob, p.email) m
    where p.application_id = a.id and p.person_id is null and not p.is_new and p.removed_at is null;
  -- Name, ARYA number and parent club only.
  select coalesce(jsonb_object_agg(x.id, x.found), '{}') into v from (select p.id, jsonb_agg(jsonb_build_object('person_id', q.id, 'name', q.given_name || ' ' || q.family_name, 'arya_no', q.arya_no, 'why', m.why,
      'clubs', (select jsonb_agg(o.name order by o.name) from public.state_members sm join public.orgs o on o.id = sm.parent_club_id where sm.person_id = q.id)) order by q.family_name, q.given_name) as found
    from public.application_people p cross join lateral app.possible_people(a.club_id, p.given_name, p.family_name, p.dob, p.email) m join public.people q on q.id = m.person_id
    where p.application_id = a.id and p.person_id is null and not p.is_new and p.removed_at is null group by p.id) x;
  return v;
end $$;

-- The club has said yes, so the applicant pays. Nothing to pay goes straight to the State.
create function app.accept_application(p_id uuid) returns void
language plpgsql security definer set search_path = '' as $$
declare a public.applications; v_total numeric;
begin
  update public.applications set approved_at = now(), due_on = current_date + (select pay_days from app.season_dates(season_id)), note = null where id = p_id returning * into a;
  insert into public.application_events (application_id, action, by_user) values (a.id, 'accepted', null);
  insert into public.fees (line, kind, state_id, club_id, season_id, application_id, amount)
  select 'member_club', k, a.state_id, a.club_id, a.season_id, a.id, (a.quote ->> k)::numeric from unnest(array['joining','club']) k where (a.quote ->> k)::numeric > 0;
  insert into public.fees (line, kind, state_id, club_id, season_id, application_id, amount)
  select 'member_club', 'state', a.state_id, a.club_id, a.season_id, a.id, (a.quote ->> 'state')::numeric from public.application_people p
  where p.application_id = a.id and p.removed_at is null and (a.quote ->> 'state')::numeric > 0 and not app.has_state_membership(p.person_id, a.state_id, a.season_id) order by p.position;
  select coalesce(sum(amount), 0) into v_total from public.fees where application_id = a.id and cancelled_at is null;
  if v_total = 0 then perform app.enrol(a.id, current_date);
  else
    update public.applications set status = 'awaiting_payment' where id = a.id;
    perform app.tell_applicant('APP_APPROVED_PAY', a.id);
  end if;
end $$;

-- p_action: approve, ask, decline. p_matches says who each person is: {"<application person>": "<person>" or "new"}.
-- Answers 'accepted' when this was the last yes that was needed, 'counted' when more are needed, or 'told'.
create function public.answer_application(p_id uuid, p_action text, p_note text default null, p_matches jsonb default '{}') returns text
language plpgsql security definer set search_path = '' as $$
declare a public.applications; p public.application_people; q public.people; v_pick text; v_ids uuid[]; v_note text := left(nullif(btrim(p_note), ''), 1000);
begin
  select * into a from public.applications where id = p_id for update;
  if a.id is null or not app.can_approve(a.club_id) then raise exception 'You cannot answer this application' using errcode = '42501'; end if;
  if a.status <> 'submitted' and not (p_action = 'decline' and a.status in ('more_info','awaiting_payment')) then raise exception 'This application is not waiting for the club' using errcode = '22023'; end if;
  if not app.flag('members', a.state_id) then raise exception 'Member records are not open in this State yet' using errcode = '22023'; end if;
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

-- Takes one person off a family application before the club approves it. The total follows.
create function public.remove_applicant(p_application_person_id uuid, p_note text) returns void
language plpgsql security definer set search_path = '' as $$
declare p public.application_people; a public.applications;
begin
  select * into p from public.application_people where id = p_application_person_id and removed_at is null;
  select * into a from public.applications where id = p.application_id for update;
  if a.id is null or not app.can_approve(a.club_id) then raise exception 'You cannot answer this application' using errcode = '42501'; end if;
  if a.status <> 'submitted' then raise exception 'This application is not waiting for the club' using errcode = '22023'; end if;
  if coalesce(btrim(p_note), '') = '' then raise exception 'Say why, so the applicant knows' using errcode = '22023'; end if;
  if (select count(*) from public.application_people where application_id = a.id and removed_at is null) < 2 then raise exception 'This is the only person left. Decline the application instead' using errcode = '22023'; end if;
  update public.application_people set removed_at = now(), removed_note = left(btrim(p_note), 1000) where id = p.id;
  insert into public.application_events (application_id, action, note) values (a.id, 'removed', p.given_name || ' ' || p.family_name || ': ' || left(btrim(p_note), 900));
end $$;

-- ---------------------------------------------------------------- paid: the application becomes memberships
create function app.enrol(p_id uuid, p_paid_on date) returns void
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
    insert into public.memberships (state_member_id, state_id, club_id, season_id, type, paid, paid_on) values (v_sm, a.state_id, a.club_id, a.season_id, t.type, true, p_paid_on)
    on conflict (state_member_id, club_id, season_id) do update set type = excluded.type, paid = true, paid_on = excluded.paid_on, status = case when public.memberships.status = 'lapsed' then 'pending' else public.memberships.status end returning id into v_m;
    update public.application_people set person_id = v_person, membership_id = v_m where id = p.id;
    insert into public.consents (person_id, kind, given, given_by, policy_id, recorded_by, at)
    select v_person, k.key, k.value::boolean, case when v_minor then 'guardian' else 'self' end, a.policy_id, a.auth_user_id, a.submitted_at from jsonb_each_text(a.answers) k
    -- One adult cannot choose for another. The others choose in My sailing record.
    where p.position = 1 or v_minor or k.key in ('policy','club_rules','member_protection');
  end loop;
end $$;

create function public.mark_application_paid(p_id uuid, p_paid_on date) returns void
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
  perform app.tell_applicant('APP_PAID', a.id);
end $$;

-- ---------------------------------------------------------------- the State has decided
-- An application ends when none of its memberships is still waiting.
create function app.finish_application(p_id uuid) returns void
language plpgsql security definer set search_path = '' as $$
declare a public.applications; n_wait int; n_yes int;
begin
  select * into a from public.applications where id = p_id and status = 'state_review' for update;
  if a.id is null then return; end if;
  select count(*) filter (where m.status in ('pending','returned')), count(*) filter (where m.status = 'active' or m.id is null) into n_wait, n_yes
  from public.application_people p left join public.memberships m on m.id = p.membership_id where p.application_id = a.id and p.removed_at is null;
  if n_wait > 0 then return; end if;
  update public.applications set status = case when n_yes > 0 then 'approved' else 'declined' end, closed_at = now(), note = case when n_yes > 0 then note else 'The club ended the membership' end where id = a.id;
  insert into public.application_events (application_id, action) values (a.id, case when n_yes > 0 then 'state_approved' else 'ended' end);
  perform app.tell_applicant(case when n_yes > 0 then 'APP_APPROVED' else 'APP_DECLINED' end, a.id, 'end');
end $$;

-- When the State approves a membership, the club owes the State its fee and the State owes ARYA its part. Once a season for each
-- person, whichever club they joined first. This covers every club, also one that sends its members from its own system.
-- The lower part-season fee needs a joining date, so it is only for online applications.
create function app.membership_decided() returns trigger
language plpgsql security definer set search_path = '' as $$
declare v_app uuid; f public.state_fees; v_amount numeric;
begin
  if tg_op = 'DELETE' then
    for v_app in select id from public.applications where status = 'state_review' and club_id = old.club_id loop perform app.finish_application(v_app); end loop;
    return null;
  end if;
  select application_id into v_app from public.application_people where membership_id = new.id and removed_at is null order by application_id limit 1;
  if new.status = 'active' and (select type from public.orgs where id = new.club_id) = 'club' then
    select * into f from public.state_fees where season_id = new.season_id and type = new.type;
    if f.id is not null and not exists (select 1 from public.fees x join public.memberships m on m.id = x.membership_id where x.line = 'club_state' and x.cancelled_at is null and m.state_member_id = new.state_member_id and x.season_id = new.season_id) then
      v_amount := coalesce((select (quote ->> 'state')::numeric from public.applications where id = v_app), f.amount);
      insert into public.fees (line, kind, state_id, club_id, season_id, application_id, membership_id, amount) values ('club_state', 'state', new.state_id, new.club_id, new.season_id, v_app, new.id, v_amount), ('state_arya', 'arya', new.state_id, new.club_id, new.season_id, v_app, new.id, f.arya_amount);
    end if;
  end if;
  if v_app is not null and new.status in ('active','lapsed') then perform app.finish_application(v_app); end if;
  return null;
end $$;
create trigger decided after insert or update of status on public.memberships for each row when (new.status in ('active','lapsed')) execute function app.membership_decided();
create trigger zz_gone after delete on public.memberships for each row execute function app.membership_decided();

-- Merging two records of one person can leave the State's fee charged twice, so the second one goes.
create function app.fees_follow_person() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  update public.fees set cancelled_at = now() where membership_id = old.id and line <> 'member_club' and cancelled_at is null
    and (tg_op = 'DELETE' or exists (select 1 from public.fees x join public.memberships m on m.id = x.membership_id where m.state_member_id = new.state_member_id and m.id <> new.id and x.season_id = new.season_id and x.line = 'club_state' and x.cancelled_at is null));
  return case when tg_op = 'DELETE' then old else new end;
end $$;
create trigger fees_gone before delete on public.memberships for each row execute function app.fees_follow_person();
create trigger fees_moved after update of state_member_id on public.memberships for each row when (old.state_member_id <> new.state_member_id) execute function app.fees_follow_person();

-- What each club owes the State for a season, and the State's part for ARYA. A club sees its own line.
create function public.fee_totals(p_org_id uuid, p_season_id uuid) returns table (club_id uuid, club text, members int, member_paid numeric, member_owed numeric, owed_to_state numeric, owed_to_arya numeric)
language sql stable security definer set search_path = '' as $$
  select o.id, o.name, (count(*) filter (where f.line = 'club_state'))::int, coalesce(sum(f.amount) filter (where f.line = 'member_club' and f.paid_on is not null), 0), coalesce(sum(f.amount) filter (where f.line = 'member_club' and f.paid_on is null), 0),
    coalesce(sum(f.amount) filter (where f.line = 'club_state'), 0), coalesce(sum(f.amount) filter (where f.line = 'state_arya'), 0)
  from public.fees f join public.orgs o on o.id = f.club_id
  where f.season_id = p_season_id and f.cancelled_at is null and (f.club_id = p_org_id or f.state_id = p_org_id)
    and (app.has_club_role(p_org_id, array['club_admin','membership_secretary','treasurer']) or p_org_id in (select app.member_states()) or app.is_system_admin())
  group by o.id, o.name order by o.name
$$;

-- ---------------------------------------------------------------- each night: reminders, expiry, retention (security-privacy.md s7)
create function app.run_application_jobs() returns void
language plpgsql security definer set search_path = '' as $$
declare r record;
begin
  delete from public.applications where status = 'draft' and updated_at < now() - interval '30 days';
  for r in select id, due_on, approved_at from public.applications where status = 'awaiting_payment' order by id for update skip locked loop
    if current_date > r.due_on then
      update public.applications set status = 'expired', closed_at = now() where id = r.id;
      update public.fees set cancelled_at = now() where application_id = r.id and paid_on is null;
      insert into public.application_events (application_id, action, by_user) values (r.id, 'expired', null);
      perform app.tell_applicant('APP_EXPIRED', r.id);
    elsif current_date >= r.due_on - 5 then perform app.tell_applicant('APP_PAYMENT_REMINDER', r.id, 'last');
    elsif current_date >= r.due_on - 16 and current_date >= r.approved_at::date + 5 then perform app.tell_applicant('APP_PAYMENT_REMINDER', r.id, 'first');
    end if;
  end loop;
  delete from public.applications where closed_at < now() - interval '7 years';
end $$;
select cron.schedule('rya-applications', '25 16 * * *', 'select app.run_application_jobs()');

-- ---------------------------------------------------------------- the public page
-- What a club that takes applications online offers this season and next. Prices only, and nothing about anyone.
-- A visitor may call no functions, so this repeats app.quote, app.season_dates and app.joining_closed.
create view app.membership_open with (security_barrier) as
  select s.id as season_id, coalesce((d.opens_on + make_interval(years => (extract(year from s.start_date) - extract(year from d.start_date))::int))::date, (s.start_date - interval '1 month')::date) as opens_on
  from public.seasons s left join lateral (select m.opens_on, x.start_date from public.membership_dates m join public.seasons x on x.id = m.season_id where x.org_id = s.org_id and x.start_date <= s.start_date order by x.start_date desc limit 1) d on true;
create view public.join_public with (security_barrier) as
  select t.club_id, y.label as season, y.start_date, t.name, t.description, t.type, t.sort, t.joining_fee,
    case when current_date >= t.part_from then t.part_fee else t.club_fee end as club_fee, case when current_date >= f.part_from then f.part_amount else f.amount end as state_fee
  from public.membership_tiers t join public.seasons y on y.id = t.season_id join public.state_fees f on f.season_id = t.season_id and f.type = t.type
  join public.membership_settings m on m.org_id = t.club_id and m.is_open join public.orgs o on o.id = t.club_id and o.status = 'active'
  join app.membership_open k on k.season_id = y.id
  where t.active and y.end_date >= current_date and k.opens_on <= current_date
    and exists (select 1 from public.feature_flags g where g.key = 'members' and g.scope_org_id = o.state_id and g.enabled)
    and not exists (select 1 from public.club_data_config c where c.club_id = o.id and c.area = 'memberships' and c.source <> 'portal')
    and exists (select 1 from public.privacy_policies v where v.org_id = o.state_id and v.status = 'published' and v.effective_from <= current_date);

-- ---------------------------------------------------------------- access
alter table public.state_fees enable row level security;
alter table public.membership_tiers enable row level security;
alter table public.membership_settings enable row level security;
alter table public.membership_dates enable row level security;
alter table public.applications enable row level security;
alter table public.application_people enable row level security;
alter table public.application_events enable row level security;
alter table public.fees enable row level security;

create policy read on public.state_fees for select to authenticated using (true);
create policy write on public.state_fees for all to authenticated using (app.has_state_role(org_id, array['state_admin'])) with check (app.has_state_role(org_id, array['state_admin']));
create policy read on public.membership_dates for select to authenticated using (true);
create policy write on public.membership_dates for all to authenticated using (app.has_state_role(org_id, array['state_admin'])) with check (app.has_state_role(org_id, array['state_admin']));
create policy read on public.membership_tiers for select to authenticated using (true);
create policy write on public.membership_tiers for all to authenticated using (app.has_club_role(club_id, array['club_admin','membership_secretary','treasurer'])) with check (app.has_club_role(club_id, array['club_admin','membership_secretary','treasurer']));
create policy read on public.membership_settings for select to authenticated
  using (app.has_club_role(org_id, array['club_admin','membership_secretary','treasurer']) or app.has_state_role(org_id, array['state_admin','registrar']));

grant select, insert, update, delete on public.state_fees, public.membership_tiers, public.membership_dates to authenticated;
grant select on public.membership_settings to authenticated;
grant select on public.join_public to anon, authenticated;
grant all on public.state_fees, public.membership_tiers, public.membership_dates, public.membership_settings, public.applications, public.application_people, public.application_events, public.fees to service_role;
revoke execute on function app.check_fee_season(), app.check_dates(), app.season_dates(uuid), app.has_club_role(uuid, text[]), app.told(public.user_roles), app.approves(public.user_roles), app.can_approve(uuid), app.approvals_needed(uuid), app.published_policy(uuid), app.joining_closed(uuid),
  app.quote(uuid, date, boolean), app.has_state_membership(uuid, uuid, uuid, uuid), app.application_total(uuid), app.portal_link(text), app.tell_applicant(text, uuid, text), app.tell_approvers(uuid, text), app.tell_eft_changed(), app.application_people_json(uuid), app.application_fees(uuid),
  app.accept_application(uuid), app.enrol(uuid, date), app.finish_application(uuid), app.membership_decided(), app.fees_follow_person(), app.run_application_jobs() from public, anon, authenticated;
grant execute on function app.has_club_role(uuid, text[]) to authenticated;
revoke execute on function public.save_membership_settings(uuid, jsonb), public.application_roles(uuid), public.set_application_role(uuid, boolean, boolean), public.season_dates(uuid), public.copy_fees(uuid, uuid, uuid), public.join_info(uuid), public.clubs_to_join(), public.save_application(uuid, uuid, jsonb, boolean),
  public.withdraw_application(uuid), public.my_applications(), public.application_list(uuid), public.application_counts(), public.application_matches(uuid), public.answer_application(uuid, text, text, jsonb), public.remove_applicant(uuid, text), public.mark_application_paid(uuid, date), public.fee_totals(uuid, uuid) from public, anon;
grant execute on function public.save_membership_settings(uuid, jsonb), public.application_roles(uuid), public.set_application_role(uuid, boolean, boolean), public.season_dates(uuid), public.copy_fees(uuid, uuid, uuid), public.join_info(uuid), public.clubs_to_join(), public.save_application(uuid, uuid, jsonb, boolean),
  public.withdraw_application(uuid), public.my_applications(), public.application_list(uuid), public.application_counts(), public.application_matches(uuid), public.answer_application(uuid, text, text, jsonb), public.remove_applicant(uuid, text), public.mark_application_paid(uuid, date), public.fee_totals(uuid, uuid) to authenticated;
