-- Role-Based Row Level Security Policies
-- Migration: 0152

-- Enable RLS on all data tables
ALTER TABLE public.accounting_entries ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.sales_orders ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.sales_invoices ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.inventory_items ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.inventory_transactions ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.employees ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.manufacturing_work_orders ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.manufacturing_batches ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.field_service_orders ENABLE ROW LEVEL SECURITY;

-- Policy: Company-level isolation for all tables
-- Users can only see data from their company
CREATE POLICY "company_isolation_accounting" ON public.accounting_entries
  FOR SELECT USING (
    company_id IN (
      SELECT DISTINCT company_id FROM public.user_roles
      WHERE user_id = auth.uid() AND is_active = true
    )
  );

CREATE POLICY "company_isolation_sales_orders" ON public.sales_orders
  FOR SELECT USING (
    company_id IN (
      SELECT DISTINCT company_id FROM public.user_roles
      WHERE user_id = auth.uid() AND is_active = true
    )
  );

CREATE POLICY "company_isolation_sales_invoices" ON public.sales_invoices
  FOR SELECT USING (
    company_id IN (
      SELECT DISTINCT company_id FROM public.user_roles
      WHERE user_id = auth.uid() AND is_active = true
    )
  );

CREATE POLICY "company_isolation_inventory_items" ON public.inventory_items
  FOR SELECT USING (
    company_id IN (
      SELECT DISTINCT company_id FROM public.user_roles
      WHERE user_id = auth.uid() AND is_active = true
    )
  );

CREATE POLICY "company_isolation_inventory_transactions" ON public.inventory_transactions
  FOR SELECT USING (
    company_id IN (
      SELECT DISTINCT company_id FROM public.user_roles
      WHERE user_id = auth.uid() AND is_active = true
    )
  );

CREATE POLICY "company_isolation_employees" ON public.employees
  FOR SELECT USING (
    company_id IN (
      SELECT DISTINCT company_id FROM public.user_roles
      WHERE user_id = auth.uid() AND is_active = true
    )
  );

CREATE POLICY "company_isolation_work_orders" ON public.manufacturing_work_orders
  FOR SELECT USING (
    company_id IN (
      SELECT DISTINCT company_id FROM public.user_roles
      WHERE user_id = auth.uid() AND is_active = true
    )
  );

CREATE POLICY "company_isolation_batches" ON public.manufacturing_batches
  FOR SELECT USING (
    company_id IN (
      SELECT DISTINCT company_id FROM public.user_roles
      WHERE user_id = auth.uid() AND is_active = true
    )
  );

CREATE POLICY "company_isolation_field_orders" ON public.field_service_orders
  FOR SELECT USING (
    company_id IN (
      SELECT DISTINCT company_id FROM public.user_roles
      WHERE user_id = auth.uid() AND is_active = true
    )
  );

-- Policy: Compliance Officer - read-only access
CREATE POLICY "compliance_read_only_accounting" ON public.accounting_entries
  FOR UPDATE USING (false)
  FOR DELETE USING (false);

CREATE POLICY "compliance_read_only_sales" ON public.sales_orders
  FOR UPDATE USING (false)
  FOR DELETE USING (false);

-- Policy: Contractor - only their assigned projects (via team_id)
CREATE POLICY "contractor_team_scoped_field" ON public.field_service_orders
  FOR SELECT USING (
    team_id IN (
      SELECT team_id FROM public.user_roles
      WHERE user_id = auth.uid() AND role_id = (SELECT id FROM roles WHERE slug = 'contractor_temp')
    )
  );

-- Policy: Field Supervisor - region scoped
CREATE POLICY "field_supervisor_region_scoped" ON public.field_service_orders
  FOR SELECT USING (
    region_code IN (
      SELECT region_code FROM public.user_roles
      WHERE user_id = auth.uid() AND role_id = (SELECT id FROM roles WHERE slug = 'field_supervisor')
    )
  );

-- Policy: Manager write restrictions - >$10k requires approval gate
-- (Approval gate is enforced at application level via ApprovalGate component)

COMMIT;
