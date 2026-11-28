-- 1635: Customer 360 on the CRM company page.
-- One read-only function that gathers what other modules hold about a CRM company: money owed and paid,
-- open deals and quotes, shop orders, subscriptions, field jobs and agreements, projects, support tickets
-- and chats, contracts, and the latest 20 events across them. Rules only, no AI, nothing is written.
--
-- How records are matched to the company (the same links the app already uses, see crm.billing):
--   * accounting customers = crm.companies.customer_id plus crm.contacts.customer_id of the company's people
--   * people = crm.contacts where company_id is the company
--   * invoices, subscriptions, shop orders, field jobs/agreements, projects, contracts: by those customer ids;
--     field jobs/agreements also by contact; projects also by company_id; jobs and contracts also by deal
--   * support tickets and chats: by contact; when a ticket/chat has no contact, by exact email (lower-case)
--     against the people's and linked customers' emails. Shop orders with no customer also match by email.
--     Email matches are marked "via": "email".
--   Nothing is matched by name.
--
-- Access: caller must be a member; crm.view must not be denied; the company must be visible to the caller
-- (own-records-only rules respected). Each section appears only when its module's view permission is not
-- denied (crm, commerce, subscriptions, field, projects, chat, revenue). Money (accounting) appears only for
-- owners, admins and accountants whose accounting.view is not denied, or anyone given accounting.view
-- explicitly (same rule as analytics.ceo_role). Own-only scopes on deals, activities, tickets, chats and
-- contracts are applied.
-- Additive only. Undo: supabase/rollback/1635_customer_360_down.sql

create or replace function crm.customer_360(p_tenant uuid, p_company uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare
  v_uid uuid := auth.uid();
  v_role text;
  v_company crm.companies;
  v_crm_own uuid[];
  v_chat_own uuid[];
  v_rev_own uuid[];
  v_money boolean;
  v_shop boolean;
  v_subs boolean;
  v_field boolean;
  v_projects boolean;
  v_chat boolean;
  v_contracts boolean;
  v_customers uuid[];
  v_contacts uuid[];
  v_emails text[];
  v_deals uuid[];
  v_out jsonb;
begin
  if v_uid is null then raise exception 'Not found' using errcode = '42501'; end if;
  v_role := access.base_role(p_tenant, v_uid);
  if v_role is null then raise exception 'Not found' using errcode = '42501'; end if;
  perform access.check(p_tenant, false, true, 'You cannot open this customer');
  if access.gate(p_tenant, 'crm.view') = 'deny' then
    raise exception '%', access.deny_message(p_tenant, 'crm.view') using errcode = '42501';
  end if;

  -- Own-records-only scopes (null = no restriction), mirroring the access_own row policies.
  if p_tenant in (select r.t from access.restricted_tenants('crm.view') r) then
    v_crm_own := array(select v_uid union select o.u from access.visible_owners('crm.view') o where o.t = p_tenant);
  end if;
  if p_tenant in (select r.t from access.restricted_tenants('chat.view') r) then
    v_chat_own := array(select v_uid union select o.u from access.visible_owners('chat.view') o where o.t = p_tenant);
  end if;
  if p_tenant in (select r.t from access.restricted_tenants('revenue.view') r) then
    v_rev_own := array(select v_uid union select o.u from access.visible_owners('revenue.view') o where o.t = p_tenant);
  end if;

  select * into v_company from crm.companies where id = p_company and tenant_id = p_tenant;
  if v_company.id is null or (v_crm_own is not null and not coalesce(v_company.owner_id = any (v_crm_own), false)) then
    raise exception 'Not found' using errcode = '42501';
  end if;

  v_money := access.gate(p_tenant, 'accounting.view') = 'allow'
    or (v_role in ('owner', 'admin', 'accountant') and access.gate(p_tenant, 'accounting.view') <> 'deny');
  v_shop := access.gate(p_tenant, 'commerce.view') <> 'deny';
  v_subs := access.gate(p_tenant, 'subscriptions.view') <> 'deny';
  v_field := access.gate(p_tenant, 'field.view') <> 'deny';
  v_projects := access.gate(p_tenant, 'projects.view') <> 'deny';
  v_chat := access.gate(p_tenant, 'chat.view') <> 'deny';
  v_contracts := access.gate(p_tenant, 'revenue.view') <> 'deny';

  -- Links (used for matching only; rows are shown under each section's own rules).
  v_customers := array(
    select v_company.customer_id where v_company.customer_id is not null
    union
    select k.customer_id from crm.contacts k where k.tenant_id = p_tenant and k.company_id = p_company and k.customer_id is not null);
  v_contacts := array(select k.id from crm.contacts k where k.tenant_id = p_tenant and k.company_id = p_company);
  v_emails := array(
    select lower(btrim(k.email)) from crm.contacts k where k.tenant_id = p_tenant and k.company_id = p_company and coalesce(btrim(k.email), '') <> ''
    union
    select lower(btrim(c.email)) from accounting.customers c where c.tenant_id = p_tenant and c.id = any (v_customers) and coalesce(btrim(c.email), '') <> '');
  v_deals := array(select d.id from crm.deals d where d.tenant_id = p_tenant and d.company_id = p_company);

  v_out := jsonb_build_object(
    'company', jsonb_build_object('id', v_company.id, 'name', v_company.name),
    'linked', jsonb_build_object('customers', cardinality(v_customers), 'contacts', cardinality(v_contacts), 'emails', cardinality(v_emails)),
    'can', jsonb_build_object('money', v_money, 'shop', v_shop, 'subscriptions', v_subs, 'field', v_field,
      'projects', v_projects, 'support', v_chat, 'contracts', v_contracts));

  -- Money
  if v_money then
    v_out := v_out || jsonb_build_object('money', (
      with posted as (
        select i.* from accounting.invoices i
        where i.tenant_id = p_tenant and i.customer_id = any (v_customers) and i.status in ('sent', 'partial', 'paid')
      ), open_inv as (
        select p.*, p.base_amount - p.base_settled as owed from posted p where p.base_amount - p.base_settled > 0.005
      )
      select jsonb_build_object(
        'customers', coalesce((select jsonb_agg(jsonb_build_object('id', c.id, 'name', c.name, 'credit_limit', c.credit_limit,
            'terms_days', t.terms_days) order by c.name)
          from accounting.customers c left join accounting.customer_credit_terms t on t.customer_id = c.id and t.tenant_id = p_tenant
          where c.tenant_id = p_tenant and c.id = any (v_customers)), '[]'::jsonb),
        'invoiced', (select coalesce(sum(base_amount), 0) from posted),
        'paid', (select coalesce(sum(base_settled), 0) from posted),
        'owed', (select coalesce(sum(owed), 0) from open_inv),
        'open_count', (select count(*) from open_inv),
        'overdue', (select coalesce(sum(owed), 0) from open_inv where due_date < current_date),
        'overdue_count', (select count(*) from open_inv where due_date < current_date),
        'oldest_overdue_days', (select max(current_date - due_date) from open_inv where due_date < current_date),
        'avg_days_to_pay', (select round(avg(greatest(paid_at::date - invoice_date, 0)))::int from posted
          where status = 'paid' and paid_at is not null and invoice_date is not null),
        'paid_count', (select count(*) from posted where status = 'paid' and paid_at is not null and invoice_date is not null),
        'credit_limit', (select sum(c.credit_limit) from accounting.customers c where c.tenant_id = p_tenant and c.id = any (v_customers) and c.credit_limit > 0),
        'open', coalesce((select jsonb_agg(jsonb_build_object('id', id, 'number', invoice_number, 'due_date', due_date,
            'amount', amount, 'currency', currency, 'balance', amount - amount_paid - amount_credited,
            'overdue', due_date < current_date) order by due_date nulls last)
          from (select * from open_inv order by due_date nulls last limit 5) x), '[]'::jsonb))));
  end if;

  -- Deals and quotes (crm.view already checked)
  v_out := v_out || jsonb_build_object('deals', (
    with d as (
      select d.id, d.title, d.value, d.expected_close, s.name as stage
      from crm.deals d join crm.stages s on s.id = d.stage_id
      where d.tenant_id = p_tenant and d.company_id = p_company and s.kind = 'open'
        and (v_crm_own is null or d.owner_id = any (v_crm_own))
    )
    select jsonb_build_object('count', (select count(*) from d), 'value', (select coalesce(sum(value), 0) from d),
      'items', coalesce((select jsonb_agg(jsonb_build_object('id', id, 'title', title, 'value', value, 'stage', stage,
        'expected_close', expected_close, 'late', expected_close < current_date) order by expected_close nulls last)
        from (select * from d order by expected_close nulls last limit 5) x), '[]'::jsonb))));

  v_out := v_out || jsonb_build_object('quotes', (
    with q as (
      select q.id, q.quote_number, q.status, q.total, q.valid_until from crm.quotes q
      where q.tenant_id = p_tenant and q.status in ('draft', 'sent')
        and (q.company_id = p_company or q.contact_id = any (v_contacts) or q.deal_id = any (v_deals))
    )
    select jsonb_build_object('count', (select count(*) from q), 'value', (select coalesce(sum(total), 0) from q),
      'items', coalesce((select jsonb_agg(jsonb_build_object('id', id, 'number', quote_number, 'status', status, 'total', total,
        'valid_until', valid_until, 'expired', valid_until < current_date) order by valid_until nulls last)
        from (select * from q order by valid_until nulls last limit 5) x), '[]'::jsonb))));

  -- Shop orders
  if v_shop then
    v_out := v_out || jsonb_build_object('shop', (
      with o as (
        select o.*, case when o.customer_id = any (v_customers) then 'customer' else 'email' end as via
        from commerce.orders o
        where o.tenant_id = p_tenant
          and (o.customer_id = any (v_customers) or (o.customer_id is null and lower(btrim(o.email)) = any (v_emails)))
      )
      select jsonb_build_object('count', (select count(*) from o),
        'spent', (select coalesce(sum(total - coalesce(refunded, 0)), 0) from o where status not in ('cancelled', 'refunded', 'new')),
        'last_order', (select max(created_at) from o),
        'items', coalesce((select jsonb_agg(jsonb_build_object('id', id, 'number', number, 'status', status, 'total', total,
          'currency', currency, 'created_at', created_at, 'via', via) order by created_at desc)
          from (select * from o order by created_at desc limit 5) x), '[]'::jsonb))));
  end if;

  -- Subscriptions
  if v_subs then
    v_out := v_out || jsonb_build_object('subscriptions', (
      with s as (
        select s.* from billing.subscriptions s where s.tenant_id = p_tenant and s.customer_id = any (v_customers)
      )
      select jsonb_build_object('count', (select count(*) from s),
        'live', (select count(*) from s where status in ('active', 'past_due')),
        'mrr', (select coalesce(sum(mrr), 0) from s where status in ('active', 'past_due')),
        'items', coalesce((select jsonb_agg(jsonb_build_object('id', id, 'number', number, 'status', status, 'mrr', mrr,
          'currency', currency, 'next_billing_date', next_billing_date, 'end_date', end_date)
          order by (status in ('active', 'past_due', 'paused')) desc, created_at desc)
          from (select * from s order by (status in ('active', 'past_due', 'paused')) desc, created_at desc limit 5) x), '[]'::jsonb))));
  end if;

  -- Field service
  if v_field then
    v_out := v_out || jsonb_build_object('field', (
      with j as (
        select j.* from field.jobs j
        where j.tenant_id = p_tenant
          and (j.customer_id = any (v_customers) or j.contact_id = any (v_contacts) or j.deal_id = any (v_deals))
      ), a as (
        select a.* from field.agreements a
        where a.tenant_id = p_tenant and (a.customer_id = any (v_customers) or a.contact_id = any (v_contacts))
      )
      select jsonb_build_object(
        'open_jobs', (select count(*) from j where status not in ('completed', 'cancelled')),
        'completed_jobs', (select count(*) from j where status = 'completed'),
        'last_completed', (select max(completed_at) from j where status = 'completed'),
        'avg_rating', (select round(avg(rating), 1) from j where rating is not null),
        'jobs', coalesce((select jsonb_agg(jsonb_build_object('id', id, 'number', number, 'title', title, 'status', status,
          'scheduled_start', scheduled_start, 'completed_at', completed_at)
          order by (status not in ('completed', 'cancelled')) desc, coalesce(scheduled_start, created_at) desc)
          from (select * from j order by (status not in ('completed', 'cancelled')) desc, coalesce(scheduled_start, created_at) desc limit 5) x), '[]'::jsonb),
        'agreements', coalesce((select jsonb_agg(jsonb_build_object('id', id, 'number', number, 'title', title, 'status', status,
          'next_visit', next_visit, 'ends_on', ends_on) order by (status = 'active') desc, next_visit nulls last)
          from (select * from a order by (status = 'active') desc, next_visit nulls last limit 5) x), '[]'::jsonb))));
  end if;

  -- Projects
  if v_projects then
    v_out := v_out || jsonb_build_object('projects', (
      with p as (
        select p.* from projects.projects p
        where p.tenant_id = p_tenant and (p.company_id = p_company or p.customer_id = any (v_customers))
      )
      select jsonb_build_object('count', (select count(*) from p),
        'open', (select count(*) from p where status in ('planned', 'active', 'on_hold')),
        'items', coalesce((select jsonb_agg(jsonb_build_object('id', id, 'number', number, 'name', name, 'status', status,
          'end_date', end_date) order by (status in ('planned', 'active', 'on_hold')) desc, created_at desc)
          from (select * from p order by (status in ('planned', 'active', 'on_hold')) desc, created_at desc limit 5) x), '[]'::jsonb))));
  end if;

  -- Support: tickets and chats
  if v_chat then
    v_out := v_out || jsonb_build_object('support', (
      with t as (
        select t.*, case when t.contact_id = any (v_contacts) then 'contact' else 'email' end as via
        from chat.tickets t
        where t.tenant_id = p_tenant and t.merged_into is null
          and (t.contact_id = any (v_contacts) or (t.contact_id is null and lower(btrim(t.customer_email)) = any (v_emails)))
          and (v_chat_own is null or t.assigned_to = any (v_chat_own))
      ), c as (
        select c.*, case when c.contact_id = any (v_contacts) then 'contact' else 'email' end as via
        from chat.conversations c
        where c.tenant_id = p_tenant
          and (c.contact_id = any (v_contacts) or (c.contact_id is null and lower(btrim(c.visitor_email)) = any (v_emails)))
          and (v_chat_own is null or c.assigned_to = any (v_chat_own))
      )
      select jsonb_build_object(
        'open_tickets', (select count(*) from t where status in ('new', 'in_progress', 'waiting')),
        'tickets_total', (select count(*) from t),
        'open_chats', (select count(*) from c where status in ('open', 'waiting')),
        'chats_total', (select count(*) from c),
        'last_contact', (select max(x) from (
          select greatest(created_at, last_customer_at, last_agent_at) as x from t
          union all select greatest(created_at, last_message_at) from c) z),
        'avg_rating', (select round(avg(r), 1) from (
          select csat_rating::numeric as r from t where csat_rating is not null
          union all select rating::numeric from c where rating is not null) z),
        'ratings', (select count(*) from (
          select 1 from t where csat_rating is not null union all select 1 from c where rating is not null) z),
        'tickets', coalesce((select jsonb_agg(jsonb_build_object('id', id, 'number', number, 'subject', subject, 'status', status,
          'priority', priority, 'created_at', created_at, 'via', via)
          order by (status in ('new', 'in_progress', 'waiting')) desc, created_at desc)
          from (select * from t order by (status in ('new', 'in_progress', 'waiting')) desc, created_at desc limit 5) x), '[]'::jsonb),
        'chats', coalesce((select jsonb_agg(jsonb_build_object('id', id, 'status', status, 'last_message', left(last_message, 120),
          'last_message_at', last_message_at, 'via', via) order by coalesce(last_message_at, created_at) desc)
          from (select * from c order by coalesce(last_message_at, created_at) desc limit 5) x), '[]'::jsonb))));
  end if;

  -- Contracts
  if v_contracts then
    v_out := v_out || jsonb_build_object('contracts', (
      with k as (
        select k.* from revenue.contracts k
        where k.tenant_id = p_tenant and (k.customer_id = any (v_customers) or k.deal_id = any (v_deals))
          and (v_rev_own is null or k.owner_id = any (v_rev_own))
      )
      select jsonb_build_object('count', (select count(*) from k),
        'current', (select count(*) from k where status not in ('expired', 'terminated')),
        'next_end', (select min(end_date) from k where status = 'active' and end_date >= current_date),
        'items', coalesce((select jsonb_agg(jsonb_build_object('id', id, 'number', number, 'title', title, 'status', status,
          'value', value, 'currency', currency, 'end_date', end_date, 'auto_renew', auto_renew,
          'notice_by', case when end_date is not null and notice_days is not null then end_date - notice_days end)
          order by (status not in ('expired', 'terminated')) desc, end_date nulls last)
          from (select * from k order by (status not in ('expired', 'terminated')) desc, end_date nulls last limit 5) x), '[]'::jsonb))));
  end if;

  -- Timeline: latest 20 events from the sections this viewer may see.
  v_out := v_out || jsonb_build_object('timeline', coalesce((
    select jsonb_agg(jsonb_build_object('at', e.at, 'module', e.module, 'title', e.title, 'href', e.href) order by e.at desc)
    from (
      select * from (
        select a.created_at::timestamptz as at, 'crm' as module,
          initcap(coalesce(a.kind, 'note')) || ': ' || coalesce(nullif(a.subject, ''), 'no subject') as title,
          '/dashboard/crm/company/' || p_company as href
        from crm.activities a
        where a.tenant_id = p_tenant and (a.company_id = p_company or a.contact_id = any (v_contacts) or a.deal_id = any (v_deals))
          and (v_crm_own is null or a.owner_id = any (v_crm_own))
        union all
        select d.created_at::timestamptz, 'crm', 'Deal opened: ' || coalesce(d.title, 'untitled'), '/dashboard/crm/deal/' || d.id
        from crm.deals d where d.tenant_id = p_tenant and d.company_id = p_company and (v_crm_own is null or d.owner_id = any (v_crm_own))
        union all
        select d.closed_at::timestamptz, 'crm', 'Deal closed: ' || coalesce(d.title, 'untitled'), '/dashboard/crm/deal/' || d.id
        from crm.deals d where d.tenant_id = p_tenant and d.company_id = p_company and d.closed_at is not null
          and (v_crm_own is null or d.owner_id = any (v_crm_own))
        union all
        select q.created_at::timestamptz, 'crm', 'Quote ' || coalesce(q.quote_number, '') || ' (' || q.status || ')', '/dashboard/crm/quote/' || q.id
        from crm.quotes q where q.tenant_id = p_tenant
          and (q.company_id = p_company or q.contact_id = any (v_contacts) or q.deal_id = any (v_deals))
        union all
        select i.invoice_date::timestamptz, 'accounting', 'Invoice ' || i.invoice_number || ' issued', '/dashboard/accounting/invoice/' || i.id
        from accounting.invoices i where v_money and i.tenant_id = p_tenant and i.customer_id = any (v_customers)
          and i.status in ('sent', 'partial', 'paid') and i.invoice_date is not null
        union all
        select i.paid_at::timestamptz, 'accounting', 'Invoice ' || i.invoice_number || ' paid', '/dashboard/accounting/invoice/' || i.id
        from accounting.invoices i where v_money and i.tenant_id = p_tenant and i.customer_id = any (v_customers)
          and i.status = 'paid' and i.paid_at is not null
        union all
        select o.created_at, 'shop', 'Order #' || o.number || ' (' || o.status || ')', '/dashboard/shop/orders?id=' || o.id
        from commerce.orders o where v_shop and o.tenant_id = p_tenant
          and (o.customer_id = any (v_customers) or (o.customer_id is null and lower(btrim(o.email)) = any (v_emails)))
        union all
        select coalesce(s.activated_at, s.created_at), 'subscriptions', 'Subscription #' || s.number || ' started', '/dashboard/subscriptions/' || s.id
        from billing.subscriptions s where v_subs and s.tenant_id = p_tenant and s.customer_id = any (v_customers)
        union all
        select s.ended_at, 'subscriptions', 'Subscription #' || s.number || ' ended', '/dashboard/subscriptions/' || s.id
        from billing.subscriptions s where v_subs and s.tenant_id = p_tenant and s.customer_id = any (v_customers) and s.ended_at is not null
        union all
        select j.created_at, 'field', 'Job #' || j.number || ' booked: ' || coalesce(j.title, 'untitled'), '/dashboard/field/jobs/' || j.id
        from field.jobs j where v_field and j.tenant_id = p_tenant
          and (j.customer_id = any (v_customers) or j.contact_id = any (v_contacts) or j.deal_id = any (v_deals))
        union all
        select j.completed_at, 'field', 'Job #' || j.number || ' completed', '/dashboard/field/jobs/' || j.id
        from field.jobs j where v_field and j.tenant_id = p_tenant and j.completed_at is not null
          and (j.customer_id = any (v_customers) or j.contact_id = any (v_contacts) or j.deal_id = any (v_deals))
        union all
        select p.created_at::timestamptz, 'projects', 'Project ' || coalesce(p.number || ' ', '') || p.name || ' created', '/dashboard/projects/' || p.id
        from projects.projects p where v_projects and p.tenant_id = p_tenant and (p.company_id = p_company or p.customer_id = any (v_customers))
        union all
        select t.created_at, 'support', 'Ticket #' || t.number || ': ' || coalesce(t.subject, 'no subject'), '/dashboard/chat/tickets?t=' || t.id
        from chat.tickets t where v_chat and t.tenant_id = p_tenant and t.merged_into is null
          and (t.contact_id = any (v_contacts) or (t.contact_id is null and lower(btrim(t.customer_email)) = any (v_emails)))
          and (v_chat_own is null or t.assigned_to = any (v_chat_own))
        union all
        select c.created_at, 'support', 'Chat started', '/dashboard/chat?c=' || c.id
        from chat.conversations c where v_chat and c.tenant_id = p_tenant
          and (c.contact_id = any (v_contacts) or (c.contact_id is null and lower(btrim(c.visitor_email)) = any (v_emails)))
          and (v_chat_own is null or c.assigned_to = any (v_chat_own))
        union all
        select k.signed_at, 'contracts', 'Contract #' || k.number || ' signed: ' || coalesce(k.title, 'untitled'), '/dashboard/revenue/contracts/' || k.id
        from revenue.contracts k where v_contracts and k.tenant_id = p_tenant and k.signed_at is not null
          and (k.customer_id = any (v_customers) or k.deal_id = any (v_deals))
          and (v_rev_own is null or k.owner_id = any (v_rev_own))
      ) all_events
      where at is not null and at <= now() + interval '1 day'
      order by at desc
      limit 20
    ) e), '[]'::jsonb));

  return v_out;
end;
$$;

revoke all on function crm.customer_360(uuid, uuid) from public, anon;
grant execute on function crm.customer_360(uuid, uuid) to authenticated;

notify pgrst, 'reload schema';
