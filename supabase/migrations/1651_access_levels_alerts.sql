-- 1651: Action levels and activity alerts for the Access Brain.
-- 1) access_levels: for the high-impact actions (payments, payroll, tax returns, contracts, journals, refunds,
--    users and roles) shows per person whether they can READ / PREPARE / EXECUTE / APPROVE, worked out by the
--    existing access.decide (same answer as access_explain / access_who_can). Lists problems: one person can
--    both prepare and approve the same action, owners/admins without two-step sign-in, and self-approvals
--    recorded by 1640. Read-only: it never changes anyone's access.
-- 2) access_alerts: rule-based alerts from logs the ERP already keeps (accounting.data_exports,
--    auth.sessions, access.events, accounting.audit_log, accounting.sod_activity, accounting.payments).
--    Each alert names its rule, a fixed risk level per rule and the evidence rows. Baselines are the person's
--    (or company's) own history; under 14 days of history is reported as "not enough history", never guessed.
--    No scores, no models. Owners/admins can mark an alert reviewed (access.alert_reviews keeps only that).
-- Rebuilt from the Nov 26 "zero trust" idea; the draft made a parallel security schema, called a
-- non-existent auth.tenant_id() and stored API keys in a table. None of that is kept. No secrets stored.
-- Additive only: one table, three functions. Undo: supabase/rollback/1651_access_levels_alerts_down.sql

create table if not exists access.alert_reviews (
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  fingerprint text not null check (length(fingerprint) between 3 and 300),
  status text not null default 'reviewed' check (status in ('open', 'reviewed')),
  note text check (note is null or length(note) <= 500),
  reviewed_by uuid,
  reviewed_at timestamptz not null default now(),
  primary key (tenant_id, fingerprint)
);
alter table access.alert_reviews enable row level security;
revoke all on access.alert_reviews from public, anon, authenticated;

-- ---------------------------------------------------------------------------------------------------
create or replace function public.access_levels(p_tenant uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path to ''
as $$
declare
  v_actions jsonb := '[
    {"key":"payments","label":"Payments and payment runs","read":"banking.view","prepare":["banking.create","banking.edit"],"execute":"banking.manage","approve":"banking.approve"},
    {"key":"payroll","label":"Pay runs and payroll release","read":"payroll.view","prepare":["payroll.create","payroll.edit"],"execute":"payroll.manage","approve":"payroll.approve"},
    {"key":"tax","label":"Tax return filing","read":"tax.view","prepare":["tax.create","tax.edit"],"execute":null,"approve":"tax.approve"},
    {"key":"contracts","label":"Contracts","read":"contracts.view","prepare":["contracts.create","contracts.edit"],"execute":null,"approve":"contracts.approve"},
    {"key":"journals","label":"Journals","read":"accounting.view","prepare":["accounting.create","accounting.edit"],"execute":"accounting.manage","approve":"accounting.approve"},
    {"key":"refunds","label":"Refunds and credit notes","read":"revenue.view","prepare":["revenue.create","revenue.edit"],"execute":"revenue.manage","approve":"revenue.approve"},
    {"key":"access","label":"User and role changes","read":"access.view","prepare":["access.create","access.edit"],"execute":"access.manage","approve":"access.approve"}
  ]'::jsonb;
  v_rows jsonb;
  v_sod jsonb;
  v_mfa jsonb;
  v_self jsonb;
begin
  perform access.require_manager(p_tenant);

  with m as (
    select tm.user_id, u.email::text as email, tm.role as base_role
      from public.tenant_members tm left join auth.users u on u.id = tm.user_id
     where tm.tenant_id = p_tenant
  ), a as (
    select x.value as act, x.ordinality as ord from jsonb_array_elements(v_actions) with ordinality x
  ), l as (
    select m.user_id, m.email, m.base_role, a.ord, a.act->>'key' as action, a.act->>'label' as label,
           coalesce((access.decide(p_tenant, m.user_id, a.act->>'read')->>'allowed')::boolean, false) as can_read,
           exists (select 1 from jsonb_array_elements_text(a.act->'prepare') k
                    where coalesce((access.decide(p_tenant, m.user_id, k)->>'allowed')::boolean, false)) as can_prepare,
           case when a.act->>'execute' is null then null
                else coalesce((access.decide(p_tenant, m.user_id, a.act->>'execute')->>'allowed')::boolean, false) end as can_execute,
           coalesce((access.decide(p_tenant, m.user_id, a.act->>'approve')->>'allowed')::boolean, false) as can_approve
      from m cross join a
  ), l2 as (
    select l.*, count(*) filter (where can_approve) over (partition by action) as approvers from l
  )
  select coalesce(jsonb_agg(jsonb_build_object(
           'user_id', user_id, 'email', email, 'base_role', base_role, 'action', action, 'label', label,
           'read', can_read, 'prepare', can_prepare, 'execute', can_execute, 'approve', can_approve,
           'highest', case when can_approve then 'approve' when can_execute then 'execute'
                           when can_prepare then 'prepare' when can_read then 'read' else 'none' end)
           order by email, ord), '[]'::jsonb),
         coalesce(jsonb_agg(jsonb_build_object(
           'user_id', user_id, 'email', email, 'action', action, 'label', label,
           'risk', case when approvers > 1 then 'high' else 'medium' end,
           'detail', case when approvers > 1
             then 'Can both prepare and approve ' || lower(label) || ' alone, while ' || (approvers - 1) || ' other person(s) could approve instead'
             else 'Can both prepare and approve ' || lower(label) || ' and is the only person who can approve it' end)
           order by email, ord) filter (where can_prepare and can_approve), '[]'::jsonb)
    into v_rows, v_sod
    from l2;

  select coalesce(jsonb_agg(jsonb_build_object('user_id', tm.user_id, 'email', u.email, 'base_role', tm.role,
           'risk', 'high', 'detail', 'Owner or admin with no verified two-step sign-in factor') order by u.email), '[]'::jsonb)
    into v_mfa
    from public.tenant_members tm
    left join auth.users u on u.id = tm.user_id
   where tm.tenant_id = p_tenant and tm.role in ('owner', 'admin')
     and not exists (select 1 from auth.mfa_factors f where f.user_id = tm.user_id and f.status = 'verified');

  select coalesce(jsonb_agg(jsonb_build_object('id', l.id, 'user_id', l.user_id, 'email', l.user_email, 'label', l.label,
           'path', l.changes->>'path', 'record', l.row_id, 'at', l.created_at, 'risk', 'medium',
           'detail', coalesce(l.changes->>'reason', 'Approved by the person who created it')) order by l.created_at desc), '[]'::jsonb)
    into v_self
    from (select * from accounting.audit_log
           where tenant_id = p_tenant and schema_name = 'access' and table_name = 'self_approval'
           order by created_at desc limit 200) l;

  return jsonb_build_object(
    'checked_at', now(),
    'actions', (select jsonb_agg(jsonb_build_object('key', x->>'key', 'label', x->>'label', 'read', x->'read',
                  'prepare', x->'prepare', 'execute', x->'execute', 'approve', x->'approve')) from jsonb_array_elements(v_actions) x),
    'levels', v_rows,
    'violations', jsonb_build_object('prepare_and_approve', v_sod, 'no_two_step', v_mfa, 'self_approved', v_self),
    'note', 'Levels come from the Access Brain rules (roles, custom roles, exceptions, cover, break-glass). Nothing here changes access.');
end;
$$;

-- ---------------------------------------------------------------------------------------------------
create or replace function public.access_alerts(p_tenant uuid, p_days integer default 30, p_pay_days integer default 7)
returns jsonb
language plpgsql
stable
security definer
set search_path to ''
as $$
declare
  v_days int := greatest(1, least(coalesce(p_days, 30), 90));
  v_pay int := greatest(1, least(coalesce(p_pay_days, 7), 60));
  v_from timestamptz := now() - make_interval(days => greatest(1, least(coalesce(p_days, 30), 90)));
  v_alerts jsonb := '[]'::jsonb;
  v_thin jsonb := '[]'::jsonb;
  v_part jsonb;
  v_thin_part jsonb;
  v_company_first timestamptz;
begin
  perform access.require_manager(p_tenant);

  select min(t) into v_company_first from (
    select min(created_at)::timestamptz as t from accounting.audit_log where tenant_id = p_tenant
    union all select min(created_at)::timestamptz from public.tenant_members where tenant_id = p_tenant) s;

  -- Rule 1: bulk export far above the person's own 30-day normal
  -- (rows > 3 x their average rows per export in the 30 days before, and at least 500 rows)
  with e as (
    select x.*, least((select min(a.created_at)::timestamptz from accounting.audit_log a
                        where a.tenant_id = p_tenant and a.user_id = x.user_id),
                      (select min(tm.created_at)::timestamptz from public.tenant_members tm
                        where tm.tenant_id = p_tenant and tm.user_id = x.user_id)) as first_seen
      from accounting.data_exports x
     where x.tenant_id = p_tenant and x.created_at >= v_from
  ), b as (
    select e.*, (select avg(p.row_count) from accounting.data_exports p
                  where p.tenant_id = p_tenant and p.user_id = e.user_id
                    and p.created_at >= e.created_at - interval '30 days' and p.created_at < e.created_at) as avg_rows,
                (select count(*) from accounting.data_exports p
                  where p.tenant_id = p_tenant and p.user_id = e.user_id
                    and p.created_at >= e.created_at - interval '30 days' and p.created_at < e.created_at) as prior_n
      from e
  )
  select coalesce(jsonb_agg(jsonb_build_object(
           'rule', 'bulk_export', 'title', 'Export far above this person''s normal',
           'risk', case when b.row_count > 10 * greatest(coalesce(b.avg_rows, 0), 50) then 'high' else 'medium' end,
           'user_id', b.user_id, 'email', b.user_email, 'at', b.created_at, 'fingerprint', 'bulk_export:' || b.id,
           'detail', b.row_count || ' rows exported; their average in the 30 days before was '
                     || coalesce(round(b.avg_rows)::text || ' rows over ' || b.prior_n || ' export(s)', 'no exports'),
           'evidence', jsonb_build_array(jsonb_build_object('source', 'accounting.data_exports', 'id', b.id, 'rows', b.row_count,
                         'format', b.format, 'tables', to_jsonb(b.tables[1:10]), 'table_count', cardinality(b.tables), 'at', b.created_at))))
           filter (where b.first_seen <= b.created_at - interval '14 days'
                     and b.row_count >= 500 and b.row_count > 3 * coalesce(b.avg_rows, 0)), '[]'::jsonb),
         coalesce(jsonb_agg(jsonb_build_object('rule', 'bulk_export', 'user_id', b.user_id, 'email', b.user_email, 'at', b.created_at,
           'detail', 'Not enough history: under 14 days of activity before this export of ' || b.row_count || ' rows'))
           filter (where b.first_seen is null or b.first_seen > b.created_at - interval '14 days'), '[]'::jsonb)
    into v_part, v_thin_part
    from b;
  v_alerts := v_alerts || v_part; v_thin := v_thin || v_thin_part;

  -- Rule 2: sign-in from an IP address the person has not used before (auth.sessions keeps IP, not country;
  -- ended sessions are removed by sign-out, so this only compares sessions still on record)
  with s as (
    select se.id, se.user_id, se.ip, se.created_at, se.user_agent,
           (select min(o.created_at) from auth.sessions o where o.user_id = se.user_id) as first_session
      from auth.sessions se
      join public.tenant_members tm on tm.user_id = se.user_id and tm.tenant_id = p_tenant
     where se.created_at >= v_from and se.ip is not null
  )
  select coalesce(jsonb_agg(jsonb_build_object(
           'rule', 'new_ip', 'title', 'Sign-in from a new IP address', 'risk', 'low',
           'user_id', s.user_id, 'email', (select email::text from auth.users where id = s.user_id), 'at', s.created_at,
           'fingerprint', 'new_ip:' || s.id,
           'detail', 'First sign-in from ' || host(s.ip) || ' among this person''s recorded sessions (country is not recorded)',
           'evidence', jsonb_build_array(jsonb_build_object('source', 'auth.sessions', 'session', s.id, 'ip', host(s.ip),
                         'device', left(coalesce(s.user_agent, ''), 120), 'at', s.created_at))))
           filter (where s.first_session <= s.created_at - interval '14 days'
                     and not exists (select 1 from auth.sessions o where o.user_id = s.user_id and o.ip = s.ip and o.created_at < s.created_at)), '[]'::jsonb),
         coalesce(jsonb_agg(distinct jsonb_build_object('rule', 'new_ip', 'user_id', s.user_id,
           'email', (select email::text from auth.users where id = s.user_id),
           'detail', 'Not enough history: recorded sessions cover under 14 days'))
           filter (where s.first_session > s.created_at - interval '14 days'), '[]'::jsonb)
    into v_part, v_thin_part
    from s;
  v_alerts := v_alerts || v_part; v_thin := v_thin || v_thin_part;

  -- Rule 3: role and permission escalations (Access Brain events + member role changes in the audit log)
  select coalesce(jsonb_agg(x.j), '[]'::jsonb) into v_part from (
    select jsonb_build_object(
             'rule', 'escalation', 'title', 'Access raised',
             'risk', case when ev.kind = 'break_glass' then 'high' else 'medium' end,
             'user_id', ev.user_id, 'email', (select email::text from auth.users where id = ev.user_id), 'at', ev.created_at,
             'fingerprint', 'escalation:event:' || ev.id,
             'detail', case ev.kind when 'role_assigned' then 'Role given' when 'override' then 'Permission exception set'
                                    when 'break_glass' then 'Emergency access opened' else 'Cover given' end
                       || coalesce(' for ' || (select email::text from auth.users where id = ev.target_user), '')
                       || coalesce(' (' || ev.perm_key || ')', ''),
             'evidence', jsonb_build_array(jsonb_build_object('source', 'access.events', 'id', ev.id, 'kind', ev.kind,
                           'permission', ev.perm_key, 'target_user', ev.target_user, 'detail', ev.detail, 'at', ev.created_at))) as j
      from access.events ev
     where ev.tenant_id = p_tenant and ev.created_at >= v_from
       and ev.kind in ('role_assigned', 'override', 'break_glass', 'delegated')
       and not (ev.kind = 'override' and coalesce(ev.detail->>'effect', '') = 'deny')
    union all
    select jsonb_build_object(
             'rule', 'escalation', 'title', 'Access raised', 'risk', 'high',
             'user_id', al.user_id, 'email', al.user_email, 'at', al.created_at,
             'fingerprint', 'escalation:member:' || al.id,
             'detail', 'Member ' || case when al.action = 'insert' then 'added as ' else 'changed to ' end
                       || coalesce(al.changes->'role'->>'to', al.changes->>'role')
                       || coalesce(' (' || (select email::text from auth.users where id::text = coalesce(al.changes->>'user_id', al.row_id)) || ')', ''),
             'evidence', jsonb_build_array(jsonb_build_object('source', 'accounting.audit_log', 'id', al.id, 'table', 'tenant_members',
                           'action', al.action, 'changes', al.changes, 'at', al.created_at)))
      from accounting.audit_log al
     where al.tenant_id = p_tenant and al.table_name = 'tenant_members' and al.created_at >= v_from::timestamp
       and al.action in ('insert', 'update')
       and coalesce(al.changes->'role'->>'to', case when al.action = 'insert' then al.changes->>'role' end) in ('owner', 'admin')
  ) x;
  v_alerts := v_alerts || v_part;

  -- Rule 4: supplier bank details changed, then a payment to that supplier within p_pay_days days
  select coalesce(jsonb_agg(jsonb_build_object(
           'rule', 'bank_change_then_pay', 'title', 'Bank details changed, then paid', 'risk', 'high',
           'user_id', sa.user_id, 'email', (select email::text from auth.users where id = sa.user_id), 'at', p.created_at,
           'fingerprint', 'bank_change_then_pay:' || sa.id || ':' || p.id,
           'detail', coalesce((select name from accounting.vendors v where v.id = sa.record_id), 'Supplier')
                     || ': bank details changed ' || to_char(sa.created_at, 'YYYY-MM-DD HH24:MI')
                     || ', paid ' || p.amount || ' on ' || to_char(p.created_at, 'YYYY-MM-DD HH24:MI')
                     || ' (' || round(extract(epoch from (p.created_at::timestamptz - sa.created_at)) / 86400.0, 1) || ' days later)',
           'evidence', jsonb_build_array(
             jsonb_build_object('source', 'accounting.sod_activity', 'id', sa.id, 'vendor', sa.record_id, 'changed_by', sa.user_id,
                                'note', sa.note, 'at', sa.created_at),
             jsonb_build_object('source', 'accounting.payments', 'id', p.id, 'bill', p.bill_id, 'amount', p.amount,
                                'reference', p.reference, 'at', p.created_at))) order by p.created_at desc), '[]'::jsonb)
    into v_part
    from accounting.sod_activity sa
    join accounting.bills b on b.tenant_id = p_tenant and b.vendor_id = sa.record_id
    join accounting.payments p on p.tenant_id = p_tenant and p.bill_id = b.id and p.voided_at is null
   where sa.tenant_id = p_tenant and sa.duty = 'change_vendor_bank'
     and p.created_at::timestamptz > sa.created_at
     and p.created_at::timestamptz <= sa.created_at + make_interval(days => v_pay)
     and p.created_at::timestamptz >= v_from;
  v_alerts := v_alerts || v_part;

  -- Rule 5: activity outside the company's usual hours (UTC). An hour is usual when the company had activity
  -- in it on at least 2 different days in the 30 days before. One alert per person per day.
  if v_company_first is null or v_company_first > now() - interval '14 days' then
    v_thin := v_thin || jsonb_build_array(jsonb_build_object('rule', 'off_hours',
      'detail', 'Not enough history: the company has under 14 days of recorded activity'));
  else
    with ev as (
      select al.id, al.user_id, al.user_email, al.created_at, al.table_name, al.action,
             extract(hour from al.created_at)::int as h, al.created_at::date as d
        from accounting.audit_log al
       where al.tenant_id = p_tenant and al.user_id is not null
         and al.created_at >= greatest(v_from, v_company_first + interval '14 days')::timestamp
    ), hd as (
      select distinct extract(hour from created_at)::int as h, created_at::date as d
        from accounting.audit_log
       where tenant_id = p_tenant and created_at >= (v_from - interval '30 days')::timestamp
    ), odd as (
      select ev.* from ev
       where (select count(*) from hd where hd.h = ev.h and hd.d >= ev.d - 30 and hd.d < ev.d) < 2
    ), g as (
      select user_id, max(user_email) as email, d, count(*) as n, array_agg(distinct h order by h) as hours,
             (jsonb_agg(jsonb_build_object('source', 'accounting.audit_log', 'id', id, 'table', table_name,
                'action', action, 'at', created_at) order by created_at))  as ev
        from odd group by user_id, d
    )
    select coalesce(jsonb_agg(jsonb_build_object(
             'rule', 'off_hours', 'title', 'Activity outside usual hours', 'risk', 'low',
             'user_id', g.user_id, 'email', g.email, 'at', g.d,
             'fingerprint', 'off_hours:' || g.user_id || ':' || g.d,
             'detail', g.n || ' change(s) on ' || g.d || ' at hour(s) ' || array_to_string(g.hours, ', ')
                       || ' UTC, when the company had little or no activity in the 30 days before',
             'evidence', (select jsonb_agg(e) from (select e from jsonb_array_elements(g.ev) e limit 5) z)) order by g.d desc), '[]'::jsonb)
      into v_part
      from g;
    v_alerts := v_alerts || v_part;
  end if;

  -- Review status
  select coalesce(jsonb_agg(a || jsonb_build_object(
           'status', coalesce(r.status, 'open'), 'reviewed_at', r.reviewed_at, 'review_note', r.note)
           order by case a->>'risk' when 'high' then 0 when 'medium' then 1 else 2 end, a->>'at' desc), '[]'::jsonb)
    into v_alerts
    from jsonb_array_elements(v_alerts) a
    left join access.alert_reviews r on r.tenant_id = p_tenant and r.fingerprint = a->>'fingerprint';

  return jsonb_build_object(
    'checked_at', now(), 'days', v_days, 'pay_days', v_pay,
    'open', (select count(*) from jsonb_array_elements(v_alerts) a where a->>'status' = 'open'),
    'alerts', v_alerts,
    'not_enough_history', v_thin,
    'rules', jsonb_build_array(
      jsonb_build_object('rule', 'bank_change_then_pay', 'risk', 'high', 'text', 'Supplier bank details changed, then that supplier was paid within ' || v_pay || ' days'),
      jsonb_build_object('rule', 'escalation', 'risk', 'high / medium', 'text', 'Someone made owner or admin, or emergency access opened (high); a role, exception or cover given (medium)'),
      jsonb_build_object('rule', 'bulk_export', 'risk', 'medium / high', 'text', 'Export of 500+ rows and over 3x the person''s average export in the 30 days before (high over 10x)'),
      jsonb_build_object('rule', 'new_ip', 'risk', 'low', 'text', 'Sign-in from an IP address not seen in the person''s recorded sessions'),
      jsonb_build_object('rule', 'off_hours', 'risk', 'low', 'text', 'Changes at an hour (UTC) the company was active on fewer than 2 days in the 30 days before')));
end;
$$;

-- ---------------------------------------------------------------------------------------------------
create or replace function public.access_alert_review(p_tenant uuid, p_fingerprint text, p_status text default 'reviewed', p_note text default null)
returns jsonb
language plpgsql
security definer
set search_path to ''
as $$
begin
  perform access.require_manager(p_tenant);
  if p_fingerprint is null or length(p_fingerprint) > 300
     or p_fingerprint !~ '^(bulk_export|new_ip|escalation|bank_change_then_pay|off_hours):[A-Za-z0-9:_-]+$' then
    raise exception 'Unknown alert';
  end if;
  if coalesce(p_status, '') not in ('open', 'reviewed') then
    raise exception 'Status must be open or reviewed';
  end if;
  if p_status = 'open' then
    delete from access.alert_reviews where tenant_id = p_tenant and fingerprint = p_fingerprint;
  else
    insert into access.alert_reviews (tenant_id, fingerprint, status, note, reviewed_by, reviewed_at)
    values (p_tenant, p_fingerprint, 'reviewed', nullif(left(btrim(coalesce(p_note, '')), 500), ''), auth.uid(), now())
    on conflict (tenant_id, fingerprint) do update
      set status = 'reviewed', note = excluded.note, reviewed_by = excluded.reviewed_by, reviewed_at = excluded.reviewed_at;
  end if;
  return jsonb_build_object('fingerprint', p_fingerprint, 'status', p_status);
end;
$$;

revoke all on function public.access_levels(uuid) from public, anon;
revoke all on function public.access_alerts(uuid, integer, integer) from public, anon;
revoke all on function public.access_alert_review(uuid, text, text, text) from public, anon;
grant execute on function public.access_levels(uuid) to authenticated;
grant execute on function public.access_alerts(uuid, integer, integer) to authenticated;
grant execute on function public.access_alert_review(uuid, text, text, text) to authenticated;

notify pgrst, 'reload schema';
