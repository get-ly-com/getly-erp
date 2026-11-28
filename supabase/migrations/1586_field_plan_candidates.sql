-- 1586: Field service - customers to offer a service agreement.
-- Reads the company's own jobs and equipment and lists customers WITHOUT an active or paused agreement who
-- (a) had two or more call-outs (completed jobs not under an agreement) in the last 12 months,
-- (b) own a unit that needed two or more visits in that time, or
-- (c) own a unit whose warranty ended in the last 30 days or ends in the next 90.
-- Each row says why, in plain words, and suggests how often to visit (from the unit's service interval,
-- or yearly). Rules only, no AI, no made-up amounts: revenue is the sum of the real invoices on those jobs.
-- Rebuilt from the Nov 26 "field service godmode" draft (1800/1801), which made a second field_service schema
-- with hard-coded prices and confidence scores and no company checks. This extends the existing field schema.
-- Additive only: one new read-only function. Undo: supabase/rollback/1586_field_plan_candidates_down.sql

create or replace function field.plan_candidates(p_tenant uuid)
returns jsonb
language plpgsql
stable security definer
set search_path to ''
as $$
declare
  v_since timestamptz := now() - interval '12 months';
begin
  perform field.require_member(p_tenant);
  return coalesce((
    with covered as (
      -- customers already on a live agreement, by id and by name
      select a.customer_id, lower(btrim(a.customer_name)) as name_key
      from field.agreements a
      where a.tenant_id = p_tenant and a.status in ('active', 'paused')
    ), calls as (
      select coalesce(j.customer_id::text, lower(btrim(j.customer_name))) as ckey, j.*
      from field.jobs j
      where j.tenant_id = p_tenant and j.status = 'completed' and j.agreement_id is null
        and j.completed_at >= v_since and coalesce(btrim(j.customer_name), '') <> ''
    ), call_sum as (
      select c.ckey, count(*) as callouts, max(c.completed_at) as last_visit,
        coalesce(sum((select round(i.subtotal * coalesce(i.exchange_rate, 1), 2) from accounting.invoices i
          where i.id = c.invoice_id and i.status <> 'void')), 0) as revenue,
        (array_agg(c.customer_id) filter (where c.customer_id is not null))[1] as customer_id,
        (array_agg(c.customer_name order by c.completed_at desc))[1] as customer_name,
        (array_agg(c.site_address order by c.completed_at desc) filter (where coalesce(c.site_address, '') <> ''))[1] as site_address,
        (array_agg(c.customer_phone order by c.completed_at desc) filter (where coalesce(c.customer_phone, '') <> ''))[1] as customer_phone,
        (array_agg(c.customer_email order by c.completed_at desc) filter (where coalesce(c.customer_email, '') <> ''))[1] as customer_email,
        mode() within group (order by c.job_type_id) as job_type_id
      from calls c group by c.ckey
    ), units as (
      select coalesce(e.customer_id::text, lower(btrim(e.customer_name))) as ckey, e.*,
        concat_ws(' ', e.make, e.model, e.kind) as what,
        (select count(*) from field.job_equipment je join field.jobs j on j.id = je.job_id
          where je.equipment_id = e.id and j.tenant_id = p_tenant and j.status = 'completed' and j.completed_at >= v_since) as visits
      from field.equipment e
      where e.tenant_id = p_tenant and e.status = 'active' and coalesce(btrim(e.customer_name), '') <> ''
    ), unit_sum as (
      select u.ckey,
        (array_agg(u.customer_id) filter (where u.customer_id is not null))[1] as customer_id,
        (array_agg(u.customer_name))[1] as customer_name,
        (array_agg(u.site_address) filter (where coalesce(u.site_address, '') <> ''))[1] as site_address,
        min(u.service_every_months) as every_months,
        jsonb_agg(jsonb_build_object('id', u.id, 'what', u.what, 'visits', u.visits) order by u.visits desc)
          filter (where u.visits >= 2) as repeat_units,
        jsonb_agg(jsonb_build_object('id', u.id, 'what', u.what, 'warranty_ends', u.warranty_ends) order by u.warranty_ends)
          filter (where u.warranty_ends between current_date - 30 and current_date + 90) as warranty_units
      from units u group by u.ckey
    ), joined as (
      select coalesce(c.ckey, u.ckey) as ckey,
        coalesce(c.customer_id, u.customer_id) as customer_id,
        coalesce(c.customer_name, u.customer_name) as customer_name,
        coalesce(c.site_address, u.site_address) as site_address,
        c.customer_phone, c.customer_email, c.job_type_id,
        coalesce(c.callouts, 0) as callouts, c.last_visit, coalesce(c.revenue, 0) as revenue,
        u.every_months, coalesce(u.repeat_units, '[]') as repeat_units, coalesce(u.warranty_units, '[]') as warranty_units
      from call_sum c full join unit_sum u on u.ckey = c.ckey
    )
    select jsonb_agg(jsonb_build_object(
        'customer_id', x.customer_id, 'customer_name', x.customer_name, 'site_address', x.site_address,
        'customer_phone', x.customer_phone, 'customer_email', x.customer_email, 'job_type_id', x.job_type_id,
        'callouts', x.callouts, 'last_visit', x.last_visit, 'revenue', x.revenue,
        'currency', accounting.base_currency(p_tenant),
        'every_months', coalesce(x.every_months, 12),
        'repeat_units', x.repeat_units, 'warranty_units', x.warranty_units,
        'reasons', to_jsonb(array_remove(array[
          case when x.callouts >= 2 then x.callouts || ' call-outs in the last 12 months without an agreement' end,
          case when jsonb_array_length(x.repeat_units) > 0 then
            (select string_agg(r->>'what' || ' needed ' || (r->>'visits') || ' visits', '; ') from jsonb_array_elements(x.repeat_units) r) end,
          case when jsonb_array_length(x.warranty_units) > 0 then
            (select string_agg(w->>'what' || CASE WHEN (w->>'warranty_ends')::date < current_date THEN ' warranty ended ' ELSE ' warranty ends ' END
              || to_char((w->>'warranty_ends')::date, 'FMDD Mon YYYY'), '; ') from jsonb_array_elements(x.warranty_units) w) end
        ], null)))
        order by x.callouts desc, x.revenue desc, jsonb_array_length(x.repeat_units) desc, lower(x.customer_name))
    from (
      select j.* from joined j
      where (j.callouts >= 2 or jsonb_array_length(j.repeat_units) > 0 or jsonb_array_length(j.warranty_units) > 0)
        and not exists (select 1 from covered v where (j.customer_id is not null and v.customer_id = j.customer_id)
          or v.name_key = lower(btrim(j.customer_name)))
        and not exists (select 1 from accounting.customers ac where ac.id = j.customer_id and ac.is_active = false)
      order by j.callouts desc, j.revenue desc
      limit 50
    ) x
  ), '[]');
end;
$$;

revoke all on function field.plan_candidates(uuid) from public, anon;
grant execute on function field.plan_candidates(uuid) to authenticated;

notify pgrst, 'reload schema';
