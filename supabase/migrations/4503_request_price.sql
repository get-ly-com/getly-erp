-- 4503: "Get your price" at the end of the five-screen start (/start).
--   * core.request_price(company, brief) puts a lead into the sales desk's CRM (scored by the CRM's own
--     rules, with the readable brief as its note) and keeps the full brief in core.price_requests.
--   * The sales desk is the ErpJoy company that sells ErpJoy (GETLY AI, where Discovery and outreach run).
--   * Only a member of the new company can ask, at most once an hour per company.
-- Undo: supabase/rollback/4503_request_price_down.sql (leads already created stay in the CRM).

create or replace function core.sales_desk()
returns uuid language sql immutable security invoker set search_path to '' as $$
  select '865f0186-bde5-40c4-9ca3-e53aa8f2e9f4'::uuid;  -- GETLY AI: change here to move price requests
$$;

-- The CRM keeps only the custom fields a company defined, so the structured brief lives here
create table if not exists core.price_requests (
  id uuid primary key default gen_random_uuid(),
  company_id uuid not null references public.tenants (id) on delete cascade,
  lead_id uuid,
  requested_by uuid,
  brief jsonb not null,
  created_at timestamptz not null default now()
);
create index if not exists price_requests_company_idx on core.price_requests (company_id, created_at desc);
alter table core.price_requests enable row level security;  -- no policies: read and written only through functions
revoke all on core.price_requests from public, anon, authenticated;

create or replace function core.request_price(p_tenant uuid, p_brief jsonb)
returns uuid language plpgsql security definer set search_path to '' as $$
declare
  v_name text := left(btrim(coalesce(p_brief->>'contact_name', '')), 120);
  v_email text := lower(left(btrim(coalesce(p_brief->>'email', '')), 200));
  v_phone text := left(regexp_replace(coalesce(p_brief->>'phone', ''), '[^0-9+]', '', 'g'), 20);
  v_size text := coalesce(p_brief->>'size', '');
  v_lead uuid;
begin
  perform accounting.require_member(p_tenant);
  if jsonb_typeof(p_brief) <> 'object' or length(p_brief::text) > 20000 then raise exception 'The request is too large'; end if;
  if v_name = '' then raise exception 'Please add your name'; end if;
  if v_phone = '' and v_email = '' then raise exception 'Add a WhatsApp number or an email so we can reach you'; end if;
  if v_email <> '' and v_email !~ '^[^@[:space:]]+@[^@[:space:]]+\.[^@[:space:]]+$' then raise exception 'That email doesn''t look right'; end if;
  if exists (select 1 from core.price_requests where company_id = p_tenant and created_at > now() - interval '1 hour') then
    raise exception 'We already have your request. A specialist will be in touch shortly';
  end if;

  insert into crm.leads (tenant_id, name, email, phone, company_name, source, campaign, notes, country, industry, employees)
  values (core.sales_desk(), v_name, nullif(v_email, ''), nullif(v_phone, ''), left(coalesce(p_brief->>'company', ''), 200),
          'Self-serve signup', 'price-request', left(coalesce(p_brief->>'note', ''), 4000),
          left(nullif(p_brief->>'country', ''), 2), left(nullif(p_brief->>'trade_name', ''), 200),
          case v_size when 'Just me' then 1 when '2-10' then 10 when '11-50' then 50 when '51-200' then 200 when '201-1000' then 1000 when '1000+' then 1000 end)
  returning id into v_lead;

  insert into core.price_requests (company_id, lead_id, requested_by, brief) values (p_tenant, v_lead, auth.uid(), p_brief);
  return v_lead;
end;
$$;

revoke all on function core.sales_desk(), core.request_price(uuid, jsonb) from public, anon, authenticated;
grant execute on function core.request_price(uuid, jsonb) to authenticated;
