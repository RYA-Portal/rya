-- A club's number on mySailingResults, for the screens that show its list of events. Their site shows the number to everyone.
-- club_msr_config stays closed to race officers, because it also names the key.
create function public.msr_club_number(p_club_id uuid) returns int
language sql stable security definer set search_path = '' as $$
  select msr_club_id from public.club_msr_config where club_id = p_club_id
$$;
revoke execute on function public.msr_club_number(uuid) from public, anon;
grant execute on function public.msr_club_number(uuid) to authenticated;
