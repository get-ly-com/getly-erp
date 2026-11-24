-- 977b: fixes found checking the Consulting toolkit live (2026-11-21)
-- 1. Product lines: invoice lines are grouped by their stock item when they have one (inventory.items via item_id);
--    otherwise by description, but only when that description was sold on 2+ invoices. True one-offs (a donation
--    receipt, a single delivery) go into one "One-off sales" line instead of each pretending to be a product line.
-- 2. Growth: a line with no sales in the earlier 6 months has nothing to compare against. 977 put it at 100% growth
--    (BCG) or top attractiveness (nine-box), which made every new line look like a star. Now it sits on the middle
--    line, marked extra.new = true, with a note saying it is too early to call.

create or replace function intelligence.fw_lines(p_tenant uuid)
returns table(line text, recent numeric, prior numeric, customers int)
language sql stable security definer set search_path = '' as $$
  with li as (
    select i.id inv, i.customer_name,
           nullif(btrim(x->>'description'), '') descr,
           case when x->>'item_id' ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' then (x->>'item_id')::uuid end item_id,
           coalesce((x->>'quantity')::numeric, 1) * coalesce((x->>'unit_price')::numeric, 0)
             * coalesce(nullif(i.base_amount, 0) / nullif(i.amount, 0), 1) amt,
           coalesce(i.invoice_date, i.created_at::date) d
    from accounting.invoices i, jsonb_array_elements(case when jsonb_typeof(i.line_items) = 'array' then i.line_items else '[]'::jsonb end) x
    where i.tenant_id = p_tenant and i.status in ('sent','partial','paid')
      and coalesce(i.invoice_date, i.created_at::date) > current_date - 365),
  named as (
    select li.*, left(coalesce(it.name, li.descr, 'Other'), 120) k, it.id is not null is_item
    from li left join inventory.items it on it.id = li.item_id and it.tenant_id = p_tenant),
  keys as (select k, bool_or(is_item) any_item, count(distinct inv) invoices from named group by k),
  grp as (
    select n.*, case when ky.any_item or ky.invoices >= 2 then n.k else 'One-off sales' end line
    from named n join keys ky on ky.k = n.k)
  select line, round(sum(amt) filter (where d > current_date - 182), 2), round(sum(amt) filter (where d <= current_date - 182), 2),
         count(distinct customer_name)::int
  from grp group by line having sum(amt) > 0 order by sum(amt) desc limit 10 $$;

create or replace function intelligence.framework_suggest_lines(p_tenant uuid, p_key text)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  base text := coalesce(accounting.base_currency(p_tenant), 'USD');
  res jsonb := '[]'::jsonb; r record; top numeric; v numeric; v2 numeric; isnew boolean; total numeric;
begin
  select max(coalesce(l.recent,0) + coalesce(l.prior,0)) into top from intelligence.fw_lines(p_tenant) l;
  for r in select * from intelligence.fw_lines(p_tenant) loop
    total := coalesce(r.recent,0) + coalesce(r.prior,0);
    isnew := coalesce(r.prior, 0) = 0;
    if p_key = 'bcg' then
      v := round(total / nullif(top, 0), 2);
      v2 := case when isnew then 10 else round((coalesce(r.recent,0) - r.prior) / r.prior * 100, 1) end;
      res := res || intelligence.fw_s('line', r.line,
        intelligence.fmt(total) || ' ' || base || ' in 12 months, ' || r.customers || ' customer(s). '
        || case when isnew then 'New: no sales in the 6 months before, so growth cannot be measured yet. Placed on the middle line.'
                when v >= 0.5 and v2 >= 10 then 'Star: keep investing.' when v >= 0.5 then 'Cash cow: protect margin, fund others.'
                when v2 >= 10 then 'Question mark: back it or drop it.' else 'Dog: fix, bundle or stop.' end,
        'Invoice lines, last 6 months against the 6 before', v, v2, null, case when isnew then '{"new":true}'::jsonb else '{}'::jsonb end);
    else
      v := round(least(9, greatest(1, 1 + 6 * total / nullif(top, 0) + least(r.customers, 10) * 0.2)), 1);
      v2 := case when isnew then 5 else round(least(9, greatest(1, 5 + ((coalesce(r.recent,0) - r.prior) / r.prior * 100) / 10)), 1) end;
      res := res || intelligence.fw_s('line', r.line,
        'Strength from your share of sales and number of customers; attractiveness from sales growth'
        || case when isnew then ' (new line, set to the middle until there is a year to compare)' else '' end
        || '. Adjust both with what you know of the market.',
        'Invoice lines, last 12 months', v, v2, null, case when isnew then '{"new":true}'::jsonb else '{}'::jsonb end);
    end if;
  end loop;
  return res;
end $$;

create or replace function analytics.framework(p_tenant uuid, p_key text)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare v_role text := analytics.ceo_role(p_tenant); c intelligence.framework_catalog;
begin
  select * into c from intelligence.framework_catalog where key = p_key;
  if c.key is null then raise exception 'No such framework' using errcode = 'P0002'; end if;
  return jsonb_build_object('key', c.key, 'family', c.family, 'name', c.name, 'purpose', c.purpose, 'how', c.how, 'layout', c.layout,
    'sections', c.sections, 'x_label', c.x_label, 'y_label', c.y_label, 'x_mid', c.x_mid, 'y_mid', c.y_mid,
    'base', coalesce(accounting.base_currency(p_tenant), 'USD'), 'can_edit', v_role in ('owner','admin','accountant'),
    'items', coalesce((select jsonb_agg(jsonb_build_object('id', i.id, 'section', i.section, 'parent_id', i.parent_id, 'title', i.title,
        'note', i.note, 'score', i.score, 'score2', i.score2, 'extra', i.extra, 'updated_at', i.updated_at) order by i.sort, i.created_at)
      from intelligence.framework_items i where i.tenant_id = p_tenant and i.framework = p_key), '[]'::jsonb),
    'suggestions', case when p_key in ('bcg','ge_nine_box') then intelligence.framework_suggest_lines(p_tenant, p_key)
                        else intelligence.framework_suggest(p_tenant, p_key) end);
end $$;

revoke all on function intelligence.framework_suggest_lines(uuid,text) from public, anon, authenticated;
revoke all on function intelligence.fw_lines(uuid) from public, anon, authenticated;
notify pgrst, 'reload schema';

-- 3. (applied as 977c) share is measured against the biggest real product line, not the "One-off sales" bucket;
--    the bucket itself is capped at 2x so it does not squash every other dot.
do $$
declare d text := pg_get_functiondef('intelligence.framework_suggest_lines(uuid,text)'::regprocedure);
begin
  d := replace(d, 'from intelligence.fw_lines(p_tenant) l;', 'from intelligence.fw_lines(p_tenant) l where l.line <> ''One-off sales'';');
  d := replace(d, 'v := round(total / nullif(top, 0), 2);', 'v := round(least(total / nullif(top, 0), 2), 2);');
  d := replace(d, 'least(9, greatest(1, 1 + 6 * total / nullif(top, 0)', 'least(9, greatest(1, 1 + 6 * least(total / nullif(top, 0), 1)');
  execute d;
end $$;
revoke all on function intelligence.framework_suggest_lines(uuid,text) from public, anon, authenticated;
