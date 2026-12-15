-- 8001 Parallel ledgers (GAAP, IFRS, local rules side by side).
--
-- The main books stay as they are. A parallel ledger ("book") is a named set of extra adjustments on top of them,
-- for example "IFRS" (lease right-of-use asset), "US GAAP" or "Local tax" (different depreciation). Each book's
-- trial balance = the main books + that book's adjustments, so one set of everyday entries gives every report.
--
--   gl_books              one row per book: short code, name, which standard, active or not
--   gl_book_adjustments   one balanced adjustment: debit account, credit account, amount, date, reason. Two-sided by
--                         design, so every book always balances.
--
-- Access: anyone in the company can read (RLS through public.tenant_members); adding or changing needs
-- accounting.ar_manager (owner, admin, accountant or accounting.manage). Reports go through analytics.ceo_role.
-- Rules only, no AI.

create table if not exists accounting.gl_books (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  code text not null check (length(btrim(code)) between 1 and 12),
  name text not null check (length(btrim(name)) between 1 and 80),
  standard text not null default 'other' check (standard in ('ifrs', 'us_gaap', 'local_gaap', 'tax', 'management', 'other')),
  notes text check (notes is null or length(notes) <= 1000),
  is_active boolean not null default true,
  created_by uuid default auth.uid(),
  created_at timestamptz not null default now(),
  unique (tenant_id, code)
);

create table if not exists accounting.gl_book_adjustments (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  book_id uuid not null references accounting.gl_books(id) on delete cascade,
  adj_date date not null,
  debit_account_id uuid not null references accounting.accounts(id),
  credit_account_id uuid not null references accounting.accounts(id),
  amount numeric(14, 2) not null check (amount > 0),
  reason text not null check (length(btrim(reason)) between 1 and 500),
  created_by uuid default auth.uid(),
  created_at timestamptz not null default now(),
  check (debit_account_id <> credit_account_id)
);
create index if not exists gl_book_adj_book_idx on accounting.gl_book_adjustments (book_id, adj_date);
create index if not exists gl_book_adj_tenant_idx on accounting.gl_book_adjustments (tenant_id);

alter table accounting.gl_books enable row level security;
alter table accounting.gl_book_adjustments enable row level security;
revoke all on accounting.gl_books, accounting.gl_book_adjustments from public, anon, authenticated;
grant select on accounting.gl_books, accounting.gl_book_adjustments to authenticated;

drop policy if exists gl_books_read on accounting.gl_books;
create policy gl_books_read on accounting.gl_books for select to authenticated
  using (tenant_id in (select m.tenant_id from public.tenant_members m where m.user_id = (select auth.uid())));
drop policy if exists gl_book_adj_read on accounting.gl_book_adjustments;
create policy gl_book_adj_read on accounting.gl_book_adjustments for select to authenticated
  using (tenant_id in (select m.tenant_id from public.tenant_members m where m.user_id = (select auth.uid())));

create or replace function analytics.gl8001_need_manager(p_tenant uuid)
returns void language plpgsql stable security definer set search_path to '' as $$
begin
  perform analytics.ceo_role(p_tenant);
  if not accounting.ar_manager(p_tenant) then
    raise exception 'Only an owner, admin or accountant can change parallel ledgers' using errcode = '42501';
  end if;
end $$;

-- Add or update a book (p_id null = new)
create or replace function analytics.gl8001_save_book(p_tenant uuid, p_id uuid, p_code text, p_name text,
                                                      p_standard text, p_notes text, p_active boolean default true)
returns uuid language plpgsql volatile security definer set search_path to '' as $$
declare v_id uuid;
begin
  perform analytics.gl8001_need_manager(p_tenant);
  if coalesce(btrim(p_code), '') = '' or coalesce(btrim(p_name), '') = '' then
    raise exception 'Give the ledger a short code and a name';
  end if;
  if p_id is null then
    insert into accounting.gl_books (tenant_id, code, name, standard, notes, is_active)
    values (p_tenant, upper(btrim(p_code)), btrim(p_name), coalesce(p_standard, 'other'), nullif(btrim(p_notes), ''),
            coalesce(p_active, true))
    returning id into v_id;
  else
    update accounting.gl_books set code = upper(btrim(p_code)), name = btrim(p_name), standard = coalesce(p_standard, 'other'),
           notes = nullif(btrim(p_notes), ''), is_active = coalesce(p_active, true)
     where id = p_id and tenant_id = p_tenant
    returning id into v_id;
    if v_id is null then raise exception 'Ledger not found'; end if;
  end if;
  return v_id;
end $$;

create or replace function analytics.gl8001_add_adjustment(p_tenant uuid, p_book uuid, p_date date, p_debit uuid,
                                                           p_credit uuid, p_amount numeric, p_reason text)
returns uuid language plpgsql volatile security definer set search_path to '' as $$
declare v_id uuid;
begin
  perform analytics.gl8001_need_manager(p_tenant);
  if not exists (select 1 from accounting.gl_books where id = p_book and tenant_id = p_tenant) then
    raise exception 'Ledger not found';
  end if;
  if p_date is null then raise exception 'Pick a date'; end if;
  if coalesce(p_amount, 0) <= 0 then raise exception 'Amount must be more than zero'; end if;
  if p_debit is null or p_credit is null or p_debit = p_credit then
    raise exception 'Pick two different accounts';
  end if;
  if (select count(*) from accounting.accounts where tenant_id = p_tenant and id in (p_debit, p_credit)) <> 2 then
    raise exception 'Account not found';
  end if;
  if coalesce(btrim(p_reason), '') = '' then raise exception 'Say why this adjustment is needed'; end if;
  insert into accounting.gl_book_adjustments (tenant_id, book_id, adj_date, debit_account_id, credit_account_id, amount, reason)
  values (p_tenant, p_book, p_date, p_debit, p_credit, round(p_amount, 2), left(btrim(p_reason), 500))
  returning id into v_id;
  return v_id;
end $$;

create or replace function analytics.gl8001_delete_adjustment(p_tenant uuid, p_id uuid)
returns boolean language plpgsql volatile security definer set search_path to '' as $$
begin
  perform analytics.gl8001_need_manager(p_tenant);
  delete from accounting.gl_book_adjustments where id = p_id and tenant_id = p_tenant;
  if not found then raise exception 'Adjustment not found'; end if;
  return true;
end $$;

-- Trial balance as of a date: main books and each active book side by side, plus the book's adjustments.
-- Balance = debit minus credit (positive = debit balance).
create or replace function analytics.gl8001_trial_balance(p_tenant uuid, p_as_of date default current_date)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare v_out jsonb; v_as_of date := coalesce(p_as_of, current_date);
begin
  perform analytics.ceo_role(p_tenant);
  with b as (
    select id, code, name, standard, notes, is_active from accounting.gl_books where tenant_id = p_tenant
  ), main as (
    select jl.account_id acc, sum(jl.debit - jl.credit) bal
      from accounting.journal_lines jl join accounting.journal_entries e on e.id = jl.entry_id
     where jl.tenant_id = p_tenant and e.entry_date <= v_as_of
     group by jl.account_id
  ), adj as (
    select book_id, acc, sum(amt) bal from (
      select book_id, debit_account_id acc, amount amt from accounting.gl_book_adjustments
       where tenant_id = p_tenant and adj_date <= v_as_of
      union all
      select book_id, credit_account_id, -amount from accounting.gl_book_adjustments
       where tenant_id = p_tenant and adj_date <= v_as_of) z
     group by book_id, acc
  ), accs as (
    select a.id, a.code, a.name, a.type, coalesce(m.bal, 0) main_bal
      from accounting.accounts a left join main m on m.acc = a.id
     where a.tenant_id = p_tenant
       and (m.bal is not null or exists (select 1 from adj where adj.acc = a.id))
  )
  select jsonb_build_object(
    'base', accounting.base_currency(p_tenant), 'as_of', v_as_of,
    'books', coalesce((select jsonb_agg(jsonb_build_object('id', b.id, 'code', b.code, 'name', b.name, 'standard', b.standard,
        'notes', b.notes, 'active', b.is_active,
        'adjustments', (select count(*) from accounting.gl_book_adjustments x where x.book_id = b.id)) order by b.code) from b), '[]'::jsonb),
    'accounts', coalesce((select jsonb_agg(jsonb_build_object('id', a.id, 'code', a.code, 'name', a.name, 'type', a.type,
        'main', round(a.main_bal, 2),
        'books', coalesce((select jsonb_object_agg(b.id, round(a.main_bal + coalesce(adj.bal, 0), 2))
                             from b left join adj on adj.book_id = b.id and adj.acc = a.id where b.is_active), '{}'::jsonb))
        order by a.code) from accs a), '[]'::jsonb),
    'profit', jsonb_build_object('main', (select round(coalesce(-sum(main_bal), 0), 2) from accs where type in ('revenue', 'expense')),
        'books', coalesce((select jsonb_object_agg(b.id, (select round(coalesce(-sum(a.main_bal + coalesce(adj.bal, 0)), 0), 2)
            from accs a left join adj on adj.book_id = b.id and adj.acc = a.id where a.type in ('revenue', 'expense')))
            from b where b.is_active), '{}'::jsonb)),
    'recent', coalesce((select jsonb_agg(r order by r->>'date' desc) from (
        select jsonb_build_object('id', x.id, 'book_id', x.book_id, 'date', x.adj_date, 'amount', x.amount, 'reason', x.reason,
               'debit', da.code || ' ' || da.name, 'credit', ca.code || ' ' || ca.name) r
          from accounting.gl_book_adjustments x
          join accounting.accounts da on da.id = x.debit_account_id
          join accounting.accounts ca on ca.id = x.credit_account_id
         where x.tenant_id = p_tenant order by x.adj_date desc, x.created_at desc limit 100) q), '[]'::jsonb),
    'can_edit', accounting.ar_manager(p_tenant))
  into v_out;
  return v_out;
end $$;

revoke all on function analytics.gl8001_need_manager(uuid) from public, anon, authenticated;
revoke all on function analytics.gl8001_save_book(uuid, uuid, text, text, text, text, boolean),
  analytics.gl8001_add_adjustment(uuid, uuid, date, uuid, uuid, numeric, text),
  analytics.gl8001_delete_adjustment(uuid, uuid), analytics.gl8001_trial_balance(uuid, date) from public, anon;
grant execute on function analytics.gl8001_save_book(uuid, uuid, text, text, text, text, boolean),
  analytics.gl8001_add_adjustment(uuid, uuid, date, uuid, uuid, numeric, text),
  analytics.gl8001_delete_adjustment(uuid, uuid), analytics.gl8001_trial_balance(uuid, date) to authenticated;
