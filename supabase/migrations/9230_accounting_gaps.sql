-- 9230 Accounting gaps: sub-accounts, sales accounts, split bank rules, reconciliation reports, ageing bill by bill.
--
-- 1. Sub-accounts: accounts.parent_id. A sub-account has its parent's type, at most five levels deep, no loops.
--    Nothing posts differently; reports add sub-accounts up under their parent. Sub-accounts of 5000 and 5100 count as
--    cost of sales in gross profit, as 5000 and 5100 do.
-- 2. Sales accounts: which income account an invoice line goes to, by product category, for lines with no product, and
--    for discount lines (below zero). Anything not set goes to 4000, as before.
--    Each invoice keeps the accounts it was first posted with (invoice_sales_accounts). Invoices posted before a company
--    set this up stay on 4000. Without that, taking a payment would re-post an old invoice, maybe into locked months.
--    Credit notes, credits on account for an invoice, revenue schedules and prepaid wash cards follow the invoice's own
--    split. Revenue contracts, project retention and credits with no invoice still use 4000: total sales is right, the
--    split between income accounts is not kept for those.
-- 3. Split bank rules: bank_rules.splits. Fixed amounts and percentages go to the listed accounts, and whatever is left
--    goes to the rule's main account, so an entry always balances. A line too small for its fixed amounts is skipped.
--    The bank posting agent (planning.bank_post_candidates) shows and posts the same splits.
-- 4. Reconciliation reports: any finished reconciliation can be opened again as it stood that day.
-- 5. Ageing detail: each unpaid invoice or bill behind the aged totals.
--
-- Existing functions are changed by small checked edits (pg_temp.patch) so later versions of them are not overwritten.
-- Rollback: supabase/rollback/9230_accounting_gaps_down.sql

set local lock_timeout = '5s';

do $$ begin
  if not exists (select 1 from information_schema.columns where table_schema = 'inventory' and table_name = 'categories' and column_name = 'parent_id') then
    raise exception 'Apply 8962 first: product categories need parent_id';
  end if;
end $$;

create or replace function pg_temp.patch(p_fn regprocedure, p_find text, p_new text) returns void language plpgsql as $$
declare d text := replace(pg_get_functiondef(p_fn), chr(13), ''); f text := replace(p_find, chr(13), '');
  r text := replace(p_new, chr(13), ''); n int;
begin
  if position(r in d) > 0 then return; end if;
  n := (length(d) - length(replace(d, f, ''))) / length(f);
  if n <> 1 then raise exception '%: expected the text once, found it % times: %', p_fn, n, left(f, 80); end if;
  execute replace(d, f, r);
end $$;

-- 1. Sub-accounts -----------------------------------------------------------------------------------------------------

alter table accounting.accounts add column if not exists parent_id uuid references accounting.accounts(id) on delete set null;
create index if not exists accounts_parent_idx on accounting.accounts (parent_id) where parent_id is not null;

create or replace function accounting.check_account_parent() returns trigger
language plpgsql security definer set search_path to '' as $$
declare v_parent accounting.accounts; v_up uuid; v_above int := 0; v_below int;
begin
  if new.parent_id is null then return new; end if;
  select * into v_parent from accounting.accounts where id = new.parent_id;
  if not found or v_parent.tenant_id <> new.tenant_id then raise exception 'Parent account not found'; end if;
  if v_parent.type <> new.type then raise exception 'A sub-account must be the same type as its parent'; end if;
  v_up := new.parent_id;
  while v_up is not null loop
    if v_up = new.id then raise exception 'An account cannot sit under itself or one of its own sub-accounts'; end if;
    v_above := v_above + 1;
    if v_above > 4 then raise exception 'Accounts can be at most five levels deep'; end if;
    select parent_id into v_up from accounting.accounts where id = v_up;
  end loop;
  with recursive down as (
    select id, 0 as depth from accounting.accounts where id = new.id
    union all
    select a.id, d.depth + 1 from accounting.accounts a join down d on a.parent_id = d.id where d.depth < 5
  ) select coalesce(max(depth), 0) into v_below from down;
  if v_above + v_below > 4 then raise exception 'Accounts can be at most five levels deep'; end if;
  return new;
end $$;

drop trigger if exists check_account_parent on accounting.accounts;
create trigger check_account_parent before insert or update of parent_id, type on accounting.accounts
  for each row execute function accounting.check_account_parent();

create or replace function accounting.set_account_parent(p_tenant uuid, p_account uuid, p_parent uuid) returns void
language plpgsql security definer set search_path to '' as $$
begin
  perform accounting.require_member(p_tenant);
  -- Two people moving accounts at once could otherwise make a loop between them
  perform pg_advisory_xact_lock(hashtextextended(p_tenant::text, 9100));
  update accounting.accounts set parent_id = p_parent where id = p_account and tenant_id = p_tenant;
  if not found then raise exception 'Account not found'; end if;
end $$;

-- Every account with its own balance and its balance including sub-accounts. Positive means the account's normal side.
create or replace function accounting.account_tree(p_tenant uuid, p_as_of date default current_date)
returns table (id uuid, parent_id uuid, own_balance numeric, total_balance numeric)
language sql stable set search_path to '' as $$
  with recursive own as (
    select a.id, a.parent_id,
      case when a.type in ('asset', 'expense') then t.debit - t.credit else t.credit - t.debit end as balance
    from accounting.accounts a
    join accounting.trial_balance(p_tenant, coalesce(p_as_of, current_date)) t on t.account_id = a.id
    where a.tenant_id = p_tenant
  ), up as (
    select o.id as root, o.id, o.balance, 0 as depth from own o
    union all
    select u.root, o.id, o.balance, u.depth + 1 from up u join own o on o.parent_id = u.id where u.depth < 5
  )
  select o.id, o.parent_id, o.balance, (select sum(u.balance) from up u where u.root = o.id) from own o;
$$;

-- 5000, 5100 and every account under them
create or replace function accounting.cost_of_sales_codes(p_tenant uuid) returns text[]
language sql stable set search_path to '' as $$
  with recursive down as (
    select a.id, a.code, 0 as depth from accounting.accounts a where a.tenant_id = p_tenant and a.code in ('5000', '5100')
    union all
    select a.id, a.code, d.depth + 1 from down d join accounting.accounts a on a.parent_id = d.id and a.tenant_id = p_tenant where d.depth < 5
  ) select coalesce(array_agg(distinct code), '{}') from down;
$$;

select pg_temp.patch(f.fn::regprocedure, $f$code IN ('5000', '5100')$f$,
  $n$code = ANY ((SELECT accounting.cost_of_sales_codes(p_tenant))::text[])$n$)
from (values ('accounting.profit_and_loss(uuid,date,date)'), ('accounting.profit_and_loss_cash(uuid,date,date)'),
  ('accounting.book_profit_and_loss(uuid,uuid,date,date)'), ('accounting.pl_compare(uuid,date,date,text[])')) f(fn);

-- 2. Sales accounts ---------------------------------------------------------------------------------------------------

create table if not exists accounting.sales_accounts (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  kind text not null check (kind in ('category', 'no_product', 'discount')),
  category_id uuid references inventory.categories(id) on delete cascade,
  account_id uuid not null references accounting.accounts(id) on delete cascade,
  created_at timestamptz not null default now(),
  check ((kind = 'category') = (category_id is not null))
);
create unique index if not exists sales_accounts_one on accounting.sales_accounts
  (tenant_id, kind, coalesce(category_id, '00000000-0000-0000-0000-000000000000'::uuid));
create index if not exists sales_accounts_account_idx on accounting.sales_accounts (account_id);
create index if not exists sales_accounts_category_idx on accounting.sales_accounts (category_id);

-- What each invoice was first posted with: {"<item id>" | "no_product": account, "discount": account or null}
create table if not exists accounting.invoice_sales_accounts (
  invoice_id uuid primary key references accounting.invoices(id) on delete cascade,
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  accounts jsonb not null default '{}'
);
create index if not exists invoice_sales_accounts_tenant_idx on accounting.invoice_sales_accounts (tenant_id);

alter table accounting.sales_accounts enable row level security;
alter table accounting.invoice_sales_accounts enable row level security;
revoke all on accounting.sales_accounts, accounting.invoice_sales_accounts from public, anon, authenticated;
grant select on accounting.sales_accounts to authenticated;
drop policy if exists tenant_rows on accounting.sales_accounts;
create policy tenant_rows on accounting.sales_accounts for select to authenticated using (tenant_id in (
  select m.tenant_id from public.tenant_members m where m.user_id = (select auth.uid()) and access.signin_ok(m.tenant_id)));
drop policy if exists access_view on accounting.sales_accounts;
create policy access_view on accounting.sales_accounts as restrictive for select to authenticated
  using (tenant_id in (select access.readable_tenants('accounting.view')));
drop trigger if exists audit_row on accounting.sales_accounts;
create trigger audit_row after insert or update or delete on accounting.sales_accounts
  for each row execute function accounting.audit_row();

-- Replaces the whole list. p_rows: [{"kind", "category_id", "account_id"}]
create or replace function accounting.save_sales_accounts(p_tenant uuid, p_rows jsonb) returns void
language plpgsql security definer set search_path to '' as $$
declare v_off text;
begin
  perform accounting.require_manager(p_tenant);
  if jsonb_typeof(p_rows) is distinct from 'array' then raise exception 'Send a list of accounts'; end if;
  if jsonb_array_length(p_rows) > 2000 then raise exception 'That is too many rows'; end if;
  perform pg_advisory_xact_lock(hashtextextended(p_tenant::text, 9231));
  select min(a.code || ' ' || a.name) into v_off from jsonb_array_elements(p_rows) r
    join accounting.accounts a on a.id = nullif(r->>'account_id', '')::uuid and a.tenant_id = p_tenant and not a.is_active;
  if v_off is not null then raise exception '% is switched off. Choose another account for it.', v_off; end if;
  if exists (select 1 from jsonb_array_elements(p_rows) r
      left join accounting.accounts a on a.id = nullif(r->>'account_id', '')::uuid and a.tenant_id = p_tenant
        and a.type = 'revenue' and a.is_active
      where a.id is null) then
    raise exception 'Choose an active income account for each row';
  end if;
  if exists (select 1 from jsonb_array_elements(p_rows) r
      left join inventory.categories c on c.id = nullif(r->>'category_id', '')::uuid and c.tenant_id = p_tenant
      where r->>'kind' = 'category' and c.id is null) then
    raise exception 'Product category not found';
  end if;
  if exists (select 1 from jsonb_array_elements(p_rows) r group by r->>'kind', nullif(r->>'category_id', '') having count(*) > 1) then
    raise exception 'Each category can only be listed once';
  end if;
  delete from accounting.sales_accounts where tenant_id = p_tenant;
  insert into accounting.sales_accounts (tenant_id, kind, category_id, account_id)
    select p_tenant, r->>'kind', nullif(r->>'category_id', '')::uuid, (r->>'account_id')::uuid
    from jsonb_array_elements(p_rows) r;
end $$;

-- The account set for one kind of line now. A product uses its category, or the nearest category above it that is set.
-- An account that has been switched off counts as not set.
create or replace function accounting.sales_account_for(p_tenant uuid, p_key text) returns uuid
language plpgsql stable security definer set search_path to '' as $$
declare v uuid;
begin
  if p_key in ('no_product', 'discount') then
    select s.account_id into v from accounting.sales_accounts s
      join accounting.accounts a on a.id = s.account_id and a.is_active
      where s.tenant_id = p_tenant and s.kind = p_key;
  else
    with recursive up as (
      select c.id, c.parent_id, 0 as depth from inventory.items i
        join inventory.categories c on c.id = i.category_id and c.tenant_id = p_tenant
        where i.id::text = p_key and i.tenant_id = p_tenant
      union all
      select c.id, c.parent_id, u.depth + 1 from up u
        join inventory.categories c on c.id = u.parent_id and c.tenant_id = p_tenant where u.depth < 20
    )
    select s.account_id into v from up u
      join accounting.sales_accounts s on s.tenant_id = p_tenant and s.kind = 'category' and s.category_id = u.id
      join accounting.accounts a on a.id = s.account_id and a.is_active
      order by u.depth limit 1;
  end if;
  if v is null and p_key <> 'discount' then v := accounting.account_by_code(p_tenant, '4000'); end if;
  return v;
end $$;

-- Shares an amount between accounts by weight, to the cent; the biggest share takes the rounding.
-- p_side is where a positive share goes; a negative share goes on the other side.
create or replace function accounting.share_lines(p_weights jsonb, p_amount numeric, p_side text, p_center uuid) returns jsonb
language sql immutable set search_path to '' as $$
  with w as (
    select k as account_id, v::numeric as weight from jsonb_each_text(p_weights) x(k, v) where v::numeric <> 0
  ), s as (
    select account_id, weight, round(p_amount * weight / (select sum(weight) from w), 2) as amount,
      row_number() over (order by weight desc, account_id) as n
    from w
  ), f as (
    select account_id, n, amount + case when n = 1 then p_amount - (select sum(amount) from s) else 0 end as amount from s
  )
  select coalesce(jsonb_agg(jsonb_build_object('account_id', account_id,
      case when (amount > 0) = (p_side = 'credit') then 'credit' else 'debit' end, abs(amount),
      'cost_center_id', p_center) order by n), '[]'::jsonb)
  from f where amount <> 0;
$$;

-- The sales side of an invoice's entry
create or replace function accounting.invoice_sales_lines(p_invoice accounting.invoices, p_net numeric) returns jsonb
language plpgsql security definer set search_path to '' as $$
declare v_plain jsonb; v_kept jsonb; v_map jsonb; v_weights jsonb := '{}'; v_total numeric := 0; l record; v_key text; v_acc text;
begin
  v_plain := jsonb_build_array(jsonb_build_object('account_id', accounting.account_by_code(p_invoice.tenant_id, '4000'),
    'credit', p_net, 'cost_center_id', p_invoice.cost_center_id));
  select accounts into v_kept from accounting.invoice_sales_accounts where invoice_id = p_invoice.id;
  if v_kept is null then
    if not exists (select 1 from accounting.sales_accounts where tenant_id = p_invoice.tenant_id) then return v_plain; end if;
    -- Posted before this was set up
    if exists (select 1 from accounting.journal_entries where tenant_id = p_invoice.tenant_id
        and source_type = 'invoice' and source_id = p_invoice.id) then return v_plain; end if;
  end if;

  v_map := coalesce(v_kept, '{}');
  if not v_map ? 'discount' then
    v_map := v_map || jsonb_build_object('discount', accounting.sales_account_for(p_invoice.tenant_id, 'discount'));
  end if;
  for l in select coalesce(nullif(x->>'item_id', ''), 'no_product') as item,
      round((x->>'quantity')::numeric * (x->>'unit_price')::numeric, 2) as amount
    from jsonb_array_elements(p_invoice.line_items) x loop
    continue when l.amount = 0;
    v_key := case when l.amount < 0 and v_map->>'discount' is not null then 'discount' else l.item end;
    if not v_map ? v_key then
      v_map := v_map || jsonb_build_object(v_key, accounting.sales_account_for(p_invoice.tenant_id, v_key));
    end if;
    v_acc := v_map->>v_key;
    v_weights := v_weights || jsonb_build_object(v_acc, coalesce((v_weights->>v_acc)::numeric, 0) + l.amount);
    v_total := v_total + l.amount;
  end loop;

  if v_map is distinct from v_kept then
    insert into accounting.invoice_sales_accounts (invoice_id, tenant_id, accounts) values (p_invoice.id, p_invoice.tenant_id, v_map)
      on conflict (invoice_id) do update set accounts = excluded.accounts;
  end if;
  if v_total <= 0 or p_net <= 0 then return v_plain; end if;
  return accounting.share_lines(v_weights, p_net, 'credit', p_invoice.cost_center_id);
end $$;

-- Part of an invoice's sales, shared the way its own entry was: for credits and for putting sales off to later
create or replace function accounting.invoice_share_lines(p_tenant uuid, p_invoice uuid, p_amount numeric, p_side text, p_center uuid) returns jsonb
language plpgsql stable security definer set search_path to '' as $$
declare v_weights jsonb; v_total numeric;
begin
  if exists (select 1 from accounting.invoice_sales_accounts where invoice_id = p_invoice and tenant_id = p_tenant) then
    select jsonb_object_agg(x.account_id, x.amount), sum(x.amount) into v_weights, v_total from (
      select l.account_id, sum(l.credit - l.debit) as amount
      from accounting.journal_entries e
      join accounting.journal_lines l on l.entry_id = e.id
      join accounting.accounts a on a.id = l.account_id and a.type = 'revenue'
      where e.tenant_id = p_tenant and e.source_type = 'invoice' and e.source_id = p_invoice and e.reversal_of is null
        and not exists (select 1 from accounting.journal_entries r where r.reversal_of = e.id)
      group by l.account_id) x;
  end if;
  if coalesce(v_total, 0) <= 0 then
    return jsonb_build_array(jsonb_build_object('account_id', accounting.account_by_code(p_tenant, '4000'),
      p_side, p_amount, 'cost_center_id', p_center));
  end if;
  return accounting.share_lines(v_weights, p_amount, p_side, p_center);
end $$;

-- Sales put off to later (a revenue schedule or prepaid card, p_source) coming back as income. Shared by what is still
-- held back from each account, so the last part clears every account exactly, even if the invoice was edited since.
create or replace function accounting.deferred_share_lines(p_tenant uuid, p_source uuid, p_amount numeric, p_center uuid) returns jsonb
language plpgsql stable security definer set search_path to '' as $$
declare v_weights jsonb; v_total numeric;
begin
  select jsonb_object_agg(x.account_id, x.amount), sum(x.amount) into v_weights, v_total from (
    select l.account_id, sum(l.debit - l.credit) as amount
    from accounting.journal_entries e
    join accounting.journal_lines l on l.entry_id = e.id
    join accounting.accounts a on a.id = l.account_id and a.type = 'revenue'
    where e.tenant_id = p_tenant and e.source_type in ('revenue', 'prepayment_release') and e.source_id = p_source
    group by l.account_id) x;
  if coalesce(v_total, 0) <= 0 then
    return jsonb_build_array(jsonb_build_object('account_id', accounting.account_by_code(p_tenant, '4000'),
      'credit', p_amount, 'cost_center_id', p_center));
  end if;
  return accounting.share_lines(v_weights, p_amount, 'credit', p_center);
end $$;

select pg_temp.patch('accounting.post_invoice()',
$f$'debit', NEW.base_amount),
      jsonb_build_object(
        'account_id', accounting.account_by_code(NEW.tenant_id, '4000'), 'credit', NEW.base_amount - tax_base,
        'cost_center_id', NEW.cost_center_id
      )
    );$f$,
$n$'debit', NEW.base_amount)
    ) || accounting.invoice_sales_lines(NEW, NEW.base_amount - tax_base);$n$);

select pg_temp.patch('accounting.issue_credit(uuid, accounting.invoices, date, numeric, text, uuid, numeric)',
$f$entry_lines := entry_lines || jsonb_build_object(
      'account_id', accounting.account_by_code(p_tenant, '4000'), 'debit', gross - tax_base,
      'cost_center_id', p_invoice.cost_center_id
    );$f$,
$n$entry_lines := entry_lines || accounting.invoice_share_lines(p_tenant, p_invoice.id, gross - tax_base, 'debit', p_invoice.cost_center_id);$n$);

select pg_temp.patch('accounting.create_revenue_schedule(uuid, uuid, date, integer)',
$f$jsonb_build_array(
      jsonb_build_object(
        'account_id', accounting.account_by_code(p_tenant, '4000'), 'debit', total,
        'cost_center_id', invoice.cost_center_id
      ),$f$,
$n$accounting.invoice_share_lines(p_tenant, p_invoice, total, 'debit', invoice.cost_center_id) || jsonb_build_array($n$);

select pg_temp.patch('accounting.recognize_amount(accounting.revenue_schedules, date, numeric, date, text)',
$f$'debit', p_amount),
      jsonb_build_object(
        'account_id', accounting.account_by_code(p_schedule.tenant_id, '4000'), 'credit', p_amount,
        'cost_center_id', center
      )
    )$f$,
$n$'debit', p_amount)
    ) || accounting.deferred_share_lines(p_schedule.tenant_id, p_schedule.id, p_amount, center)$n$);

select pg_temp.patch('accounting.ar_credit_note(uuid, jsonb)',
$f$entry_lines || jsonb_build_object('account_id', accounting.account_by_code(p_tenant, '4000'), 'debit', amt - tax,
      'cost_center_id', inv.cost_center_id);$f$,
$n$entry_lines || accounting.invoice_share_lines(p_tenant, inv.id, amt - tax, 'debit', inv.cost_center_id);$n$);

select pg_temp.patch('commerce.cw_move_revenue(uuid, uuid, numeric, boolean, text)',
$f$jsonb_build_array(jsonb_build_object('account_id', CASE WHEN p_to_deferred THEN sales ELSE def END, 'debit', round(p_amount, 2)),
      jsonb_build_object('account_id', CASE WHEN p_to_deferred THEN def ELSE sales END, 'credit', round(p_amount, 2))));$f$,
$n$CASE WHEN p_to_deferred
      THEN accounting.invoice_share_lines(p_tenant, (SELECT c.invoice_id FROM commerce.cw_cards c WHERE c.id = p_card AND c.tenant_id = p_tenant), round(p_amount, 2), 'debit', NULL)
        || jsonb_build_array(jsonb_build_object('account_id', def, 'credit', round(p_amount, 2)))
      ELSE jsonb_build_array(jsonb_build_object('account_id', def, 'debit', round(p_amount, 2)))
        || accounting.deferred_share_lines(p_tenant, p_card, round(p_amount, 2), NULL) END);$n$);

-- Cash basis shares each invoice by what has been paid. With several income accounts the shares can miss the total by a
-- cent, so the biggest line takes the difference. Invoices with one income line are not changed.
select pg_temp.patch('accounting.profit_and_loss_cash(uuid,date,date)',
$f$      round(CASE WHEN a.type = 'revenue' THEN l.credit - l.debit ELSE l.debit - l.credit END * sh.share, 2) AS amount$f$,
$n$      CASE WHEN a.type = 'revenue' THEN round((l.credit - l.debit) * sh.share, 2)
        + CASE WHEN row_number() OVER (PARTITION BY e.id, a.type ORDER BY l.credit - l.debit DESC, l.id) = 1
            THEN round(sum(l.credit - l.debit) OVER (PARTITION BY e.id, a.type) * sh.share, 2)
              - sum(round((l.credit - l.debit) * sh.share, 2)) OVER (PARTITION BY e.id, a.type) ELSE 0 END
      ELSE round((l.debit - l.credit) * sh.share, 2) END AS amount$n$);

-- 3. Split bank rules -------------------------------------------------------------------------------------------------

alter table accounting.bank_rules add column if not exists splits jsonb not null default '[]'
  check (jsonb_typeof(splits) = 'array');

-- p_rule: what save_bank_rule takes, plus splits: [{"account_id", "kind": "percent" | "amount", "value"}]
create or replace function accounting.save_split_bank_rule(p_tenant uuid, p_rule jsonb) returns uuid
language plpgsql security definer set search_path to '' as $$
declare v_id uuid; v_splits jsonb := coalesce(nullif(p_rule->'splits', 'null'::jsonb), '[]'); v_clean jsonb := '[]'; s jsonb;
  v_value numeric; v_percent numeric := 0; v_account uuid;
begin
  v_id := accounting.save_bank_rule(p_tenant, nullif(p_rule->>'id', '')::uuid, p_rule->>'name', p_rule->>'match_text',
    p_rule->>'direction', nullif(p_rule->>'min_amount', '')::numeric, nullif(p_rule->>'max_amount', '')::numeric,
    nullif(p_rule->>'bank_account_id', '')::uuid, nullif(p_rule->>'account_id', '')::uuid, p_rule->>'memo',
    nullif(p_rule->>'position', '')::int, (p_rule->>'is_active')::boolean);
  if jsonb_typeof(v_splits) <> 'array' or jsonb_array_length(v_splits) > 20 then raise exception 'A rule can have at most 20 splits'; end if;
  for s in select x from jsonb_array_elements(v_splits) x loop
    v_account := nullif(s->>'account_id', '')::uuid;
    v_value := round(nullif(s->>'value', '')::numeric, 2);
    if coalesce(s->>'kind', '') not in ('percent', 'amount') then raise exception 'Choose percent or amount for each split'; end if;
    if v_value is null or not v_value > 0 or v_value >= 1e12 then raise exception 'Each split needs a number above zero'; end if;
    if not exists (select 1 from accounting.accounts where id = v_account and tenant_id = p_tenant and is_active
        and id is distinct from nullif(p_rule->>'bank_account_id', '')::uuid and code not in ('1200', '2000')) then
      raise exception 'Choose another account for each split. Customer and vendor money should be matched to its payment.';
    end if;
    if s->>'kind' = 'percent' then v_percent := v_percent + v_value; end if;
    v_clean := v_clean || jsonb_build_object('account_id', v_account, 'kind', s->>'kind', 'value', v_value);
  end loop;
  if v_percent > 100 then raise exception 'The percentages add up to more than 100'; end if;
  update accounting.bank_rules set splits = v_clean where id = v_id and tenant_id = p_tenant;
  return v_id;
end $$;

-- What each split of a rule takes from a line: [{"account_id", "amount"}]. Null when they come to more than the line.
create or replace function accounting.split_amounts(p_total numeric, p_splits jsonb) returns jsonb
language plpgsql immutable set search_path to '' as $$
declare s jsonb; v_left numeric := p_total; v_part numeric; v_out jsonb := '[]';
begin
  for s in select x from jsonb_array_elements(p_splits) x loop
    v_part := case when s->>'kind' = 'percent' then round(p_total * (s->>'value')::numeric / 100, 2) else (s->>'value')::numeric end;
    -- Percentages that make 100 can round to a cent over
    if v_part > v_left and s->>'kind' = 'percent' and v_part - v_left <= 0.2 then v_part := v_left; end if;
    if v_part > v_left then return null; end if;
    continue when v_part = 0;
    v_left := v_left - v_part;
    v_out := v_out || jsonb_build_object('account_id', s->>'account_id', 'amount', v_part);
  end loop;
  return v_out;
end $$;

-- Posts a statement line the way its rule says. Called by apply_bank_rules and the bank posting agent's approval, which
-- have checked the person.
create or replace function accounting.post_bank_line_by_rule(p_tenant uuid, p_line uuid, p_rule uuid, p_memo text) returns uuid
language plpgsql security definer set search_path to '' as $$
declare r accounting.bank_rules; bank accounting.bank_lines; s jsonb; v_parts jsonb; v_left numeric;
  v_side text; v_lines jsonb; v_entry uuid; v_matched uuid;
begin
  select * into r from accounting.bank_rules where id = p_rule and tenant_id = p_tenant;
  if not found then raise exception 'Rule not found'; end if;
  if jsonb_array_length(r.splits) = 0 then return accounting.post_bank_line(p_tenant, p_line, r.account_id, p_memo); end if;
  perform accounting.require_member(p_tenant);

  select * into bank from accounting.bank_lines where id = p_line and tenant_id = p_tenant for update;
  if not found then raise exception 'Not found'; end if;
  if bank.status <> 'unmatched' then raise exception 'This line has already been dealt with'; end if;
  if exists (select 1 from (select r.account_id::text as id union all select x->>'account_id' from jsonb_array_elements(r.splits) x) used
      left join accounting.accounts a on a.id::text = used.id and a.tenant_id = p_tenant and a.is_active
        and a.id <> bank.account_id and a.code not in ('1200', '2000')
      where a.id is null) then
    raise exception 'One of this rule''s accounts can no longer be used';
  end if;

  v_left := abs(bank.amount);
  v_parts := accounting.split_amounts(v_left, r.splits);
  if v_parts is null then raise exception 'The splits come to more than this line'; end if;
  v_side := case when bank.amount < 0 then 'debit' else 'credit' end;
  v_lines := jsonb_build_array(jsonb_build_object('account_id', bank.account_id,
    'debit', greatest(bank.amount, 0), 'credit', greatest(-bank.amount, 0)));
  for s in select x from jsonb_array_elements(v_parts) x loop
    v_left := v_left - (s->>'amount')::numeric;
    v_lines := v_lines || jsonb_build_object('account_id', s->>'account_id', v_side, (s->>'amount')::numeric);
  end loop;
  if v_left > 0 then v_lines := v_lines || jsonb_build_object('account_id', r.account_id, v_side, v_left); end if;

  v_entry := accounting.insert_entry(p_tenant, bank.line_date, coalesce(nullif(trim(p_memo), ''), bank.description), 'bank', p_line, null, v_lines);
  select id into v_matched from accounting.journal_lines where entry_id = v_entry and account_id = bank.account_id;
  update accounting.bank_lines set status = 'matched', journal_line_id = v_matched where id = p_line;
  return v_entry;
end $$;

select pg_temp.patch('accounting.apply_bank_rules(uuid, uuid, uuid[])',
  'PERFORM accounting.post_bank_line(p_tenant, hit.line_id, hit.account_id, hit.memo);',
  'PERFORM accounting.post_bank_line_by_rule(p_tenant, hit.line_id, hit.rule_id, hit.memo);');
select pg_temp.patch('accounting.bank_rule_matches(uuid, uuid)',
  $f$a.code || ' ' || a.name, coalesce($f$,
  $n$a.code || ' ' || a.name || CASE WHEN jsonb_array_length(r.splits) > 0 THEN ' + ' || jsonb_array_length(r.splits) || ' more' ELSE '' END, coalesce($n$);

-- The bank posting agent: a rule's splits show in the proposal, a line they don't fit is left for a person, and approving
-- posts the split. If the splits changed after the proposal was made, that line is skipped.
select pg_temp.patch('planning.bank_post_candidates(uuid)',
$f$r.name as rule_name, r.account_id as rule_account,$f$,
$n$r.name as rule_name, coalesce(r.splits, '[]'::jsonb) as splits, r.account_id as rule_account,$n$);
select pg_temp.patch('planning.bank_post_candidates(uuid)',
$f$from c where c.rule_account is not null or c.hist_account is not null$f$,
$n$from c where (c.rule_account is not null or c.hist_account is not null)
      and (c.rule_account is null or accounting.split_amounts(abs(c.amount), c.splits) is not null)$n$);
select pg_temp.patch('planning.bank_post_candidates(uuid)',
$f$'title', 'Post ' || p.description || ' to ' || a.code || ' ' || a.name,$f$,
$n$'splits', p.splits, 'title', 'Post ' || p.description || ' to ' || a.code || ' ' || a.name
        || case when jsonb_array_length(p.splits) > 0 then ' + ' || jsonb_array_length(p.splits) || ' more' else '' end,$n$);
select pg_temp.patch('planning.bank_post_candidates(uuid)',
$f$then 'Matches the bank rule "' || p.rule_name || '"'$f$,
$n$then 'Matches the bank rule "' || p.rule_name || '"' || coalesce((
                  select ', which splits it: ' || string_agg(sa.code || ' ' || sa.name || ' ' || (x->>'amount'), ', ' order by sa.code) || ', and any rest to ' || a.code || ' ' || a.name
                  from jsonb_array_elements(accounting.split_amounts(abs(p.amount), p.splits)) x join accounting.accounts sa on sa.id::text = x->>'account_id'), '')$n$);
select pg_temp.patch('planning.approve_bank_post_unmatched(uuid, uuid)',
$f$and y->>'account_id' = it->>'account_id';$f$,
$n$and y->>'account_id' = it->>'account_id'
       and coalesce(y->'splits', '[]'::jsonb) = coalesce(it->'splits', '[]'::jsonb);$n$);
select pg_temp.patch('planning.approve_bank_post_unmatched(uuid, uuid)',
$f$v_entry := accounting.post_bank_line(p_tenant, (now_it->>'bank_line_id')::uuid, (now_it->>'account_id')::uuid, now_it->>'memo');$f$,
$n$v_entry := case when jsonb_array_length(coalesce(now_it->'splits', '[]'::jsonb)) > 0
      then accounting.post_bank_line_by_rule(p_tenant, (now_it->>'bank_line_id')::uuid, (now_it->>'rule_id')::uuid, now_it->>'memo')
      else accounting.post_bank_line(p_tenant, (now_it->>'bank_line_id')::uuid, (now_it->>'account_id')::uuid, now_it->>'memo') end;$n$);

-- 4. Reconciliation reports -------------------------------------------------------------------------------------------

create or replace function accounting.reconciliation_history(p_tenant uuid, p_account uuid)
returns table (id uuid, statement_date date, statement_balance numeric, finished_at timestamptz)
language sql stable set search_path to '' as $$
  select r.id, r.statement_date, r.statement_balance, r.created_at::timestamptz from accounting.reconciliations r
  where r.tenant_id = p_tenant and r.account_id = p_account
  order by r.statement_date desc, r.created_at desc limit 200;
$$;

create or replace function accounting.reconciliation_report(p_tenant uuid, p_id uuid) returns json
language sql stable set search_path to '' as $$
  with rec as (
    select r.*, a.code, a.name from accounting.reconciliations r join accounting.accounts a on a.id = r.account_id
    where r.id = p_id and r.tenant_id = p_tenant
  ), previous as (
    select p.statement_date, p.statement_balance from accounting.reconciliations p, rec
    where p.tenant_id = p_tenant and p.account_id = rec.account_id and p.created_at < rec.created_at
    order by p.created_at desc limit 1
  ), cleared_by as (
    -- When each book line was reconciled, matched one to one or as part of a group
    select b.journal_line_id as line_id, r.id as rec_id, r.created_at
      from accounting.bank_lines b join accounting.reconciliations r on r.id = b.reconciliation_id, rec
      where b.tenant_id = p_tenant and b.account_id = rec.account_id and b.journal_line_id is not null
    union all
    select gj.journal_line_id, r.id, r.created_at
      from rec join accounting.bank_match_groups g on g.tenant_id = p_tenant and g.account_id = rec.account_id
      join accounting.bank_match_group_journal gj on gj.group_id = g.id
      join lateral (select gb.reconciliation_id from accounting.bank_match_group_lines gl
        join accounting.bank_lines gb on gb.id = gl.bank_line_id
        where gl.group_id = g.id and gb.reconciliation_id is not null limit 1) x on true
      join accounting.reconciliations r on r.id = x.reconciliation_id
  ), book as (
    select l.id, e.entry_number, e.entry_date, e.memo, l.debit - l.credit as amount,
      c.rec_id, c.created_at as cleared_at, e.created_at > rec.created_at as added_later
    from rec join accounting.journal_lines l on l.tenant_id = p_tenant and l.account_id = rec.account_id
    join accounting.journal_entries e on e.id = l.entry_id and e.entry_date <= rec.statement_date
    left join cleared_by c on c.line_id = l.id
  ), cleared as (select * from book where rec_id = p_id),
  open_items as (select b.* from book b, rec where b.rec_id is null or (b.rec_id <> p_id and b.cleared_at > rec.created_at))
  select json_build_object(
    'id', rec.id, 'account_id', rec.account_id, 'account', rec.code || ' ' || rec.name, 'statement_date', rec.statement_date,
    'statement_balance', rec.statement_balance, 'finished_at', rec.created_at::timestamptz,
    'previous_date', (select statement_date from previous),
    'opening', rec.statement_balance - (select coalesce(sum(amount), 0) from cleared),
    'money_in', (select coalesce(sum(amount), 0) from cleared where amount > 0),
    'money_out', (select coalesce(sum(amount), 0) from cleared where amount < 0),
    'cleared', coalesce((select json_agg(json_build_object('id', id, 'entry_number', entry_number, 'entry_date', entry_date,
      'memo', memo, 'amount', amount) order by entry_date, entry_number) from cleared), '[]'::json),
    'uncleared_total', (select coalesce(sum(amount), 0) from open_items where not added_later),
    'uncleared', coalesce((select json_agg(json_build_object('id', id, 'entry_number', entry_number, 'entry_date', entry_date,
      'memo', memo, 'amount', amount) order by entry_date, entry_number) from open_items where not added_later), '[]'::json),
    'added_later_total', (select coalesce(sum(amount), 0) from open_items where added_later),
    'added_later', (select count(*) from open_items where added_later),
    'book_balance', (select coalesce(sum(amount), 0) from book where not (added_later and rec_id is distinct from p_id))
  ) from rec;
$$;

-- 5. Ageing detail ----------------------------------------------------------------------------------------------------

-- Same documents, amounts and day count as aged_balances, so the lines add up to its totals
create or replace function accounting.aged_detail(p_tenant uuid, p_kind text, p_party uuid default null) returns json
language sql stable set search_path to '' as $$
  with docs as (
    select i.id, i.invoice_number as number, null::text as reference, c.id as party_id, c.name as party, i.invoice_date as doc_date,
      i.due_date, i.base_amount as amount, i.base_amount - i.base_settled as balance,
      current_date - coalesce(i.due_date, i.invoice_date) as days
    from accounting.invoices i join accounting.customers c on c.id = i.customer_id
    where p_kind = 'receivable' and i.tenant_id = p_tenant and i.status in ('sent', 'partial')
      and (p_party is null or c.id = p_party)
    union all
    select b.id, b.bill_number, b.vendor_ref, v.id, v.name, b.bill_date, b.due_date, b.base_amount, b.base_amount - b.base_settled,
      current_date - coalesce(b.due_date, b.bill_date)
    from accounting.bills b join accounting.vendors v on v.id = b.vendor_id
    where p_kind = 'payable' and b.tenant_id = p_tenant and b.status in ('open', 'partial')
      and (p_party is null or v.id = p_party)
  )
  select json_build_object('count', (select count(*) from docs), 'total', (select coalesce(sum(balance), 0) from docs),
    'rows', coalesce((select json_agg(d order by d.party, d.party_id, d.days desc, d.number)
      from (select * from docs order by party, party_id, days desc, number limit 5000) d), '[]'::json));
$$;

-- Who may call what ---------------------------------------------------------------------------------------------------

revoke all on function accounting.check_account_parent(), accounting.set_account_parent(uuid, uuid, uuid), accounting.account_tree(uuid, date),
  accounting.cost_of_sales_codes(uuid), accounting.save_sales_accounts(uuid, jsonb), accounting.sales_account_for(uuid, text), accounting.share_lines(jsonb, numeric, text, uuid),
  accounting.invoice_sales_lines(accounting.invoices, numeric), accounting.invoice_share_lines(uuid, uuid, numeric, text, uuid),
  accounting.deferred_share_lines(uuid, uuid, numeric, uuid), accounting.split_amounts(numeric, jsonb),
  accounting.save_split_bank_rule(uuid, jsonb), accounting.post_bank_line_by_rule(uuid, uuid, uuid, text),
  accounting.reconciliation_history(uuid, uuid), accounting.reconciliation_report(uuid, uuid), accounting.aged_detail(uuid, text, uuid)
  from public, anon, authenticated;
grant execute on function accounting.set_account_parent(uuid, uuid, uuid), accounting.account_tree(uuid, date),
  accounting.cost_of_sales_codes(uuid), accounting.save_sales_accounts(uuid, jsonb), accounting.save_split_bank_rule(uuid, jsonb), accounting.reconciliation_history(uuid, uuid),
  accounting.reconciliation_report(uuid, uuid), accounting.aged_detail(uuid, text, uuid) to authenticated;

-- The free plan's module locks (9180) cover the new calls that save, the same way they cover saving a bank rule
do $$ begin
  if to_regclass('sysadmin.module_calls') is not null then
    insert into sysadmin.module_calls (schema_name, name, kind, modules)
      select c.schema_name, n.name, c.kind, c.modules from sysadmin.module_calls c
        cross join unnest(array['set_account_parent', 'save_sales_accounts', 'save_split_bank_rule']) n(name)
        where c.schema_name = 'accounting' and c.name = 'save_bank_rule' and c.kind = 'f'
      on conflict (schema_name, name, kind) do update set modules = excluded.modules;
  end if;
end $$;
