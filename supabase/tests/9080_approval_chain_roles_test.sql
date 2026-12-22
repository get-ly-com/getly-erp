-- Test for 9080. Load 8390, 8420, 8910 and 9080 first in the same transaction, then roll back. Never commit it.
create function pg_temp.act_as(u uuid) returns void language sql as $$
  select set_config('request.jwt.claims', json_build_object('sub', u, 'role', 'authenticated', 'aal', 'aal2')::text, true),
         set_config('request.jwt.claim.sub', u::text, true);
$$;
create function pg_temp.told(u uuid, t text) returns boolean language sql as $$
  select exists (select 1 from crm.notifications where user_id = u and title = t);
$$;
do $$
declare t uuid; own uuid; adm uuid := gen_random_uuid(); adm2 uuid := gen_random_uuid(); acc uuid := gen_random_uuid(); ch uuid; r uuid; x text;
begin
  select m.tenant_id, min(m.user_id::text)::uuid into t, own from public.tenant_members m group by 1 having count(*) = 1 and min(m.role) = 'owner' limit 1;
  insert into auth.users (id, email) values (adm, 'adm@test.invalid'), (adm2, 'adm2@test.invalid'), (acc, 'acc@test.invalid');
  insert into public.tenant_members (tenant_id, user_id, role) values (t, adm, 'admin'), (t, adm2, 'admin'), (t, acc, 'accountant');
  perform pg_temp.act_as(adm);

  begin
    perform core.ac8390_chain_save(t, null, '{"name":"Bad step","steps":[{"role":"member","sla_hours":24}]}');
    raise exception 'member step accepted' using errcode = 'P0004';
  exception when raise_exception then null; end;
  begin
    perform core.ac8390_chain_save(t, null, '{"name":"Bad late","steps":[{"role":"admin","sla_hours":24}],"escalate_role":"member"}');
    raise exception 'member escalation accepted' using errcode = 'P0004';
  exception when check_violation then null; end;
  raise notice 'PASS member role refused';

  ch := core.ac8390_chain_save(t, null, '{"name":"T9080","steps":[{"role":"admin","sla_hours":24},{"role":"accountant","sla_hours":24}],"escalate_role":"admin"}');

  -- Same role: the other admin is told, the asker and the owner are not
  r := core.ac8390_start(t, ch, 'One');
  assert pg_temp.told(adm2, 'Approval needed: One') and not pg_temp.told(adm, 'Approval needed: One') and not pg_temp.told(own, 'Approval needed: One'), 'start';
  update core.ac8390_requests set due_at = now() - interval '1 hour' where id = r;
  perform core.ac8390_sweep(t);
  assert pg_temp.told(adm2, 'Overdue approval: One') and not pg_temp.told(adm, 'Overdue approval: One'), 'overdue';
  raise notice 'PASS asker left out';

  -- The asker is the only accountant: at step 2 the owner is told instead, and can finish it
  perform pg_temp.act_as(acc); r := core.ac8390_start(t, ch, 'Two');
  perform pg_temp.act_as(adm); assert core.ac8390_decide(t, r, true) = 'next step';
  assert pg_temp.told(own, 'Approval needed: Two') and not pg_temp.told(acc, 'Approval needed: Two'), 'owner fallback';
  perform pg_temp.act_as(own); assert core.ac8390_decide(t, r, true) = 'approved';
  assert pg_temp.told(acc, 'Approved: Two'), 'answer still sent';
  raise notice 'PASS owner fallback';

  assert not has_function_privilege('authenticated', 'core.ac8390_notify(uuid,text,text,text,text,uuid)', 'execute')
     and has_function_privilege('authenticated', 'core.ac8390_start(uuid,uuid,text,text,numeric)', 'execute')
     and not has_function_privilege('anon', 'core.ac8390_start(uuid,uuid,text,text,numeric)', 'execute'), 'grants kept';
  raise notice 'PASS grants';
end $$;
