-- Undo 9230. Refuses once a company has posted invoices to its own sales accounts: without the record of which accounts
-- each invoice used, the next payment on it would post it again to 4000.
set local lock_timeout = '5s';
do $$ begin
  if exists (select 1 from accounting.invoice_sales_accounts) then
    raise exception 'Invoices have been posted to chosen sales accounts. Keep 9230 and clear accounting.sales_accounts instead.';
  end if;
  -- Without its splits a rule would post whole lines to its main account
  if exists (select 1 from accounting.bank_rules where splits <> '[]') then
    raise exception 'Some bank rules split lines between accounts. Save those rules and take their splits off first.';
  end if;
end $$;

create or replace function pg_temp.patch(p_fn regprocedure, p_find text, p_new text) returns void language plpgsql as $$
declare d text := replace(pg_get_functiondef(p_fn), chr(13), ''); f text := replace(p_find, chr(13), ''); r text := replace(p_new, chr(13), ''); n int;
begin
  n := (length(d) - length(replace(d, f, ''))) / length(f);
  if n <> 1 then raise exception '%: expected the text once, found it % times', p_fn, n; end if;
  execute replace(d, f, r);
end $$;

-- In reverse order, so every step in between is valid
select pg_temp.patch('planning.approve_bank_post_unmatched(uuid, uuid)',
$f$v_entry := case when jsonb_array_length(coalesce(now_it->'splits', '[]'::jsonb)) > 0
      then accounting.post_bank_line_by_rule(p_tenant, (now_it->>'bank_line_id')::uuid, (now_it->>'rule_id')::uuid, now_it->>'memo')
      else accounting.post_bank_line(p_tenant, (now_it->>'bank_line_id')::uuid, (now_it->>'account_id')::uuid, now_it->>'memo') end;$f$,
$n$v_entry := accounting.post_bank_line(p_tenant, (now_it->>'bank_line_id')::uuid, (now_it->>'account_id')::uuid, now_it->>'memo');$n$);
select pg_temp.patch('planning.approve_bank_post_unmatched(uuid, uuid)',
$f$and y->>'account_id' = it->>'account_id'
       and coalesce(y->'splits', '[]'::jsonb) = coalesce(it->'splits', '[]'::jsonb);$f$,
$n$and y->>'account_id' = it->>'account_id';$n$);
select pg_temp.patch('planning.bank_post_candidates(uuid)',
$f$then 'Matches the bank rule "' || p.rule_name || '"' || coalesce((
                  select ', which splits it: ' || string_agg(sa.code || ' ' || sa.name || ' ' || (x->>'amount'), ', ' order by sa.code) || ', and any rest to ' || a.code || ' ' || a.name
                  from jsonb_array_elements(accounting.split_amounts(abs(p.amount), p.splits)) x join accounting.accounts sa on sa.id::text = x->>'account_id'), '')$f$,
$n$then 'Matches the bank rule "' || p.rule_name || '"'$n$);
select pg_temp.patch('planning.bank_post_candidates(uuid)',
$f$'splits', p.splits, 'title', 'Post ' || p.description || ' to ' || a.code || ' ' || a.name
        || case when jsonb_array_length(p.splits) > 0 then ' + ' || jsonb_array_length(p.splits) || ' more' else '' end,$f$,
$n$'title', 'Post ' || p.description || ' to ' || a.code || ' ' || a.name,$n$);
select pg_temp.patch('planning.bank_post_candidates(uuid)',
$f$from c where (c.rule_account is not null or c.hist_account is not null)
      and (c.rule_account is null or accounting.split_amounts(abs(c.amount), c.splits) is not null)$f$,
$n$from c where c.rule_account is not null or c.hist_account is not null$n$);
select pg_temp.patch('planning.bank_post_candidates(uuid)',
$f$r.name as rule_name, coalesce(r.splits, '[]'::jsonb) as splits, r.account_id as rule_account,$f$,
$n$r.name as rule_name, r.account_id as rule_account,$n$);
select pg_temp.patch('accounting.bank_rule_matches(uuid, uuid)',
$f$a.code || ' ' || a.name || CASE WHEN jsonb_array_length(r.splits) > 0 THEN ' + ' || jsonb_array_length(r.splits) || ' more' ELSE '' END, coalesce($f$,
$n$a.code || ' ' || a.name, coalesce($n$);
select pg_temp.patch('accounting.profit_and_loss_cash(uuid,date,date)',
$f$      CASE WHEN a.type = 'revenue' THEN round((l.credit - l.debit) * sh.share, 2)
        + CASE WHEN row_number() OVER (PARTITION BY e.id, a.type ORDER BY l.credit - l.debit DESC, l.id) = 1
            THEN round(sum(l.credit - l.debit) OVER (PARTITION BY e.id, a.type) * sh.share, 2)
              - sum(round((l.credit - l.debit) * sh.share, 2)) OVER (PARTITION BY e.id, a.type) ELSE 0 END
      ELSE round((l.debit - l.credit) * sh.share, 2) END AS amount$f$,
$n$      round(CASE WHEN a.type = 'revenue' THEN l.credit - l.debit ELSE l.debit - l.credit END * sh.share, 2) AS amount$n$);
select pg_temp.patch('commerce.cw_move_revenue(uuid, uuid, numeric, boolean, text)',
$f$CASE WHEN p_to_deferred
      THEN accounting.invoice_share_lines(p_tenant, (SELECT c.invoice_id FROM commerce.cw_cards c WHERE c.id = p_card AND c.tenant_id = p_tenant), round(p_amount, 2), 'debit', NULL)
        || jsonb_build_array(jsonb_build_object('account_id', def, 'credit', round(p_amount, 2)))
      ELSE jsonb_build_array(jsonb_build_object('account_id', def, 'debit', round(p_amount, 2)))
        || accounting.deferred_share_lines(p_tenant, p_card, round(p_amount, 2), NULL) END);$f$,
$n$jsonb_build_array(jsonb_build_object('account_id', CASE WHEN p_to_deferred THEN sales ELSE def END, 'debit', round(p_amount, 2)),
      jsonb_build_object('account_id', CASE WHEN p_to_deferred THEN def ELSE sales END, 'credit', round(p_amount, 2))));$n$);
select pg_temp.patch('accounting.ar_credit_note(uuid, jsonb)',
$f$entry_lines || accounting.invoice_share_lines(p_tenant, inv.id, amt - tax, 'debit', inv.cost_center_id);$f$,
$n$entry_lines || jsonb_build_object('account_id', accounting.account_by_code(p_tenant, '4000'), 'debit', amt - tax,
      'cost_center_id', inv.cost_center_id);$n$);
select pg_temp.patch('accounting.recognize_amount(accounting.revenue_schedules, date, numeric, date, text)',
$f$'debit', p_amount)
    ) || accounting.deferred_share_lines(p_schedule.tenant_id, p_schedule.id, p_amount, center)$f$,
$n$'debit', p_amount),
      jsonb_build_object(
        'account_id', accounting.account_by_code(p_schedule.tenant_id, '4000'), 'credit', p_amount,
        'cost_center_id', center
      )
    )$n$);
select pg_temp.patch('accounting.create_revenue_schedule(uuid, uuid, date, integer)',
$f$accounting.invoice_share_lines(p_tenant, p_invoice, total, 'debit', invoice.cost_center_id) || jsonb_build_array($f$,
$n$jsonb_build_array(
      jsonb_build_object(
        'account_id', accounting.account_by_code(p_tenant, '4000'), 'debit', total,
        'cost_center_id', invoice.cost_center_id
      ),$n$);
select pg_temp.patch('accounting.issue_credit(uuid, accounting.invoices, date, numeric, text, uuid, numeric)',
$f$entry_lines := entry_lines || accounting.invoice_share_lines(p_tenant, p_invoice.id, gross - tax_base, 'debit', p_invoice.cost_center_id);$f$,
$n$entry_lines := entry_lines || jsonb_build_object(
      'account_id', accounting.account_by_code(p_tenant, '4000'), 'debit', gross - tax_base,
      'cost_center_id', p_invoice.cost_center_id
    );$n$);
select pg_temp.patch('accounting.post_invoice()',
$f$'debit', NEW.base_amount)
    ) || accounting.invoice_sales_lines(NEW, NEW.base_amount - tax_base);$f$,
$n$'debit', NEW.base_amount),
      jsonb_build_object(
        'account_id', accounting.account_by_code(NEW.tenant_id, '4000'), 'credit', NEW.base_amount - tax_base,
        'cost_center_id', NEW.cost_center_id
      )
    );$n$);
select pg_temp.patch('accounting.apply_bank_rules(uuid, uuid, uuid[])',
  'PERFORM accounting.post_bank_line_by_rule(p_tenant, hit.line_id, hit.rule_id, hit.memo);',
  'PERFORM accounting.post_bank_line(p_tenant, hit.line_id, hit.account_id, hit.memo);');
select pg_temp.patch(f.fn::regprocedure, $f$code = ANY ((SELECT accounting.cost_of_sales_codes(p_tenant))::text[])$f$, $n$code IN ('5000', '5100')$n$)
from (values ('accounting.profit_and_loss(uuid,date,date)'), ('accounting.profit_and_loss_cash(uuid,date,date)'),
  ('accounting.book_profit_and_loss(uuid,uuid,date,date)'), ('accounting.pl_compare(uuid,date,date,text[])')) f(fn);

drop function accounting.aged_detail(uuid, text, uuid), accounting.reconciliation_report(uuid, uuid), accounting.reconciliation_history(uuid, uuid),
  accounting.post_bank_line_by_rule(uuid, uuid, uuid, text), accounting.split_amounts(numeric, jsonb), accounting.deferred_share_lines(uuid, uuid, numeric, uuid), accounting.save_split_bank_rule(uuid, jsonb),
  accounting.invoice_share_lines(uuid, uuid, numeric, text, uuid), accounting.invoice_sales_lines(accounting.invoices, numeric),
  accounting.share_lines(jsonb, numeric, text, uuid), accounting.sales_account_for(uuid, text), accounting.save_sales_accounts(uuid, jsonb),
  accounting.cost_of_sales_codes(uuid), accounting.account_tree(uuid, date), accounting.set_account_parent(uuid, uuid, uuid);
drop table accounting.invoice_sales_accounts, accounting.sales_accounts;
alter table accounting.bank_rules drop column splits;
drop trigger check_account_parent on accounting.accounts;
drop function accounting.check_account_parent();
alter table accounting.accounts drop column parent_id;

do $$ begin
  if to_regclass('sysadmin.module_calls') is not null then
    delete from sysadmin.module_calls where schema_name = 'accounting' and kind = 'f'
      and name in ('set_account_parent', 'save_sales_accounts', 'save_split_bank_rule');
  end if;
end $$;
