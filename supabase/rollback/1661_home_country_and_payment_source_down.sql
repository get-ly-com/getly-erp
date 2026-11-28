-- Undo 1661. Removes the einvoice.tax_checks branch 1661 added, restores 1658's planning.approve_payment_run_prep exactly, drops the
-- home-country trigger and removes only the home-country rows 1661's backfill inserted (still home, same country).
-- Home countries set by the trigger after 1661 was applied stay; they are ordinary rows (Countries page).
-- Draft payment runs already created by approvals stay; cancel them on the Payment runs page.
drop trigger if exists home_country_from_pack on accounting.tenant_packs;
drop function if exists accounting.home_country_from_pack();
delete from core.tenant_countries tc using core.tenant_countries_1661_backfill b
 where tc.tenant_id = b.tenant_id and tc.country = b.country and tc.is_home;
drop table if exists core.tenant_countries_1661_backfill;

create or replace function planning.approve_payment_run_prep(p_tenant uuid, p_proposal uuid)
returns jsonb
language plpgsql
security definer
set search_path to ''
as $function$
declare
  p planning.agent_proposals := planning.finance_prep_proposal(p_tenant, p_proposal, 'payment_run_prep', true);
  v_acct accounting.deposit_accounts;
  v_tag text := 'Brain ' || left(p_proposal::text, 8);
  it jsonb; bl jsonb;
  v_bank record;
  v_amt numeric; v_nums text; v_purpose text;
  v_id uuid;
  v_orders jsonb := '[]'::jsonb; v_skipped jsonb := '[]'::jsonb;
  v_left numeric;
begin
  select * into v_acct from accounting.deposit_accounts a
   where a.tenant_id = p_tenant and a.status = 'open' and a.kind = 'savings'
   order by a.balance desc limit 1;
  if not found then raise exception 'Add an open account to pay from before approving the payment run'; end if;
  v_left := v_acct.balance;

  for it in select x from jsonb_array_elements(p.items) x where not ((x->>'key') = any (coalesce(p.skipped, '{}')))
  loop
    -- already drafted for this proposal (approve called twice)
    if exists (select 1 from accounting.fin_payment_orders o where o.tenant_id = p_tenant and o.status <> 'cancelled'
                 and o.purpose like v_tag || ' ' || '%' and o.purpose like '%' || (it->>'vendor_id') || '%') then
      v_skipped := v_skipped || jsonb_build_object('vendor', it->>'vendor', 'reason', 'already drafted');
      continue;
    end if;

    -- re-check each bill against the books now: still open, balance unchanged
    v_amt := 0; v_nums := null;
    for bl in select y from jsonb_array_elements(it->'bills') y loop
      if exists (select 1 from accounting.bills b where b.id = (bl->>'bill_id')::uuid and b.tenant_id = p_tenant
                   and b.status in ('open', 'partial') and round(b.amount - coalesce(b.amount_paid, 0), 2) = (bl->>'balance')::numeric) then
        v_amt := v_amt + (bl->>'amount')::numeric;
        v_nums := coalesce(v_nums || ', ', '') || (bl->>'bill_number');
      end if;
    end loop;
    v_amt := round(v_amt, 2);

    select coalesce(nullif(btrim(t.iban), ''), nullif(btrim(t.account_number), '')) as account,
           nullif(upper(btrim(t.swift)), '') as swift, coalesce(nullif(btrim(t.account_name), ''), v.name) as payee
      into v_bank
      from accounting.vendors v left join accounting.ap_vendor_terms t on t.vendor_id = v.id and t.tenant_id = p_tenant
     where v.id = (it->>'vendor_id')::uuid and v.tenant_id = p_tenant;

    if v_amt <= 0 then
      v_skipped := v_skipped || jsonb_build_object('vendor', it->>'vendor', 'reason', 'bills changed or already paid');
    elsif v_bank.account is null then
      v_skipped := v_skipped || jsonb_build_object('vendor', it->>'vendor', 'reason', 'no bank details');
    elsif v_amt > v_left then
      v_skipped := v_skipped || jsonb_build_object('vendor', it->>'vendor', 'reason', 'not enough in the pay-from account', 'amount', v_amt);
    else
      v_purpose := left(v_tag || ' ' || (it->>'vendor_id') || ' ' || v_nums, 140);
      v_id := accounting.save_payment_order(p_tenant, jsonb_build_object(
        'account_id', v_acct.id, 'rail', case when v_bank.swift is not null then 'swift' else 'local' end,
        'beneficiary_name', v_bank.payee, 'beneficiary_account', v_bank.account, 'bank_code', v_bank.swift,
        'amount', v_amt, 'purpose', v_purpose));
      v_left := v_left - v_amt;
      v_orders := v_orders || jsonb_build_object('payment_order_id', v_id, 'vendor', it->>'vendor', 'amount', v_amt,
        'bills', v_nums, 'status', 'draft');
    end if;
  end loop;

  return jsonb_build_object('ok', true, 'agent', 'payment_run_prep', 'orders', v_orders, 'skipped', v_skipped,
    'total', (select coalesce(sum((o->>'amount')::numeric), 0) from jsonb_array_elements(v_orders) o),
    'message', jsonb_array_length(v_orders) || ' draft payment order' || case when jsonb_array_length(v_orders) = 1 then '' else 's' end
      || ' created. Nothing is paid until the owner approves each one.');
end;
$function$;

revoke all on function planning.approve_payment_run_prep(uuid, uuid) from public, anon;
grant execute on function planning.approve_payment_run_prep(uuid, uuid) to authenticated;

-- einvoice.tax_checks: remove exactly the CASE branch 1661 added (the live body is not in any repo file).
do $m$
declare
  d text := pg_get_functiondef('einvoice.tax_checks(uuid)'::regprocedure);
  nl text := case when position(chr(13) || chr(10) in d) > 0 then chr(13) || chr(10) else chr(10) end;
  add text := $a$when v_country is not null and coalesce(v_verified, false) then 'The ' || coalesce(v_country_name, v_country) || ' country pack has no tax return cycle set, so no due date is assumed. Start your first return and the next periods will follow it.'$a$;
begin
  if position(add || nl || '        ' in d) > 0 then
    execute replace(d, add || nl || '        ', '');
  end if;
end;
$m$;

delete from supabase_migrations.schema_migrations where name = '1661_home_country_and_payment_source';
notify pgrst, 'reload schema';
