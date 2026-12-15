-- 7300 Duplicate suppliers.
--
-- The same supplier entered twice splits its bills, its statement and its spend, makes duplicate payments easier to miss,
-- and two different supplier names paid into ONE bank account is a classic fake-supplier pattern. This lists likely
-- duplicate supplier records side by side with what each holds. REPORT ONLY: nothing is merged, renamed or changed.
--
-- How a pair is found (rules only, no AI), inside one company at a time:
--   same bank account   95   from accounting.ap_vendor_terms (098): IBAN (letters and digits, 10+), or account number
--                            (6+ characters) at the same routing code / SWIFT bank / bank name. Same account number at a
--                            different bank is NOT a match.
--   same tax number     95   letters and digits only, upper case, 5+ characters, not one repeated character
--   same email          85   trimmed, lower case; 55 for a shared mailbox (info@, accounts@...) so it needs another signal
--   same phone          75   digits only, last 9 compared (+971 50 123 4567 = 050 123 4567), 7+ digits
--   same name           70   case, punctuation, "the/and" and company suffixes (LLC, Ltd, FZE, Trading...) dropped
--   similar name        similarity x 100 - 25, pg_trgm 0.80+ when installed; numbers in the names must be identical
-- Each extra signal adds 5 (max 99). Listed at 60+. A key value shared by more than 10 suppliers is a placeholder and ignored.
-- Lookalikes held back: different tax numbers on a name-only pair are different companies (dropped); different tax numbers
-- otherwise cost 30 points, EXCEPT a shared bank account, which stays listed and is marked "different tax numbers, one
-- bank account" (the fake-supplier pattern). Name-only pairs whose emails differ lose 10. Pairs of two inactive records skip.
--
-- Reused / overlap:
--   * 6250 dup-contacts (build/dup-contacts, not merged) pairs customers AND suppliers on tax/email/phone/name. Its rules,
--     scores and lookalike guards are copied here 1:1 so both screens agree; 6250 has no bank signal and no bill history
--     detail. Because 6250 is not on this base, its dc_* helpers cannot be called; when both ship, 6250's supplier half can
--     be dropped in favour of this one (or this one can call dc_pairs for the non-bank signals).
--   * 6860 dup-customers (worktree only, uncommitted) is the customer-side twin; same rules.
--   * 6850 vendor-bank (worktree only, uncommitted) watches bank CHANGES over time; this one compares bank details ACROSS
--     suppliers at one moment. The account normalisation (strip spaces, dashes, dots, upper case) matches vb6850_norm.
--   * analytics.data_quality (932) flags single rows with the same name/email/tax; it does not pair them or use banks.
--   * 5660 dup-pay looks at duplicate bills/payments, not duplicate supplier records.
-- Access: owner, admin, accountant (analytics.ceo_role). Daily job 15:00 UTC tells owners once per new likely pair (80+).

create or replace function analytics.ds7300_norm_name(p_name text)
returns text language sql immutable set search_path to '' as $$
  select btrim(regexp_replace(s4, '\s+', ' ', 'g'))
    from (select regexp_replace(s3, '\m(the|and|ltd|limited|llc|inc|incorporated|co|company|corp|corporation|pvt|private|plc|gmbh|sarl|fze|fzco|fzc|llp|sdn|bhd|pty|trading)\M', ' ', 'g') s4
            from (select regexp_replace(s2, '[^[:alnum:]]+', ' ', 'g') s3
                    from (select replace(s1, '&', ' and ') s2
                            from (select regexp_replace(lower(coalesce(p_name, '')), '\ml\.?\s*l\.?\s*c\M\.?', ' ', 'g') s1) a) b) c) d
$$;

create or replace function analytics.ds7300_code(p text)
returns text language sql immutable set search_path to '' as $$
  select nullif(upper(regexp_replace(coalesce(p, ''), '[^0-9A-Za-z]', '', 'g')), '')
$$;

create or replace function analytics.ds7300_tax_key(p_tax text)
returns text language sql immutable set search_path to '' as $$
  select case when length(k) >= 5 and k !~ '^(.)\1*$' then k end from (select analytics.ds7300_code(p_tax) k) x
$$;

create or replace function analytics.ds7300_email_key(p_email text)
returns text language sql immutable set search_path to '' as $$
  select case when k ~ '^[^@[:space:]]+@[^@[:space:]]+\.[^@[:space:]]{2,}$' then k end
    from (select lower(btrim(coalesce(p_email, ''))) k) x
$$;

create or replace function analytics.ds7300_email_shared(p_key text)
returns boolean language sql immutable set search_path to '' as $$
  select split_part(coalesce(p_key, ''), '@', 1) in
    ('info', 'sales', 'admin', 'accounts', 'accounting', 'finance', 'billing', 'contact', 'hello', 'office', 'support', 'enquiries', 'inquiries', 'mail', 'team', 'hr', 'procurement', 'purchasing')
$$;

create or replace function analytics.ds7300_phone_key(p_phone text)
returns text language sql immutable set search_path to '' as $$
  select case when length(d) >= 7 and d !~ '^(.)\1*$' then right(d, 9) end
    from (select regexp_replace(regexp_replace(coalesce(p_phone, ''), '[^0-9]', '', 'g'), '^0+', '') d) x
$$;

-- One key per bank account: the IBAN when there is one, else account number at a named bank (routing, SWIFT bank part, or bank name)
create or replace function analytics.ds7300_bank_key(p_bank text, p_acct text, p_route text, p_iban text, p_swift text)
returns text language sql immutable set search_path to '' as $$
  select case
    when length(i) >= 10 and i !~ '^(.)\1*$' then 'IBAN:' || i
    when length(a) >= 6 and a !~ '^(.)\1*$' and coalesce(r, s, b) is not null then 'ACCT:' || a || '@' || coalesce(r, s, b)
  end
  from (select analytics.ds7300_code(p_iban) i, analytics.ds7300_code(p_acct) a, analytics.ds7300_code(p_route) r,
               left(analytics.ds7300_code(p_swift), 8) s, analytics.ds7300_code(p_bank) b) x
$$;

create or replace function analytics.ds7300_name_numbers(p_norm text)
returns text language sql immutable set search_path to '' as $$
  select coalesce(string_agg(m[1], ',' order by o), '')
    from regexp_matches(coalesce(p_norm, ''), '[0-9]+', 'g') with ordinality as t(m, o)
$$;

do $do$
declare v_schema text;
begin
  select n.nspname into v_schema from pg_extension e join pg_namespace n on n.oid = e.extnamespace where e.extname = 'pg_trgm';
  if v_schema is not null then
    execute format($f$create or replace function analytics.ds7300_sim(a text, b text) returns numeric
      language sql immutable set search_path to '' as $b$ select %I.similarity(a, b)::numeric $b$$f$, v_schema);
  else
    execute $f$create or replace function analytics.ds7300_sim(a text, b text) returns numeric
      language sql immutable set search_path to '' as $b$ select null::numeric $b$$f$;
  end if;
end $do$;

-- Every likely supplier pair in one company. No role check: callers are dup_suppliers and the daily job.
create or replace function analytics.ds7300_pairs(p_tenant uuid)
returns table (a_id uuid, b_id uuid, reasons text[], score int, similarity numeric, tax_conflict boolean)
language sql stable security definer set search_path to '' as $$
  with k0 as (
    select v.id, coalesce(v.is_active, true) active, analytics.ds7300_norm_name(v.name) norm,
           analytics.ds7300_email_key(v.email) ek, analytics.ds7300_phone_key(v.phone) pk, analytics.ds7300_tax_key(v.tax_number) tk,
           analytics.ds7300_bank_key(t.bank_name, t.account_number, t.routing_code, t.iban, t.swift) bk
      from accounting.vendors v
      left join accounting.ap_vendor_terms t on t.vendor_id = v.id and t.tenant_id = v.tenant_id
     where v.tenant_id = p_tenant),
  k as (  -- a value held by more than 10 suppliers is a placeholder
    select id, active, norm,
           case when count(*) over (partition by ek) <= 10 then ek end ek,
           case when count(*) over (partition by pk) <= 10 then pk end pk,
           case when count(*) over (partition by tk) <= 10 then tk end tk,
           case when count(*) over (partition by bk) <= 10 then bk end bk
      from k0),
  cand as (
    select a.id aid, b.id bid from k a join k b on a.bk = b.bk and a.id < b.id
    union select a.id, b.id from k a join k b on a.tk = b.tk and a.id < b.id
    union select a.id, b.id from k a join k b on a.ek = b.ek and a.id < b.id
    union select a.id, b.id from k a join k b on a.pk = b.pk and a.id < b.id
    union select a.id, b.id from k a join k b on a.norm = b.norm and a.norm <> '' and a.id < b.id
    union select a.id, b.id from k a join k b
            on left(a.norm, 2) = left(b.norm, 2) and a.id < b.id and length(a.norm) >= 4 and length(b.norm) >= 4
           and abs(length(a.norm) - length(b.norm)) <= 6
         where (select count(*) from k) <= 3000 and analytics.ds7300_sim(a.norm, b.norm) >= 0.8),
  sig as (
    select c.aid, c.bid, a.active or b.active either_active,
           a.bk is not null and a.bk = b.bk bank_same,
           a.tk is not null and a.tk = b.tk tax_same,
           a.ek is not null and a.ek = b.ek email_same,
           a.pk is not null and a.pk = b.pk phone_same,
           a.norm <> '' and a.norm = b.norm name_same,
           a.norm <> b.norm and analytics.ds7300_sim(a.norm, b.norm) >= 0.8
             and analytics.ds7300_name_numbers(a.norm) = analytics.ds7300_name_numbers(b.norm) name_alike,
           analytics.ds7300_sim(a.norm, b.norm) sim,
           a.tk is not null and b.tk is not null and a.tk <> b.tk tax_diff,
           a.ek is not null and b.ek is not null and a.ek <> b.ek email_diff,
           coalesce(a.ek = b.ek and analytics.ds7300_email_shared(a.ek), false) mailbox
      from cand c join k a on a.id = c.aid join k b on b.id = c.bid),
  sc as (
    select s.*,
           array_remove(array[
             case when bank_same then 'bank_account' end,
             case when tax_same then 'tax_number' end,
             case when email_same then 'email' end,
             case when phone_same then 'phone' end,
             case when name_same then 'name' when name_alike then 'similar_name' end], null) rs,
           greatest(
             case when bank_same then 95 else 0 end,
             case when tax_same then 95 else 0 end,
             case when email_same then (case when mailbox then 55 else 85 end) else 0 end,
             case when phone_same then 75 else 0 end,
             case when name_same then 70 else 0 end,
             case when name_alike then round(100 * sim)::int - 25 else 0 end) base
      from sig s),
  fin as (
    select aid, bid, rs, sim, tax_diff, either_active, bank_same, email_same, phone_same,
           least(99, base + 5 * (cardinality(rs) - 1)
                     - (case when tax_diff and not bank_same then 30 else 0 end)
                     - (case when email_diff and not (bank_same or tax_same or email_same or phone_same) then 10 else 0 end))::int sc
      from sc)
  select aid, bid, rs, sc, round(sim, 2), tax_diff
    from fin
   where either_active and cardinality(rs) > 0
     and not (tax_diff and not (bank_same or email_same or phone_same))
     and sc >= 60
$$;

-- The whole answer for one company: both sides of every pair with bills and what is owed. No role check.
create or replace function analytics.ds7300_build(p_tenant uuid, p_limit int default 50)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare v_out jsonb; v_lim int := greatest(1, least(coalesce(p_limit, 50), 200));
begin
  with pr as materialized (select * from analytics.ds7300_pairs(p_tenant)),
  ids as (select a_id id from pr union select b_id from pr),
  rec as (
    select v.id, v.name, v.email, v.phone, v.tax_number, coalesce(v.is_active, true) active, v.created_at,
           analytics.ds7300_code(coalesce(nullif(t.iban, ''), t.account_number)) acct
      from accounting.vendors v
      left join accounting.ap_vendor_terms t on t.vendor_id = v.id and t.tenant_id = v.tenant_id
     where v.tenant_id = p_tenant and v.id in (select id from ids)),
  docs as (
    select b.vendor_id id, count(*)::int n, max(b.bill_date) last_on,
           coalesce(sum(case when b.bill_date >= current_date - 365
             then b.amount * coalesce(nullif(b.base_amount, 0) / nullif(b.amount, 0), nullif(b.exchange_rate, 0), 1) end), 0) spend_12m,
           coalesce(sum(case when b.status not in ('draft', 'paid')
             then greatest(b.amount - coalesce(b.amount_paid, 0), 0)
                  * coalesce(nullif(b.base_amount, 0) / nullif(b.amount, 0), nullif(b.exchange_rate, 0), 1) end), 0) open_amt
      from accounting.bills b
     where b.tenant_id = p_tenant and b.status <> 'void' and b.vendor_id in (select id from ids)
     group by b.vendor_id),
  side as (
    select r.id, jsonb_build_object('id', r.id, 'name', r.name, 'email', nullif(btrim(r.email), ''), 'phone', nullif(btrim(r.phone), ''),
             'tax_number', nullif(btrim(r.tax_number), ''), 'active', r.active, 'created_at', r.created_at::date,
             'bank_ending', case when length(r.acct) >= 4 then right(r.acct, 4) end,
             'bills', coalesce(d.n, 0), 'last_bill', d.last_on, 'spend_12m', round(coalesce(d.spend_12m, 0), 2),
             'open_balance', round(coalesce(d.open_amt, 0), 2)) j,
           coalesce(d.n, 0) n, coalesce(d.open_amt, 0) open_amt, coalesce(d.spend_12m, 0) spend
      from rec r left join docs d on d.id = r.id),
  full_ as (
    select p.*, sa.j aj, sb.j bj, sa.open_amt + sb.open_amt combined, sa.spend + sb.spend spend,
           (sa.n > 0 and sb.n > 0) split, ('bank_account' = any(p.reasons) and p.tax_conflict) fake_risk
      from pr p join side sa on sa.id = p.a_id join side sb on sb.id = p.b_id),
  ranked as (select f.*, row_number() over (order by f.fake_risk desc, f.score desc, f.combined desc, f.a_id, f.b_id) rn from full_ f)
  select jsonb_build_object(
    'currency', coalesce(accounting.base_currency(p_tenant), 'USD'), 'as_of', current_date,
    'pairs', (select count(*) from ranked),
    'likely', (select count(*) from ranked where score >= 80),
    'shared_bank', (select count(*) from ranked where 'bank_account' = any(reasons)),
    'one_bank_two_tax', (select count(*) from ranked where fake_risk),
    'split', (select count(*) from ranked where split),
    'combined_open', round(coalesce((select sum(combined) from ranked), 0), 2),
    'combined_spend_12m', round(coalesce((select sum(spend) from ranked), 0), 2),
    'search', case when analytics.ds7300_sim('a', 'a') is null then 'exact names only (pg_trgm is not installed)' else 'exact and similar names' end,
    'rows', coalesce((select jsonb_agg(jsonb_build_object(
        'a', aj, 'b', bj, 'reasons', to_jsonb(reasons), 'score', score,
        'confidence', case when score >= 80 then 'high' else 'medium' end,
        'name_similarity', similarity, 'different_tax_numbers', tax_conflict, 'one_bank_two_tax', fake_risk,
        'split', split, 'combined_open', round(combined, 2), 'combined_spend_12m', round(spend, 2)) order by rn)
      from ranked where rn <= v_lim), '[]'::jsonb))
    into v_out;
  return v_out;
end $$;

-- What the card calls
create or replace function analytics.dup_suppliers(p_tenant uuid, p_limit int default 50)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
begin
  perform analytics.ceo_role(p_tenant);
  return analytics.ds7300_build(p_tenant, p_limit);
end $$;

-- Daily: tell owners once per likely pair (score 80+), worst first, at most 3 new notices per company per day.
create or replace function analytics.ds7300_notify_all()
returns int language plpgsql volatile security definer set search_path to '' as $$
declare t record; p record; n int := 0; k int; v_body text; v_a text; v_b text;
begin
  for t in
    select distinct o.tenant_id from public.tenant_members o
     where o.role = 'owner'
       and (select count(*) from accounting.vendors v where v.tenant_id = o.tenant_id) >= 2
  loop
    begin
      k := 0;
      for p in
        select * from analytics.ds7300_pairs(t.tenant_id) x
         where x.score >= 80
           and not exists (select 1 from crm.notifications c where c.tenant_id = t.tenant_id
                             and c.dedupe_key = 'ds7300:' || x.a_id || ':' || x.b_id)
         order by ('bank_account' = any(x.reasons) and x.tax_conflict) desc, x.score desc, x.a_id, x.b_id
      loop
        exit when k >= 3;
        select name into v_a from accounting.vendors where id = p.a_id;
        select name into v_b from accounting.vendors where id = p.b_id;
        v_body := format('%s and %s look like the same supplier (%s).', v_a, v_b,
                    replace(array_to_string(p.reasons, ', '), '_', ' '))
                  || case when 'bank_account' = any(p.reasons) and p.tax_conflict
                       then ' They have different tax numbers but one bank account: check before the next payment.' else '' end;
        insert into crm.notifications (tenant_id, user_id, title, body, link, dedupe_key, category)
        select t.tenant_id, o.user_id, 'Possible duplicate supplier', v_body,
               '/dashboard/accounting/vendors#duplicate-suppliers', 'ds7300:' || p.a_id || ':' || p.b_id, 'insights'
          from public.tenant_members o where o.tenant_id = t.tenant_id and o.role = 'owner'
        on conflict do nothing;
        k := k + 1; n := n + 1;
      end loop;
    exception when others then
      null; -- one company's broken data must not stop the others
    end;
  end loop;
  return n;
end $$;

revoke all on function analytics.ds7300_norm_name(text), analytics.ds7300_code(text), analytics.ds7300_tax_key(text),
  analytics.ds7300_email_key(text), analytics.ds7300_email_shared(text), analytics.ds7300_phone_key(text),
  analytics.ds7300_bank_key(text, text, text, text, text), analytics.ds7300_name_numbers(text), analytics.ds7300_sim(text, text),
  analytics.ds7300_pairs(uuid), analytics.ds7300_build(uuid, int), analytics.ds7300_notify_all() from public, anon, authenticated;
revoke all on function analytics.dup_suppliers(uuid, int) from public, anon;
grant execute on function analytics.dup_suppliers(uuid, int) to authenticated;

select cron.schedule('dup-suppliers-daily', '0 15 * * *', 'select analytics.ds7300_notify_all()')
 where not exists (select 1 from cron.job where jobname = 'dup-suppliers-daily');
