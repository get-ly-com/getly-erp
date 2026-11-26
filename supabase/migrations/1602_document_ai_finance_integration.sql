-- 1602: Document AI → Finance/AP integration
-- Routes invoice extractions to AP module for bill creation

-- Create default invoice extraction model
insert into documents.extraction_models (
  tenant_id, created_by, name, document_type, extraction_fields,
  confidence_threshold, is_active, status
) select
  id as tenant_id,
  (select id from auth.users limit 1) as created_by,
  'Default Invoice Model' as name,
  'invoice' as document_type,
  jsonb_build_array(
    jsonb_build_object('field_name', 'vendor_name', 'field_type', 'text', 'required', true, 'validation_rules', jsonb_build_object('min_length', 1)),
    jsonb_build_object('field_name', 'vendor_id', 'field_type', 'uuid', 'required', false),
    jsonb_build_object('field_name', 'invoice_number', 'field_type', 'text', 'required', true, 'validation_rules', jsonb_build_object('pattern', '^[A-Z0-9-]+$')),
    jsonb_build_object('field_name', 'invoice_date', 'field_type', 'date', 'required', true),
    jsonb_build_object('field_name', 'due_date', 'field_type', 'date', 'required', true),
    jsonb_build_object('field_name', 'total_amount', 'field_type', 'numeric', 'required', true, 'validation_rules', jsonb_build_object('min', 0)),
    jsonb_build_object('field_name', 'currency', 'field_type', 'text', 'required', true, 'validation_rules', jsonb_build_object('pattern', '^[A-Z]{3}$')),
    jsonb_build_object('field_name', 'line_items', 'field_type', 'jsonb', 'required', false)
  ) as extraction_fields,
  0.85 as confidence_threshold,
  true as is_active,
  'active' as status
from tenants;

-- Create default routing rule: Invoice → Finance/AP
insert into documents.routing_rules (
  tenant_id, created_by, name, document_type, target_module, target_action,
  route_data_mapping, is_active
) select
  id as tenant_id,
  (select id from auth.users limit 1) as created_by,
  'Default Invoice to AP' as name,
  'invoice' as document_type,
  'finance' as target_module,
  'create_ap_bill' as target_action,
  jsonb_build_object(
    'vendor_id', 'vendor_id',
    'vendor_name', 'vendor_name',
    'invoice_number', 'invoice_number',
    'invoice_date', 'invoice_date',
    'due_date', 'due_date',
    'amount', 'total_amount',
    'currency', 'currency',
    'line_items', 'line_items'
  ) as route_data_mapping,
  true as is_active
from tenants;

-- Function to create AP bill from invoice extraction
create or replace function accounting.create_ap_bill_from_extraction(
  p_tenant uuid,
  p_extraction_id uuid,
  p_route_data jsonb
)
returns uuid language plpgsql security definer set search_path = '' as $$
declare
  v_vendor_id uuid;
  v_vendor_name text;
  v_invoice_number text;
  v_invoice_date date;
  v_due_date date;
  v_amount numeric;
  v_currency text;
  v_bill_id uuid;
  v_line_items jsonb;
begin
  -- Extract data from route_data
  v_vendor_name := p_route_data->>'vendor_name';
  v_invoice_number := p_route_data->>'invoice_number';
  v_invoice_date := (p_route_data->>'invoice_date')::date;
  v_due_date := (p_route_data->>'due_date')::date;
  v_amount := (p_route_data->>'total_amount')::numeric;
  v_currency := p_route_data->>'currency';
  v_line_items := p_route_data->'line_items';

  -- Try to find vendor by name
  select id into v_vendor_id from accounting.vendors
  where tenant_id = p_tenant and name = v_vendor_name limit 1;

  -- If vendor doesn't exist, create one (auto-creation)
  if v_vendor_id is null then
    insert into accounting.vendors (tenant_id, name, status, created_by)
    values (p_tenant, v_vendor_name, 'active', auth.uid())
    returning id into v_vendor_id;
  end if;

  -- Create bill in accounting
  -- This assumes accounting.bills table exists; replace with actual bill creation logic
  begin
    insert into accounting.bills (
      tenant_id, vendor_id, invoice_number, invoice_date, due_date,
      base_amount, currency, status, created_by, source_extraction_id
    ) values (
      p_tenant, v_vendor_id, v_invoice_number, v_invoice_date, v_due_date,
      v_amount, v_currency, 'draft', auth.uid(), p_extraction_id
    ) returning id into v_bill_id;
  exception when others then
    raise warning 'Failed to create bill: %', sqlerrm;
    return null;
  end;

  -- Log the successful routing
  update documents.routing_log
  set routing_status = 'success', target_record_id = v_bill_id::text
  where extraction_id = p_extraction_id;

  return v_bill_id;
end $$;

-- Hook into document routing to call finance integration
create or replace function documents.route_extraction_extended(
  p_tenant uuid,
  p_upload_id uuid
)
returns void language plpgsql security definer set search_path = '' as $$
declare
  v_extraction record;
  v_extraction_validation record;
  v_rule record;
  v_route_data jsonb;
  v_bill_id uuid;
begin
  select e.*, ev.validation_data
  into v_extraction, v_extraction_validation
  from documents.extractions e
  left join documents.extraction_validations ev on e.id = ev.extraction_id
  where e.upload_id = p_upload_id;

  if v_extraction is null then
    return;
  end if;

  v_route_data := coalesce(v_extraction_validation, v_extraction.raw_data);

  select * into v_rule
  from documents.routing_rules
  where tenant_id = p_tenant
    and document_type = (select document_type from documents.uploads where id = p_upload_id)
    and is_active = true
  limit 1;

  if v_rule is not null then
    insert into documents.routing_log (
      tenant_id, extraction_id, rule_id, target_module, target_action,
      routed_data, routing_status
    ) values (
      p_tenant, v_extraction.id, v_rule.id,
      v_rule.target_module, v_rule.target_action,
      v_route_data, 'pending'
    );

    -- Route to target module
    if v_rule.target_module = 'finance' and v_rule.target_action = 'create_ap_bill' then
      v_bill_id := accounting.create_ap_bill_from_extraction(p_tenant, v_extraction.id, v_route_data);
      if v_bill_id is not null then
        update documents.routing_log
        set routing_status = 'success', target_record_id = v_bill_id::text
        where extraction_id = v_extraction.id;
      else
        update documents.routing_log
        set routing_status = 'failed', error_message = 'Failed to create bill'
        where extraction_id = v_extraction.id;
      end if;
    else
      -- Handle other module types here
      update documents.routing_log
      set routing_status = 'pending'
      where extraction_id = v_extraction.id;
    end if;
  else
    insert into documents.routing_log (
      tenant_id, extraction_id, target_module, target_action,
      routed_data, routing_status
    ) values (
      p_tenant, v_extraction.id, 'manual', 'review',
      v_route_data, 'manual_review'
    );
  end if;
end $$;

-- Daily metrics aggregation
create or replace function documents.aggregate_daily_metrics()
returns void language plpgsql security definer set search_path = '' as $$
declare
  v_model record;
  v_tenant record;
  v_date date := now()::date;
begin
  for v_tenant in select distinct tenant_id from documents.extractions loop
    for v_model in select distinct model_id from documents.extractions where tenant_id = v_tenant.tenant_id loop
      insert into documents.extraction_metrics (
        tenant_id, model_id, metric_date,
        total_documents_processed,
        successful_extractions,
        avg_confidence_score,
        manual_corrections,
        straight_through_rate,
        avg_processing_time_ms,
        error_count
      ) select
        v_tenant.tenant_id,
        v_model.model_id,
        v_date,
        count(*) as total_documents_processed,
        count(case when status in ('approved', 'validated') then 1 end) as successful_extractions,
        avg(confidence_score) as avg_confidence_score,
        count(case when status = 'pending' then 1 end) as manual_corrections,
        (count(case when status = 'approved' then 1 end)::numeric / nullif(count(*), 0)) as straight_through_rate,
        0 as avg_processing_time_ms, -- Would populate from processing_metadata
        count(case when status = 'failed' then 1 end) as error_count
      from documents.extractions
      where tenant_id = v_tenant.tenant_id
        and model_id = v_model.model_id
        and date(created_at) = v_date
      on conflict (tenant_id, model_id, metric_date) do update set
        total_documents_processed = excluded.total_documents_processed,
        successful_extractions = excluded.successful_extractions,
        avg_confidence_score = excluded.avg_confidence_score,
        manual_corrections = excluded.manual_corrections,
        straight_through_rate = excluded.straight_through_rate,
        error_count = excluded.error_count;
    end loop;
  end loop;
end $$;
