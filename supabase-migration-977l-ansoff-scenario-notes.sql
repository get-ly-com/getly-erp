-- 977l: two honesty notes found testing 977k on the demo company
--  - Ansoff: when the books are younger than the 6-month window, every product and customer counts as "new"; say so.
--  - Scenarios: months of cash use the 12-month average loss net of sales; the CEO view's runway uses last month's
--    spending with no sales, so the two differ. The note now says which rate it is.
do $$
declare d text := pg_get_functiondef('intelligence.fw_suggest_new(uuid,text)'::regprocedure);
begin
  d := replace(d, $q$    if coalesce(total, 0) > 0 then
      res := (select jsonb_agg(e || jsonb_build_object('note', (e->>'note') || ' ' || round((e->>'score')::numeric / total * 100) || '% of the period''s sales.')) from jsonb_array_elements(res) e);
    end if;$q$,
  $q$    if coalesce(total, 0) > 0 then
      res := (select jsonb_agg(e || jsonb_build_object('note', (e->>'note') || ' ' || round((e->>'score')::numeric / total * 100) || '% of the period''s sales.')) from jsonb_array_elements(res) e);
    end if;
    if (select min(coalesce(invoice_date, created_at::date)) from accounting.invoices where tenant_id = p_tenant and status in ('sent','partial','paid')) > current_date - 182 then
      res := res || intelligence.fw_s('penetration', 'Too early to split: your sales history is under 6 months',
        'Every product and customer counts as new until there are 6 months of sales to compare. Re-run this once you have them.', 'Invoices');
    end if;$q$);
  d := replace(d, $q$case when v3 is null then 'Cash is not running down in this case.' else 'Cash lasts about ' || v3 || ' months.' end$q$,
                  $q$case when v3 is null then 'Cash is not running down in this case.' else 'Cash lasts about ' || v3 || ' months at the 12-month average loss, net of sales (the CEO view''s runway uses last month''s spending with no sales, so it is shorter).' end$q$);
  if position('Too early to split' in d) = 0 or position('12-month average loss' in d) = 0 then raise exception 'patch did not apply'; end if;
  execute d;
end $$;
revoke all on function intelligence.fw_suggest_new(uuid,text) from public, anon, authenticated;
