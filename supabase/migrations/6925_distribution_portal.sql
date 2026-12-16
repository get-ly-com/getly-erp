-- 6925 Distributor portal. A signed-in user is a distributor when distributors.user_id
-- matches, or on first sign-in when their verified auth email matches an active/paused
-- distributor with no user yet (claimed once). Every function only touches that
-- distributor's own rows.

create or replace function distribution._me() returns uuid
language plpgsql security definer set search_path = '' as $$
declare v_id uuid; v_email text;
begin
  if auth.uid() is null then raise exception 'Please sign in' using errcode = '42501'; end if;
  select id into v_id from distribution.distributors
    where user_id = auth.uid() and status in ('active','paused','dormant');
  if v_id is not null then return v_id; end if;

  select lower(email) into v_email from auth.users where id = auth.uid() and email_confirmed_at is not null;
  if v_email is null then raise exception 'Not a distributor account' using errcode = '42501'; end if;
  update distribution.distributors set user_id = auth.uid(), updated_at = now()
    where lower(email) = v_email and user_id is null and status in ('active','paused','dormant')
    returning id into v_id;
  if v_id is null then raise exception 'Not a distributor account' using errcode = '42501'; end if;
  return v_id;
end $$;

create or replace function distribution._touch(p_id uuid) returns void
language sql security definer set search_path = '' as $$
  update distribution.distributors set last_activity_at = now(),
    status = case when status = 'dormant' then 'active' else status end
  where id = p_id;
$$;

create or replace function distribution.portal_overview() returns jsonb
language plpgsql security definer set search_path = '' as $$
declare v uuid := distribution._me();
begin
  perform distribution._touch(v);
  return jsonb_build_object(
    'me', (select jsonb_build_object('company_name', d.company_name, 'status', d.status, 'tier', tr.name,
        'commission_pct', tr.commission_pct, 'recurring_pct', tr.recurring_pct,
        'next_tier', (select jsonb_build_object('name', n.name, 'min_annual_revenue', n.min_annual_revenue,
            'min_active_customers', n.min_active_customers)
          from distribution.tiers n where n.rank = tr.rank + 1),
        'won_12m', (select coalesce(sum(annual_value),0) from distribution.deals
          where distributor_id = v and stage = 'won' and closed_at > now() - interval '12 months'),
        'customers_12m', (select count(*) from distribution.deals
          where distributor_id = v and stage = 'won' and closed_at > now() - interval '12 months'),
        'countries', (select coalesce(array_agg(distinct country), '{}') from distribution.territories where distributor_id = v))
      from distribution.distributors d join distribution.tiers tr on tr.code = d.tier where d.id = v),
    'leads', (select coalesce(jsonb_agg(jsonb_build_object('id', id, 'company_name', company_name, 'country', country,
        'trade', trade, 'est_value', est_value, 'status', status, 'routed_at', routed_at) order by routed_at desc), '[]')
      from distribution.leads where distributor_id = v and status in ('routed','accepted')),
    'deals', (select coalesce(jsonb_agg(jsonb_build_object('id', id, 'customer_name', customer_name, 'country', country,
        'stage', stage, 'annual_value', annual_value, 'protected_until', protected_until) order by stage_changed_at desc), '[]')
      from distribution.deals where distributor_id = v),
    'commissions', (select jsonb_build_object(
        'accrued', coalesce(sum(amount) filter (where status = 'accrued'), 0),
        'approved', coalesce(sum(amount) filter (where status = 'approved'), 0),
        'paid', coalesce(sum(amount) filter (where status = 'paid'), 0))
      from distribution.commissions where distributor_id = v),
    'payouts', (select coalesce(jsonb_agg(jsonb_build_object('amount', amount, 'currency', currency, 'status', status,
        'created_at', created_at, 'paid_at', paid_at) order by created_at desc), '[]')
      from distribution.payouts where distributor_id = v)
  );
end $$;

-- Accept a routed lead (turns it into a protected deal) or hand it back to the pool.
create or replace function distribution.portal_lead(p_lead uuid, p_action text) returns void
language plpgsql security definer set search_path = '' as $$
declare v uuid := distribution._me(); l distribution.leads;
begin
  select * into l from distribution.leads where id = p_lead and distributor_id = v and status = 'routed' for update;
  if not found then raise exception 'Lead not found'; end if;
  if p_action = 'accept' then
    update distribution.leads set status = 'accepted' where id = p_lead;
    insert into distribution.deals (distributor_id, lead_id, customer_name, country, annual_value)
      values (v, p_lead, l.company_name, l.country, l.est_value);
  elsif p_action = 'return' then
    update distribution.leads set status = 'returned', distributor_id = null where id = p_lead;
  else raise exception 'Unknown action';
  end if;
  insert into distribution.autopilot_log (action, subject_id, detail)
    values ('lead_' || p_action || 'ed', p_lead, jsonb_build_object('distributor', v));
  perform distribution._touch(v);
end $$;

-- Register a deal the distributor found themselves. Blocked if another distributor
-- already protects a deal with the same customer name in that country.
create or replace function distribution.portal_register_deal(p_customer text, p_country text, p_annual_value numeric)
returns uuid language plpgsql security definer set search_path = '' as $$
declare v uuid := distribution._me(); v_id uuid; v_c text := upper(trim(coalesce(p_country,'')));
begin
  if length(trim(coalesce(p_customer,''))) < 2 then raise exception 'Enter the customer name'; end if;
  if v_c !~ '^[A-Z]{2}$' then raise exception 'Country must be a 2-letter code'; end if;
  if coalesce(p_annual_value, 0) < 0 or p_annual_value > 100000000 then raise exception 'Check the deal value'; end if;
  if exists (select 1 from distribution.deals where country = v_c and lower(customer_name) = lower(trim(p_customer))
      and distributor_id <> v and stage not in ('lost') and (stage = 'won' or protected_until > now())) then
    raise exception 'This customer is already registered by another partner';
  end if;
  insert into distribution.deals (distributor_id, customer_name, country, annual_value)
    values (v, trim(p_customer), v_c, coalesce(p_annual_value, 0)) returning id into v_id;
  perform distribution._touch(v);
  return v_id;
end $$;

-- Move a deal along. Won deals are final here (admin handles changes after a win).
create or replace function distribution.portal_deal_stage(p_deal uuid, p_stage text) returns void
language plpgsql security definer set search_path = '' as $$
declare v uuid := distribution._me();
begin
  if p_stage not in ('registered','demo','proposal','won','lost') then raise exception 'Unknown stage'; end if;
  update distribution.deals set stage = p_stage, stage_changed_at = now(),
    closed_at = case when p_stage in ('won','lost') then now() else null end
  where id = p_deal and distributor_id = v and stage <> 'won';
  if not found then raise exception 'Deal not found or already won'; end if;
  update distribution.leads l set status = case when p_stage = 'won' then 'won' when p_stage = 'lost' then 'lost' else l.status end
    from distribution.deals d where d.id = p_deal and l.id = d.lead_id;
  perform distribution._touch(v);
end $$;

revoke all on function distribution._me(), distribution._touch(uuid) from public, anon, authenticated;
grant execute on function distribution.portal_overview(), distribution.portal_lead(uuid, text),
  distribution.portal_register_deal(text, text, numeric), distribution.portal_deal_stage(uuid, text) to authenticated;
