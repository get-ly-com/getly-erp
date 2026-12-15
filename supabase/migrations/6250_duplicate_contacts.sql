-- 6250 Duplicate customer and supplier finder.
--
-- Data quality (932, analytics.data_quality) already flags a single record as "same name / same email / same tax number as
-- another customer or supplier" and counts it against the data score. It does not say WHICH record it matches, does not
-- normalise phone numbers, does not catch near-identical names, and does not show what is owed on each side. This pairs the
-- records up and shows both sides next to each other. Reused from 932: the tax number rule (letters and digits only, upper
-- case) and the email rule (trimmed, lower case). crm.duplicates only covers CRM contacts and leads, not the accounts
-- customers (accounting.customers) and suppliers (accounting.vendors) that invoices and bills point at.
--
-- A pair is listed when its score is 60 or more. Signals (the best one sets the base score, each extra signal adds 5, max 99):
--   same tax number         95   letters and digits only, 5 or more characters, not a run of one character
--   same email              85   exact address, trimmed and lower case; 55 when it is a shared mailbox (listed only together with another signal) (info@, sales@, accounts@...)
--   same phone              75   digits only, last 9 digits compared so +971 50 123 4567 matches 050 123 4567; 7+ digits, not one repeated digit
--   same name               70   after dropping case, punctuation, "the", "and" and company suffixes (Ltd, LLC, Inc, FZE, GmbH...)
--   similar name            sim x 100 - 25   pg_trgm similarity of 0.80 or more on the cleaned names (only when pg_trgm is installed, else same name only);
--                                            the numbers in the two names must be identical, so "Branch 1" and "Branch 2" are not a pair
-- Lookalikes that are NOT flagged: two records with different tax numbers are different legal entities, so a pair whose only
-- signals are the name is dropped, and any other pair loses 30 points; a name-only pair where both records have an email and
-- the emails differ loses 10; a pair where both records are inactive is skipped.
-- For each side: what is still owed (open invoices for a customer, unpaid bills for a supplier, base currency), the number of
-- documents, the last document date. "Split" = both records have documents, so the balance sits across two accounts.
-- Read only: nothing is merged or changed. Rules only, no AI. Owners, admins and accountants (analytics.ceo_role).
-- A weekly job (Monday 09:40 UTC) tells owners once a week when a likely duplicate (score 80 or more) exists.

-- Cleaned name: lower case, no punctuation, no filler words or company suffixes
create or replace function analytics.dc_norm_name(p_name text)
returns text language sql immutable set search_path to '' as $$
  select btrim(regexp_replace(s4, '\s+', ' ', 'g'))
    from (select regexp_replace(s3, '\m(the|and|ltd|limited|llc|inc|incorporated|co|company|corp|corporation|pvt|private|plc|gmbh|sarl|fze|fzco|fzc|llp|sdn|bhd|pty|trading)\M', ' ', 'g') s4
            from (select regexp_replace(s2, '[^[:alnum:]]+', ' ', 'g') s3
                    from (select replace(s1, '&', ' and ') s2
                            from (select regexp_replace(lower(coalesce(p_name, '')), '\ml\.?\s*l\.?\s*c\M\.?', ' ', 'g') s1) a) b) c) d
$$;

create or replace function analytics.dc_tax_key(p_tax text)
returns text language sql immutable set search_path to '' as $$
  select case when length(k) >= 5 and k !~ '^(.)\1*$' then k end
    from (select upper(regexp_replace(coalesce(p_tax, ''), '[^0-9A-Za-z]', '', 'g')) k) x
$$;

create or replace function analytics.dc_email_key(p_email text)
returns text language sql immutable set search_path to '' as $$
  select case when k ~ '^[^@[:space:]]+@[^@[:space:]]+\.[^@[:space:]]{2,}$' then k end
    from (select lower(btrim(coalesce(p_email, ''))) k) x
$$;

create or replace function analytics.dc_email_shared(p_key text)
returns boolean language sql immutable set search_path to '' as $$
  select split_part(coalesce(p_key, ''), '@', 1) in
    ('info', 'sales', 'admin', 'accounts', 'accounting', 'finance', 'billing', 'contact', 'hello', 'office', 'support', 'enquiries', 'inquiries', 'mail', 'team', 'hr', 'procurement', 'purchasing')
$$;

create or replace function analytics.dc_phone_key(p_phone text)
returns text language sql immutable set search_path to '' as $$
  select case when length(d) >= 7 and d !~ '^(.)\1*$' then right(d, 9) end
    from (select regexp_replace(regexp_replace(coalesce(p_phone, ''), '[^0-9]', '', 'g'), '^0+', '') d) x
$$;

-- The numbers inside a cleaned name, in order ("branch 12 north 3" -> "12,3")
create or replace function analytics.dc_name_numbers(p_norm text)
returns text language sql immutable set search_path to '' as $$
  select coalesce(string_agg(m[1], ',' order by o), '')
    from regexp_matches(coalesce(p_norm, ''), '[0-9]+', 'g') with ordinality as t(m, o)
$$;

-- Name similarity from pg_trgm when it is installed (wherever it lives), otherwise null (then only identical cleaned names match)
do $do$
declare v_schema text;
begin
  select n.nspname into v_schema from pg_extension e join pg_namespace n on n.oid = e.extnamespace where e.extname = 'pg_trgm';
  if v_schema is not null then
    execute format($f$create or replace function analytics.dc_sim(a text, b text) returns numeric
      language sql immutable set search_path to '' as $b$ select %I.similarity(a, b)::numeric $b$$f$, v_schema);
  else
    execute $f$create or replace function analytics.dc_sim(a text, b text) returns numeric
      language sql immutable set search_path to '' as $b$ select null::numeric $b$$f$;
  end if;
end $do$;

-- Every likely pair of one kind ('customer' or 'supplier') in one company. No role check: callers are dup_contacts and the weekly job.
create or replace function analytics.dc_pairs(p_tenant uuid, p_kind text)
returns table (a_id uuid, b_id uuid, reasons text[], score int, similarity numeric, tax_conflict boolean)
language sql stable security definer set search_path to '' as $$
  with src as (
    select c.id, c.name, c.email, c.phone, c.tax_number, coalesce(c.is_active, true) active
      from accounting.customers c where p_kind = 'customer' and c.tenant_id = p_tenant
    union all
    select v.id, v.name, v.email, v.phone, v.tax_number, coalesce(v.is_active, true)
      from accounting.vendors v where p_kind = 'supplier' and v.tenant_id = p_tenant),
  k as (
    select s.id, s.active, n.norm, analytics.dc_email_key(s.email) ek, analytics.dc_phone_key(s.phone) pk, analytics.dc_tax_key(s.tax_number) tk
      from src s, lateral (select analytics.dc_norm_name(s.name) norm) n),
  cand as (
    select a.id aid, b.id bid from k a join k b on a.tk = b.tk and a.id < b.id
    union select a.id, b.id from k a join k b on a.ek = b.ek and a.id < b.id
    union select a.id, b.id from k a join k b on a.pk = b.pk and a.id < b.id
    union select a.id, b.id from k a join k b on a.norm = b.norm and a.norm <> '' and a.id < b.id
    union select a.id, b.id from k a join k b
            on left(a.norm, 2) = left(b.norm, 2) and a.id < b.id and length(a.norm) >= 4 and length(b.norm) >= 4
           and abs(length(a.norm) - length(b.norm)) <= 6
         where (select count(*) from k) <= 3000 and analytics.dc_sim(a.norm, b.norm) >= 0.8),
  sig as (
    select c.aid, c.bid, a.active or b.active either_active,
           a.tk is not null and a.tk = b.tk tax_same,
           a.ek is not null and a.ek = b.ek email_same,
           a.pk is not null and a.pk = b.pk phone_same,
           a.norm <> '' and a.norm = b.norm name_same,
           a.norm <> b.norm and analytics.dc_sim(a.norm, b.norm) >= 0.8
             and analytics.dc_name_numbers(a.norm) = analytics.dc_name_numbers(b.norm) name_alike,
           analytics.dc_sim(a.norm, b.norm) sim,
           a.tk is not null and b.tk is not null and a.tk <> b.tk tax_diff,
           a.ek is not null and b.ek is not null and a.ek <> b.ek email_diff,
           coalesce(a.ek = b.ek and analytics.dc_email_shared(a.ek), false) mailbox
      from cand c join k a on a.id = c.aid join k b on b.id = c.bid),
  sc as (
    select s.*,
           array_remove(array[
             case when tax_same then 'tax_number' end,
             case when email_same then 'email' end,
             case when phone_same then 'phone' end,
             case when name_same then 'name' when name_alike then 'similar_name' end], null) rs,
           greatest(
             case when tax_same then 95 else 0 end,
             case when email_same then (case when mailbox then 55 else 85 end) else 0 end,
             case when phone_same then 75 else 0 end,
             case when name_same then 70 else 0 end,
             case when name_alike then round(100 * sim)::int - 25 else 0 end) base
      from sig s)
  select aid, bid, rs,
         least(99, base + 5 * (cardinality(rs) - 1) - (case when tax_diff then 30 else 0 end)
                   - (case when email_diff and not (tax_same or email_same or phone_same) then 10 else 0 end))::int,
         round(sim, 2), tax_diff
    from sc
   where either_active and cardinality(rs) > 0
     and not (tax_diff and not (email_same or phone_same))
     and least(99, base + 5 * (cardinality(rs) - 1) - (case when tax_diff then 30 else 0 end)
                   - (case when email_diff and not (tax_same or email_same or phone_same) then 10 else 0 end)) >= 60
$$;

-- Both sides of every pair, with what is owed and how many documents each has. No role check.
create or replace function analytics.dc_kind(p_tenant uuid, p_kind text, p_limit int)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare v_out jsonb;
begin
  with pr as materialized (select * from analytics.dc_pairs(p_tenant, p_kind)),
  ids as (select a_id id from pr union select b_id from pr),
  rec as (
    select c.id, c.name, c.email, c.phone, c.tax_number, coalesce(c.is_active, true) active, c.created_at
      from accounting.customers c where p_kind = 'customer' and c.tenant_id = p_tenant and c.id in (select id from ids)
    union all
    select v.id, v.name, v.email, v.phone, v.tax_number, coalesce(v.is_active, true), v.created_at
      from accounting.vendors v where p_kind = 'supplier' and v.tenant_id = p_tenant and v.id in (select id from ids)),
  docs as (
    select i.customer_id id, count(*)::int n, max(coalesce(i.invoice_date, i.created_at::date)) last_on,
           coalesce(sum(case when i.status not in ('draft', 'paid')
             then greatest(i.amount - coalesce(i.amount_paid, 0) - coalesce(i.amount_credited, 0), 0)
                  * coalesce(nullif(i.base_amount, 0) / nullif(i.amount, 0), nullif(i.exchange_rate, 0), 1) end), 0) open_amt
      from accounting.invoices i
     where p_kind = 'customer' and i.tenant_id = p_tenant and i.status <> 'void' and i.customer_id in (select id from ids)
     group by i.customer_id
    union all
    select b.vendor_id, count(*)::int, max(b.bill_date),
           coalesce(sum(case when b.status not in ('draft', 'paid')
             then greatest(b.amount - coalesce(b.amount_paid, 0), 0)
                  * coalesce(nullif(b.base_amount, 0) / nullif(b.amount, 0), nullif(b.exchange_rate, 0), 1) end), 0)
      from accounting.bills b
     where p_kind = 'supplier' and b.tenant_id = p_tenant and b.status <> 'void' and b.vendor_id in (select id from ids)
     group by b.vendor_id),
  side as (
    select r.id, jsonb_build_object('id', r.id, 'name', r.name, 'email', nullif(btrim(r.email), ''), 'phone', nullif(btrim(r.phone), ''),
             'tax_number', nullif(btrim(r.tax_number), ''), 'active', r.active, 'created_at', r.created_at::date,
             'documents', coalesce(d.n, 0), 'last_document', d.last_on, 'open_balance', round(coalesce(d.open_amt, 0), 2)) j,
           coalesce(d.n, 0) n, coalesce(d.open_amt, 0) open_amt
      from rec r left join docs d on d.id = r.id),
  full_ as (
    select p.*, sa.j aj, sb.j bj, sa.open_amt + sb.open_amt combined, (sa.n > 0 and sb.n > 0) split
      from pr p join side sa on sa.id = p.a_id join side sb on sb.id = p.b_id),
  ranked as (select f.*, row_number() over (order by f.score desc, f.combined desc, f.a_id, f.b_id) rn from full_ f)
  select jsonb_build_object(
    'pairs', (select count(*) from ranked),
    'likely', (select count(*) from ranked where score >= 80),
    'split', (select count(*) from ranked where split),
    'combined_open', round(coalesce((select sum(combined) from ranked), 0), 2),
    'rows', coalesce((select jsonb_agg(jsonb_build_object(
        'a', aj, 'b', bj, 'reasons', to_jsonb(reasons), 'score', score,
        'confidence', case when score >= 80 then 'high' else 'medium' end,
        'name_similarity', similarity, 'different_tax_numbers', tax_conflict,
        'split', split, 'combined_open', round(combined, 2)) order by rn)
      from ranked where rn <= p_limit), '[]'::jsonb))
    into v_out;
  return v_out;
end $$;

-- The whole answer for one company. No role check.
create or replace function analytics.dc_build(p_tenant uuid, p_limit int default 50)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare v_c jsonb; v_s jsonb;
begin
  v_c := analytics.dc_kind(p_tenant, 'customer', greatest(1, least(coalesce(p_limit, 50), 200)));
  v_s := analytics.dc_kind(p_tenant, 'supplier', greatest(1, least(coalesce(p_limit, 50), 200)));
  return jsonb_build_object(
    'currency', coalesce(accounting.base_currency(p_tenant), 'USD'), 'as_of', current_date,
    'customers', v_c, 'suppliers', v_s,
    'pairs', (v_c->>'pairs')::int + (v_s->>'pairs')::int,
    'likely', (v_c->>'likely')::int + (v_s->>'likely')::int,
    'search', case when analytics.dc_sim('a', 'a') is null then 'exact names only (pg_trgm is not installed)' else 'exact and similar names' end);
end $$;

-- What the card calls
create or replace function analytics.dup_contacts(p_tenant uuid, p_limit int default 50)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
begin
  perform analytics.ceo_role(p_tenant);
  return analytics.dc_build(p_tenant, p_limit);
end $$;

-- Weekly: tell each owner once a week when a likely duplicate (score 80 or more) exists.
create or replace function analytics.dup_contacts_notify_all()
returns int language plpgsql volatile security definer set search_path to '' as $$
declare t record; g jsonb; n int := 0; v_key text := to_char(current_date, 'IYYY-IW'); v_body text; v_top jsonb; v_kind text;
begin
  for t in
    select distinct o.tenant_id from public.tenant_members o
     where o.role = 'owner'
       and (exists (select 1 from accounting.customers c where c.tenant_id = o.tenant_id)
         or exists (select 1 from accounting.vendors v where v.tenant_id = o.tenant_id))
  loop
    begin
      g := analytics.dc_build(t.tenant_id, 5);
      if (g->>'likely')::int > 0 then
        v_kind := case when (g->'customers'->>'likely')::int > 0 then 'customers' else 'suppliers' end;
        v_top := g->v_kind->'rows'->0;
        v_body := concat_ws(' and ',
            case when (g->'customers'->>'likely')::int > 0 then (g->'customers'->>'likely') || ' likely duplicate customer' || case when g->'customers'->>'likely' = '1' then '' else 's' end end,
            case when (g->'suppliers'->>'likely')::int > 0 then (g->'suppliers'->>'likely') || ' likely duplicate supplier' || case when g->'suppliers'->>'likely' = '1' then '' else 's' end end)
          || format('. Most likely: %s and %s (%s).', v_top->'a'->>'name', v_top->'b'->>'name',
               replace(replace(replace(replace(replace(v_top->>'reasons', '"', ''), '[', ''), ']', ''), '_', ' '), ',', ', '));
        insert into crm.notifications (tenant_id, user_id, title, body, link, dedupe_key, category)
        select t.tenant_id, o.user_id, 'Possible duplicate customers or suppliers', v_body,
               '/dashboard/analytics/ceo#duplicate-contacts', 'dupcontacts:' || v_key, 'insights'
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

revoke all on function analytics.dc_norm_name(text), analytics.dc_tax_key(text), analytics.dc_email_key(text),
  analytics.dc_email_shared(text), analytics.dc_phone_key(text), analytics.dc_name_numbers(text), analytics.dc_sim(text, text),
  analytics.dc_pairs(uuid, text), analytics.dc_kind(uuid, text, int), analytics.dc_build(uuid, int),
  analytics.dup_contacts_notify_all() from public, anon, authenticated;
revoke all on function analytics.dup_contacts(uuid, int) from public, anon;
grant execute on function analytics.dup_contacts(uuid, int) to authenticated;

select cron.schedule('dup-contacts-weekly', '40 9 * * 1', 'select analytics.dup_contacts_notify_all()')
 where not exists (select 1 from cron.job where jobname = 'dup-contacts-weekly');
