-- The change log says which State a switch is for. A system admin opens and closes member records in Portal > ARYA > System, and that State sees it
-- in its own Change log. The rest is as before.
create or replace function app.write_audit() returns trigger
language plpgsql security definer set search_path = '' as $$
declare
  v_old jsonb := case when tg_op <> 'INSERT' then to_jsonb(old) end;
  v_new jsonb := case when tg_op <> 'DELETE' then to_jsonb(new) end;
  v_row jsonb := coalesce(v_new, v_old);
  v_changed text[];
  v_org uuid;
begin
  if tg_op = 'UPDATE' then
    select array_agg(k order by k) into v_changed
    from jsonb_object_keys(v_new) k
    where k <> 'updated_at' and v_new -> k is distinct from v_old -> k;
    if v_changed is null then return null; end if;
  end if;
  v_org := case when tg_table_name = 'orgs' then (v_row ->> 'id')::uuid
                else coalesce(v_row ->> 'org_id', v_row ->> 'club_id', v_row ->> 'parent_club_id', v_row ->> 'scope_org_id')::uuid end;
  insert into public.audit_log (table_name, row_id, action, changed, old, new, org_id, state_id, by_user, source)
  values (tg_table_name, coalesce(v_row ->> 'id', v_row ->> 'club_id', v_row ->> 'key'), lower(tg_op), v_changed,
    case when tg_nargs = 0 and tg_op = 'UPDATE' then (select jsonb_object_agg(k, v_old -> k) from unnest(v_changed) k)
         when tg_nargs = 0 then v_old end,
    case when tg_nargs = 0 and tg_op = 'UPDATE' then (select jsonb_object_agg(k, v_new -> k) from unnest(v_changed) k)
         when tg_nargs = 0 then v_new end,
    v_org, (select o.state_id from public.orgs o where o.id = v_org),
    auth.uid(), coalesce(nullif(current_setting('app.source', true), ''), case when auth.uid() is null then 'system' else 'portal' end));
  return null;
end $$;
