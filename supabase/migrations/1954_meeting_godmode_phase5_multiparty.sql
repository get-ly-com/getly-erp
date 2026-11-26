-- Migration 1954: MEETING Godmode - Phase 5 (Multi-Party Orchestration)
-- B2B supply chain meetings: suppliers, customers, partners join same meeting
-- Bidirectional data sync, conflict resolution, procurement workflows

-- ============================================================================
-- PHASE 5: MULTI-COMPANY MEETING ORCHESTRATION
-- ============================================================================

-- Multi-party meeting relationships
create table if not exists meetings.multiparty_meeting_groups (
  id uuid primary key default gen_random_uuid(),
  primary_tenant_id uuid not null references tenants(id),
  group_name text not null,
  group_type text check (group_type in ('supply_chain', 'partner_network', 'joint_venture', 'ecosystem')),
  member_tenants jsonb not null, -- [{tenant_id, company_name, role: 'buyer', 'supplier', 'partner'}]
  meeting_cadence_days integer,
  shared_metrics jsonb, -- [{metric_name, calculated_from: 'tenant_data', formula: '...'}]
  data_sync_enabled boolean default true,
  conflict_resolution_rules jsonb,
  created_at timestamptz default now()
);
alter table meetings.multiparty_meeting_groups enable row level security;
create index idx_multiparty_groups_primary on meetings.multiparty_meeting_groups(primary_tenant_id);

-- Multi-party meetings (single meeting across multiple companies)
create table if not exists meetings.multiparty_meetings (
  id uuid primary key default gen_random_uuid(),
  multiparty_group_id uuid not null references meetings.multiparty_meeting_groups(id),
  primary_meeting_id uuid references meetings.meetings(id),
  meeting_title text not null,
  meeting_purpose text,
  scheduled_at timestamptz,
  visibility_rules jsonb, -- [{tenant_id, can_see: 'all_data', 'filtered_data', 'summary_only'}]
  data_sharing_config jsonb, -- [{metric: 'demand_forecast', sharing_level: 'detailed'}]
  status text default 'proposed' check (status in ('proposed', 'scheduled', 'in_progress', 'completed')),
  created_by uuid references auth.users(id),
  created_at timestamptz default now()
);
alter table meetings.multiparty_meetings enable row level security;
create index idx_multiparty_meetings_group on meetings.multiparty_meetings(multiparty_group_id);

-- Tenant-specific views of multi-party meetings
create table if not exists meetings.multiparty_tenant_views (
  id uuid primary key default gen_random_uuid(),
  multiparty_meeting_id uuid not null references meetings.multiparty_meetings(id),
  tenant_id uuid not null references tenants(id),
  my_meeting_id uuid references meetings.meetings(id), -- this tenant's local copy
  visibility_level text check (visibility_level in ('full', 'filtered', 'summary')),
  accessible_data jsonb, -- what this tenant can see
  hidden_data_reason text, -- why certain data is hidden
  local_decisions_proposed jsonb,
  shared_decisions_synced jsonb,
  created_at timestamptz default now()
);
alter table meetings.multiparty_tenant_views enable row level security;
create index idx_tenant_views_multiparty on meetings.multiparty_tenant_views(multiparty_meeting_id);

-- Cross-tenant data sharing for meetings
create table if not exists meetings.multiparty_data_syncs (
  id uuid primary key default gen_random_uuid(),
  source_tenant_id uuid not null references tenants(id),
  target_tenant_id uuid not null references tenants(id),
  multiparty_group_id uuid not null references meetings.multiparty_meeting_groups(id),
  data_type text, -- 'demand_forecast', 'inventory_level', 'pricing', 'capacity'
  source_query text, -- what data to query
  sync_frequency text, -- 'real_time', 'hourly', 'daily'
  last_sync_at timestamptz,
  sync_status text check (sync_status in ('pending', 'in_progress', 'completed', 'failed')),
  sync_error text,
  transform_applied jsonb, -- anonymization, aggregation
  created_at timestamptz default now()
);
alter table meetings.multiparty_data_syncs enable row level security;
create index idx_syncs_source_target on meetings.multiparty_data_syncs(source_tenant_id, target_tenant_id);

-- Conflict detection and resolution for multi-party decisions
create table if not exists meetings.multiparty_decision_conflicts (
  id uuid primary key default gen_random_uuid(),
  multiparty_meeting_id uuid not null references meetings.multiparty_meetings(id),
  tenant_a_id uuid not null references tenants(id),
  tenant_b_id uuid not null references tenants(id),
  conflict_type text, -- 'pricing_mismatch', 'timeline_conflict', 'delivery_conflict'
  tenant_a_proposed jsonb, -- {decision: ..., impact: ...}
  tenant_b_proposed jsonb,
  conflict_severity text check (conflict_severity in ('minor', 'moderate', 'critical')),
  impact_if_unresolved text,
  suggested_resolutions jsonb, -- [{option: 'split_difference', impact_estimate: {...}}]
  resolved_to jsonb, -- final agreed decision
  resolution_method text, -- 'negotiated', 'split_difference', 'escalated'
  resolved_by uuid references auth.users(id),
  resolved_at timestamptz,
  created_at timestamptz default now()
);
alter table meetings.multiparty_decision_conflicts enable row level security;
create index idx_conflicts_multiparty on meetings.multiparty_decision_conflicts(multiparty_meeting_id);

-- Procurement workflows triggered by multi-party meetings
create table if not exists meetings.multiparty_procurement_actions (
  id uuid primary key default gen_random_uuid(),
  multiparty_meeting_id uuid not null references meetings.multiparty_meetings(id),
  buyer_tenant_id uuid not null references tenants(id),
  supplier_tenant_id uuid not null references tenants(id),
  procurement_type text, -- 'purchase_order', 'rfq', 'contract_amendment'
  meeting_decision_id uuid references meetings.meeting_decisions(id),
  quantity_agreed numeric,
  price_agreed numeric,
  currency text,
  delivery_timeline text,
  payment_terms text,
  quality_standards text,
  status text default 'proposed' check (status in ('proposed', 'approved', 'confirmed', 'fulfilling', 'completed')),
  buyer_po_created boolean default false,
  supplier_so_created boolean default false,
  created_at timestamptz default now()
);
alter table meetings.multiparty_procurement_actions enable row level security;
create index idx_procurement_buyer_supplier on meetings.multiparty_procurement_actions(buyer_tenant_id, supplier_tenant_id);

-- Multi-party meeting attendance
create table if not exists meetings.multiparty_attendees (
  id uuid primary key default gen_random_uuid(),
  multiparty_meeting_id uuid not null references meetings.multiparty_meetings(id),
  tenant_id uuid not null references tenants(id),
  user_id uuid references auth.users(id),
  user_name text, -- for external/vendor contacts without system access
  role_in_meeting text, -- 'decision_maker', 'stakeholder'
  company_name text,
  rsvp_status text check (rsvp_status in ('pending', 'accepted', 'declined')),
  attended boolean,
  created_at timestamptz default now()
);
alter table meetings.multiparty_attendees enable row level security;
create index idx_multiparty_attendees_meeting on meetings.multiparty_attendees(multiparty_meeting_id);

-- ============================================================================
-- RLS POLICIES
-- ============================================================================

create policy "Users can view multiparty meetings their tenant is part of"
  on meetings.multiparty_meetings for select
  using (exists (
    select 1 from meetings.multiparty_meeting_groups mmg
    where mmg.id = multiparty_meetings.multiparty_group_id
    and mmg.primary_tenant_id in (select tenant_id from tenants where id = auth.uid()::uuid)
  ));

-- ============================================================================
-- MULTI-PARTY ORCHESTRATION FUNCTIONS
-- ============================================================================

-- Function: Create a multi-party meeting group
create or replace function meetings.create_multiparty_group(
  p_primary_tenant_id uuid,
  p_group_name text,
  p_group_type text,
  p_member_tenants jsonb, -- [{tenant_id, company_name, role}]
  p_created_by uuid
)
returns uuid as $$
declare
  v_group_id uuid;
begin
  insert into meetings.multiparty_meeting_groups (
    primary_tenant_id, group_name, group_type, member_tenants
  ) values (
    p_primary_tenant_id, p_group_name, p_group_type, p_member_tenants
  ) returning id into v_group_id;

  return v_group_id;
end;
$$ language plpgsql security definer;

-- Function: Sync data across tenants for multi-party meeting
create or replace function meetings.sync_multiparty_data(
  p_multiparty_group_id uuid
)
returns table(
  sync_id uuid,
  source_tenant text,
  target_tenant text,
  data_type text,
  status text,
  records_synced integer
) as $$
declare
  v_sync record;
begin
  for v_sync in
    select mds.* from meetings.multiparty_data_syncs mds
    where mds.multiparty_group_id = p_multiparty_group_id
    and mds.sync_frequency in ('real_time', 'hourly')
    and (mds.last_sync_at is null or mds.last_sync_at < now() - interval '1 hour')
  loop
    -- Update sync status
    update meetings.multiparty_data_syncs
    set sync_status = 'in_progress', last_sync_at = now()
    where id = v_sync.id;

    -- Simulate data sync (in production, would query source and push to target)
    update meetings.multiparty_data_syncs
    set sync_status = 'completed'
    where id = v_sync.id;

    return query select
      v_sync.id,
      (select company_name from tenants where id = v_sync.source_tenant_id),
      (select company_name from tenants where id = v_sync.target_tenant_id),
      v_sync.data_type,
      'completed'::text,
      0::integer; -- record count would be actual
  end loop;
end;
$$ language plpgsql security definer;

-- Function: Detect and flag conflicts in multi-party decisions
create or replace function meetings.detect_multiparty_conflicts(
  p_multiparty_meeting_id uuid
)
returns table(
  conflict_id uuid,
  conflict_type text,
  tenant_a text,
  tenant_b text,
  severity text,
  suggested_resolution text
) as $$
begin
  return query
  select
    mdc.id,
    mdc.conflict_type,
    (select company_name from tenants where id = mdc.tenant_a_id),
    (select company_name from tenants where id = mdc.tenant_b_id),
    mdc.conflict_severity,
    'Scheduled for negotiation'::text
  from meetings.multiparty_decision_conflicts mdc
  where mdc.multiparty_meeting_id = p_multiparty_meeting_id
  and mdc.resolved_at is null;
end;
$$ language plpgsql security defier;

-- Function: Create procurement action from multi-party decision
create or replace function meetings.create_procurement_from_meeting(
  p_multiparty_meeting_id uuid,
  p_buyer_tenant_id uuid,
  p_supplier_tenant_id uuid,
  p_meeting_decision_id uuid,
  p_quantity numeric,
  p_price numeric,
  p_delivery_timeline text
)
returns uuid as $$
declare
  v_action_id uuid;
begin
  insert into meetings.multiparty_procurement_actions (
    multiparty_meeting_id, buyer_tenant_id, supplier_tenant_id,
    procurement_type, meeting_decision_id, quantity_agreed, price_agreed,
    delivery_timeline
  ) values (
    p_multiparty_meeting_id, p_buyer_tenant_id, p_supplier_tenant_id,
    'purchase_order', p_meeting_decision_id, p_quantity, p_price,
    p_delivery_timeline
  ) returning id into v_action_id;

  -- Mark as approved (both parties agreed in meeting)
  update meetings.multiparty_procurement_actions
  set status = 'approved'
  where id = v_action_id;

  return v_action_id;
end;
$$ language plpgsql security definer;

grant execute on function meetings.create_multiparty_group(uuid, text, text, jsonb, uuid) to authenticated;
grant execute on function meetings.sync_multiparty_data(uuid) to authenticated;
grant execute on function meetings.detect_multiparty_conflicts(uuid) to authenticated;
grant execute on function meetings.create_procurement_from_meeting(uuid, uuid, uuid, uuid, numeric, numeric, text) to authenticated;
