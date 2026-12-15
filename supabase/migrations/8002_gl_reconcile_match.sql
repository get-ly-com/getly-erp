-- 8002 Account reconciliation matching.
--
-- Clearing, suspense, accrual and "money in transit" accounts should net to zero: each debit has a credit that clears it.
-- This screen pairs them up so the owner sees what is still open and why. Rules, not AI; every suggestion says why.
--
-- Suggestion rules (one debit line with one credit line on the same account, neither already matched):
--   * the amounts must be exactly equal (required)
--   * score = 60 for the equal amount
--           + up to 30 for closeness in time (30 on the same day, minus 1 per day apart, 0 at 30+ days)
--           + 10 when both entries have the same description
--   * only pairs within p_days of each other (default 45), and only when each line's best pair is the other line
--     (so one line is never offered twice). Strong = 85+, good = 70-84, weak = below 70.
-- Matches are kept in accounting.gl_recon_matches; the journal itself is never changed. Undo removes the match.
-- Access: owners, admins and accountants (analytics.ceo_role) read; accounting.ar_manager confirms or undoes.

create table if not exists accounting.gl_recon_matches (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  account_id uuid not null references accounting.accounts(id) on delete cascade,
  debit_line_id uuid not null unique references accounting.journal_lines(id) on delete cascade,
  credit_line_id uuid not null unique references accounting.journal_lines(id) on delete cascade,
  amount numeric(14, 2) not null,
  score int check (score between 0 and 100),
  why text check (why is null or length(why) <= 300),
  matched_by uuid default auth.uid(),
  created_at timestamptz not null default now()
);
create index if not exists gl_recon_matches_acc_idx on accounting.gl_recon_matches (tenant_id, account_id);

alter table accounting.gl_recon_matches enable row level security;
revoke all on accounting.gl_recon_matches from public, anon, authenticated;
grant select on accounting.gl_recon_matches to authenticated;
drop policy if exists gl_recon_matches_read on accounting.gl_recon_matches;
create policy gl_recon_matches_read on accounting.gl_recon_matches for select to authenticated
  using (tenant_id in (select m.tenant_id from public.tenant_members m where m.user_id = (select auth.uid())));

-- Asset and liability accounts with their open (unmatched) lines, most open first.
create or replace function analytics.gl8002_accounts(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare v_out jsonb;
begin
  perform analytics.ceo_role(p_tenant);
  with open_l as (
    select jl.account_id acc, jl.debit, jl.credit
      from accounting.journal_lines jl
     where jl.tenant_id = p_tenant
       and not exists (select 1 from accounting.gl_recon_matches m where m.debit_line_id = jl.id or m.credit_line_id = jl.id)
  )
  select coalesce(jsonb_agg(jsonb_build_object('id', a.id, 'code', a.code, 'name', a.name, 'type', a.type,
           'open_lines', x.n, 'open_net', round(x.net, 2), 'matched', coalesce(mm.n, 0))
           order by x.n desc, a.code), '[]'::jsonb)
    into v_out
    from accounting.accounts a
    join (select acc, count(*) n, sum(debit - credit) net from open_l group by acc) x on x.acc = a.id
    left join (select account_id, count(*) n from accounting.gl_recon_matches where tenant_id = p_tenant group by account_id) mm
           on mm.account_id = a.id
   where a.tenant_id = p_tenant and a.type in ('asset', 'liability');
  return jsonb_build_object('base', accounting.base_currency(p_tenant), 'accounts', v_out,
                            'can_edit', accounting.ar_manager(p_tenant));
end $$;

-- Suggestions, open lines and recent matches for one account.
create or replace function analytics.gl8002_review(p_tenant uuid, p_account uuid, p_days int default 45)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare v_out jsonb; v_days int := least(greatest(coalesce(p_days, 45), 1), 365);
begin
  perform analytics.ceo_role(p_tenant);
  if not exists (select 1 from accounting.accounts where id = p_account and tenant_id = p_tenant) then
    raise exception 'Account not found';
  end if;
  with l as (
    select jl.id, jl.debit, jl.credit, e.entry_number, e.entry_date d, e.memo
      from accounting.journal_lines jl join accounting.journal_entries e on e.id = jl.entry_id
     where jl.tenant_id = p_tenant and jl.account_id = p_account
       and not exists (select 1 from accounting.gl_recon_matches m where m.debit_line_id = jl.id or m.credit_line_id = jl.id)
  ), pairs as (
    select dr.id did, cr.id cid, dr.debit amt, abs(dr.d - cr.d) gap,
           lower(btrim(coalesce(dr.memo, ''))) = lower(btrim(coalesce(cr.memo, ''))) and btrim(coalesce(dr.memo, '')) <> '' same_memo
      from l dr join l cr on cr.credit > 0 and cr.credit = dr.debit and abs(dr.d - cr.d) <= v_days
     where dr.debit > 0
  ), scored as (
    select p.*, 60 + greatest(30 - gap, 0) + case when same_memo then 10 else 0 end score from pairs p
  ), ranked as (
    select s.*, row_number() over (partition by did order by score desc, gap, cid) rd,
                row_number() over (partition by cid order by score desc, gap, did) rc
      from scored s
  ), best as (
    select * from ranked where rd = 1 and rc = 1
  )
  select jsonb_build_object(
    'base', accounting.base_currency(p_tenant),
    'open', jsonb_build_object('lines', (select count(*) from l), 'debits', coalesce((select sum(debit) from l), 0),
                               'credits', coalesce((select sum(credit) from l), 0),
                               'net', coalesce((select round(sum(debit - credit), 2) from l), 0)),
    'suggestions', coalesce((select jsonb_agg(jsonb_build_object(
        'debit_line', b.did, 'credit_line', b.cid, 'amount', b.amt, 'score', b.score,
        'strength', case when b.score >= 85 then 'strong' when b.score >= 70 then 'good' else 'weak' end,
        'why', 'Same amount' || case when b.gap = 0 then ', same day' when b.gap = 1 then ', 1 day apart'
                                     else ', ' || b.gap || ' days apart' end
               || case when b.same_memo then ', same description' else '' end,
        'debit', jsonb_build_object('number', d.entry_number, 'date', d.d, 'memo', d.memo),
        'credit', jsonb_build_object('number', c.entry_number, 'date', c.d, 'memo', c.memo))
        order by b.score desc, b.amt desc)
        from (select * from best order by score desc, amt desc limit 200) b
        join l d on d.id = b.did join l c on c.id = b.cid), '[]'::jsonb),
    'unmatched', coalesce((select jsonb_agg(jsonb_build_object('id', id, 'number', entry_number, 'date', d, 'memo', memo,
        'debit', debit, 'credit', credit, 'age_days', current_date - d) order by d)
        from (select * from l where id not in (select did from best union all select cid from best) order by d limit 300) u), '[]'::jsonb),
    'matched', coalesce((select jsonb_agg(jsonb_build_object('id', m.id, 'amount', m.amount, 'score', m.score, 'why', m.why,
        'on', m.created_at, 'debit_number', de.entry_number, 'credit_number', ce.entry_number) order by m.created_at desc)
        from (select * from accounting.gl_recon_matches where tenant_id = p_tenant and account_id = p_account
               order by created_at desc limit 50) m
        join accounting.journal_lines dl on dl.id = m.debit_line_id join accounting.journal_entries de on de.id = dl.entry_id
        join accounting.journal_lines cl on cl.id = m.credit_line_id join accounting.journal_entries ce on ce.id = cl.entry_id), '[]'::jsonb))
  into v_out;
  return v_out;
end $$;

-- Confirm a pair (a suggestion or one picked by hand). Checks both lines belong to the account and the amounts agree.
create or replace function analytics.gl8002_confirm(p_tenant uuid, p_debit_line uuid, p_credit_line uuid,
                                                    p_score int default null, p_why text default null)
returns uuid language plpgsql volatile security definer set search_path to '' as $$
declare v_d record; v_c record; v_id uuid;
begin
  perform analytics.ceo_role(p_tenant);
  if not accounting.ar_manager(p_tenant) then
    raise exception 'Only an owner, admin or accountant can match lines' using errcode = '42501';
  end if;
  select id, account_id, debit into v_d from accounting.journal_lines where id = p_debit_line and tenant_id = p_tenant;
  select id, account_id, credit into v_c from accounting.journal_lines where id = p_credit_line and tenant_id = p_tenant;
  if v_d.id is null or v_c.id is null then raise exception 'Line not found'; end if;
  if v_d.account_id <> v_c.account_id then raise exception 'Both lines must be on the same account'; end if;
  if coalesce(v_d.debit, 0) <= 0 or coalesce(v_c.credit, 0) <= 0 then
    raise exception 'Pick one debit line and one credit line';
  end if;
  if v_d.debit <> v_c.credit then raise exception 'The amounts are different, so these lines do not clear each other'; end if;
  if exists (select 1 from accounting.gl_recon_matches where debit_line_id in (p_debit_line, p_credit_line)
                                                        or credit_line_id in (p_debit_line, p_credit_line)) then
    raise exception 'One of these lines is already matched';
  end if;
  insert into accounting.gl_recon_matches (tenant_id, account_id, debit_line_id, credit_line_id, amount, score, why)
  values (p_tenant, v_d.account_id, p_debit_line, p_credit_line, v_d.debit,
          case when p_score between 0 and 100 then p_score end,
          coalesce(left(nullif(btrim(p_why), ''), 300), 'Matched by hand'))
  returning id into v_id;
  return v_id;
end $$;

create or replace function analytics.gl8002_unmatch(p_tenant uuid, p_match uuid)
returns boolean language plpgsql volatile security definer set search_path to '' as $$
begin
  perform analytics.ceo_role(p_tenant);
  if not accounting.ar_manager(p_tenant) then
    raise exception 'Only an owner, admin or accountant can undo a match' using errcode = '42501';
  end if;
  delete from accounting.gl_recon_matches where id = p_match and tenant_id = p_tenant;
  if not found then raise exception 'Match not found'; end if;
  return true;
end $$;

revoke all on function analytics.gl8002_accounts(uuid), analytics.gl8002_review(uuid, uuid, int),
  analytics.gl8002_confirm(uuid, uuid, uuid, int, text), analytics.gl8002_unmatch(uuid, uuid) from public, anon;
grant execute on function analytics.gl8002_accounts(uuid), analytics.gl8002_review(uuid, uuid, int),
  analytics.gl8002_confirm(uuid, uuid, uuid, int, text), analytics.gl8002_unmatch(uuid, uuid) to authenticated;
