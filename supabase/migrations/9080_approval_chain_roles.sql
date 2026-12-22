-- 9080 Approval chains: real roles only, and no "Approval needed" for your own request (follows 8390, 8910).
--
-- 1. Chains offered a "member" role that companies do not have (public.tenant_members allows owner, admin,
--    accountant and viewer), so such a step had no approver of its own. The role is no longer accepted.
-- 2. The person who asked is left out of "Approval needed" and "Overdue approval" alerts, because they cannot decide.
--    When nobody else holds the role, the owners are told instead, since an owner can always decide.
--
-- Undo: supabase/rollback/9080_approval_chain_roles_down.sql

-- ---------- 1. Roles ----------
update core.ac8390_chains set escalate_role = 'owner', updated_at = now() where escalate_role = 'member';
update core.ac8390_chains c set updated_at = now(), steps = (
    select jsonb_agg(case when e ->> 'role' = 'member' then e || '{"role":"owner"}' else e end order by n)
      from jsonb_array_elements(c.steps) with ordinality s(e, n))
 where c.steps @> '[{"role":"member"}]';
alter table core.ac8390_chains drop constraint if exists ac8390_chains_escalate_role_check;
alter table core.ac8390_chains add constraint ac8390_chains_escalate_role_check check (escalate_role in ('owner', 'admin', 'accountant'));

-- ---------- 2. Alerts ----------
drop function if exists core.ac8390_notify(uuid, text, text, text, text);
create or replace function core.ac8390_notify(p_tenant uuid, p_role text, p_title text, p_body text, p_key text, p_asker uuid)
returns void language plpgsql security definer set search_path to '' as $$
declare v_role text := p_role;
begin
  if not exists (select 1 from public.tenant_members m where m.tenant_id = p_tenant and m.role = p_role and m.user_id is distinct from p_asker) then
    v_role := 'owner';
  end if;
  insert into crm.notifications (tenant_id, user_id, title, body, link, dedupe_key, category)
  select p_tenant, m.user_id, left(p_title, 200), left(p_body, 500), '/dashboard/setup/approval-chains', p_key || ':' || m.user_id, 'approvals'
    from public.tenant_members m where m.tenant_id = p_tenant and m.role = v_role and m.user_id is distinct from p_asker
  on conflict do nothing;
exception when others then
  raise warning 'Approval chain: approvers were not told: %', sqlerrm; -- a notice must never block an approval
end $$;
revoke all on function core.ac8390_notify(uuid, text, text, text, text, uuid) from public, anon, authenticated;

-- Small edits to the 8390 and 8910 functions, made in place. Each one must match exactly once, or nothing changes.
do $patch$
declare x record; v_def text;
begin
  for x in select * from (values
    ('core.ac8390_chain_save(uuid,uuid,jsonb)', $a$('owner', 'admin', 'accountant', 'member')$a$, $b$('owner', 'admin', 'accountant')$b$),
    ('core.ac8390_start(uuid,uuid,text,text,numeric)', $a$'ac8390:' || v_id || ':1')$a$, $b$'ac8390:' || v_id || ':1', auth.uid())$b$),
    ('core.ac8390_decide(uuid,uuid,boolean,text)', $a$'ac8390:' || r.id || ':' || (r.step + 1))$a$, $b$'ac8390:' || r.id || ':' || (r.step + 1), r.requested_by)$b$),
    ('core.ac8390_sweep(uuid)', $a$select r.id, r.step, r.title,$a$, $b$select r.id, r.step, r.title, r.requested_by,$b$),
    ('core.ac8390_sweep(uuid)', $a$'ac8390esc:' || x.id || ':' || x.step)$a$, $b$'ac8390esc:' || x.id || ':' || x.step, x.requested_by)$b$)
  ) t(fn, was, now_is) loop
    v_def := pg_get_functiondef(x.fn::regprocedure);
    if position(x.now_is in v_def) > 0 then continue; end if;
    if (length(v_def) - length(replace(v_def, x.was, ''))) <> length(x.was) then raise exception '9080: % has changed, patch it by hand', x.fn; end if;
    execute replace(v_def, x.was, x.now_is);
  end loop;
end $patch$;
