-- Phase 4, step 4: statements of what a club owes the State, and reports for a club, a State and ARYA.
-- Design: reporting.md. Payment stays EFT: the State sends a statement, the club pays, and the State marks it received.
-- What the State owes ARYA is shown as a total only, until ARYA says how it wants to be paid (ARYA-07).

create sequence public.statement_no;
create table public.statements (
  id uuid primary key default gen_random_uuid(),
  no int not null unique default nextval('public.statement_no'),
  state_id uuid not null references public.orgs(id),
  club_id uuid not null references public.orgs(id),
  season_id uuid not null references public.seasons(id),
  amount numeric(10,2) not null,                               -- new fees less credits
  arya_amount numeric(10,2) not null,                          -- the part of it that the State passes on
  people int not null,
  status text not null default 'issued' check (status in ('issued','paid','cancelled')),
  due_on date not null,
  eft jsonb not null,                                          -- the State's bank account on the day
  paid_on date,
  note text check (length(note) <= 500),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  created_by uuid default auth.uid()
);
create index statements_club on public.statements (club_id, created_at desc);
create index statements_state on public.statements (state_id, season_id);
create trigger touch before update on public.statements for each row execute function app.touch();
select app.audit('statements');
-- The statement a fee is on. A fee that is cancelled after that goes on a later one as a credit.
alter table public.fees add column statement_id uuid references public.statements(id), add column credit_id uuid references public.statements(id);
create index fees_statement on public.fees (statement_id);
create index fees_credit on public.fees (credit_id);

create function app.sees_statements(p_club uuid, p_state uuid) returns boolean
language sql stable security definer set search_path = '' as $$
  select app.has_club_role(p_club, array['club_admin','membership_secretary','treasurer']) or p_state in (select app.member_states()) or app.is_system_admin()
$$;
alter table public.statements enable row level security;
create policy read on public.statements for select to authenticated using (app.sees_statements(club_id, state_id));
revoke all on public.statements from anon, authenticated;
grant select on public.statements to authenticated;
grant all on public.statements to service_role;
revoke all on sequence public.statement_no from anon, authenticated;

insert into public.email_templates (code, subject, body, name, about, area, level, fields, needs) values
  ('STATEMENT', 'Statement {{ref}} from {{state}}: ${{amount}}', '{{state}} has sent {{club}} a statement of State fees for {{season}}: ${{amount}} for {{people}}. Please pay by EFT by {{due}}. Account name: {{eft_name}}. BSB: {{eft_bsb}}. Account number: {{eft_account}}. Reference: {{ref}}. To see who it covers, open Portal > Fees and joining.',
    'Statement of State fees', 'The club''s admins and treasurer, when the State sends a statement.', 'Clubs', 'state', array['club','state','season','ref','amount','people','due','eft_name','eft_bsb','eft_account'], array['ref','amount','due','eft_name','eft_bsb','eft_account']);
create or replace function app.sample_fields(p_org uuid) returns jsonb
language sql stable security definer set search_path = '' as $$
  select jsonb_build_object('club', case when o.type = 'club' then o.name else 'Lakeside Radio Yacht Club' end, 'state', s.name, 'org', s.name, 'season', '2026-27', 'ref', 'RYA-1A2B3C4', 'note', 'Which class of boat do you sail?', 'amount', '145.00',
    'due', '31 July 2026', 'last', '31 July 2026', 'eft_name', 'Lakeside Radio Yacht Club', 'eft_bsb', '000-000', 'eft_account', '12345678', 'link', app.portal_link('join'), 'record', app.portal_link('record'), 'boats', 'IOM 42 (Swift)',
    'event', 'Lakeside Cup', 'host', 'Lakeside Radio Yacht Club', 'dates', '14 Mar 2027', 'schedule', 'IOM State series', 'count', '6', 'decision', 'approved', 'people', '12 members')
  from public.orgs o join public.orgs s on s.id = o.state_id where o.id = p_org
$$;

-- ---------------------------------------------------------------- what is not on a statement yet
create function app.open_fees(p_club uuid, p_season uuid) returns table (id bigint, line text, credit boolean, amount numeric, membership_id uuid)
language sql stable security definer set search_path = '' as $$
  select f.id, f.line, false, f.amount, f.membership_id from public.fees f where f.club_id = p_club and f.season_id = p_season and f.line in ('club_state','state_arya') and f.cancelled_at is null and f.statement_id is null
  union all
  select f.id, f.line, true, -f.amount, f.membership_id from public.fees f where f.club_id = p_club and f.season_id = p_season and f.line in ('club_state','state_arya') and f.cancelled_at is not null and f.statement_id is not null and f.credit_id is null
$$;
create function public.statements_due(p_state_id uuid, p_season_id uuid) returns table (club_id uuid, club text, people int, amount numeric)
language sql stable security definer set search_path = '' as $$
  select o.id, o.name, (count(*) filter (where not f.credit))::int, sum(f.amount) from public.orgs o cross join lateral app.open_fees(o.id, p_season_id) f
  where o.state_id = p_state_id and o.type = 'club' and f.line = 'club_state' and (p_state_id in (select app.member_states()) or app.is_system_admin()) group by o.id, o.name order by o.name
$$;
create function app.statement_ref(s public.statements) returns text
language sql stable security definer set search_path = '' as $$ select (select region_code from public.orgs where id = s.state_id) || '-S' || lpad(s.no::text, 4, '0') $$;

create function public.issue_statement(p_club_id uuid, p_season_id uuid, p_due_on date, p_note text default null) returns uuid
language plpgsql security definer set search_path = '' as $$
declare c public.orgs; e public.membership_settings; s public.statements; v_amount numeric; v_arya numeric; v_people int; v_to text; v_ref text;
begin
  select * into c from public.orgs where id = p_club_id and type = 'club' for update;   -- one at a time for a club
  if c.id is null or not app.has_state_role(c.state_id, array['state_admin']) then raise exception 'Only a State admin can send a statement' using errcode = '42501'; end if;
  if not exists (select 1 from public.seasons where id = p_season_id and org_id = c.state_id) then raise exception 'Choose one of your State''s seasons' using errcode = '22023'; end if;
  if p_due_on is null or p_due_on < current_date or p_due_on > current_date + 366 then raise exception 'Choose a day to pay by, from today on' using errcode = '22023'; end if;
  select * into e from public.membership_settings where org_id = c.state_id;
  if e.eft_account is null then raise exception 'Enter the State''s bank account first' using errcode = '22023'; end if;
  select coalesce(sum(amount) filter (where line = 'club_state'), 0), coalesce(sum(amount) filter (where line = 'state_arya'), 0), count(*) filter (where line = 'club_state' and not credit) into v_amount, v_arya, v_people from app.open_fees(p_club_id, p_season_id);
  -- A credit alone waits for the next new fee.
  if v_amount <= 0 then raise exception 'This club owes nothing that is not on a statement already' using errcode = '22023'; end if;
  insert into public.statements (state_id, club_id, season_id, amount, arya_amount, people, due_on, eft, note)
  values (c.state_id, c.id, p_season_id, v_amount, v_arya, v_people, p_due_on, jsonb_build_object('name', e.eft_name, 'bsb', e.eft_bsb, 'account', e.eft_account), nullif(btrim(p_note), '')) returning * into s;
  update public.fees f set credit_id = s.id from app.open_fees(p_club_id, p_season_id) o where o.id = f.id and o.credit;
  update public.fees f set statement_id = s.id from app.open_fees(p_club_id, p_season_id) o where o.id = f.id and not o.credit;
  v_ref := app.statement_ref(s);
  for v_to in select * from app.org_recipients(c.id, array['club_admin','treasurer']) loop
    perform app.queue_email('STATEMENT', c.id, v_to, jsonb_build_object('club', c.name, 'state', (select name from public.orgs where id = c.state_id), 'season', (select label from public.seasons where id = p_season_id), 'ref', v_ref, 'amount', to_char(v_amount, 'FM999990.00'),
      'people', v_people || case when v_people = 1 then ' member' else ' members' end, 'due', to_char(p_due_on, 'FMDD FMMonth YYYY'), 'eft_name', e.eft_name, 'eft_bsb', e.eft_bsb, 'eft_account', e.eft_account), 'statement', s.id);
  end loop;
  return s.id;
end $$;
-- p_paid_on: the day the money arrived. Empty takes the mark off again.
create function public.mark_statement(p_id uuid, p_paid_on date) returns void
language plpgsql security definer set search_path = '' as $$
declare s public.statements;
begin
  select * into s from public.statements where id = p_id for update;
  if s.id is null or not app.has_state_role(s.state_id, array['state_admin']) then raise exception 'Only a State admin can mark a payment' using errcode = '42501'; end if;
  if s.status = 'cancelled' then raise exception 'This statement is cancelled' using errcode = '22023'; end if;
  if p_paid_on > (now() at time zone 'Australia/Sydney')::date then raise exception 'The day it was paid cannot be in the future' using errcode = '22023'; end if;
  update public.statements set status = case when p_paid_on is null then 'issued' else 'paid' end, paid_on = p_paid_on where id = p_id;
end $$;
-- Its fees go on the next statement instead.
create function public.cancel_statement(p_id uuid) returns void
language plpgsql security definer set search_path = '' as $$
declare s public.statements;
begin
  select * into s from public.statements where id = p_id for update;
  if s.id is null or not app.has_state_role(s.state_id, array['state_admin']) then raise exception 'Only a State admin can cancel a statement' using errcode = '42501'; end if;
  if s.status <> 'issued' then raise exception 'Only a statement that is not paid can be cancelled' using errcode = '22023'; end if;
  if exists (select 1 from public.fees where statement_id = p_id and credit_id is not null) then raise exception 'A later statement gives credit for fees on this one, so cancel that one first' using errcode = '22023'; end if;
  update public.fees set statement_id = null where statement_id = p_id; update public.fees set credit_id = null where credit_id = p_id;
  update public.statements set status = 'cancelled' where id = p_id;
end $$;
create function public.statement_list(p_org_id uuid, p_season_id uuid) returns jsonb
language sql stable security definer set search_path = '' as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', s.id, 'ref', app.statement_ref(s), 'club', c.name, 'state', t.name, 'season', y.label, 'at', s.created_at, 'due_on', s.due_on, 'amount', s.amount, 'arya_amount', s.arya_amount, 'people', s.people, 'status', s.status, 'paid_on', s.paid_on, 'eft', s.eft, 'note', s.note,
    'late', s.status = 'issued' and s.due_on < current_date) order by s.no desc), '[]')
  from public.statements s join public.orgs c on c.id = s.club_id join public.orgs t on t.id = s.state_id join public.seasons y on y.id = s.season_id
  where (s.club_id = p_org_id or s.state_id = p_org_id) and s.season_id = p_season_id and app.sees_statements(s.club_id, s.state_id)
$$;
-- Who a statement covers. Both sides already see these members.
create function public.statement_lines(p_id uuid) returns table (name text, type text, amount numeric)
language sql stable security definer set search_path = '' as $$
  select coalesce(p.given_name || ' ' || p.family_name, 'A membership that was removed'), m.type, case when f.credit_id = s.id then -f.amount else f.amount end
  from public.statements s join public.fees f on f.line = 'club_state' and (f.statement_id = s.id or f.credit_id = s.id) left join public.memberships m on m.id = f.membership_id left join public.state_members sm on sm.id = m.state_member_id left join public.people p on p.id = sm.person_id
  where s.id = p_id and app.sees_statements(s.club_id, s.state_id) order by 3 < 0, p.family_name, p.given_name, f.id
$$;

-- ---------------------------------------------------------------- reports: numbers only, worked out when they are read
create function app.has_notice(e public.events) returns boolean
language sql stable security definer set search_path = '' as $$ select e.nor_url is not null or exists (select 1 from public.nors n where n.event_id = e.id and n.status = 'published') $$;
-- Events that need a Notice of Race of their own in the next 60 days and have none.
create function app.no_notice(p_org uuid, p_state uuid) returns jsonb
language sql stable security definer set search_path = '' as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', e.id, 'org_id', e.org_id, 'name', e.name, 'start_date', e.start_date, 'waiting', exists (select 1 from public.nors n where n.event_id = e.id and n.status = 'submitted')) order by e.start_date, e.name), '[]')
  from public.events e where (e.org_id = p_org or e.state_id = p_state) and e.tier <> 'club' and e.status in ('provisional','sanctioned') and e.start_date between current_date and current_date + 60 and not app.has_notice(e)
$$;
create function public.club_report(p_club_id uuid, p_season_id uuid) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare v_before uuid := app.season_before(p_season_id); v_state uuid := (select state_id from public.orgs where id = p_club_id and type = 'club');
begin
  if v_state is null or not app.sees_statements(p_club_id, v_state) then raise exception 'Your role does not open this report' using errcode = '42501'; end if;
  if not exists (select 1 from public.seasons where id = p_season_id and org_id = v_state) then raise exception 'Choose one of your State''s seasons' using errcode = '22023'; end if;
  return jsonb_build_object(
    'members', (select coalesce(jsonb_agg(x order by x.type), '[]') from (select type, count(*) filter (where status = 'active') as active, count(*) filter (where status in ('pending','returned')) as waiting, count(*) filter (where status = 'lapsed') as lapsed, count(*) filter (where status = 'active' and not paid) as unpaid from public.memberships where club_id = p_club_id and season_id = p_season_id group by type) x),
    'before', (select count(*) from public.memberships where club_id = p_club_id and season_id = v_before and status = 'active'),
    'not_back', (select count(*) from public.memberships m where m.club_id = p_club_id and m.season_id = v_before and m.status = 'active' and not exists (select 1 from public.memberships n where n.club_id = p_club_id and n.season_id = p_season_id and n.state_member_id = m.state_member_id and n.status <> 'lapsed')),
    'gaps', (select jsonb_build_object('arya_no', count(*) filter (where p.arya_no is null), 'dob', count(*) filter (where p.dob is null), 'email', count(*) filter (where app.person_contact(p.id) is null), 'bounced', count(*) filter (where app.is_suppressed(app.person_contact(p.id), 'transactional', null)))
      from public.memberships m join public.state_members sm on sm.id = m.state_member_id join public.people p on p.id = sm.person_id where m.club_id = p_club_id and m.season_id = p_season_id and m.status = 'active'),
    'boats', (select jsonb_build_object('all', count(*), 'no_hull', count(*) filter (where b.hrn is null)) from public.club_boats c join public.boats b on b.id = c.boat_id where c.club_id = p_club_id and c.ended_at is null and c.active and b.retired_at is null),
    'applications', (select count(*) from public.applications where club_id = p_club_id and status in ('submitted','more_info','awaiting_payment')),
    'no_notice', app.no_notice(p_club_id, null), 'season_notice', exists (select 1 from public.season_nors where club_id = p_club_id and season_id = p_season_id and status = 'published'),
    'results_due', case when app.flag('results', v_state) then (select count(*) from public.events e where e.org_id = p_club_id and e.status = 'completed' and e.end_date between current_date - 60 and current_date and e.results_url is null and app.public_set(e.id) is null) end);
end $$;
create function public.state_report(p_state_id uuid, p_season_id uuid) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare v_before uuid := app.season_before(p_season_id); s public.seasons;
begin
  if not (app.has_state_role(p_state_id) or app.is_system_admin()) then raise exception 'Your role does not open this report' using errcode = '42501'; end if;
  select * into s from public.seasons where id = p_season_id and org_id = p_state_id;
  if s.id is null then raise exception 'Choose one of your State''s seasons' using errcode = '22023'; end if;
  return jsonb_build_object(
    'clubs', (select coalesce(jsonb_agg(jsonb_build_object('id', c.id, 'name', c.name, 'status', c.status,
        'members', (select count(*) from public.memberships where club_id = c.id and season_id = p_season_id and status = 'active'), 'before', (select count(*) from public.memberships where club_id = c.id and season_id = v_before and status = 'active'),
        'boats', (select count(*) from public.club_boats x join public.boats b on b.id = x.boat_id where x.club_id = c.id and x.ended_at is null and x.active and b.retired_at is null),
        'events', (select count(*) from public.events e where e.org_id = c.id and e.status in ('provisional','sanctioned','completed') and e.start_date between s.start_date and s.end_date),
        'season_notice', exists (select 1 from public.season_nors where club_id = c.id and season_id = p_season_id and status = 'published'),
        'admins', (select count(*) from public.user_roles r where r.org_id = c.id and r.role = 'club_admin' and (r.ends_at is null or r.ends_at > now()))) order by c.name), '[]')
      from public.orgs c where c.state_id = p_state_id and c.type = 'club' and c.status <> 'pending'),
    'people', (select count(distinct state_member_id) from public.memberships where state_id = p_state_id and season_id = p_season_id and status = 'active'),
    'people_before', (select count(distinct state_member_id) from public.memberships where state_id = p_state_id and season_id = v_before and status = 'active'),
    'waiting', (select jsonb_build_object('week', count(*) filter (where updated_at > now() - interval '7 days'), 'fortnight', count(*) filter (where updated_at <= now() - interval '7 days' and updated_at > now() - interval '14 days'), 'longer', count(*) filter (where updated_at <= now() - interval '14 days')) from public.memberships where state_id = p_state_id and status = 'pending'),
    'tickets', (select jsonb_build_object('open', count(*), 'late', count(*) filter (where sla_due_at < now())) from public.tickets where assigned_org_id = p_state_id and status in ('new','open','escalated')),
    'results_waiting', (select count(*) from public.result_sets r join public.events e on e.id = r.event_id where e.state_id = p_state_id and e.tier <> 'national' and r.status = 'submitted'),
    'no_notice', app.no_notice(null, p_state_id));
end $$;
-- ARYA sees clubs and events, and no member numbers until the data-sharing agreement (ARYA-04) is signed.
create function public.national_report() returns jsonb
language plpgsql stable security definer set search_path = '' as $$
begin
  if not app.is_national() then raise exception 'Your role does not open this report' using errcode = '42501'; end if;
  return jsonb_build_object('states', (select coalesce(jsonb_agg(jsonb_build_object('id', o.id, 'name', o.name, 'status', o.status, 'members_open', app.flag('members', o.id), 'results_open', app.flag('results', o.id), 'email_on', app.flag('email', o.id),
      'clubs', (select count(*) from public.orgs c where c.state_id = o.id and c.type = 'club' and c.status = 'active'), 'clubs_run', (select count(*) from public.orgs c where c.state_id = o.id and c.type = 'club' and c.status = 'active' and app.has_admin(c.id, 'club_admin')),
      'admins', (select count(*) from public.user_roles r where r.org_id = o.id and r.role = 'state_admin' and (r.ends_at is null or r.ends_at > now())),
      'events', (select count(*) from public.events e where e.state_id = o.id and e.tier in ('state','regional') and e.status in ('provisional','sanctioned') and e.start_date >= current_date), 'season_notices', (select count(*) from public.season_nors n join public.seasons y on y.id = n.season_id where y.org_id = o.id and n.status = 'published' and current_date between y.start_date and y.end_date),
      'no_notice', jsonb_array_length(app.no_notice(null, o.id))) order by o.name), '[]') from public.orgs o where o.type = 'state'),
    'no_notice', (select coalesce(jsonb_agg(x), '[]') from public.orgs n cross join lateral jsonb_array_elements(app.no_notice(n.id, null)) x where n.type = 'national'));
end $$;
-- Every event of a season, for an insurer or a committee. No names.
create function public.event_report(p_org_id uuid, p_season_id uuid) returns table (event text, start_date date, end_date date, classes text, venue text, host text, tier text, status text, notice text, boats int)
language plpgsql stable security definer set search_path = '' as $$
declare o public.orgs; s public.seasons;
begin
  select * into o from public.orgs where id = p_org_id; select * into s from public.seasons where id = p_season_id and org_id = o.state_id;
  if o.type is null or o.type not in ('club','state') or s.id is null then raise exception 'Choose one of your State''s seasons' using errcode = '22023'; end if;
  if not app.can_read_org(p_org_id) then raise exception 'Your role does not open this report' using errcode = '42501'; end if;
  return query select e.name, e.start_date, e.end_date, (select string_agg(k.code, ', ' order by k.sort) from public.classes k where k.id = any (e.class_ids)), coalesce(v.name, e.venue_text), h.name, e.tier, e.status,
      case when e.tier = 'club' and exists (select 1 from public.season_nors n where n.club_id = e.org_id and n.season_id = s.id and n.status = 'published') then 'Season notice' when app.has_notice(e) then 'Published' else 'None' end,
      (select count(*)::int from public.result_entries r where r.set_id = app.public_set(e.id))
    from public.events e join public.orgs h on h.id = e.org_id left join public.venues v on v.id = e.venue_id
    where (e.org_id = o.id or (o.type = 'state' and e.state_id = o.id)) and e.start_date between s.start_date and s.end_date and e.status <> 'withdrawn' order by e.start_date, e.name;
end $$;

revoke execute on function app.sees_statements(uuid, uuid), app.sample_fields(uuid), app.open_fees(uuid, uuid), app.statement_ref(public.statements), app.has_notice(public.events), app.no_notice(uuid, uuid), public.statements_due(uuid, uuid), public.issue_statement(uuid, uuid, date, text), public.mark_statement(uuid, date), public.cancel_statement(uuid),
  public.statement_list(uuid, uuid), public.statement_lines(uuid), public.club_report(uuid, uuid), public.state_report(uuid, uuid), public.national_report(), public.event_report(uuid, uuid) from public, anon, authenticated;
grant execute on function app.sees_statements(uuid, uuid), public.statements_due(uuid, uuid), public.issue_statement(uuid, uuid, date, text), public.mark_statement(uuid, date), public.cancel_statement(uuid), public.statement_list(uuid, uuid), public.statement_lines(uuid),
  public.club_report(uuid, uuid), public.state_report(uuid, uuid), public.national_report(), public.event_report(uuid, uuid) to authenticated;
