-- Undo 9080. Steps and escalation roles that were "member" stay "owner".
do $patch$
declare x record;
begin
  for x in select * from (values
    ('core.ac8390_chain_save(uuid,uuid,jsonb)', $a$('owner', 'admin', 'accountant')$a$, $b$('owner', 'admin', 'accountant', 'member')$b$),
    ('core.ac8390_start(uuid,uuid,text,text,numeric)', $a$'ac8390:' || v_id || ':1', auth.uid())$a$, $b$'ac8390:' || v_id || ':1')$b$),
    ('core.ac8390_decide(uuid,uuid,boolean,text)', $a$'ac8390:' || r.id || ':' || (r.step + 1), r.requested_by)$a$, $b$'ac8390:' || r.id || ':' || (r.step + 1))$b$),
    ('core.ac8390_sweep(uuid)', $a$select r.id, r.step, r.title, r.requested_by,$a$, $b$select r.id, r.step, r.title,$b$),
    ('core.ac8390_sweep(uuid)', $a$'ac8390esc:' || x.id || ':' || x.step, x.requested_by)$a$, $b$'ac8390esc:' || x.id || ':' || x.step)$b$)
  ) t(fn, now_is, was) loop
    execute replace(pg_get_functiondef(x.fn::regprocedure), x.now_is, x.was);
  end loop;
end $patch$;

drop function if exists core.ac8390_notify(uuid, text, text, text, text, uuid);
create or replace function core.ac8390_notify(p_tenant uuid, p_role text, p_title text, p_body text, p_key text)
returns void language plpgsql security definer set search_path to '' as $$
begin
  if to_regclass('crm.notifications') is null then return; end if;
  insert into crm.notifications (tenant_id, user_id, title, body, link, dedupe_key, category)
  select p_tenant, m.user_id, left(p_title, 200), left(p_body, 500), '/dashboard/integrations/approval-chains', p_key || ':' || m.user_id, 'approvals'
    from public.tenant_members m where m.tenant_id = p_tenant and m.role = p_role
  on conflict do nothing;
exception when others then null; -- a notice must never block an approval
end $$;
revoke all on function core.ac8390_notify(uuid, text, text, text, text) from public, anon, authenticated;

alter table core.ac8390_chains drop constraint if exists ac8390_chains_escalate_role_check;
alter table core.ac8390_chains add constraint ac8390_chains_escalate_role_check check (escalate_role in ('owner', 'admin', 'accountant', 'member'));
