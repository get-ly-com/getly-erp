-- 7450 Duplicate items.
--
-- The same product entered twice splits its stock and its sales history: one record shows 3 on hand and "slow", the other
-- shows 0 and "out of stock", so reorder, dead-stock and margin numbers are all wrong. This lists likely duplicate stock
-- item records side by side, with what each one holds. It is a REPORT ONLY: nothing is merged, renamed or changed.
--
-- How a pair is found (rules only, no AI), inside one company at a time:
--   same barcode    letters and digits only, upper case, 6 or more characters, not one repeated character       95
--   same SKU        letters and digits only, upper case, 3 or more characters, not one repeated character         90
--   same name       lower case, punctuation removed, "500 ml" -> "500ml", filler words dropped (the, and, new)     75
--   similar name    pg_trgm similarity 0.85 or more on those cleaned names, same first 2 letters             sim x 100 - 20
--   (inventory.items is already unique on (tenant, sku) and (tenant, barcode) as typed, so the barcode and SKU signals catch
--    the same code typed differently: case, spaces, dashes, "abc-777" vs "ABC777")
-- Each extra signal adds 5, max 99. A pair is listed at 60 or more; "likely" is 80 or more.
-- Lookalikes that are NOT paired:
--   * different sizes: the numbers in the two names must be identical ("Rice 5kg" vs "Rice 10kg", "Branch 1" vs "Branch 2")
--   * different variants: the colour / size words must be identical ("Shirt red L" vs "Shirt blue L", "Cup small" vs "Cup large")
--   * two records that both carry a barcode and the barcodes differ are different products, unless the SKU also matches
--   * a barcode, SKU or cleaned name shared by more than 10 items is a placeholder and is ignored (idea from 6860)
-- The similar-name pass only runs when the company has 5,000 items or fewer, so the job stays bounded.
--
-- For each side: quantity on hand, stock value, price, average cost, invoice lines in the last 12 months (count, quantity,
-- last sold) and bill lines in the last 12 months. "Split" = both records have stock or sales, so the history sits across two.
--
-- Reused, not duplicated:
--   * the matching approach of 6250 (dup-contacts) and 6860 (dup-customers): normalise keys, candidate pairs only by equal
--     keys or a blocked trigram pass, scored signals, conflict penalties, numbers-in-name guard, pg_trgm found in any schema.
--     Those helpers are not on this base branch and are customer/supplier specific, so the item versions live here (di7450_).
--   * analytics.data_quality (1653) already marks one item as "Same SKU / Same barcode as another item" in the data score.
--     It does not pair the records, does not match names, and does not show the split stock or sales. This is its follow-up.
--   * 7230 item-gaps (missing cost, barcode, tax code, unit, category) looks at one record at a time; no overlap.
--   * the invoice line reading of analytics.price_lines (5203): line_items jsonb with item_id, uuid and number checks.
--   * analytics.ceo_role for the access check (owner, admin, accountant).
-- Read only. A daily job (15:45 UTC) tells owners at most once a week when a likely duplicate exists.

create or replace function analytics.di7450_norm_name(p text)
returns text language sql immutable set search_path to '' as $$
  select btrim(regexp_replace(
           regexp_replace(
             regexp_replace(
               regexp_replace(replace(lower(coalesce(p, '')), '&', ' and '), '[^[:alnum:]]+', ' ', 'g'),
               '([0-9]) (ml|l|ltr|litre|liter|kg|g|gm|gram|grams|mg|oz|lb|lbs|cm|mm|m|pcs|pc|pack|x)\M', '\1\2', 'g'),
             '\m(the|and|new|item|product)\M', ' ', 'g'),
           '\s+', ' ', 'g'))
$$;

-- Barcode / SKU key: letters and digits only, upper case, long enough, not one repeated character
create or replace function analytics.di7450_code_key(p text, p_min int)
returns text language sql immutable set search_path to '' as $$
  select case when length(k) >= p_min and k !~ '^(.)\1*$' then k end
    from (select upper(regexp_replace(coalesce(p, ''), '[^0-9A-Za-z]', '', 'g')) k) x
$$;

-- The numbers inside a cleaned name, in order ("rice 5kg bag 2" -> "5,2")
create or replace function analytics.di7450_numbers(p_norm text)
returns text language sql immutable set search_path to '' as $$
  select coalesce(string_agg(m[1], ',' order by o), '')
    from regexp_matches(coalesce(p_norm, ''), '[0-9]+', 'g') with ordinality as t(m, o)
$$;

-- Colour and size words inside a cleaned name, sorted ("shirt red l" -> "l,red")
create or replace function analytics.di7450_variants(p_norm text)
returns text language sql immutable set search_path to '' as $$
  select coalesce(string_agg(distinct w, ',' order by w), '')
    from regexp_split_to_table(coalesce(p_norm, ''), ' ') w
   where w in ('red', 'blue', 'green', 'black', 'white', 'grey', 'gray', 'yellow', 'pink', 'purple', 'orange', 'brown', 'silver',
               'gold', 'navy', 'beige', 'xs', 's', 'm', 'l', 'xl', 'xxl', 'xxxl', 'small', 'medium', 'large', 'mini', 'jumbo',
               'single', 'double', 'left', 'right', 'men', 'women', 'kids', 'boys', 'girls')
$$;

-- Name similarity from pg_trgm when it is installed (wherever it lives), otherwise null (then only identical names match)
do $do$
declare v_schema text;
begin
  select n.nspname into v_schema from pg_extension e join pg_namespace n on n.oid = e.extnamespace where e.extname = 'pg_trgm';
  if v_schema is not null then
    execute format($f$create or replace function analytics.di7450_sim(a text, b text) returns numeric
      language sql immutable set search_path to '' as $b$ select %I.similarity(a, b)::numeric $b$$f$, v_schema);
  else
    execute $f$create or replace function analytics.di7450_sim(a text, b text) returns numeric
      language sql immutable set search_path to '' as $b$ select null::numeric $b$$f$;
  end if;
end $do$;

-- Every likely pair in one company. No role check: callers are di7450_dup_items and the daily job.
create or replace function analytics.di7450_pairs(p_tenant uuid)
returns table (a_id uuid, b_id uuid, reasons text[], score int, similarity numeric, barcode_conflict boolean)
language sql stable security definer set search_path to '' as $$
  with k0 as (
    select i.id, analytics.di7450_norm_name(i.name) norm,
           analytics.di7450_code_key(i.barcode, 6) bk, analytics.di7450_code_key(i.sku, 3) sk
      from inventory.items i where i.tenant_id = p_tenant),
  k as (  -- a value shared by more than 10 items is a placeholder, not a match
    select k0.id,
           case when count(*) over (partition by k0.norm) <= 10 then k0.norm else '' end norm,
           case when k0.bk is not null and count(*) over (partition by k0.bk) <= 10 then k0.bk end bk,
           case when k0.sk is not null and count(*) over (partition by k0.sk) <= 10 then k0.sk end sk,
           k0.bk raw_bk
      from k0),
  cand as (
    select a.id aid, b.id bid from k a join k b on a.bk = b.bk and a.id < b.id
    union select a.id, b.id from k a join k b on a.sk = b.sk and a.id < b.id
    union select a.id, b.id from k a join k b on a.norm = b.norm and a.norm <> '' and a.id < b.id
    union select a.id, b.id from k a join k b
            on left(a.norm, 2) = left(b.norm, 2) and a.id < b.id and length(a.norm) >= 4 and length(b.norm) >= 4
           and a.norm <> b.norm and abs(length(a.norm) - length(b.norm)) <= 6
         where (select count(*) from k) <= 5000 and analytics.di7450_sim(a.norm, b.norm) >= 0.85),
  sig as (
    select c.aid, c.bid,
           a.bk is not null and a.bk = b.bk bar_same,
           a.sk is not null and a.sk = b.sk sku_same,
           a.norm <> '' and a.norm = b.norm name_same,
           a.norm <> b.norm and coalesce(analytics.di7450_sim(a.norm, b.norm), 0) >= 0.85 name_alike,
           analytics.di7450_numbers(a.norm) = analytics.di7450_numbers(b.norm)
             and analytics.di7450_variants(a.norm) = analytics.di7450_variants(b.norm) same_shape,
           analytics.di7450_sim(a.norm, b.norm) sim,
           a.raw_bk is not null and b.raw_bk is not null and a.raw_bk <> b.raw_bk bar_diff
      from cand c join k a on a.id = c.aid join k b on b.id = c.bid),
  sc as (
    select s.*,
           array_remove(array[
             case when bar_same then 'barcode' end,
             case when sku_same then 'sku' end,
             case when name_same then 'name' when name_alike and same_shape then 'similar_name' end], null) rs,
           greatest(
             case when bar_same then 95 else 0 end,
             case when sku_same then 90 else 0 end,
             case when name_same then 75 else 0 end,
             case when name_alike and same_shape then round(100 * sim)::int - 20 else 0 end) base
      from sig s),
  fin as (
    select aid, bid, rs, sim, bar_diff, least(99, base + 5 * (cardinality(rs) - 1))::int score
      from sc
     where cardinality(rs) > 0
       and not (bar_diff and not sku_same))   -- two different barcodes = two products, unless the SKU also matches
  select aid, bid, rs, score, round(sim, 2), bar_diff from fin where score >= 60
$$;

-- Both sides of every pair, with stock and 12 months of sales and purchases. No role check.
create or replace function analytics.di7450_build(p_tenant uuid, p_limit int default 50)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare v_out jsonb; v_lim int := greatest(1, least(coalesce(p_limit, 50), 200));
begin
  with pr as materialized (select * from analytics.di7450_pairs(p_tenant)),
  ids as (select a_id id from pr union select b_id from pr),
  sold as (
    select (x->>'item_id')::uuid id, count(*)::int n, sum(coalesce((x->>'quantity')::numeric, 1)) qty,
           max(coalesce(i.invoice_date, i.created_at::date)) last_on
      from accounting.invoices i
      cross join lateral jsonb_array_elements(case when jsonb_typeof(i.line_items) = 'array' then i.line_items else '[]'::jsonb end) x
     where i.tenant_id = p_tenant and i.status in ('sent', 'partial', 'paid')
       and coalesce(i.invoice_date, i.created_at::date) between current_date - 365 and current_date
       and x->>'item_id' ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
       and coalesce(x->>'quantity', '1') ~ '^[0-9]+(\.[0-9]+)?$'
       and (x->>'item_id')::uuid in (select id from ids)
     group by 1),
  bought as (
    select (x->>'item_id')::uuid id, count(*)::int n, max(b.bill_date) last_on
      from accounting.bills b
      cross join lateral jsonb_array_elements(case when jsonb_typeof(b.line_items) = 'array' then b.line_items else '[]'::jsonb end) x
     where b.tenant_id = p_tenant and b.status in ('open', 'partial', 'paid') and b.bill_date between current_date - 365 and current_date
       and x->>'item_id' ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
       and (x->>'item_id')::uuid in (select id from ids)
     group by 1),
  side as (
    select it.id,
           jsonb_build_object('id', it.id, 'name', it.name, 'sku', nullif(btrim(it.sku), ''), 'barcode', nullif(btrim(it.barcode), ''),
             'unit', nullif(btrim(it.unit), ''), 'on_hand', coalesce(it.quantity, 0), 'stock_value', round(coalesce(it.stock_value, 0), 2),
             'price', it.price, 'avg_cost', round(it.avg_cost, 4), 'created_at', it.created_at::date,
             'sales_lines', coalesce(s.n, 0), 'sold_qty', coalesce(s.qty, 0), 'last_sold', s.last_on,
             'purchase_lines', coalesce(bo.n, 0), 'last_bought', bo.last_on) j,
           (coalesce(it.quantity, 0) <> 0 or coalesce(s.n, 0) > 0 or coalesce(bo.n, 0) > 0) used,
           coalesce(it.stock_value, 0) val, coalesce(it.quantity, 0) qty, it.price, nullif(btrim(it.unit), '') unit
      from inventory.items it
      left join sold s on s.id = it.id left join bought bo on bo.id = it.id
     where it.tenant_id = p_tenant and it.id in (select id from ids)),
  full_ as (
    select p.*, sa.j aj, sb.j bj, (sa.used and sb.used) split, sa.qty + sb.qty qty, sa.val + sb.val val,
           (sa.price is not null and sb.price is not null and sa.price <> sb.price) price_diff,
           (sa.unit is not null and sb.unit is not null and lower(sa.unit) <> lower(sb.unit)) unit_diff
      from pr p join side sa on sa.id = p.a_id join side sb on sb.id = p.b_id),
  ranked as (select f.*, row_number() over (order by f.score desc, f.split desc, f.val desc, f.a_id, f.b_id) rn from full_ f)
  select jsonb_build_object(
    'currency', coalesce(accounting.base_currency(p_tenant), 'USD'), 'as_of', current_date,
    'items', (select count(*) from inventory.items where tenant_id = p_tenant),
    'pairs', (select count(*) from ranked),
    'likely', (select count(*) from ranked where score >= 80),
    'split', (select count(*) from ranked where split),
    'split_stock_value', round(coalesce((select sum(val) from ranked where split), 0), 2),
    'search', case when analytics.di7450_sim('a', 'a') is null then 'exact names only (pg_trgm is not installed)'
                   when (select count(*) from inventory.items where tenant_id = p_tenant) > 5000 then 'exact names only (over 5,000 items)'
                   else 'exact and similar names' end,
    'rows', coalesce((select jsonb_agg(jsonb_build_object(
        'a', aj, 'b', bj, 'reasons', to_jsonb(reasons), 'score', score,
        'confidence', case when score >= 80 then 'high' else 'medium' end,
        'name_similarity', similarity, 'different_barcodes', barcode_conflict,
        'price_differs', price_diff, 'unit_differs', unit_diff,
        'split', split, 'combined_on_hand', qty, 'combined_stock_value', round(val, 2)) order by rn)
      from ranked where rn <= v_lim), '[]'::jsonb))
    into v_out;
  return v_out;
end $$;

-- What the card calls
create or replace function analytics.di7450_dup_items(p_tenant uuid, p_limit int default 50)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
begin
  perform analytics.ceo_role(p_tenant);
  return analytics.di7450_build(p_tenant, p_limit);
end $$;

-- Daily: tell each owner, at most once a week, when a likely duplicate item (score 80 or more) exists.
create or replace function analytics.di7450_notify_all()
returns int language plpgsql volatile security definer set search_path to '' as $$
declare t record; g jsonb; v_top jsonb; n int := 0; v_key text := to_char(current_date, 'IYYY-IW');
begin
  for t in
    select distinct o.tenant_id from public.tenant_members o
     where o.role = 'owner' and exists (select 1 from inventory.items i where i.tenant_id = o.tenant_id)
  loop
    begin
      g := analytics.di7450_build(t.tenant_id, 1);
      if (g->>'likely')::int > 0 then
        v_top := g->'rows'->0;
        insert into crm.notifications (tenant_id, user_id, title, body, link, dedupe_key, category)
        select t.tenant_id, o.user_id, 'Possible duplicate stock items',
               format('%s likely duplicate item pair%s, %s with stock or sales on both records. Most likely: %s and %s (%s).',
                 g->>'likely', case when g->>'likely' = '1' then '' else 's' end, g->>'split',
                 v_top->'a'->>'name', v_top->'b'->>'name',
                 replace(replace(replace(replace(replace(v_top->>'reasons', '"', ''), '[', ''), ']', ''), '_', ' '), ',', ', ')),
               '/dashboard/inventory#duplicate-items', 'dupitems:' || v_key, 'insights'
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

revoke all on function analytics.di7450_norm_name(text), analytics.di7450_code_key(text, int), analytics.di7450_numbers(text),
  analytics.di7450_variants(text), analytics.di7450_sim(text, text), analytics.di7450_pairs(uuid),
  analytics.di7450_build(uuid, int), analytics.di7450_notify_all() from public, anon, authenticated;
revoke all on function analytics.di7450_dup_items(uuid, int) from public, anon;
grant execute on function analytics.di7450_dup_items(uuid, int) to authenticated;

select cron.schedule('dup-items-daily', '45 15 * * *', 'select analytics.di7450_notify_all()')
 where not exists (select 1 from cron.job where jobname = 'dup-items-daily');
