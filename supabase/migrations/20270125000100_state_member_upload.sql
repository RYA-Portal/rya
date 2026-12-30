-- The State uploads one member file for all its clubs. The Portal sends each club's rows through import_list, as the club would, so every
-- rule, the check first, the log and the undo are the club's own. Design: portal-feed.md, Lists in and out.
-- One State file is a check and a save for each club, so a State's own people get a higher limit an hour. The rest is as before.
create or replace function app.can_import(p_club uuid, p_area text, p_rows jsonb) returns void
language plpgsql security definer set search_path = '' as $$
declare v_state uuid := (select state_id from public.orgs where id = p_club and type = 'club' and status = 'active');
begin
  if not app.can_keep_members(p_club) then raise exception 'Your role cannot upload a list here' using errcode = '42501'; end if;
  if v_state is null then raise exception 'This club is not active' using errcode = '22023'; end if;
  if not app.flag('members', v_state) then raise exception 'Member records are not open in this State yet' using errcode = '22023'; end if;
  if app.area_source(p_club, p_area) <> 'portal' then raise exception 'This club''s own system keeps this list, so change it there' using errcode = '42501'; end if;
  if jsonb_typeof(p_rows) is distinct from 'array' or jsonb_array_length(p_rows) not between 1 and 300 then raise exception 'A file has 1 to 300 rows. Split a longer one' using errcode = '22023'; end if;
  if not app.within_rate('list_upload:' || auth.uid(), case when v_state in (select app.member_states()) then 1000 else 60 end, 3600) then raise exception 'Too many uploads. Try again in an hour' using errcode = '22023'; end if;
end $$;
