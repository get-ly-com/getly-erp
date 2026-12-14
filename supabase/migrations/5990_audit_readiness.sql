-- 5990 Audit readiness score.
--
-- A 0-100 score for "if the auditor (or the tax office) walked in on Monday, how ready are the books?". Six weighted
-- checks, each read straight from the ledger and documents, each with the screen that fixes it:
--   bank_stale    20  bank lines still unmatched after 30 days                       (accounting.bank_lines)
--   attachments   20  posted bills from the last 12 months with no file behind them  (core.attachments, bill_captures)
--   unposted      15  invoices and bills left as drafts for 14+ days, recurring journals that failed to post
--   locked        15  months that ended 90+ days ago and are still open for editing  (accounting.settings.lock_date)
--   tax_numbers   15  suppliers (with taxed bills) and business customers (with taxed invoices) without a tax number,
--                     only when the company itself has a tax number
--   suspense      15  balance left in suspense / clearing / uncategorised accounts
-- A check that has nothing to look at (no bank lines, no bills, company not tax-registered) is left out and the rest are
-- rescaled, so a company is never marked down for something that does not apply to it. Within a check the points lost grow
-- with the share of items that are bad, up to the whole weight when that share reaches the check's tolerance.
--
-- Reused, not rebuilt: the suspense account pattern and 30-day stale-bank rule come from intelligence.book_checks / the
-- lender pack checks (1060), the lock date is the one self-closing books (5470) and the close checklist (1644) set, and
-- bill files are the core.attachments and bill_captures already used by the bills screen. Those say pass or fail for one
-- month or one pack; this one is a standing score with a weekly trend. Rules only, no AI.
--
-- Owners, admins and accountants (analytics.ceo_role). Weekly job (Monday 08:18 UTC) saves the score and tells owners
-- once a week when it is under 80. One small table for the weekly trend; nothing else is written.

create table if not exists accounting.audit_ready_snapshots (
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  snap_date date not null,
  score int,
  checks jsonb not null default '[]'::jsonb,
  created_at timestamptz not null default now(),
  primary key (tenant_id, snap_date)
);
alter table accounting.audit_ready_snapshots enable row level security;
revoke all on accounting.audit_ready_snapshots from public, anon, authenticated;

-- Share of points lost: 0 when nothing is bad, 1 when the bad share reaches the tolerance
create or replace function analytics.ar_loss(p_bad numeric, p_total numeric, p_tol numeric)
returns numeric language sql immutable set search_path to '' as $$
  select case when coalesce(p_bad, 0) <= 0 or coalesce(p_total, 0) <= 0 then 0
              else least(1, (p_bad / p_total) / p_tol) end
$$;

-- One check as json
create or replace function analytics.ar_check(p_key text, p_label text, p_weight int, p_applicable boolean, p_bad numeric,
  p_total numeric, p_loss numeric, p_amount numeric, p_detail text, p_ok text, p_link text, p_na text default 'Nothing to check yet.')
returns jsonb language sql immutable set search_path to '' as $$
  select jsonb_build_object(
    'key', p_key, 'label', p_label, 'weight', p_weight, 'applicable', p_applicable,
    'bad', p_bad, 'total', p_total, 'amount', round(coalesce(p_amount, 0), 2),
    'points', case when p_applicable then round(p_weight * (1 - p_loss), 1) else null end,
    'lost', case when p_applicable then round(p_weight * p_loss, 1) else 0 end,
    'status', case when not p_applicable then 'na' when p_loss <= 0 then 'ok' when p_loss >= 0.5 then 'fail' else 'warn' end,
    'detail', case when not p_applicable then p_na when p_loss <= 0 then p_ok else p_detail end,
    'link', p_link)
$$;

-- The whole answer for one company. No role check: callers are audit_readiness (checks) and the weekly job.
create or replace function analytics.ar_build(p_tenant uuid, p_today date default current_date)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare
  v_checks jsonb := '[]'::jsonb;
  v_yr date := p_today - 365;
  v_lock date; v_taxreg boolean;
  bad numeric; tot numeric; amt numeric; bad2 numeric; tot2 numeric; v_rev numeric; v_end date;
  v_score numeric; v_weights numeric; v_top jsonb; v_prev record; v_cur text;
begin
  select lock_date, coalesce(btrim(tax_number), '') <> '' into v_lock, v_taxreg
    from accounting.settings where tenant_id = p_tenant;
  v_taxreg := coalesce(v_taxreg, false);

  -- 1. Bank lines unmatched for more than 30 days (ignored lines are explained, so they do not count)
  select count(*) filter (where status = 'unmatched' and line_date < p_today - 30),
         count(*), coalesce(sum(abs(amount)) filter (where status = 'unmatched' and line_date < p_today - 30), 0)
    into bad, tot, amt
    from accounting.bank_lines where tenant_id = p_tenant and status in ('matched', 'unmatched');
  v_checks := v_checks || analytics.ar_check('bank_stale', 'Bank lines matched within 30 days', 20, tot > 0, bad, tot,
    analytics.ar_loss(bad, tot, 0.1), amt,
    format('%s bank line%s older than 30 days %s not matched to the books.', bad, case when bad = 1 then '' else 's' end, case when bad = 1 then 'is' else 'are' end),
    'Every bank line older than 30 days is matched or ignored.', '/dashboard/accounting/banking');

  -- 2. Posted bills of the last 12 months with a file behind them (uploaded file or the captured original). Bills from the
  -- last 7 days are given time. Expenses cannot carry a file today (core.attachments has no expense type), so only bills count.
  select count(*) filter (where not exists (select 1 from core.attachments a where a.tenant_id = p_tenant and a.record_type = 'bill' and a.record_id = b.id)
                            and not exists (select 1 from accounting.bill_captures c where c.tenant_id = p_tenant and c.bill_id = b.id and c.storage_path is not null)),
         count(*),
         coalesce(sum(coalesce(b.base_amount, b.amount)) filter (where not exists (select 1 from core.attachments a where a.tenant_id = p_tenant and a.record_type = 'bill' and a.record_id = b.id)
                            and not exists (select 1 from accounting.bill_captures c where c.tenant_id = p_tenant and c.bill_id = b.id and c.storage_path is not null)), 0)
    into bad, tot, amt
    from accounting.bills b
   where b.tenant_id = p_tenant and b.status not in ('draft', 'void') and b.bill_date between v_yr and p_today - 7;
  v_checks := v_checks || analytics.ar_check('attachments', 'Bills have the supplier document attached', 20, tot > 0, bad, tot,
    analytics.ar_loss(bad, tot, 0.25), amt,
    format('%s of %s bills from the last 12 months have no invoice or receipt attached.', bad, tot),
    'Every bill from the last 12 months has its document attached.', '/dashboard/accounting/bills');

  -- 3. Drafts left lying around and recurring journals that could not post. The ledger has no draft journal status:
  -- an unposted document is a draft invoice or bill, an unposted journal is a recurring one that failed on its last run.
  select (select count(*) from accounting.invoices i where i.tenant_id = p_tenant and i.status = 'draft'
             and coalesce(i.invoice_date, i.created_at::date) < p_today - 14)
       + (select count(*) from accounting.bills b where b.tenant_id = p_tenant and b.status = 'draft' and b.bill_date < p_today - 14)
       + (select count(*) from accounting.recurring_journals r where r.tenant_id = p_tenant and r.is_active and r.last_problem is not null),
         (select count(*) from accounting.invoices i where i.tenant_id = p_tenant and i.status <> 'void' and coalesce(i.invoice_date, i.created_at::date) >= v_yr)
       + (select count(*) from accounting.bills b where b.tenant_id = p_tenant and b.status <> 'void' and b.bill_date >= v_yr)
       + (select count(*) from accounting.recurring_journals r where r.tenant_id = p_tenant and r.is_active),
         (select coalesce(sum(coalesce(i.base_amount, i.amount)), 0) from accounting.invoices i where i.tenant_id = p_tenant and i.status = 'draft'
             and coalesce(i.invoice_date, i.created_at::date) < p_today - 14)
       + (select coalesce(sum(coalesce(b.base_amount, b.amount)), 0) from accounting.bills b where b.tenant_id = p_tenant and b.status = 'draft' and b.bill_date < p_today - 14)
    into bad, tot, amt;
  v_checks := v_checks || analytics.ar_check('unposted', 'Nothing left unposted', 15, tot > 0, bad, tot,
    analytics.ar_loss(bad, tot, 0.05), amt,
    format('%s draft invoice%s, bill%s or failed recurring journal%s %s not in the ledger.', bad, case when bad = 1 then '' else 's' end, case when bad = 1 then '' else 's' end, case when bad = 1 then '' else 's' end, case when bad = 1 then 'is' else 'are' end),
    'No draft older than 14 days and no recurring journal stuck.', '/dashboard/accounting/bills');

  -- 4. Old months locked. Months with entries that ended 90+ days ago and are still open for editing.
  select count(*) filter (where v_lock is null or v_lock < (m + interval '1 month - 1 day')::date), count(*)
    into bad, tot
    from (select distinct date_trunc('month', e.entry_date)::date m from accounting.journal_entries e
           where e.tenant_id = p_tenant and (date_trunc('month', e.entry_date) + interval '1 month - 1 day')::date <= p_today - 90) q;
  v_checks := v_checks || analytics.ar_check('locked', 'Closed months are locked', 15, tot > 0, bad, tot,
    analytics.ar_loss(bad, tot, 0.5), 0,
    format('%s month%s that ended over 90 days ago %s still open for changes. Locked through %s.', bad, case when bad = 1 then '' else 's' end, case when bad = 1 then 'is' else 'are' end,
           coalesce(to_char(v_lock, 'FMDD Mon YYYY'), 'no date yet')),
    'Every month that ended over 90 days ago is locked.', '/dashboard/accounting/close');

  -- 5. Tax numbers, only when the company is itself tax-registered. Suppliers whose bills carry tax (input tax needs their
  -- number), and customers that look like businesses (company words in the name) whose invoices carry tax.
  select count(*) filter (where coalesce(btrim(v.tax_number), '') = ''), count(*) into bad, tot
    from accounting.vendors v
   where v.tenant_id = p_tenant and exists (select 1 from accounting.bills b where b.tenant_id = p_tenant and b.vendor_id = v.id
          and b.status not in ('draft', 'void') and b.bill_date >= v_yr and coalesce(b.tax_amount, 0) > 0);
  select count(*) filter (where coalesce(btrim(c.tax_number), '') = ''), count(*) into bad2, tot2
    from accounting.customers c
   where c.tenant_id = p_tenant
     and c.name ~* '(\m(ltd|limited|llc|l\.l\.c|llp|inc|incorporated|corp|corporation|gmbh|plc|pvt|pte|fze|fzco|fzc|sarl|s\.a|bv|ab|oy|company|co|trading|enterprises?|group|holdings?|industries|contracting|establishment|est|services|solutions|associates)\M)'
     and exists (select 1 from accounting.invoices i where i.tenant_id = p_tenant and i.customer_id = c.id
          and i.status not in ('draft', 'void') and coalesce(i.invoice_date, i.created_at::date) >= v_yr and coalesce(i.tax_amount, 0) > 0);
  v_checks := v_checks || analytics.ar_check('tax_numbers', 'Suppliers and business customers have tax numbers', 15,
    v_taxreg and (tot + tot2) > 0, bad + bad2, tot + tot2, analytics.ar_loss(bad + bad2, tot + tot2, 0.2), 0,
    format('%s supplier%s and %s business customer%s with tax on their documents %s no tax number.', bad, case when bad = 1 then '' else 's' end, bad2, case when bad2 = 1 then '' else 's' end, case when bad + bad2 = 1 then 'has' else 'have' end),
    'Every supplier and business customer with tax on their documents has a tax number.',
    case when bad2 > bad then '/dashboard/accounting/customers' else '/dashboard/accounting/vendors' end,
    case when not v_taxreg then 'Not checked: your company has no tax number set.' else 'No supplier or business customer has tax on their documents yet.' end);

  -- 6. Suspense, clearing and uncategorised accounts should be empty. Judged against 2% of the last 12 months of sales.
  select coalesce(sum(abs(s.bal)), 0), count(*) into amt, bad
    from (select sum(l.debit - l.credit) bal from accounting.journal_lines l join accounting.accounts a on a.id = l.account_id
           where l.tenant_id = p_tenant and (a.name ilike '%suspense%' or a.name ilike '%uncategori%' or a.name ilike '%ask my accountant%' or a.name ilike '%clearing%')
           group by a.id having abs(sum(l.debit - l.credit)) > 0.01) s;
  select coalesce(sum(l.credit - l.debit), 0) into v_rev
    from accounting.journal_lines l join accounting.journal_entries e on e.id = l.entry_id join accounting.accounts a on a.id = l.account_id
   where l.tenant_id = p_tenant and a.type = 'revenue' and e.source_type <> 'closing' and e.entry_date between v_yr and p_today;
  v_checks := v_checks || analytics.ar_check('suspense', 'Suspense accounts are empty', 15,
    exists (select 1 from accounting.journal_entries e where e.tenant_id = p_tenant), bad, null,
    case when amt <= 0.01 then 0 else least(1, amt / greatest(0.02 * greatest(v_rev, 0), 1)) end, amt,
    format('%s sits in %s suspense or clearing account%s.', to_char(round(amt), 'FM999,999,999,990'), bad, case when bad = 1 then '' else 's' end),
    'Nothing is left in suspense or clearing accounts.', '/dashboard/accounting/ledger');

  select coalesce(sum((c->>'points')::numeric), 0), coalesce(sum((c->>'weight')::numeric), 0)
    into v_score, v_weights from jsonb_array_elements(v_checks) c where (c->>'applicable')::boolean;
  select c into v_top from jsonb_array_elements(v_checks) c where (c->>'lost')::numeric > 0 order by (c->>'lost')::numeric desc limit 1;

  select snap_date, score into v_prev from accounting.audit_ready_snapshots
   where tenant_id = p_tenant and snap_date < p_today order by snap_date desc limit 1;
  v_cur := coalesce(accounting.base_currency(p_tenant), 'USD');

  return jsonb_build_object(
    'today', p_today, 'currency', v_cur,
    'score', case when v_weights > 0 then round(100 * v_score / v_weights)::int end,
    'grade', case when v_weights = 0 then 'Nothing to check yet'
                  when round(100 * v_score / v_weights) >= 90 then 'Audit ready'
                  when round(100 * v_score / v_weights) >= 75 then 'Nearly there'
                  when round(100 * v_score / v_weights) >= 50 then 'Needs work' else 'Not ready' end,
    'checks', v_checks, 'top_fix', v_top,
    'previous_score', v_prev.score, 'previous_date', v_prev.snap_date,
    'change', case when v_prev.score is not null and v_weights > 0 then round(100 * v_score / v_weights)::int - v_prev.score end);
end $$;

-- What the card calls
create or replace function analytics.audit_readiness(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
begin
  perform analytics.ceo_role(p_tenant);
  return analytics.ar_build(p_tenant, current_date);
end $$;

-- Weekly: save the score for the trend and tell the owners once a week while it is under 80.
create or replace function analytics.audit_ready_notify_all()
returns int language plpgsql volatile security definer set search_path to '' as $$
declare t record; g jsonb; n int := 0; v_key text := to_char(current_date, 'IYYY-"W"IW'); v_body text; v_score int;
begin
  for t in
    select distinct tm.tenant_id from public.tenant_members tm
     where tm.role = 'owner'
       and exists (select 1 from accounting.journal_entries e where e.tenant_id = tm.tenant_id and e.entry_date >= current_date - 120)
  loop
    begin
      g := analytics.ar_build(t.tenant_id, current_date);
      v_score := (g->>'score')::int;
      if v_score is null then continue; end if;
      insert into accounting.audit_ready_snapshots (tenant_id, snap_date, score, checks)
      values (t.tenant_id, current_date, v_score, g->'checks')
      on conflict (tenant_id, snap_date) do update set score = excluded.score, checks = excluded.checks;
      if v_score < 80 then
        select string_agg('- ' || (c->>'label') || ': ' || (c->>'detail') || ' (' || (c->>'lost') || ' points)', E'\n' order by (c->>'lost')::numeric desc)
          into v_body from (select c from jsonb_array_elements(g->'checks') c where (c->>'lost')::numeric > 0
                             order by (c->>'lost')::numeric desc limit 3) q;
        insert into crm.notifications (tenant_id, user_id, title, body, link, dedupe_key, category)
        select t.tenant_id, o.user_id,
               'Audit readiness ' || v_score || ' out of 100' || case when (g->>'change') is not null then ' (' || case when (g->>'change')::int >= 0 then '+' else '' end || (g->>'change') || ' this week)' else '' end,
               left('Biggest gaps:' || E'\n' || coalesce(v_body, ''), 2000),
               '/dashboard/accounting#audit-ready', 'audit-ready:' || v_key, 'accounting'
          from public.tenant_members o where o.tenant_id = t.tenant_id and o.role = 'owner'
        on conflict do nothing;
        n := n + 1;
      end if;
    exception when others then
      null; -- one company's broken data must not stop the others
    end;
  end loop;
  return n;
end $$;

revoke all on function analytics.ar_loss(numeric, numeric, numeric),
  analytics.ar_check(text, text, int, boolean, numeric, numeric, numeric, numeric, text, text, text, text),
  analytics.ar_build(uuid, date), analytics.audit_ready_notify_all() from public, anon, authenticated;
revoke all on function analytics.audit_readiness(uuid) from public, anon;
grant execute on function analytics.audit_readiness(uuid) to authenticated;

select cron.schedule('audit-readiness-weekly', '18 8 * * 1', 'select analytics.audit_ready_notify_all()')
 where not exists (select 1 from cron.job where jobname = 'audit-readiness-weekly');
