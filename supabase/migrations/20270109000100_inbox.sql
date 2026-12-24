-- Phase 4, step 1: the emails the Portal wrote to someone, also shown in the Portal.
-- Design: email-handling.md s5b. The email log is the source, so there is nothing to keep in step: a person sees the emails to the address they sign in with.

create table public.inbox_state (
  email_id uuid not null references public.email_outbox(id) on delete cascade,
  user_id uuid not null references auth.users(id) on delete cascade,
  read_at timestamptz,
  archived_at timestamptz,
  primary key (user_id, email_id)
);
create index inbox_state_email on public.inbox_state (email_id);
create index email_outbox_recipient on public.email_outbox (recipient, created_at desc);
-- Read and written through the functions below only.
alter table public.inbox_state enable row level security;
revoke all on public.inbox_state from anon, authenticated;
grant all on public.inbox_state to service_role;
-- Nobody starts with a pile of unread messages that they already had by email.
insert into public.inbox_state (email_id, user_id, read_at) select b.id, u.id, now() from public.email_outbox b join auth.users u on lower(u.email) = b.recipient;

-- A notice that someone unsubscribed from is not shown to them here either.
create function app.my_messages() returns setof public.email_outbox
language sql stable security definer set search_path = '' as $$
  select b.* from public.email_outbox b where b.recipient = app.my_email()
    and not (b.kind = 'notice' and exists (select 1 from public.email_suppressions s where s.email = b.recipient and s.reason in ('unsubscribed','complaint') and s.created_at <= b.created_at and (s.org_id is null or s.org_id = b.org_id)))
$$;
create function public.my_inbox(p_archived boolean default false, p_before timestamptz default null)
returns table (id uuid, at timestamptz, org text, subject text, body text, path text, read boolean)
language sql stable security definer set search_path = '' as $$
  select b.id, b.created_at, o.name, b.subject, b.body, app.email_path(b.code, b.org_id, b.entity_type, b.entity_id), s.read_at is not null
  from app.my_messages() b left join public.orgs o on o.id = b.org_id left join public.inbox_state s on s.email_id = b.id and s.user_id = auth.uid()
  where (s.archived_at is not null) = coalesce(p_archived, false) and (p_before is null or b.created_at < p_before)
  order by b.created_at desc, b.id limit 50
$$;
create function public.my_unread() returns int
language sql stable security definer set search_path = '' as $$
  select count(*)::int from app.my_messages() b left join public.inbox_state s on s.email_id = b.id and s.user_id = auth.uid() where s.read_at is null and s.archived_at is null
$$;
-- p_ids null means every message that is not archived.
create function public.mark_inbox(p_ids uuid[], p_action text) returns void
language plpgsql security definer set search_path = '' as $$
begin
  if p_action is null or p_action not in ('read','unread','archive','restore') then raise exception 'Unknown action' using errcode = '22023'; end if;
  insert into public.inbox_state as s (email_id, user_id, read_at, archived_at)
  select b.id, auth.uid(), case when p_action <> 'unread' then now() end, case when p_action = 'archive' then now() end
  from app.my_messages() b left join public.inbox_state x on x.email_id = b.id and x.user_id = auth.uid()
  where case when p_ids is null then x.archived_at is null else b.id = any (p_ids) end
  on conflict (user_id, email_id) do update set
    read_at = case when p_action = 'unread' then null else coalesce(s.read_at, now()) end,
    archived_at = case p_action when 'archive' then now() when 'restore' then null else s.archived_at end;
end $$;

revoke execute on function app.my_messages(), public.my_inbox(boolean, timestamptz), public.my_unread(), public.mark_inbox(uuid[], text) from public, anon, authenticated;
grant execute on function public.my_inbox(boolean, timestamptz), public.my_unread(), public.mark_inbox(uuid[], text) to authenticated;
