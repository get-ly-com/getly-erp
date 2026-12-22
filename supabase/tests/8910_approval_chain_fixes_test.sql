-- Test for 8910. Needs 8390, 8420 and 8910 loaded in the same transaction; the caller rolls back. Never commit it.
-- The asker is an accountant because companies have only owner, admin, accountant and viewer roles.
-- Run: { echo 'begin;'; cat 8390.. 8420.. 8910.. this file; echo 'rollback;'; } | docker exec -i <db> psql -U postgres -v ON_ERROR_STOP=1
create function pg_temp.act_as(u uuid) returns void language sql as $$
  select set_config('request.jwt.claims', json_build_object('sub', u, 'role', 'authenticated', 'aal', 'aal2')::text, true),
         set_config('request.jwt.claim.sub', u::text, true);
$$;
create function pg_temp.chain_items(t uuid) returns jsonb language sql as $$
  select coalesce(jsonb_agg(i), '[]'::jsonb) from jsonb_array_elements(core.approvals_inbox(t)::jsonb -> 'items') i where i ->> 'kind' = 'approval_chain';
$$;
do $$
declare t uuid; own uuid; asker uuid := gen_random_uuid(); adm uuid := gen_random_uuid(); acc uuid := gen_random_uuid(); view uuid := gen_random_uuid();
  ch uuid; r1 uuid; r2 uuid; r3 uuid; r4 uuid; r5 uuid; r6 uuid; j jsonb; n int; x record;
begin
  select tenant_id, user_id into t, own from public.tenant_members where role = 'owner' limit 1;
  insert into auth.users (id, email) values (asker, 'asker@test.invalid'), (adm, 'adm@test.invalid'), (acc, 'acc@test.invalid'), (view, 'view@test.invalid');
  insert into public.tenant_members (tenant_id, user_id, role) values (t, asker, 'accountant'), (t, adm, 'admin'), (t, acc, 'accountant'), (t, view, 'viewer');

  perform pg_temp.act_as(adm);
  ch := core.ac8390_chain_save(t, null, '{"name":"T8910","steps":[{"role":"admin","sla_hours":24},{"role":"accountant","sla_hours":24}],"escalate_role":"accountant"}');

  -- Email can be switched on for approvals, and phone settings list it
  perform pg_temp.act_as(asker);
  j := core.notification_prefs_save(t, '{"prefs":[{"category":"approvals","email":"instant","in_app":true}]}');
  assert exists (select 1 from jsonb_array_elements(j -> 'categories') c where c ->> 'key' = 'approvals' and c ->> 'email' = 'instant'), 'email setting saved';
  assert exists (select 1 from jsonb_array_elements(core.push_prefs_get(t) -> 'categories') c where c ->> 'key' = 'approvals'), 'phone setting listed';
  raise notice 'PASS settings';

  -- Inbox: right people only, at the right step
  r1 := core.ac8390_start(t, ch, 'New laptop', null, 0);
  assert jsonb_array_length(pg_temp.chain_items(t)) = 0, 'asker does not see own request';
  perform pg_temp.act_as(acc); assert jsonb_array_length(pg_temp.chain_items(t)) = 0, 'step 2 role does not see step 1';
  perform pg_temp.act_as(view); assert jsonb_array_length(pg_temp.chain_items(t)) = 0, 'viewer sees nothing';
  perform pg_temp.act_as(own); assert jsonb_array_length(pg_temp.chain_items(t)) = 1, 'owner sees it';
  perform pg_temp.act_as(adm); j := pg_temp.chain_items(t);
  assert jsonb_array_length(j) = 1 and j -> 0 ->> 'title' = 'Approve: New laptop' and j -> 0 ->> 'amount' is null, 'step 1 role sees it';
  assert not (core.approvals_inbox(t)::jsonb -> 'skipped' ? 'approval chains'), 'inbox part did not fail';
  raise notice 'PASS inbox: %', j -> 0 ->> 'detail';

  -- Approve: told once, at the end only, with an email built
  assert core.ac8390_decide(t, r1, true) = 'next step';
  assert not exists (select 1 from crm.notifications where user_id = asker and title like 'Approved%'), 'no outcome at a middle step';
  assert jsonb_array_length(pg_temp.chain_items(t)) = 0, 'gone from step 1 inbox';
  perform pg_temp.act_as(acc); assert jsonb_array_length(pg_temp.chain_items(t)) = 1, 'now in step 2 inbox';
  assert core.ac8390_decide(t, r1, true, 'Order the 14 inch') = 'approved';
  select * into x from crm.notifications where user_id = asker and title like 'Approved%';
  assert x.title = 'Approved: New laptop' and x.body like '%Note: Order the 14 inch', 'told of approval';
  select count(*) into n from core.notification_outbox where user_id = asker and category = 'approvals' and mode = 'instant' and title like 'Approved%';
  assert n = 1, 'queued for email';
  perform core.notification_email_tick();
  select * into x from core.notification_emails where user_id = asker and subject like '%Approved%';
  assert x.body like '%Approval chains%' and x.body like '%/dashboard/integrations/approval-chains%', 'email body built';
  raise notice 'PASS approved + email: %', x.subject;

  -- Turned down
  perform pg_temp.act_as(asker); r2 := core.ac8390_start(t, ch, 'Second screen');
  perform pg_temp.act_as(adm); perform core.ac8390_decide(t, r2, false, 'Not this quarter');
  assert exists (select 1 from crm.notifications where user_id = asker and title = 'Turned down: Second screen' and body like '%Not this quarter'), 'told of rejection';

  -- Cancelled by an admin: told. Cancelled by yourself: not told
  perform pg_temp.act_as(asker); r3 := core.ac8390_start(t, ch, 'Chair'); r4 := core.ac8390_start(t, ch, 'Desk');
  perform core.ac8390_cancel(t, r4);
  perform pg_temp.act_as(adm); perform core.ac8390_cancel(t, r3);
  assert exists (select 1 from crm.notifications where user_id = asker and title = 'Cancelled: Chair'), 'told of cancel';
  assert not exists (select 1 from crm.notifications where user_id = asker and title like '%Desk'), 'own cancel is quiet';
  raise notice 'PASS turned down + cancelled';

  -- A chain shortened under a waiting request must not let just anyone approve it
  perform pg_temp.act_as(asker); r6 := core.ac8390_start(t, ch, 'Shortened');
  perform pg_temp.act_as(adm); perform core.ac8390_decide(t, r6, true);
  perform core.ac8390_chain_save(t, ch, '{"name":"T8910","steps":[{"role":"admin","sla_hours":24}],"escalate_role":"owner"}');
  perform pg_temp.act_as(view);
  begin
    perform core.ac8390_decide(t, r6, true);
    raise exception 'viewer approved a shortened chain' using errcode = 'P0004';
  exception when insufficient_privilege then null; end;
  perform pg_temp.act_as(own); assert core.ac8390_decide(t, r6, true) = 'approved', 'owner can still finish it';
  raise notice 'PASS shortened chain';

  -- Escalated: the escalation role sees it
  perform pg_temp.act_as(adm);
  perform core.ac8390_chain_save(t, ch, '{"name":"T8910","steps":[{"role":"admin","sla_hours":24},{"role":"accountant","sla_hours":24}],"escalate_role":"accountant"}');
  perform pg_temp.act_as(asker); r5 := core.ac8390_start(t, ch, 'Late one');
  update core.ac8390_requests set due_at = now() - interval '1 hour' where id = r5;
  perform core.ac8390_sweep(t);
  perform pg_temp.act_as(acc); j := pg_temp.chain_items(t);
  assert jsonb_array_length(j) = 1 and j -> 0 ->> 'detail' like '%overdue', 'escalation role sees it';

  -- Someone who left is not told, and the decision still works
  delete from public.tenant_members where tenant_id = t and user_id = asker;
  assert core.ac8390_decide(t, r5, false) = 'rejected';
  assert not exists (select 1 from crm.notifications where user_id = asker and title = 'Turned down: Late one'), 'left the company, not told';
  assert not has_function_privilege('authenticated', 'core.ac8390_notify_asker(uuid,text,text)', 'execute'), 'helper is private';
  raise notice 'PASS escalation, leaver, privacy';
end $$;
