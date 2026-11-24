-- 836: Custom Reports & Company Branding for all 97 modules
-- Hyper-flexible reporting with industry-specific defaults and full company personalization

-- ===== COMPANY BRANDING =====
CREATE TABLE accounting.company_branding (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL UNIQUE REFERENCES accounting.companies(tenant_id),
  logo_url text,
  primary_color text DEFAULT '#3B82F6',
  secondary_color text DEFAULT '#1F2937',
  accent_color text DEFAULT '#10B981',
  font_family text DEFAULT 'Inter, sans-serif',
  report_footer_text text,
  report_footer_left text,
  report_footer_right text,
  created_at timestamptz DEFAULT now(),
  updated_at timestamptz DEFAULT now()
);

-- ===== FLEXIBLE CUSTOM FIELDS - ALL MODULES =====
CREATE TABLE core.module_custom_fields (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES accounting.companies(tenant_id),
  module_name text NOT NULL,  -- 'accounting', 'hr', 'inventory', 'crm', 'shop', etc.
  entity_type text NOT NULL,  -- 'invoice', 'employee', 'item', 'contact', 'order', etc.
  field_name text NOT NULL,
  field_type text CHECK (field_type IN ('text', 'number', 'date', 'currency', 'percent', 'select', 'multiselect', 'checkbox', 'textarea', 'email', 'url', 'phone')),
  field_label text NOT NULL,
  description text,
  is_required boolean DEFAULT false,
  is_searchable boolean DEFAULT false,
  is_sortable boolean DEFAULT false,
  show_in_list boolean DEFAULT false,
  show_in_detail boolean DEFAULT true,
  show_in_form boolean DEFAULT true,
  display_order integer DEFAULT 0,
  default_value text,
  field_options jsonb,  -- { choices: [], validation: {}, conditional: {} }
  visibility_rule jsonb,  -- { role: 'manager', department: 'sales' }
  created_by uuid REFERENCES auth.users(id),
  archived boolean DEFAULT false,
  created_at timestamptz DEFAULT now(),
  updated_at timestamptz DEFAULT now(),
  UNIQUE(tenant_id, module_name, entity_type, field_name)
);

-- ===== CUSTOM REPORT BUILDER =====
CREATE TABLE reports.custom_reports (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES accounting.companies(tenant_id),
  report_name text NOT NULL,
  report_type text CHECK (report_type IN ('sales', 'financial', 'operational', 'hr', 'inventory', 'custom')),
  source_module text NOT NULL,  -- 'accounting', 'hr', 'inventory', etc.
  source_table text NOT NULL,  -- 'invoices', 'employees', 'items', etc.

  -- Report structure
  columns jsonb NOT NULL,  -- [{ field: 'name', label: 'Customer Name', format: 'text', width: 150 }]
  filters jsonb,           -- [{ field: 'status', operator: 'eq', value: 'paid' }]
  group_by jsonb,          -- [{ field: 'customer_id', subtotal: 'amount' }]
  sort_by jsonb,           -- [{ field: 'date', direction: 'desc' }]

  -- Calculations & aggregations
  totals jsonb,            -- [{ field: 'amount', function: 'sum' }, { function: 'count' }]
  subtotals jsonb,         -- { group_field: 'customer_id', calculations: [...] }
  custom_calculations jsonb,  -- [{ label: 'Margin %', formula: '(amount - cost) / amount * 100' }]

  -- Formatting & presentation
  format_settings jsonb,   -- { pageSize: 'A4', orientation: 'portrait', margins: 10 }
  conditional_formatting jsonb,  -- [{ field: 'amount', condition: 'gt 100000', bgColor: '#FEE2E2' }]
  chart_config jsonb,      -- { type: 'pie', field: 'category', metric: 'amount' }

  -- Sharing & scheduling
  is_public boolean DEFAULT false,
  shared_with text[],      -- ['role:manager', 'user:uuid', 'department:sales']
  schedule text,           -- 'daily', 'weekly', 'monthly', 'custom'
  email_recipients text[],

  created_by uuid REFERENCES auth.users(id),
  is_favorite boolean DEFAULT false,
  view_count integer DEFAULT 0,
  last_viewed_at timestamptz,
  created_at timestamptz DEFAULT now(),
  updated_at timestamptz DEFAULT now(),
  UNIQUE(tenant_id, report_name)
);

-- ===== INDUSTRY-SPECIFIC REPORT TEMPLATES =====
CREATE TABLE reports.report_templates (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  industry_id text NOT NULL,  -- 'retail', 'manufacturing', 'saas', 'healthcare', etc.
  industry_name text,
  report_name text NOT NULL,
  report_type text,
  template_config jsonb NOT NULL,  -- Complete report definition
  description text,
  is_default boolean DEFAULT false,
  sort_order integer DEFAULT 0,
  created_at timestamptz DEFAULT now()
);

-- ===== SAVED REPORT INSTANCES =====
CREATE TABLE reports.report_runs (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES accounting.companies(tenant_id),
  report_id uuid REFERENCES reports.custom_reports(id),
  generated_by uuid REFERENCES auth.users(id),
  report_data jsonb NOT NULL,  -- Cached report data
  row_count integer,
  total_pages integer,
  generation_time_ms integer,
  generated_at timestamptz DEFAULT now(),
  expires_at timestamptz DEFAULT now() + interval '30 days'
);

-- ===== REPORT DISTRIBUTION HISTORY =====
CREATE TABLE reports.report_distributions (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES accounting.companies(tenant_id),
  report_id uuid REFERENCES reports.custom_reports(id),
  distribution_method text CHECK (distribution_method IN ('email', 'print', 'export', 'web')),
  recipient text,
  sent_at timestamptz DEFAULT now(),
  status text CHECK (status IN ('pending', 'sent', 'failed', 'viewed'))
);

-- ===== INDEXES =====
CREATE INDEX idx_custom_fields_module ON core.module_custom_fields(tenant_id, module_name, entity_type);
CREATE INDEX idx_custom_reports_tenant ON reports.custom_reports(tenant_id);
CREATE INDEX idx_custom_reports_created ON reports.custom_reports(created_by, created_at DESC);
CREATE INDEX idx_report_runs_report ON reports.report_runs(report_id);
CREATE INDEX idx_branding_tenant ON accounting.company_branding(tenant_id);

-- ===== RLS POLICIES =====
ALTER TABLE accounting.company_branding ENABLE ROW LEVEL SECURITY;
ALTER TABLE core.module_custom_fields ENABLE ROW LEVEL SECURITY;
ALTER TABLE reports.custom_reports ENABLE ROW LEVEL SECURITY;
ALTER TABLE reports.report_runs ENABLE ROW LEVEL SECURITY;

CREATE POLICY tenant_policy ON accounting.company_branding
  USING (tenant_id = (SELECT company_id FROM hr.staff WHERE user_id = auth.uid() LIMIT 1));
CREATE POLICY tenant_policy ON core.module_custom_fields
  USING (tenant_id = (SELECT company_id FROM hr.staff WHERE user_id = auth.uid() LIMIT 1));
CREATE POLICY tenant_policy ON reports.custom_reports
  USING (tenant_id = (SELECT company_id FROM hr.staff WHERE user_id = auth.uid() LIMIT 1));
CREATE POLICY tenant_policy ON reports.report_runs
  USING (tenant_id = (SELECT company_id FROM hr.staff WHERE user_id = auth.uid() LIMIT 1));

-- ===== API FUNCTIONS =====

-- Get company branding (public, cacheable)
CREATE OR REPLACE FUNCTION accounting.get_company_branding(p_tenant uuid)
RETURNS accounting.company_branding LANGUAGE sql STABLE SET search_path = '' AS $$
  SELECT * FROM accounting.company_branding WHERE tenant_id = p_tenant;
$$;
REVOKE EXECUTE ON FUNCTION accounting.get_company_branding(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION accounting.get_company_branding(uuid) TO authenticated;

-- Save/update branding
CREATE OR REPLACE FUNCTION accounting.save_company_branding(p_tenant uuid, p_branding jsonb)
RETURNS accounting.company_branding LANGUAGE sql SECURITY DEFINER SET search_path = '' AS $$
  INSERT INTO accounting.company_branding (tenant_id, logo_url, primary_color, secondary_color, accent_color, font_family, report_footer_text)
  VALUES (p_tenant, p_branding->>'logo_url', p_branding->>'primary_color', p_branding->>'secondary_color', p_branding->>'accent_color', p_branding->>'font_family', p_branding->>'report_footer_text')
  ON CONFLICT (tenant_id) DO UPDATE SET
    logo_url = COALESCE(EXCLUDED.logo_url, accounting.company_branding.logo_url),
    primary_color = COALESCE(EXCLUDED.primary_color, accounting.company_branding.primary_color),
    secondary_color = COALESCE(EXCLUDED.secondary_color, accounting.company_branding.secondary_color),
    accent_color = COALESCE(EXCLUDED.accent_color, accounting.company_branding.accent_color),
    font_family = COALESCE(EXCLUDED.font_family, accounting.company_branding.font_family),
    report_footer_text = COALESCE(EXCLUDED.report_footer_text, accounting.company_branding.report_footer_text),
    updated_at = now()
  RETURNING *;
$$;
REVOKE EXECUTE ON FUNCTION accounting.save_company_branding(uuid, jsonb) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION accounting.save_company_branding(uuid, jsonb) TO authenticated;

-- Add custom field to any module
CREATE OR REPLACE FUNCTION core.add_custom_field(p_tenant uuid, p_module text, p_entity text, p_config jsonb)
RETURNS core.module_custom_fields LANGUAGE sql SECURITY DEFINER SET search_path = '' AS $$
  INSERT INTO core.module_custom_fields (
    tenant_id, module_name, entity_type, field_name, field_type, field_label, description,
    is_required, is_searchable, is_sortable, show_in_list, default_value, field_options,
    created_by
  )
  VALUES (
    p_tenant, p_module, p_entity, p_config->>'field_name', p_config->>'field_type',
    p_config->>'field_label', p_config->>'description',
    (p_config->>'is_required')::boolean, (p_config->>'is_searchable')::boolean,
    (p_config->>'is_sortable')::boolean, (p_config->>'show_in_list')::boolean,
    p_config->>'default_value', p_config->'field_options', auth.uid()
  )
  RETURNING *;
$$;
REVOKE EXECUTE ON FUNCTION core.add_custom_field(uuid, text, text, jsonb) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION core.add_custom_field(uuid, text, text, jsonb) TO authenticated;

-- Create custom report
CREATE OR REPLACE FUNCTION reports.create_custom_report(p_tenant uuid, p_config jsonb)
RETURNS reports.custom_reports LANGUAGE sql SECURITY DEFINER SET search_path = '' AS $$
  INSERT INTO reports.custom_reports (
    tenant_id, report_name, report_type, source_module, source_table,
    columns, filters, group_by, sort_by, totals, format_settings, created_by
  )
  VALUES (
    p_tenant, p_config->>'report_name', p_config->>'report_type',
    p_config->>'source_module', p_config->>'source_table',
    p_config->'columns', p_config->'filters', p_config->'group_by',
    p_config->'sort_by', p_config->'totals', p_config->'format_settings', auth.uid()
  )
  RETURNING *;
$$;
REVOKE EXECUTE ON FUNCTION reports.create_custom_report(uuid, jsonb) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION reports.create_custom_report(uuid, jsonb) TO authenticated;

-- Get industry template reports
CREATE OR REPLACE FUNCTION reports.get_industry_templates(p_industry text)
RETURNS SETOF reports.report_templates LANGUAGE sql STABLE SET search_path = '' AS $$
  SELECT * FROM reports.report_templates
  WHERE industry_id = p_industry
  ORDER BY is_default DESC, sort_order ASC;
$$;
REVOKE EXECUTE ON FUNCTION reports.get_industry_templates(text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION reports.get_industry_templates(text) TO authenticated;

-- Apply industry template to company
CREATE OR REPLACE FUNCTION reports.apply_industry_templates(p_tenant uuid, p_industry text)
RETURNS TABLE(report_id uuid, report_name text, status text) LANGUAGE sql SECURITY DEFINER SET search_path = '' AS $$
  WITH applied AS (
    INSERT INTO reports.custom_reports (
      tenant_id, report_name, report_type, source_module, source_table,
      columns, filters, group_by, sort_by, totals, format_settings, created_by
    )
    SELECT
      p_tenant, t.report_name, t.template_config->>'report_type',
      t.template_config->>'source_module', t.template_config->>'source_table',
      t.template_config->'columns', t.template_config->'filters',
      t.template_config->'group_by', t.template_config->'sort_by',
      t.template_config->'totals', t.template_config->'format_settings', auth.uid()
    FROM reports.report_templates t
    WHERE t.industry_id = p_industry AND t.is_default = true
    ON CONFLICT (tenant_id, report_name) DO NOTHING
    RETURNING id, report_name
  )
  SELECT applied.id, applied.report_name, 'created'::text FROM applied;
$$;
REVOKE EXECUTE ON FUNCTION reports.apply_industry_templates(uuid, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION reports.apply_industry_templates(uuid, text) TO authenticated;
