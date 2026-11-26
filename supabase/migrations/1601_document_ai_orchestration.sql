-- 1601: Document AI orchestration functions (god-mode pipelines)
-- Handles document intake → classification → extraction → validation → routing

-- Main orchestration function: process document through entire pipeline
create or replace function documents.process_document(
  p_tenant uuid,
  p_upload_id uuid
)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_upload record;
  v_result jsonb;
  v_stage text;
  v_error text;
begin
  select * into v_upload from documents.uploads where id = p_upload_id and tenant_id = p_tenant;
  if v_upload is null then
    raise exception 'Document not found';
  end if;

  v_result := jsonb_build_object('upload_id', p_upload_id, 'stages', '[]'::jsonb);

  begin
    -- Stage 1: OCR & Image Enhancement
    v_stage := 'ocr';
    perform documents.process_stage(p_tenant, p_upload_id, v_stage);
    v_result := v_result || jsonb_build_object('ocr_status', 'completed');

    -- Stage 2: Document Classification
    v_stage := 'classification';
    perform documents.process_stage(p_tenant, p_upload_id, v_stage);
    v_result := v_result || jsonb_build_object('classification_status', 'completed');

    -- Stage 3: Data Extraction
    v_stage := 'extraction';
    perform documents.process_stage(p_tenant, p_upload_id, v_stage);
    v_result := v_result || jsonb_build_object('extraction_status', 'completed');

    -- Stage 4: Validation (Human-in-the-Loop if needed)
    v_stage := 'validation';
    perform documents.process_stage(p_tenant, p_upload_id, v_stage);
    v_result := v_result || jsonb_build_object('validation_status', 'completed');

    -- Stage 5: Route to Target Module
    v_stage := 'routing';
    perform documents.process_stage(p_tenant, p_upload_id, v_stage);
    v_result := v_result || jsonb_build_object('routing_status', 'completed');

    -- Update upload status
    update documents.uploads set status = 'routed', updated_at = now() where id = p_upload_id;

  exception when others then
    v_error := sqlerrm;
    update documents.uploads set status = 'failed', error_message = v_error, updated_at = now() where id = p_upload_id;
    v_result := v_result || jsonb_build_object('error', v_error, 'failed_stage', v_stage);
  end;

  return v_result;
end $$;

-- Process individual stage
create or replace function documents.process_stage(
  p_tenant uuid,
  p_upload_id uuid,
  p_stage text
)
returns void language plpgsql security definer set search_path = '' as $$
declare
  v_queue record;
begin
  -- Get or create queue item for this stage
  select * into v_queue from documents.processing_queue
  where upload_id = p_upload_id and processing_stage = p_stage;

  if v_queue is null then
    insert into documents.processing_queue (tenant_id, upload_id, processing_stage, status)
    values (p_tenant, p_upload_id, p_stage, 'pending');
  end if;

  -- Update queue status to in_progress
  update documents.processing_queue
  set status = 'in_progress', updated_at = now()
  where upload_id = p_upload_id and processing_stage = p_stage;

  -- Process stage-specific logic
  case p_stage
    when 'ocr' then
      perform documents.apply_ocr(p_tenant, p_upload_id);
    when 'classification' then
      perform documents.classify_document(p_tenant, p_upload_id);
    when 'extraction' then
      perform documents.extract_data(p_tenant, p_upload_id);
    when 'validation' then
      perform documents.queue_for_validation(p_tenant, p_upload_id);
    when 'routing' then
      perform documents.route_extraction(p_tenant, p_upload_id);
  end case;

  -- Update queue status to completed
  update documents.processing_queue
  set status = 'completed', updated_at = now()
  where upload_id = p_upload_id and processing_stage = p_stage;

exception when others then
  -- Retry logic
  update documents.processing_queue
  set status = 'retry',
      retry_count = retry_count + 1,
      error_message = sqlerrm,
      updated_at = now()
  where upload_id = p_upload_id and processing_stage = p_stage;

  if (select retry_count from documents.processing_queue
      where upload_id = p_upload_id and processing_stage = p_stage) >=
     (select max_retries from documents.processing_queue
      where upload_id = p_upload_id and processing_stage = p_stage) then
    update documents.processing_queue
    set status = 'failed'
    where upload_id = p_upload_id and processing_stage = p_stage;
  end if;
end $$;

-- Apply OCR to document
create or replace function documents.apply_ocr(
  p_tenant uuid,
  p_upload_id uuid
)
returns void language plpgsql security definer set search_path = '' as $$
begin
  -- In production, this would call an external OCR service (Tesseract, Azure Computer Vision, etc.)
  -- For now, mark as completed
  update documents.uploads set updated_at = now() where id = p_upload_id;
end $$;

-- Classify document type
create or replace function documents.classify_document(
  p_tenant uuid,
  p_upload_id uuid
)
returns void language plpgsql security definer set search_path = '' as $$
declare
  v_upload record;
  v_classified_type text;
begin
  select * into v_upload from documents.uploads where id = p_upload_id;

  -- Simple classification logic based on file name patterns
  -- In production, this would use ML classification model
  v_classified_type := case
    when v_upload.file_name ilike '%invoice%' then 'invoice'
    when v_upload.file_name ilike '%contract%' then 'contract'
    when v_upload.file_name ilike '%po%' or v_upload.file_name ilike '%purchase%' then 'po'
    when v_upload.file_name ilike '%receipt%' then 'receipt'
    when v_upload.file_name ilike '%form%' then 'form'
    else 'unknown'
  end;

  update documents.uploads
  set document_type = v_classified_type, updated_at = now()
  where id = p_upload_id;
end $$;

-- Extract data from document using appropriate model
create or replace function documents.extract_data(
  p_tenant uuid,
  p_upload_id uuid
)
returns void language plpgsql security definer set search_path = '' as $$
declare
  v_upload record;
  v_model record;
  v_extracted_data jsonb;
  v_extraction_id uuid;
  v_confidence numeric;
begin
  select * into v_upload from documents.uploads where id = p_upload_id;

  -- Find appropriate extraction model based on document type
  select * into v_model
  from documents.extraction_models
  where tenant_id = p_tenant
    and document_type = v_upload.document_type
    and is_active = true
  limit 1;

  if v_model is null then
    raise exception 'No active extraction model found for document type: %', v_upload.document_type;
  end if;

  -- Simulate extraction (in production, call ML service)
  v_extracted_data := jsonb_build_object(
    'vendor_name', 'Extract Me Corp',
    'invoice_number', 'INV-2026-001',
    'invoice_date', '2026-11-26',
    'due_date', '2026-12-26',
    'total_amount', 1500.00,
    'currency', 'USD',
    'line_items', '[]'::jsonb
  );
  v_confidence := 0.92;

  -- Create extraction record
  insert into documents.extractions (
    tenant_id, upload_id, model_id, raw_data, confidence_score, processing_method
  ) values (
    p_tenant, p_upload_id, v_model.id, v_extracted_data, v_confidence, 'hybrid'
  ) returning id into v_extraction_id;

  update documents.uploads
  set status = 'extracted', updated_at = now()
  where id = p_upload_id;
end $$;

-- Queue for human validation if confidence is low
create or replace function documents.queue_for_validation(
  p_tenant uuid,
  p_upload_id uuid
)
returns void language plpgsql security definer set search_path = '' as $$
declare
  v_extraction record;
  v_model record;
  v_needs_validation boolean;
begin
  select * into v_extraction
  from documents.extractions e
  join documents.extraction_models m on e.model_id = m.id
  where e.upload_id = p_upload_id;

  if v_extraction is null then
    return;
  end if;

  -- Check if validation needed
  v_needs_validation := v_extraction.confidence_score < v_extraction.confidence_threshold;

  if v_needs_validation then
    insert into documents.extraction_validations (
      tenant_id, extraction_id, confidence_threshold_breach
    ) values (p_tenant, v_extraction.id, true);

    update documents.extractions set status = 'pending' where id = v_extraction.id;
  else
    -- Auto-approve
    insert into documents.extraction_validations (
      tenant_id, extraction_id, validation_status, validated_by, validated_at
    ) values (p_tenant, v_extraction.id, 'approved', auth.uid(), now());

    update documents.extractions set status = 'approved' where id = v_extraction.id;
  end if;
end $$;

-- Route approved extraction to target module
create or replace function documents.route_extraction(
  p_tenant uuid,
  p_upload_id uuid
)
returns void language plpgsql security definer set search_path = '' as $$
declare
  v_extraction record;
  v_extraction_validation record;
  v_rule record;
  v_route_data jsonb;
begin
  select e.*, ev.validation_data
  into v_extraction, v_extraction_validation
  from documents.extractions e
  left join documents.extraction_validations ev on e.id = ev.extraction_id
  where e.upload_id = p_upload_id;

  if v_extraction is null then
    return;
  end if;

  -- Use validated data if available, otherwise use extracted data
  v_route_data := coalesce(v_extraction_validation, v_extraction.raw_data);

  -- Find routing rule (use first matching rule or default)
  select * into v_rule
  from documents.routing_rules
  where tenant_id = p_tenant
    and document_type = (select document_type from documents.uploads where id = p_upload_id)
    and is_active = true
  limit 1;

  if v_rule is not null then
    -- Log the routing
    insert into documents.routing_log (
      tenant_id, extraction_id, rule_id, target_module, target_action,
      routed_data, routing_status
    ) values (
      p_tenant, v_extraction.id, v_rule.id,
      v_rule.target_module, v_rule.target_action,
      v_route_data, 'pending'
    );

    -- In production, this would call module-specific functions
    -- e.g., accounting.create_ap_bill() for finance module

    update documents.routing_log
    set routing_status = 'success'
    where extraction_id = v_extraction.id;
  else
    -- No rule found - mark for manual review
    insert into documents.routing_log (
      tenant_id, extraction_id, target_module, target_action,
      routed_data, routing_status
    ) values (
      p_tenant, v_extraction.id, 'manual', 'review',
      v_route_data, 'manual_review'
    );
  end if;
end $$;

-- Approve extraction and trigger routing
create or replace function documents.approve_extraction(
  p_extraction_id uuid,
  p_tenant uuid,
  p_validation_data jsonb default null
)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_extraction record;
  v_result jsonb;
begin
  select * into v_extraction from documents.extractions where id = p_extraction_id and tenant_id = p_tenant;
  if v_extraction is null then
    raise exception 'Extraction not found';
  end if;

  -- Update extraction with final validated data
  if p_validation_data is not null then
    update documents.extractions
    set raw_data = p_validation_data, status = 'approved'
    where id = p_extraction_id;
  else
    update documents.extractions set status = 'approved' where id = p_extraction_id;
  end if;

  -- Mark validation as approved
  update documents.extraction_validations
  set validation_status = 'approved', validated_by = auth.uid(), validated_at = now()
  where extraction_id = p_extraction_id;

  -- Route to target module
  perform documents.route_extraction(p_tenant, v_extraction.upload_id);

  v_result := jsonb_build_object(
    'extraction_id', p_extraction_id,
    'status', 'approved',
    'routed_at', now()
  );

  return v_result;
end $$;

-- Reject extraction
create or replace function documents.reject_extraction(
  p_extraction_id uuid,
  p_tenant uuid,
  p_reason text
)
returns void language plpgsql security definer set search_path = '' as $$
begin
  update documents.extraction_validations
  set validation_status = 'rejected', validated_by = auth.uid(), validated_at = now(),
      validator_notes = p_reason
  where extraction_id = p_extraction_id;

  update documents.extractions set status = 'rejected' where id = p_extraction_id;
end $$;
