-- The State no longer approves each member (John, 2 Jan). A membership is active as soon as the club adds it, and a new person gets a State number then.
-- The State rejects someone for one reason only: they are not in good standing with it, with another State, or with ARYA.
-- Design: membership-application.md s0, data-model.md.

-- ---------------------------------------------------------------- good standing
-- One row each time a State says that a person is not in good standing. It belongs to the person, so a new membership is rejected too, in any club and any State.
create table public.member_standing (
  id uuid primary key default gen_random_uuid(),
  person_id uuid not null references public.people(id),
  org_id uuid not null references public.orgs(id),             -- the State that recorded it, and the only one that can end it
  with_body text not null check (with_body in ('state','other_state','arya')),
  note text not null check (length(btrim(note)) between 1 and 1000),
  created_at timestamptz not null default now(),
  created_by uuid default auth.uid(),
  ended_at timestamptz,
  ended_by uuid
);
create unique index member_standing_open on public.member_standing (person_id, org_id) where ended_at is null;
select app.audit('member_standing');
alter table public.member_standing enable row level security;
create policy read on public.member_standing for select to authenticated using (org_id in (select app.member_states()));
revoke all on public.member_standing from anon, authenticated;
grant select on public.member_standing to authenticated;
grant all on public.member_standing to service_role;

-- What a club reads. The reason goes only to clubs of the State that wrote it. Null when the person is in good standing.
create function app.standing_text(p_person uuid, p_state uuid) returns text
language sql stable security definer set search_path = '' as $$
  select string_agg('Not in good standing with ' || case t.with_body when 'arya' then 'ARYA' when 'state' then o.name else 'another State' end || case when t.org_id = p_state then ': ' || btrim(t.note) else '' end, '. ' order by t.created_at)
  from public.member_standing t join public.orgs o on o.id = t.org_id where t.person_id = p_person and t.ended_at is null
$$;

-- ---------------------------------------------------------------- accepted at once
-- Every way in writes 'pending': the Portal, a file, the Feed, an online application, and a membership that comes back. This turns it into the answer.
create function app.accept_member() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  if current_setting('app.hold_members', true) = 'on' then return new; end if;
  new.status := case when exists (select 1 from public.member_standing t join public.state_members sm on sm.person_id = t.person_id where sm.id = new.state_member_id and t.ended_at is null) then 'returned' else 'active' end;
  return new;
end $$;
create trigger accept before insert or update of status on public.memberships for each row when (new.status = 'pending') execute function app.accept_member();

-- The answer is kept with the State's decisions, where the club's list and the Feed read it. decided_by is empty when the Portal found it by itself.
-- The State's fee goes with the membership, and comes back if the person is accepted later.
create function app.member_rejected() returns trigger
language plpgsql security definer set search_path = '' as $$
declare v_why text := app.standing_text((select person_id from public.state_members where id = new.state_member_id), new.state_id);
begin
  if v_why is null or (tg_op = 'UPDATE' and old.status = 'returned') then return null; end if;
  insert into public.approvals (process_code, entity, entity_id, from_org_id, to_org_id, decision, comment, submitted_by, decided_by, decided_at)
  values ('MEMBER_REG', 'membership', new.id, new.club_id, new.state_id, 'returned', left(v_why, 2000), new.created_by, case when current_setting('app.rejecting', true) = 'on' then auth.uid() end, now());
  update public.fees set cancelled_at = now() where membership_id = new.id and line <> 'member_club' and cancelled_at is null;
  return null;
end $$;
create trigger rejected after insert or update of status on public.memberships for each row when (new.status = 'returned') execute function app.member_rejected();

-- Looks again at someone's memberships in a State, for the seasons that have not ended.
create function app.check_standing(p_person uuid, p_state uuid) returns void
language sql security definer set search_path = '' as $$
  update public.memberships m set status = 'pending' from public.state_members sm, public.seasons s
  where sm.id = m.state_member_id and s.id = m.season_id and sm.person_id = p_person and m.state_id = p_state and s.end_date >= current_date and m.status in ('active','returned')
$$;

create function public.set_standing(p_state_member_id uuid, p_with text, p_note text) returns void
language plpgsql security definer set search_path = '' as $$
declare sm public.state_members;
begin
  select * into sm from public.state_members where id = p_state_member_id;
  if sm.id is null or sm.state_id not in (select app.member_states()) then raise exception 'Only the State can say this' using errcode = '42501'; end if;
  if p_with is null or p_with not in ('state','other_state','arya') then raise exception 'Choose who the person is not in good standing with' using errcode = '22023'; end if;
  if coalesce(btrim(p_note), '') = '' then raise exception 'Say why, so the club knows' using errcode = '22023'; end if;
  if exists (select 1 from public.member_standing where person_id = sm.person_id and org_id = sm.state_id and ended_at is null) then raise exception 'This person is already marked' using errcode = '22023'; end if;
  insert into public.member_standing (person_id, org_id, with_body, note) values (sm.person_id, sm.state_id, p_with, left(btrim(p_note), 1000));
  perform set_config('app.rejecting', 'on', true);
  perform app.check_standing(sm.person_id, sm.state_id);
  perform set_config('app.rejecting', '', true);
end $$;
create function public.end_standing(p_state_member_id uuid) returns void
language plpgsql security definer set search_path = '' as $$
declare sm public.state_members;
begin
  select * into sm from public.state_members where id = p_state_member_id;
  if sm.id is null or sm.state_id not in (select app.member_states()) then raise exception 'Only the State can say this' using errcode = '42501'; end if;
  update public.member_standing set ended_at = now(), ended_by = auth.uid() where person_id = sm.person_id and org_id = sm.state_id and ended_at is null;
  perform app.check_standing(sm.person_id, sm.state_id);
end $$;

-- A record with no name on it any more keeps no reason either.
create function app.forget_standing() returns trigger
language plpgsql security definer set search_path = '' as $$ begin delete from public.member_standing where person_id = new.id; return null; end $$;
create trigger forget_standing after update of anonymised_at on public.people for each row when (new.anonymised_at is not null) execute function app.forget_standing();

-- Nothing waits for the State, so there is no list to work through and no email about one.
drop function public.decide_members(uuid[], boolean, text);
drop trigger tell on public.memberships;
drop function app.membership_waiting();
drop function app.tell_registrar(uuid, uuid);
update public.email_templates set subject = 'A membership at {{club}} is rejected', body = 'The State has rejected {{count}} of {{club}}''s memberships, because the person is not in good standing. Open Portal > Members to see who, and why.' where code = 'MEMBERS_RETURNED';
update public.email_templates set body = 'Your membership of {{club}} is active. To see your details, add your boats and set your privacy choices, open {{record}}.', about = 'The new member, when the club marks the payment.' where code = 'APP_APPROVED';
update public.email_templates set body = '{{club}} has your payment for application {{ref}}. Your membership is not active yet. {{club}} can tell you more.', about = 'The applicant, when the club marks the payment and the State has rejected the membership.' where code = 'APP_PAID';
-- One email for each time the State marks someone. The club sees the Portal's own answer on the screen or in the Feed.
create or replace function app.membership_returned() returns trigger
language plpgsql security definer set search_path = '' as $$
declare r record; v_to text;
begin
  for r in select a.from_org_id, a.comment, count(*) as n from changed a where a.process_code = 'MEMBER_REG' and a.decision = 'returned' and a.decided_by is not null group by 1, 2 loop
    for v_to in select * from app.org_recipients(r.from_org_id, array['membership_secretary','club_admin']) loop
      perform app.queue_email('MEMBERS_RETURNED', r.from_org_id, v_to, jsonb_build_object('club', (select name from public.orgs where id = r.from_org_id), 'count', r.n),
        'org', r.from_org_id, md5(r.comment || now()::text));
    end loop;
  end loop;
  return null;
end $$;

-- ---------------------------------------------------------------- who sees the details
-- A second club sees them as soon as it adds the member (John, 2 Jan). The parent club still sees a member who was rejected.
create or replace function app.club_sees(p_state_member uuid, p_club uuid) returns boolean
language sql stable security definer set search_path = '' as $$
  select exists (select 1 from public.memberships m join public.seasons s on s.id = m.season_id
                 where m.state_member_id = p_state_member and m.club_id = p_club and s.end_date > current_date - interval '12 months'
                   and (m.status = 'active'
                     or (m.status = 'returned' and exists (select 1 from public.state_members where id = p_state_member and parent_club_id = p_club))
                     or exists (select 1 from public.approvals a where a.entity_id = m.id and a.process_code = 'MEMBER_REG' and a.decision = 'approved')
                     or not exists (select 1 from public.memberships x join public.state_members sx on sx.id = x.state_member_id
                                    where sx.person_id = (select person_id from public.state_members where id = p_state_member) and x.club_id <> p_club)))
$$;

-- ---------------------------------------------------------------- is it the same person?
-- The club sends a member's details. When the State register may have them already, its details go back to the club, which says whether it is the same person (John, 2 Jan).
-- Someone with the same name anywhere in the State is a question too, so that nobody gets a second record and a second State number.
create or replace function app.possible_people(p_club uuid, p_given text, p_family text, p_dob date, p_email text)
returns table (person_id uuid, why text) language sql stable security definer set search_path = '' as $$
  select p.id, case when p.dob = p_dob and lower(p.family_name) = lower(p_family) and lower(p.given_name) = lower(p_given) then 'name and date of birth' when p.email = lower(p_email) then 'email'
      when exists (select 1 from public.state_members sm join public.memberships m on m.state_member_id = sm.id where sm.person_id = p.id and m.club_id = p_club) then 'name, in this club' else 'name only' end
  from public.people p
  where p.email = lower(p_email)
     or (lower(p.family_name) = lower(p_family) and lower(p.given_name) = lower(p_given) and (p.dob = p_dob
        or ((p.dob is null or p_dob is null) and exists (select 1 from public.state_members sm join public.orgs o on o.state_id = sm.state_id where sm.person_id = p.id and o.id = p_club))))
$$;
-- What the club compares. A name alone is not enough to read someone's contact details: the club sees the State number and the clubs, and can ask the person.
-- Details of someone who is only in another State do not go out.
create function app.match_details(p_person uuid, p_state uuid, p_why text) returns jsonb
language sql stable security definer set search_path = '' as $$
  select coalesce((select jsonb_strip_nulls(jsonb_build_object('state_no', sm.member_no) || case when p_why = 'name only' then '{}' else jsonb_build_object('dob', p.dob, 'email', p.email, 'phone', sm.phone, 'address', sm.address) end)
    from public.state_members sm join public.people p on p.id = sm.person_id where sm.person_id = p_person and sm.state_id = p_state), '{}')
$$;
create or replace function public.application_matches(p_id uuid) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare a public.applications; v jsonb;
begin
  select * into a from public.applications where id = p_id;
  if a.id is null or not app.can_approve(a.club_id) then raise exception 'You cannot answer this application' using errcode = '42501'; end if;
  if not app.within_rate('member_match:' || auth.uid(), 200, 3600) then raise exception 'Too many matches looked up. Try again in an hour' using errcode = '22023'; end if;
  insert into public.sensitive_read_log (org_id, person_id, reason) select distinct a.club_id, m.person_id, 'possible match shown' from public.application_people p cross join lateral app.possible_people(a.club_id, p.given_name, p.family_name, p.dob, p.email) m
    where p.application_id = a.id and p.person_id is null and not p.is_new and p.removed_at is null;
  select coalesce(jsonb_object_agg(x.id, x.found), '{}') into v from (select p.id, jsonb_agg(jsonb_build_object('person_id', q.id, 'name', q.given_name || ' ' || q.family_name, 'arya_no', q.arya_no, 'why', m.why,
      'clubs', (select jsonb_agg(o.name order by o.name) from public.state_members sm join public.orgs o on o.id = sm.parent_club_id where sm.person_id = q.id)) || app.match_details(q.id, a.state_id, m.why) order by q.family_name, q.given_name) as found
    from public.application_people p cross join lateral app.possible_people(a.club_id, p.given_name, p.family_name, p.dob, p.email) m join public.people q on q.id = m.person_id
    where p.application_id = a.id and p.person_id is null and not p.is_new and p.removed_at is null group by p.id) x;
  return v;
end $$;

-- ---------------------------------------------------------------- small changes in long functions
-- Each replaces one piece of text and stops if it is not there exactly once. Some functions on the hosted project have Windows line ends, so those go first.
create function pg_temp.change(p_function regprocedure, p_old text, p_new text) returns void language plpgsql as $$
declare v_def text := replace(pg_get_functiondef(p_function), E'\r', '');
begin
  if (length(v_def) - length(replace(v_def, p_old, ''))) / length(p_old) <> 1 then raise exception '% does not have this text once: %', p_function, p_old; end if;
  execute replace(v_def, p_old, p_new);
end $$;

-- An application's memberships start together, once each is tied to its person: the State's fee comes from the quote, and the applicant gets one answer.
select pg_temp.change('app.enrol(uuid,date)', 'update public.applications set status = ''state_review''', 'perform set_config(''app.hold_members'', ''on'', true);
  update public.applications set status = ''state_review''');
select pg_temp.change('app.enrol(uuid,date)', '-- Nothing changed since the State approved these members, so it does not check them again (agreed 14 Dec).
  if a.auto then perform app.finish_application(a.id); end if;', 'perform set_config(''app.hold_members'', '''', true);
  update public.memberships set status = ''pending'' where status = ''pending'' and id in (select membership_id from public.application_people where application_id = a.id and removed_at is null);
  perform app.finish_application(a.id);');
select pg_temp.change('app.enrol(uuid,date)', 'case when a.auto then ''active'' else ''pending'' end', '''pending''');
select pg_temp.change('public.mark_application_paid(uuid,date)', 'if not a.auto then', 'if exists (select 1 from public.applications where id = a.id and status = ''state_review'') then');

-- An upload can be undone, also when its members are active. Only those the State approved by hand, before this change, stay.
select pg_temp.change('public.undo_import(bigint)', 'm.status = ''active'' or exists', 'exists');
select pg_temp.change('public.add_member(uuid,uuid,jsonb,uuid,boolean)', 'where sm.person_id = p.id)) order by p.family_name', 'where sm.person_id = p.id)) || app.match_details(p.id, v_state, m.why) order by p.family_name');
select pg_temp.change('public.add_member(uuid,uuid,jsonb,uuid,boolean)', '      -- Name, ARYA number and parent club only.
', '');
select pg_temp.change('public.update_member(uuid,jsonb)', '% keeps these details, or the State has not approved this member yet', '% keeps these details');
select pg_temp.change('app.import_members(uuid,uuid,jsonb,bigint)', ' keeps this member''''s details. You see them once the State approves the membership', ' keeps this member''''s details');

-- The State's list says who is not in good standing, and merging two records keeps it.
select pg_temp.change('public.state_member_list(uuid,uuid)', '''memberships'', x.list)', '''memberships'', x.list, ''standing'', app.standing_text(p.id, sm.state_id),
      ''standing_ours'', exists (select 1 from public.member_standing t where t.person_id = p.id and t.org_id = sm.state_id and t.ended_at is null))');
select pg_temp.change('public.merge_people(uuid,uuid)', '  for s in select * from public.state_members where person_id = p_drop loop', '  update public.member_standing t set ended_at = now(), ended_by = auth.uid() where person_id = p_drop and ended_at is null and exists (select 1 from public.member_standing x where x.person_id = p_keep and x.org_id = t.org_id and x.ended_at is null);
  update public.member_standing set person_id = p_keep where person_id = p_drop;
  for s in select * from public.state_members where person_id = p_drop loop');
select pg_temp.change('public.merge_people(uuid,uuid)', E'\nend $function$', E'\n  perform app.check_standing(p_keep, x) from app.member_states() x;\nend $function$');

-- What waited until now.
update public.memberships set status = 'pending' where status = 'pending';

revoke execute on function app.standing_text(uuid, uuid), app.accept_member(), app.member_rejected(), app.check_standing(uuid, uuid), app.forget_standing(), app.match_details(uuid, uuid, text), public.set_standing(uuid, text, text), public.end_standing(uuid) from public, anon, authenticated;
grant execute on function public.set_standing(uuid, text, text), public.end_standing(uuid) to authenticated;
