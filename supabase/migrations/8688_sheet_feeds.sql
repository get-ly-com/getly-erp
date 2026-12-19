-- 8688 Live sheet feeds: a secret link that returns a report as CSV, for Google Sheets =IMPORTDATA(url)
-- and Excel "Get Data > From Web".
--
--   accounting.sheet_feeds      one row per feed: name, report, period rule, sha256 of the secret token (the token
--                               itself is never stored), who made it, revoked or not, last used, use count.
--   accounting.sheet_feed_uses  every request against a feed: when, caller address, outcome, rows. Append-only.
--
-- Managers (accounting.require_manager) create, list and revoke feeds. The token is shown once, at creation.
-- The serving function takes the token HASH, finds the feed and tenant itself, and is granted to service_role only
-- (frontend/pages/api/sheets/[token].ts calls it with the service role key on the server).
--
-- Export guard (8660) is obeyed on every serve: the feed's creator must still be a member whose role is in
-- export_roles; max_rows_per_export and max_rows_per_day (counted for the creator) stop the feed (nobody is there
-- to approve, so over-limit always blocks); every serve and every stop goes to security.export_log, allowed serves
-- also to accounting.data_exports, stops raise a 'bulk_export' threat alert. Feeds carry no emails, phones,
-- bank, card, salary or ID columns. Watermark rule adds a last line naming the feed and its owner.
--
-- Rate limit: 60 requests per feed per rolling hour, counted in sheet_feed_uses under a row lock.
--
-- NOT APPLIED. Live database apply needs the founder's yes. Needs 8660 (export guard) and 8600 (threat alerts).

create table if not exists accounting.sheet_feeds (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  name text not null check (length(btrim(name)) between 1 and 80),
  report text not null check (report in ('trial_balance', 'profit_and_loss', 'balance_sheet', 'open_invoices', 'open_bills')),
  period text not null default 'this_year' check (period in ('this_month', 'last_month', 'this_quarter', 'this_year',
    'last_year', 'last_12_months', 'last_12_months_by_month')),
  token_hash text not null unique check (token_hash ~ '^[0-9a-f]{64}$'),
  created_by uuid not null references auth.users(id) on delete cascade,
  created_at timestamptz not null default now(),
  revoked_at timestamptz,
  revoked_by uuid,
  last_used_at timestamptz,
  use_count bigint not null default 0
);
create index if not exists sheet_feeds_tenant on accounting.sheet_feeds (tenant_id, created_at desc);

create table if not exists accounting.sheet_feed_uses (
  id bigint generated always as identity primary key,
  feed_id uuid not null references accounting.sheet_feeds(id) on delete cascade,
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  ip text,
  outcome text not null check (outcome in ('served', 'rate_limited', 'blocked')),
  row_count int not null default 0,
  reason text,
  created_at timestamptz not null default now()
);
create index if not exists sheet_feed_uses_feed_time on accounting.sheet_feed_uses (feed_id, created_at desc);

create or replace function accounting.sheet_feed_uses_append_only() returns trigger language plpgsql set search_path to '' as $$
begin
  raise exception 'The feed log cannot be changed';
end $$;
drop trigger if exists sheet_feed_uses_no_change on accounting.sheet_feed_uses;
create trigger sheet_feed_uses_no_change before update on accounting.sheet_feed_uses
  for each row execute function accounting.sheet_feed_uses_append_only();

alter table accounting.sheet_feeds enable row level security;
alter table accounting.sheet_feed_uses enable row level security;
revoke all on accounting.sheet_feeds, accounting.sheet_feed_uses from public, anon, authenticated;

-- ---------- Manage (signed-in managers) ----------

create or replace function accounting.sheet_feed_create(p_tenant uuid, p_name text, p_report text, p_period text default 'this_year')
returns jsonb language plpgsql security definer set search_path to '' as $$
declare
  v_role text := accounting.require_manager(p_tenant);
  v_rules jsonb := security.export_rules_of(p_tenant);
  v_token text := encode(extensions.gen_random_bytes(32), 'hex');
  v_id uuid;
begin
  if not (v_role = any (array(select jsonb_array_elements_text(v_rules -> 'export_roles')))) then
    raise exception 'Your role is not allowed to export data in this company' using errcode = '42501';
  end if;
  if (select count(*) from accounting.sheet_feeds f where f.tenant_id = p_tenant and f.revoked_at is null) >= 50 then
    raise exception 'A company can have up to 50 live feeds. Revoke one first';
  end if;
  insert into accounting.sheet_feeds (tenant_id, name, report, period, token_hash, created_by)
  values (p_tenant, btrim(left(coalesce(p_name, ''), 80)), p_report, coalesce(nullif(p_period, ''), 'this_year'),
          encode(sha256(convert_to(v_token, 'UTF8')), 'hex'), auth.uid())
  returning id into v_id;
  -- The token leaves the database only here, once.
  return jsonb_build_object('id', v_id, 'token', v_token);
end $$;

create or replace function accounting.sheet_feed_list(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
begin
  perform accounting.require_manager(p_tenant);
  return coalesce((select jsonb_agg(jsonb_build_object('id', f.id, 'name', f.name, 'report', f.report, 'period', f.period,
      'created_at', f.created_at, 'created_by', u.email, 'last_used_at', f.last_used_at, 'use_count', f.use_count,
      'revoked_at', f.revoked_at) order by f.revoked_at nulls first, f.created_at desc)
    from accounting.sheet_feeds f left join auth.users u on u.id = f.created_by
    where f.tenant_id = p_tenant), '[]'::jsonb);
end $$;

create or replace function accounting.sheet_feed_revoke(p_tenant uuid, p_feed uuid)
returns jsonb language plpgsql security definer set search_path to '' as $$
begin
  perform accounting.require_manager(p_tenant);
  update accounting.sheet_feeds f set revoked_at = now(), revoked_by = auth.uid()
   where f.id = p_feed and f.tenant_id = p_tenant and f.revoked_at is null;
  if not found then raise exception 'not found'; end if;
  return jsonb_build_object('ok', true);
end $$;

-- ---------- Report bodies (internal) ----------

create or replace function accounting.sheet_feed_range(p_period text, out d_from date, out d_to date)
language sql stable set search_path to '' as $$
  select case p_period
      when 'this_month' then date_trunc('month', current_date)::date
      when 'last_month' then (date_trunc('month', current_date) - interval '1 month')::date
      when 'this_quarter' then date_trunc('quarter', current_date)::date
      when 'last_year' then (date_trunc('year', current_date) - interval '1 year')::date
      when 'this_year' then date_trunc('year', current_date)::date
      else (date_trunc('month', current_date) - interval '11 months')::date end,
    case p_period
      when 'last_month' then (date_trunc('month', current_date) - interval '1 day')::date
      when 'last_year' then (date_trunc('year', current_date) - interval '1 day')::date
      else current_date end;
$$;

-- Returns {header: [...], rows: [[...], ...]}
create or replace function accounting.sheet_feed_body(p_tenant uuid, p_report text, p_period text)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare
  r record;
begin
  select * into r from accounting.sheet_feed_range(p_period);
  if p_report = 'trial_balance' then
    return jsonb_build_object('header', jsonb_build_array('Code', 'Account', 'Type', 'Debit', 'Credit'),
      'rows', coalesce((select jsonb_agg(jsonb_build_array(a.code, a.name, a.type,
          greatest(t.net, 0), greatest(-t.net, 0)) order by a.code)
        from accounting.accounts a
        join (select l.account_id, round(sum(l.debit - l.credit), 2) net
                from accounting.journal_lines l join accounting.journal_entries e on e.id = l.entry_id
               where l.tenant_id = p_tenant and e.tenant_id = p_tenant and e.entry_date <= r.d_to
               group by l.account_id) t on t.account_id = a.id
        where a.tenant_id = p_tenant and t.net <> 0), '[]'::jsonb));
  elsif p_report = 'profit_and_loss' and p_period = 'last_12_months_by_month' then
    return jsonb_build_object('header', jsonb_build_array('Month', 'Code', 'Account', 'Type', 'Amount'),
      'rows', coalesce((select jsonb_agg(jsonb_build_array(to_char(m.month, 'YYYY-MM'), a.code, a.name, a.type, m.amount)
          order by m.month, a.type desc, a.code)
        from (select date_trunc('month', e.entry_date)::date as month, l.account_id,
                     round(sum(l.credit - l.debit), 2) amount
                from accounting.journal_lines l join accounting.journal_entries e on e.id = l.entry_id
               where l.tenant_id = p_tenant and e.tenant_id = p_tenant and e.entry_date between r.d_from and r.d_to
               group by 1, 2) m
        join accounting.accounts a on a.id = m.account_id and a.tenant_id = p_tenant
        where a.type in ('revenue', 'expense') and m.amount <> 0), '[]'::jsonb));
  elsif p_report = 'profit_and_loss' then
    return jsonb_build_object('header', jsonb_build_array('From', 'To', 'Code', 'Account', 'Type', 'Amount'),
      'rows', coalesce((select jsonb_agg(jsonb_build_array(r.d_from, r.d_to, a.code, a.name, a.type, t.amount)
          order by a.type desc, a.code)
        from (select l.account_id, round(sum(l.credit - l.debit), 2) amount
                from accounting.journal_lines l join accounting.journal_entries e on e.id = l.entry_id
               where l.tenant_id = p_tenant and e.tenant_id = p_tenant and e.entry_date between r.d_from and r.d_to
               group by 1) t
        join accounting.accounts a on a.id = t.account_id and a.tenant_id = p_tenant
        where a.type in ('revenue', 'expense') and t.amount <> 0), '[]'::jsonb));
  elsif p_report = 'balance_sheet' then
    -- Assets as debit balances, liabilities and equity as credit balances; profit not yet closed shown as one line.
    return jsonb_build_object('header', jsonb_build_array('As of', 'Section', 'Code', 'Account', 'Balance'),
      'rows', coalesce((select jsonb_agg(x.row order by x.ord, x.code) from (
          select case a.type when 'asset' then 1 when 'liability' then 2 else 3 end ord, a.code,
                 jsonb_build_array(r.d_to, a.type, a.code, a.name,
                   case when a.type = 'asset' then t.net else -t.net end) row
            from accounting.accounts a
            join (select l.account_id, round(sum(l.debit - l.credit), 2) net
                    from accounting.journal_lines l join accounting.journal_entries e on e.id = l.entry_id
                   where l.tenant_id = p_tenant and e.tenant_id = p_tenant and e.entry_date <= r.d_to
                   group by 1) t on t.account_id = a.id
           where a.tenant_id = p_tenant and a.type in ('asset', 'liability', 'equity') and t.net <> 0
          union all
          select 4, '', jsonb_build_array(r.d_to, 'equity', '', 'Profit not yet closed',
                 coalesce(round(sum(l.credit - l.debit), 2), 0))
            from accounting.journal_lines l join accounting.journal_entries e on e.id = l.entry_id
            join accounting.accounts a on a.id = l.account_id and a.tenant_id = p_tenant
           where l.tenant_id = p_tenant and e.tenant_id = p_tenant and e.entry_date <= r.d_to
             and a.type in ('revenue', 'expense')) x), '[]'::jsonb));
  elsif p_report = 'open_invoices' then
    return jsonb_build_object('header', jsonb_build_array('Invoice', 'Customer', 'Date', 'Due', 'Currency', 'Amount', 'Paid', 'Open', 'Days overdue'),
      'rows', coalesce((select jsonb_agg(jsonb_build_array(i.invoice_number, i.customer_name, i.invoice_date, i.due_date,
          i.currency, i.amount, coalesce(i.amount_paid, 0) + coalesce(i.amount_credited, 0),
          i.amount - coalesce(i.amount_paid, 0) - coalesce(i.amount_credited, 0),
          greatest(current_date - i.due_date, 0)) order by i.due_date nulls last, i.invoice_number)
        from accounting.invoices i
        where i.tenant_id = p_tenant and i.status in ('sent', 'partial')), '[]'::jsonb));
  elsif p_report = 'open_bills' then
    return jsonb_build_object('header', jsonb_build_array('Bill', 'Supplier ref', 'Date', 'Due', 'Currency', 'Amount', 'Paid', 'Open', 'Days overdue'),
      'rows', coalesce((select jsonb_agg(jsonb_build_array(b.bill_number, b.vendor_ref, b.bill_date, b.due_date,
          b.currency, b.amount, coalesce(b.amount_paid, 0), b.amount - coalesce(b.amount_paid, 0),
          greatest(current_date - b.due_date, 0)) order by b.due_date nulls last, b.bill_number)
        from accounting.bills b
        where b.tenant_id = p_tenant and b.status in ('open', 'partial')), '[]'::jsonb));
  end if;
  raise exception 'Unknown report';
end $$;

-- ---------- Serve (service_role only) ----------
-- Returns {status: 'ok', filename, header, rows} or {status: 'not_found' | 'rate_limited' | 'blocked', message}.
create or replace function accounting.sheet_feed_serve(p_token_hash text, p_ip text default null)
returns jsonb language plpgsql security definer set search_path to '' as $$
declare
  f accounting.sheet_feeds%rowtype;
  v_rules jsonb;
  v_role text;
  v_email text;
  v_body jsonb;
  v_rows int;
  v_today bigint;
  v_why text;
  v_source text;
  v_ip text := left(nullif(btrim(coalesce(p_ip, '')), ''), 64);
begin
  if coalesce(p_token_hash, '') !~ '^[0-9a-f]{64}$' then
    return jsonb_build_object('status', 'not_found', 'message', 'This feed link is not valid');
  end if;
  select * into f from accounting.sheet_feeds s where s.token_hash = p_token_hash and s.revoked_at is null for update;
  if not found then
    return jsonb_build_object('status', 'not_found', 'message', 'This feed link is not valid or was revoked');
  end if;

  if (select count(*) from accounting.sheet_feed_uses u where u.feed_id = f.id and u.outcome = 'served'
        and u.created_at > now() - interval '1 hour') >= 60 then
    insert into accounting.sheet_feed_uses (feed_id, tenant_id, ip, outcome) values (f.id, f.tenant_id, v_ip, 'rate_limited');
    return jsonb_build_object('status', 'rate_limited', 'message', 'This feed was asked for more than 60 times in an hour. Try again later');
  end if;

  v_source := left('sheet_feed:' || f.name, 200);
  v_rules := security.export_rules_of(f.tenant_id);
  select m.role into v_role from public.tenant_members m where m.tenant_id = f.tenant_id and m.user_id = f.created_by;
  select u.email into v_email from auth.users u where u.id = f.created_by;
  v_body := accounting.sheet_feed_body(f.tenant_id, f.report, f.period);
  v_rows := jsonb_array_length(v_body -> 'rows');

  if v_role is null or not (v_role = any (array(select jsonb_array_elements_text(v_rules -> 'export_roles')))) then
    v_why := 'The person who made this feed may no longer export data';
  elsif (v_rules ->> 'max_rows_per_export') is not null and v_rows > (v_rules ->> 'max_rows_per_export')::int then
    v_why := format('The feed has %s rows, over the %s-row export limit', v_rows, v_rules ->> 'max_rows_per_export');
  elsif (v_rules ->> 'max_rows_per_day') is not null then
    select coalesce(sum(l.row_count), 0) into v_today from security.export_log l
     where l.tenant_id = f.tenant_id and l.user_id = f.created_by and l.outcome in ('allowed', 'masked', 'approved')
       and l.created_at >= date_trunc('day', now());
    if v_today + v_rows > (v_rules ->> 'max_rows_per_day')::int then
      v_why := format('Over the daily limit of %s exported rows for the feed owner', v_rules ->> 'max_rows_per_day');
    end if;
  end if;

  if v_why is not null then
    insert into security.export_log (tenant_id, user_id, email, role, source, format, row_count, columns, outcome, reason)
    values (f.tenant_id, f.created_by, v_email, v_role, v_source, 'csv', v_rows,
            security.export_clean_columns(array(select jsonb_array_elements_text(v_body -> 'header'))), 'blocked', v_why);
    insert into accounting.sheet_feed_uses (feed_id, tenant_id, ip, outcome, row_count, reason)
    values (f.id, f.tenant_id, v_ip, 'blocked', v_rows, v_why);
    perform security.export_alert(f.tenant_id, f.created_by, v_email, 'medium', 'Sheet feed stopped by export rules',
      format('Feed "%s" was asked for and stopped', f.name), v_why,
      jsonb_build_object('feed_id', f.id, 'rows', v_rows, 'ip', v_ip),
      'sheet_feed_block:' || f.id || ':' || to_char(now(), 'YYYY-MM-DD'));
    return jsonb_build_object('status', 'blocked', 'message', v_why);
  end if;

  insert into security.export_log (tenant_id, user_id, email, role, source, format, row_count, columns, outcome)
  values (f.tenant_id, f.created_by, v_email, v_role, v_source, 'csv', v_rows,
          security.export_clean_columns(array(select jsonb_array_elements_text(v_body -> 'header'))), 'allowed');
  insert into accounting.data_exports (tenant_id, user_id, user_email, format, tables, row_count)
  values (f.tenant_id, f.created_by, v_email, 'csv', array[v_source], v_rows);
  insert into accounting.sheet_feed_uses (feed_id, tenant_id, ip, outcome, row_count)
  values (f.id, f.tenant_id, v_ip, 'served', v_rows);
  update accounting.sheet_feeds s set last_used_at = now(), use_count = s.use_count + 1 where s.id = f.id;

  return v_body || jsonb_build_object('status', 'ok',
    'filename', regexp_replace(lower(f.name), '[^a-z0-9]+', '-', 'g') || '.csv',
    'watermark', case when coalesce((v_rules ->> 'watermark')::boolean, false)
      then format('Feed "%s" of %s, served %s', f.name, coalesce(v_email, 'unknown'), to_char(now(), 'YYYY-MM-DD HH24:MI "UTC"'))
      end);
end $$;

revoke all on function accounting.sheet_feed_create(uuid, text, text, text), accounting.sheet_feed_list(uuid),
  accounting.sheet_feed_revoke(uuid, uuid), accounting.sheet_feed_range(text), accounting.sheet_feed_body(uuid, text, text),
  accounting.sheet_feed_serve(text, text), accounting.sheet_feed_uses_append_only() from public, anon, authenticated;
grant execute on function accounting.sheet_feed_create(uuid, text, text, text), accounting.sheet_feed_list(uuid),
  accounting.sheet_feed_revoke(uuid, uuid) to authenticated;
grant execute on function accounting.sheet_feed_serve(text, text) to service_role;

notify pgrst, 'reload schema';
