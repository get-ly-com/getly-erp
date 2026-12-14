-- 6010 Invoice number gaps.
--
-- Tax auditors read numbers in order and ask about every hole. For each numbering series this finds:
--   gaps          numbers missing from the running sequence, with what the audit log says happened to them
--   duplicates    two documents whose numbers differ only in case, spacing or leading zeros (INV-0005 and inv-5)
--   out of order  a document dated earlier than the one numbered just before it (more than 3 days back)
--   voids         invoices voided, and till or shop orders cancelled, with no reason on record
-- Series checked (nothing new is stored, no new table, no new audit):
--   invoices        accounting.invoices.invoice_number, one series per prefix
--   credit notes    accounting.credit_notes.credit_number, one series per prefix
--   receipts        commerce.orders.number. Till and online orders share ONE counter (commerce.next_number), so the till
--                   receipts are checked together with the shop orders: a missing number is a missing order of either kind.
-- A number's series is its text before the last run of digits; the digits are its place in the series, so INV-2026-001 and
-- INV-001 are different series. A series is only read as a running sequence when it has 5 or more documents and they fill at
-- least 30% of their own number range (imports, SAMPLE-... and hand-typed numbers are not sequences). Numbers without trailing
-- digits are not read. Number reuse is already handled by the app: the next number is highest + 1, so a deleted last document
-- is not a gap. A missing number is "explained" only when accounting.audit_log shows that document deleted as a draft.
-- Reused: accounting.audit_log (who deleted what, who voided), commerce.orders.cancel_reason, accounting.credit_notes.reason.
-- Rules only, no AI. Read only. Owners, admins and accountants (analytics.ceo_role).
--
-- Credit notes: voiding one stores no reason anywhere (accounting.void_credit_note takes none), so voided credit notes are
-- not counted as "voided without a reason".

create or replace function analytics.ig_build(p_tenant uuid, p_today date, p_days int)
returns jsonb language sql stable security definer set search_path to '' as $$
with p as (select p_today - p_days as since),
raw as (
  select 'invoice'::text dt, i.invoice_number num_text, i.invoice_date dd, i.id, i.customer_name party, i.amount amt,
         i.status = 'void' voided,
         coalesce(nullif(btrim(oo.cancel_reason), ''),
                  case when i.description ~* '(void|cancel|duplicate|mistake|wrong|error|replace|re-?issue|re-?bill|incorrect|not a real|test)'
                       then i.description end) why
    from accounting.invoices i
    left join lateral (select o.cancel_reason from commerce.orders o
                        where o.tenant_id = i.tenant_id and o.invoice_id = i.id order by o.created_at limit 1) oo on true
   where i.tenant_id = p_tenant
  union all
  select 'credit_note', c.credit_number, c.credit_date, c.id, i.customer_name, c.amount, c.voided_at is not null, c.reason
    from accounting.credit_notes c join accounting.invoices i on i.id = c.invoice_id
   where c.tenant_id = p_tenant
  union all
  select 'receipt', o.number::text, (o.created_at at time zone 'utc')::date, o.id, o.customer_name, o.total,
         o.status = 'cancelled', nullif(btrim(o.cancel_reason), '')
    from commerce.orders o where o.tenant_id = p_tenant
),
docs as (
  select r.dt, r.num_text, r.dd, r.id, r.party, r.amt, r.voided, r.why,
         m[1] prefix, length(m[2]) width, m[2]::bigint num,
         r.dt || '|' || upper(regexp_replace(m[1], '\s', '', 'g')) series
    from raw r, lateral regexp_match(r.num_text, '^\s*(.*?)(\d{1,15})\s*$') m
   where m is not null and upper(btrim(m[1])) not like 'SAMPLE%'
),
stat as (
  select series, dt, count(distinct num) n, min(num) lo, max(num) hi, min(prefix) prefix,
         count(distinct num)::numeric / (max(num) - min(num) + 1) fill
    from docs group by series, dt
),
seq as (select *, n >= 5 and fill >= 0.3 is_seq from stat),
one as (select distinct on (series, num) * from docs order by series, num, num_text),
-- ---- gaps
nb as (
  select o.*, lead(o.num) over w nxt_num, lead(o.num_text) over w nxt_text, lead(o.dd) over w nxt_dd,
         lead(o.party) over w nxt_party
    from one o join seq s on s.series = o.series and s.is_seq
  window w as (partition by o.series order by o.num)
),
gp as (
  select nb.*, nxt_num - num - 1 cnt from nb, p
   where nxt_num - num > 1 and greatest(dd, nxt_dd) >= p.since
),
del as (
  select a.created_at, a.user_email, a.changes->>'status' st,
         case a.table_name when 'invoices' then 'invoice' else 'credit_note' end || '|' || upper(regexp_replace(m[1], '\s', '', 'g')) series,
         m[2]::bigint num
    from accounting.audit_log a,
         lateral regexp_match(coalesce(a.changes->>'invoice_number', a.changes->>'credit_number'), '^\s*(.*?)(\d{1,15})\s*$') m
   where a.tenant_id = p_tenant and a.action = 'delete' and a.table_name in ('invoices', 'credit_notes') and m is not null
),
gx as (
  select g.*, d.n_del, d.n_issued, d.last_at, d.by_user
    from gp g
    left join lateral (
      select count(distinct x.num) n_del, count(distinct x.num) filter (where coalesce(x.st, '') <> 'draft') n_issued,
             max(x.created_at) last_at, (array_agg(x.user_email order by x.created_at desc))[1] by_user
        from del x where x.series = g.series and x.num > g.num and x.num < g.nxt_num) d on true
),
gap_rows as (
  select g.dt, g.dd, g.cnt,
    case when g.cnt = 1 or g.cnt is null then g.prefix || lpad((g.num + 1)::text, g.width, '0')
         else g.prefix || lpad((g.num + 1)::text, g.width, '0') || ' to ' || g.prefix || lpad((g.nxt_num - 1)::text, g.width, '0') end missing,
    case when g.dt = 'receipt' then 'unexplained'
         when coalesce(g.n_del, 0) = 0 then 'unexplained'
         when g.n_del >= g.cnt and coalesce(g.n_issued, 0) = 0 then 'explained'
         else 'review' end status,
    jsonb_build_object(
      'doc_type', g.dt, 'missing', g.prefix || lpad((g.num + 1)::text, g.width, '0')
         || case when g.cnt > 1 then ' to ' || g.prefix || lpad((g.nxt_num - 1)::text, g.width, '0') else '' end,
      'count', g.cnt,
      'before', jsonb_build_object('number', g.num_text, 'date', g.dd, 'party', g.party, 'id', g.id),
      'after', jsonb_build_object('number', g.nxt_text, 'date', g.nxt_dd, 'party', g.nxt_party),
      'days_apart', g.nxt_dd - g.dd,
      'deleted_count', coalesce(g.n_del, 0),
      'status', case when g.dt = 'receipt' or coalesce(g.n_del, 0) = 0 then 'unexplained'
                     when g.n_del >= g.cnt and coalesce(g.n_issued, 0) = 0 then 'explained' else 'review' end,
      'explanation',
        case
          when g.dt = 'receipt' then 'Till and shop orders are not written to the audit log, so nothing shows what happened to this number.'
          when coalesce(g.n_del, 0) = 0 then 'The audit log has no record of this number being deleted. It may have been skipped, removed outside the app, or deleted before the audit log began.'
          when g.n_del >= g.cnt and coalesce(g.n_issued, 0) = 0 then format('Deleted as a draft on %s by %s.', to_char(g.last_at, 'FMDD Mon YYYY'), coalesce(g.by_user, 'a user'))
          when g.n_del >= g.cnt then format('Deleted on %s by %s, and at least one was an issued document, not a draft.', to_char(g.last_at, 'FMDD Mon YYYY'), coalesce(g.by_user, 'a user'))
          else format('Only %s of %s missing numbers are in the audit log as deleted (last on %s by %s).', g.n_del, g.cnt, to_char(g.last_at, 'FMDD Mon YYYY'), coalesce(g.by_user, 'a user'))
        end
        || format(' Nearest documents: %s (%s, %s) and %s (%s, %s).', g.num_text, to_char(g.dd, 'FMDD Mon YYYY'), coalesce(nullif(g.party, ''), 'no name'),
                  g.nxt_text, to_char(g.nxt_dd, 'FMDD Mon YYYY'), coalesce(nullif(g.nxt_party, ''), 'no name'))
    ) j
  from gx g
),
-- ---- duplicates: same series and place, different spelling
dup as (
  select d.series, d.dt, d.num, max(d.dd) max_dd,
         jsonb_agg(jsonb_build_object('number', d.num_text, 'date', d.dd, 'party', d.party, 'amount', d.amt, 'id', d.id) order by d.dd, d.num_text) docs
    from docs d join seq s on s.series = d.series
   group by d.series, d.dt, d.num
  having count(distinct d.num_text) > 1 and max(d.dd) >= (select since from p)
),
-- ---- out of order
ord as (
  select o.*, lag(o.num) over w pv_num, lag(o.num_text) over w pv_text, lag(o.dd) over w pv_dd, lag(o.party) over w pv_party,
         lead(o.dd) over w nx_dd
    from one o join seq s on s.series = o.series and s.is_seq
  window w as (partition by o.series order by o.num)
),
oo as (
  select o.*, o.pv_dd - o.dd days_back from ord o, p
   where o.pv_dd is not null and o.dd < o.pv_dd - 3 and o.dd >= p.since
),
-- ---- voided with no reason (invoices; till and shop orders)
vd as (
  select d.*, a.user_email by_user, a.created_at at_time
    from docs d cross join p
    left join lateral (select x.user_email, x.created_at from accounting.audit_log x
                        where x.tenant_id = p_tenant and x.table_name = 'invoices' and x.action = 'update' and x.row_id = d.id::text
                          and x.changes->'status'->>'to' = 'void' order by x.created_at desc limit 1) a on d.dt = 'invoice'
   where d.voided and d.why is null and d.dt in ('invoice', 'receipt') and d.dd >= p.since
),
-- ---- results
cnt as (
  select (select count(*) from gap_rows where status = 'unexplained') g_un,
         (select count(*) from gap_rows where status = 'review') g_rev,
         (select count(*) from gap_rows where status = 'explained') g_ok,
         (select count(*) from dup) n_dup, (select count(*) from oo) n_ord, (select count(*) from vd) n_void,
         (select count(*) from raw) n_docs, (select count(*) from docs) n_read
)
select jsonb_build_object(
  'today', p_today, 'days', p_days,
  'counts', jsonb_build_object('gaps_unexplained', c.g_un, 'gaps_review', c.g_rev, 'gaps_explained', c.g_ok,
      'duplicates', c.n_dup, 'out_of_order', c.n_ord, 'voided_no_reason', c.n_void,
      'documents', c.n_docs, 'unread_numbers', c.n_docs - c.n_read),
  'status', case when c.g_un + c.g_rev + c.n_dup + c.n_ord + c.n_void > 0 then 'attention'
                 when c.n_read = 0 then 'empty' else 'clean' end,
  'series', coalesce((select jsonb_agg(jsonb_build_object('doc_type', s.dt, 'prefix', s.prefix, 'count', s.n,
        'lowest', s.lo, 'highest', s.hi, 'sequence', s.is_seq) order by s.dt, s.series) from seq s), '[]'),
  'gaps', coalesce((select jsonb_agg(j order by dd desc) from (select j, dd from gap_rows order by dd desc limit 50) z), '[]'),
  'duplicates', coalesce((select jsonb_agg(jsonb_build_object('doc_type', dt, 'docs', docs) order by max_dd desc)
                            from (select * from dup order by max_dd desc limit 50) z), '[]'),
  'out_of_order', coalesce((select jsonb_agg(jsonb_build_object('doc_type', dt, 'number', num_text, 'date', dd, 'party', party,
      'days_back', days_back, 'previous', jsonb_build_object('number', pv_text, 'date', pv_dd, 'party', pv_party),
      'explanation', case when nx_dd is not null and nx_dd < pv_dd - 3
          then format('%s is dated %s, later than %s and the documents after it, so %s may be the one with the wrong date.', pv_text, to_char(pv_dd, 'FMDD Mon YYYY'), num_text, pv_text)
          else format('%s is dated %s, which is %s day%s before %s (%s), the document numbered just before it.', num_text, to_char(dd, 'FMDD Mon YYYY'), days_back,
                      case when days_back = 1 then '' else 's' end, pv_text, to_char(pv_dd, 'FMDD Mon YYYY')) end) order by dd desc)
      from (select * from oo order by dd desc limit 50) z), '[]'),
  'voids', coalesce((select jsonb_agg(jsonb_build_object('doc_type', dt, 'number', num_text, 'date', dd, 'party', party, 'amount', amt, 'id', id,
      'voided_by', by_user, 'voided_on', at_time::date,
      'explanation', case when dt = 'invoice'
          then 'Voided with no reason on the invoice or its order.' || coalesce(format(' Voided on %s by %s.', to_char(at_time, 'FMDD Mon YYYY'), by_user), '')
          else 'Cancelled with no reason recorded.' end) order by dd desc)
      from (select * from vd order by dd desc limit 50) z), '[]')
) from cnt c
$$;

-- What the card calls
create or replace function analytics.invoice_gaps(p_tenant uuid, p_days int default 365)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
begin
  perform analytics.ceo_role(p_tenant);
  return analytics.ig_build(p_tenant, current_date, least(greatest(coalesce(p_days, 365), 30), 1100));
end $$;

-- Daily: tell the owners once a week while there are gaps with no explanation, duplicates, or documents out of order.
create or replace function analytics.invoice_gaps_notify_all()
returns int language plpgsql volatile security definer set search_path to '' as $$
declare t record; r jsonb; c jsonb; n int := 0; v_key text := to_char(current_date, 'IYYY-IW');
begin
  for t in
    select distinct m.tenant_id from public.tenant_members m
     where m.role = 'owner'
       and exists (select 1 from accounting.invoices i where i.tenant_id = m.tenant_id and i.invoice_date >= current_date - 90)
  loop
    begin
      r := analytics.ig_build(t.tenant_id, current_date, 90);
      c := r->'counts';
      if (c->>'gaps_unexplained')::int + (c->>'gaps_review')::int + (c->>'duplicates')::int + (c->>'out_of_order')::int > 0 then
        insert into crm.notifications (tenant_id, user_id, title, body, link, dedupe_key, category)
        select t.tenant_id, o.user_id, 'Invoice numbers need a look',
               format('In the last 90 days: %s missing number%s with no clear reason, %s duplicate%s, %s out of date order, %s voided without a reason.',
                      (c->>'gaps_unexplained')::int + (c->>'gaps_review')::int,
                      case when (c->>'gaps_unexplained')::int + (c->>'gaps_review')::int = 1 then '' else 's' end,
                      c->>'duplicates', case when (c->>'duplicates')::int = 1 then '' else 's' end,
                      c->>'out_of_order', c->>'voided_no_reason'),
               '/dashboard/accounting/tax-returns#invoice-gaps', 'invoicegaps:' || v_key, 'insights'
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

revoke all on function analytics.ig_build(uuid, date, int), analytics.invoice_gaps_notify_all() from public, anon, authenticated;
revoke all on function analytics.invoice_gaps(uuid, int) from public, anon;
grant execute on function analytics.invoice_gaps(uuid, int) to authenticated;

select cron.schedule('invoice-gaps-daily', '32 8 * * *', 'select analytics.invoice_gaps_notify_all()')
 where not exists (select 1 from cron.job where jobname = 'invoice-gaps-daily');
