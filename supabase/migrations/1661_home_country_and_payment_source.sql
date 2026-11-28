-- 1661: home country from the installed country pack, payment-run drafts on the normal bill-payment path,
-- clearer tax-cycle wording.
--
-- 1. core.tenant_countries was empty for every company: setup only calls accounting.install_country_pack, which
--    records accounting.tenant_packs but never sets a home country, so country-driven features (tax agents,
--    einvoice.tax_checks, setup_check, payroll from packs) saw none. A trigger on accounting.tenant_packs now sets
--    the installed country as home when the company has no home country yet (same row core.set_country writes).
--    Backfill: companies with exactly one installed country pack and no tenant_countries row get it as home.
--    Inserted rows are logged in core.tenant_countries_1661_backfill so the undo removes only those.
-- 2. planning.approve_payment_run_prep (1658) drafted accounting.fin_payment_orders, which pay out of
--    accounting.deposit_accounts (the member savings feature), so a normal company could not approve a payment run.
--    Bills are paid with accounting.record_payment from a cash/bank GL account; batches of bills go through
--    accounting.ap_payment_runs (Payment runs page: draft -> approved by another person -> paid, which calls
--    record_payment). The approval now creates a DRAFT accounting.ap_payment_runs run via accounting.ap_create_run
--    from the company's cash/bank account. Nothing is paid: a person approves and pays the run on the Payment runs page.
-- 3. einvoice.tax_checks said "<country> country pack is not verified yet" when the pack is verified but has no
--    tax_return_every. It now says the pack has no return cycle set.
-- Undo: supabase/rollback/1661_home_country_and_payment_source_down.sql

---------------------------------------------------------------- 1. home country
create or replace function accounting.home_country_from_pack()
returns trigger
language plpgsql
security definer
set search_path to ''
as $function$
begin
  if new.kind = 'country'
     and exists (select 1 from core.country_packs c where c.code = new.code)
     and not exists (select 1 from core.tenant_countries tc where tc.tenant_id = new.tenant_id and tc.is_home) then
    insert into core.tenant_countries (tenant_id, country, is_home, added_by)
    values (new.tenant_id, new.code, true, new.installed_by)
    on conflict (tenant_id, country) do update set is_home = true;
  end if;
  return null;
end;
$function$;

revoke all on function accounting.home_country_from_pack() from public, anon, authenticated;

drop trigger if exists home_country_from_pack on accounting.tenant_packs;
create trigger home_country_from_pack
  after insert or update of code, kind on accounting.tenant_packs
  for each row execute function accounting.home_country_from_pack();

create table if not exists core.tenant_countries_1661_backfill (
  tenant_id uuid primary key,
  country text not null,
  added_at timestamptz not null default now()
);
alter table core.tenant_countries_1661_backfill enable row level security;
revoke all on core.tenant_countries_1661_backfill from public, anon, authenticated;

with one_pack as (
  select p.tenant_id, min(p.code) as code, min(p.installed_by::text)::uuid as installed_by
  from accounting.tenant_packs p
  where p.kind = 'country'
  group by p.tenant_id
  having count(*) = 1
), ins as (
  insert into core.tenant_countries (tenant_id, country, is_home, added_by)
  select o.tenant_id, o.code, true, u.id
  from one_pack o
  left join auth.users u on u.id = o.installed_by
  where exists (select 1 from core.country_packs c where c.code = o.code)
    and not exists (select 1 from core.tenant_countries tc where tc.tenant_id = o.tenant_id)
  returning tenant_id, country
)
insert into core.tenant_countries_1661_backfill (tenant_id, country)
select tenant_id, country from ins;

---------------------------------------------------------------- 2. payment run draft on accounting.ap_payment_runs
create or replace function planning.approve_payment_run_prep(p_tenant uuid, p_proposal uuid)
returns jsonb
language plpgsql
security definer
set search_path to ''
as $function$
declare
  p planning.agent_proposals := planning.finance_prep_proposal(p_tenant, p_proposal, 'payment_run_prep', true);
  v_tag text := 'Brain ' || left(p_proposal::text, 8);
  v_prev accounting.ap_payment_runs;
  v_bank uuid; v_bank_name text;
  v_due date;
  v_cand jsonb;
  c jsonb; it jsonb; bl jsonb;
  v_bills uuid[] := '{}';
  v_skipped jsonb := '[]'::jsonb;
  v_run accounting.ap_payment_runs;
  v_run_id uuid;
begin
  -- already drafted for this proposal (approve called twice)
  select * into v_prev from accounting.ap_payment_runs r
   where r.tenant_id = p_tenant and r.status <> 'cancelled' and r.note like v_tag || ' %'
   order by r.created_at desc limit 1;
  if found then
    return jsonb_build_object('ok', true, 'agent', 'payment_run_prep', 'run_id', v_prev.id, 'run_number', v_prev.run_number,
      'status', v_prev.status, 'total', v_prev.total_cash, 'skipped', '[]'::jsonb,
      'message', 'Payment run ' || v_prev.run_number || ' was already drafted from this proposal.');
  end if;

  -- pay from the company's cash/bank account: the one used most for bill payments this year,
  -- else the first by code (the Payment runs page default)
  select a.id, a.code || ' ' || a.name into v_bank, v_bank_name
    from accounting.accounts a
   where a.tenant_id = p_tenant and a.is_cash and a.is_active
   order by (select count(*) from accounting.payments y where y.tenant_id = p_tenant and y.account_id = a.id
               and y.bill_id is not null and y.payment_date >= current_date - 365) desc, a.code
   limit 1;
  if v_bank is null then
    raise exception 'Add a cash or bank account to your chart of accounts before approving the payment run';
  end if;

  select greatest(current_date, max(coalesce(nullif(y->>'due_date', '')::date, current_date))) into v_due
    from jsonb_array_elements(p.items) x, jsonb_array_elements(x->'bills') y
   where not ((x->>'key') = any (coalesce(p.skipped, '{}')));
  v_due := coalesce(v_due, current_date);
  v_cand := accounting.ap_run_candidates(p_tenant, v_due, current_date);

  -- re-check each bill against the books now: still open, balance unchanged, approved, not in another run
  for it in select x from jsonb_array_elements(p.items) x where not ((x->>'key') = any (coalesce(p.skipped, '{}')))
  loop
    for bl in select y from jsonb_array_elements(it->'bills') y loop
      select e into c from jsonb_array_elements(v_cand) e where e->>'bill_id' = bl->>'bill_id';
      if c is null then
        v_skipped := v_skipped || jsonb_build_object('vendor', it->>'vendor', 'bill', bl->>'bill_number',
          'reason', 'paid, changed or already in another payment run');
      elsif round((c->>'balance')::numeric, 2) <> round((bl->>'balance')::numeric, 2) then
        v_skipped := v_skipped || jsonb_build_object('vendor', it->>'vendor', 'bill', bl->>'bill_number',
          'reason', 'balance changed since the proposal');
      elsif not (c->>'payable')::boolean then
        v_skipped := v_skipped || jsonb_build_object('vendor', it->>'vendor', 'bill', bl->>'bill_number',
          'reason', case when c->>'approval' not in ('approved', 'not_needed') then 'bill approval is ' || (c->>'approval')
                         else 'bill is in ' || (c->>'currency') || ', not the base currency' end);
      else
        v_bills := v_bills || (bl->>'bill_id')::uuid;
      end if;
      c := null;
    end loop;
  end loop;

  if coalesce(array_length(v_bills, 1), 0) = 0 then
    return jsonb_build_object('ok', true, 'agent', 'payment_run_prep', 'run_id', null, 'skipped', v_skipped, 'total', 0,
      'message', 'No bill in this proposal can go into a payment run now, so nothing was drafted.');
  end if;

  v_run_id := accounting.ap_create_run(p_tenant, current_date, v_due, v_bank, v_bills,
    v_tag || ' payment run drafted from the payment run agent');
  select * into v_run from accounting.ap_payment_runs r where r.id = v_run_id;

  return jsonb_build_object('ok', true, 'agent', 'payment_run_prep', 'run_id', v_run.id, 'run_number', v_run.run_number,
    'status', v_run.status, 'bank_account_id', v_bank, 'bank_account', v_bank_name,
    'bills', array_length(v_bills, 1), 'total', v_run.total_cash, 'discount', v_run.total_discount, 'skipped', v_skipped,
    'link', '/dashboard/accounting/payment-runs',
    'message', 'Draft payment run ' || v_run.run_number || ' created for ' || array_length(v_bills, 1) || ' bill'
      || case when array_length(v_bills, 1) = 1 then '' else 's' end || ' (' || v_run.total_cash || ') from ' || v_bank_name
      || '. Nothing is paid until someone else approves it and it is marked paid on the Payment runs page.');
end;
$function$;

revoke all on function planning.approve_payment_run_prep(uuid, uuid) from public, anon;
grant execute on function planning.approve_payment_run_prep(uuid, uuid) to authenticated;

---------------------------------------------------------------- 3. tax_checks wording
-- The live body of einvoice.tax_checks is newer than any file in this repo (it reads document_branding_core), so
-- the wording is changed in place on the live definition: one CASE branch is added before the "not verified" one.
do $m$
declare
  d text := pg_get_functiondef('einvoice.tax_checks(uuid)'::regprocedure);
  nl text := case when position(chr(13) || chr(10) in d) > 0 then chr(13) || chr(10) else chr(10) end;
  old text := $o$when v_country is not null then 'The ' || coalesce(v_country_name, v_country) || ' country pack is not verified yet, so no return cycle or due date is assumed. Start your first return and the next periods will follow it.'$o$;
  add text := $a$when v_country is not null and coalesce(v_verified, false) then 'The ' || coalesce(v_country_name, v_country) || ' country pack has no tax return cycle set, so no due date is assumed. Start your first return and the next periods will follow it.'$a$;
begin
  if position(add in d) > 0 then
    return;
  end if;
  if (length(d) - length(replace(d, old, ''))) / length(old) <> 1 then
    raise exception '1661: einvoice.tax_checks wording not found exactly once';
  end if;
  execute replace(d, old, add || nl || '        ' || old);
end;
$m$;

notify pgrst, 'reload schema';
