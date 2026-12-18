-- Undo 8610: core.scim_sync as it was before (migration 922f)
create or replace function core.scim_sync(p_id uuid)
 returns text language plpgsql security definer set search_path to ''
as $function$
declare u core.scim_users; v_member uuid; v_member_role text; v_invite uuid; r record;
begin
  select * into u from core.scim_users where id = p_id;
  select tm.user_id, tm.role into v_member, v_member_role from public.tenant_members tm join auth.users au on au.id = tm.user_id
    where tm.tenant_id = u.tenant_id and lower(au.email) = u.user_name limit 1;
  if u.active then
    if v_member is not null then
      update core.scim_users set user_id = v_member, last_error = null where id = p_id;
      return 'member';
    end if;
    select id into v_invite from public.tenant_invites where tenant_id = u.tenant_id and email = u.user_name and accepted_at is null and expires_at > now()
      order by created_at desc limit 1;
    if v_invite is null then
      v_invite := public.invite_member(u.tenant_id, u.user_name, u.role);
    end if;
    update core.scim_users set invite_id = v_invite, last_error = null where id = p_id;
    return 'invited';
  end if;
  if v_member is not null then
    perform public.remove_member(u.tenant_id, v_member);
  end if;
  for r in select id from public.tenant_invites where tenant_id = u.tenant_id and email = u.user_name and accepted_at is null loop
    perform public.revoke_invite(u.tenant_id, r.id);
  end loop;
  update core.scim_users set invite_id = null, last_error = null where id = p_id;
  return 'removed';
end $function$;
