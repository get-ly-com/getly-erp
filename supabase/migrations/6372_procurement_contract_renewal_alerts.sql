-- Procurement gap register: "Contract management" (Procurement, MEDIUM priority).
--
-- Findings before writing a single line here (see the build report for the full detail):
--   - procure.purchase_contracts and procure.blanket_orders already exist live. purchase_contracts
--     already has vendor_id, value_cap, notice_days, auto_renews and a status check, plus
--     procure.purchase_contract_save/_end and procure.purchase_contracts_list(), which already computes
--     an 'ending_soon' display flag from end_date/notice_days on every list read. blanket_orders is a
--     usage-cap purchase agreement (no renewal/notice fields) with its own working proactive alert,
--     procure.blanket_alerts(), scheduled by pg_cron as 'blanket-order-alerts'.
--   - accounting.contracts does not exist. The generic legal-contract tracker the gap register calls
--     "accounting.contracts" is actually wired to revenue.contracts (customers, NDAs, partners,
--     employment -- its kind check even allows 'vendor', but accounting-service's contracts.js never
--     exposes that option and nothing routes vendor-specific procurement work through it).
--   - revenue.contracts is the live ASC 606-adjacent contract engine (versions, clauses, obligations,
--     approvals, e-sign). It is the most complete contract concept in this codebase but is a generic/
--     revenue concept, not a procurement one.
--   - clm.contracts and platform.contracts also exist (a separate CLM module, and ErpJoy's own
--     Vercel/Railway subscription contract with its customers) -- neither is a vendor/procurement
--     concept either.
--   - The one real gap for procurement contract management: purchase_contracts has the notice_days/
--     auto_renews fields and the list already *displays* an ending_soon flag, but nothing proactively
--     alerts anyone the way procure.blanket_alerts() does for blanket orders, and procurement has zero
--     HTTP routes anywhere (confirmed by grep: no JS file in accounting-service referenced
--     purchase_contracts or blanket_orders before this migration/its paired route file).
--
-- This migration adds only that missing piece: a notify helper + proactive alert sweep for
-- purchase_contracts (mirroring procure.blanket_notify/blanket_alerts), a per-tenant on-demand version
-- for the new API route, and the pg_cron schedule. No new tables; no changes to purchase_contracts_list,
-- purchase_contract_save or purchase_contract_end, which already work.
--
-- Access: owner, admin, accountant, viewer can all read (via the existing procure.purchase_contracts_list
-- and this migration's own alert output); only owner, admin or accountant can trigger the on-demand
-- alert run. Any other role (manager, staff, sales, ...) is refused by purchase_contract_alerts_run.

-- Same shape as procure.blanket_notify: tell the owner/admin and whoever created the contract, dedupe
-- by (tenant, user, key) so a nightly sweep does not repeat itself once something has already been said.
create or replace function procure.purchase_contract_notify(
  c procure.purchase_contracts, p_title text, p_body text, p_key text
) returns void
language sql
security definer
set search_path = ''
as $$
  insert into crm.notifications (tenant_id, user_id, title, body, link, dedupe_key)
  select c.tenant_id, m.user_id, left(p_title, 200), left(p_body, 1000),
         '/saas/procurement/contracts?open=' || c.id, p_key
  from public.tenant_members m
  where m.tenant_id = c.tenant_id and (m.role in ('owner', 'admin', 'accountant') or m.user_id = c.created_by)
    and m.user_id is distinct from auth.uid()
  on conflict (tenant_id, user_id, dedupe_key) where dedupe_key is not null do nothing;
$$;

-- The sweep for one tenant: end contracts that will not renew themselves, notify on three conditions.
-- Shared by the cron-wide procure.purchase_contract_alerts() and the on-demand
-- procure.purchase_contract_alerts_run(p_tenant). Returns counts so a manual run can report what it did.
create or replace function procure.pc8170_sweep_tenant(p_tenant uuid) returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  c procure.purchase_contracts;
  v_ended int := 0;
  v_notified int := 0;
  v_vendor text;
begin
  -- 1. Past its end date and will not renew itself: it has lapsed, so mark it ended and say so.
  for c in
    update procure.purchase_contracts
       set status = 'ended', updated_at = now()
     where tenant_id = p_tenant and status = 'active' and end_date < current_date and not auto_renews
    returning *
  loop
    v_ended := v_ended + 1;
    select v.name into v_vendor from accounting.vendors v where v.id = c.vendor_id;
    perform procure.purchase_contract_notify(c,
      coalesce(c.reference, c.title) || ' has ended',
      'The agreement with ' || coalesce(v_vendor, 'the supplier') || ' ended on '
        || to_char(c.end_date, 'DD Mon YYYY') || '. Agree a new contract or raise normal purchase orders.',
      'pc-ended:' || c.id || ':' || c.end_date);
    v_notified := v_notified + 1;
  end loop;

  -- 2. Still active and now inside its own notice window: the chance to renegotiate or give notice
  -- is closing. notice_days is per contract, unlike blanket_orders' fixed 30-day window.
  for c in
    select * from procure.purchase_contracts
     where tenant_id = p_tenant and status = 'active'
       and end_date >= current_date and end_date - current_date <= notice_days
  loop
    select v.name into v_vendor from accounting.vendors v where v.id = c.vendor_id;
    perform procure.purchase_contract_notify(c,
      coalesce(c.reference, c.title) || ' ends in ' || (c.end_date - current_date) || ' days',
      'The agreement with ' || coalesce(v_vendor, 'the supplier') || ' ends on '
        || to_char(c.end_date, 'DD Mon YYYY') || '. The notice period is ' || c.notice_days || ' days. '
        || case when c.auto_renews then 'It renews by itself unless you give notice before then.'
                else 'Renew it or line up another supplier before then.' end,
      'pc-notice:' || c.id || ':' || c.end_date);
    v_notified := v_notified + 1;
  end loop;

  -- 3. Auto-renews, past its end date, and so never hit branch 1: it quietly renewed itself and the
  -- notice window to stop that closed without anyone being told while it was still open. One alert,
  -- deduped by end_date so it does not repeat every night until the row's end_date next changes.
  for c in
    select * from procure.purchase_contracts
     where tenant_id = p_tenant and status = 'active' and auto_renews and end_date < current_date
  loop
    select v.name into v_vendor from accounting.vendors v where v.id = c.vendor_id;
    perform procure.purchase_contract_notify(c,
      coalesce(c.reference, c.title) || ' auto-renewed past its notice window',
      'The agreement with ' || coalesce(v_vendor, 'the supplier') || ' passed its ' || c.notice_days
        || '-day notice window on ' || to_char(c.end_date - c.notice_days, 'DD Mon YYYY')
        || ' and renewed itself on ' || to_char(c.end_date, 'DD Mon YYYY')
        || '. Review its terms or give notice for the next renewal.',
      'pc-autorenewed:' || c.id || ':' || c.end_date);
    v_notified := v_notified + 1;
  end loop;

  return jsonb_build_object('ended', v_ended, 'notified', v_notified);
end;
$$;

-- Cron target: every tenant with at least one purchase contract, once a night.
create or replace function procure.purchase_contract_alerts() returns void
language plpgsql
security definer
set search_path = ''
as $$
declare v_tenant uuid;
begin
  for v_tenant in select distinct tenant_id from procure.purchase_contracts loop
    perform procure.pc8170_sweep_tenant(v_tenant);
  end loop;
end;
$$;

-- On-demand run for one tenant, from the "check renewals now" action on the contracts screen.
-- Restricted to owner, admin or accountant -- the same set procure.pc8170_require_write already allows
-- for editing a purchase contract, minus 'manager' (this is a notification side effect across the whole
-- tenant, not a single record a manager owns) and never a role outside
-- {owner, admin, accountant, viewer}.
create or replace function procure.purchase_contract_alerts_run(p_tenant uuid) returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare v_role text := procure.require_read(p_tenant);
begin
  if v_role not in ('owner', 'admin', 'accountant') then
    raise exception 'Only an owner, admin or accountant can run the renewal alert check';
  end if;
  return procure.pc8170_sweep_tenant(p_tenant);
end;
$$;

revoke all on function procure.purchase_contract_notify(procure.purchase_contracts, text, text, text) from public;
revoke all on function procure.pc8170_sweep_tenant(uuid) from public;
revoke all on function procure.purchase_contract_alerts() from public;
grant execute on function procure.purchase_contract_alerts_run(uuid) to authenticated;

select cron.schedule('purchase-contract-alerts', '58 6 * * *', 'select procure.purchase_contract_alerts()');
