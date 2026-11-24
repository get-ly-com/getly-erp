-- 740: Fitness / studio: class timetable, waitlist, memberships and packs, fees, tips.
-- Built on the Scheduler: a class is a group service (capacity > 1) with a person and a start time,
-- and every place taken is an ordinary scheduler.bookings row (so the calendar, public page,
-- reminders, attendance and HR commissions all keep working).

ALTER TABLE scheduler.services
  ADD COLUMN IF NOT EXISTS late_cancel_hours INT NOT NULL DEFAULT 12 CHECK (late_cancel_hours BETWEEN 0 AND 336),
  ADD COLUMN IF NOT EXISTS late_cancel_fee NUMERIC(12,2) NOT NULL DEFAULT 0 CHECK (late_cancel_fee >= 0),
  ADD COLUMN IF NOT EXISTS no_show_fee NUMERIC(12,2) NOT NULL DEFAULT 0 CHECK (no_show_fee >= 0),
  ADD COLUMN IF NOT EXISTS deposit_pct NUMERIC(5,2) NOT NULL DEFAULT 0 CHECK (deposit_pct BETWEEN 0 AND 100),
  ADD COLUMN IF NOT EXISTS credits_per_booking INT NOT NULL DEFAULT 1 CHECK (credits_per_booking BETWEEN 0 AND 50);

CREATE TABLE IF NOT EXISTS scheduler.studio_plans (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  name TEXT NOT NULL CHECK (length(btrim(name)) BETWEEN 1 AND 120),
  kind TEXT NOT NULL DEFAULT 'membership' CHECK (kind IN ('membership', 'pack')),
  price NUMERIC(12,2) NOT NULL DEFAULT 0 CHECK (price >= 0),
  period TEXT NOT NULL DEFAULT 'month' CHECK (period IN ('week', 'month', 'year')),
  credits INT CHECK (credits IS NULL OR credits BETWEEN 1 AND 1000), -- NULL = unlimited classes
  valid_days INT CHECK (valid_days IS NULL OR valid_days BETWEEN 1 AND 1095), -- packs expire
  freeze_max_days INT NOT NULL DEFAULT 60 CHECK (freeze_max_days BETWEEN 0 AND 365),
  active BOOLEAN NOT NULL DEFAULT true,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, name)
);

CREATE TABLE IF NOT EXISTS scheduler.studio_memberships (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  plan_id UUID NOT NULL REFERENCES scheduler.studio_plans(id),
  contact_id UUID NOT NULL REFERENCES crm.contacts(id) ON DELETE CASCADE,
  status TEXT NOT NULL DEFAULT 'active' CHECK (status IN ('active', 'frozen', 'cancelled', 'expired')),
  started_on DATE NOT NULL DEFAULT current_date,
  next_due DATE,
  expires_on DATE,
  credits_left INT CHECK (credits_left IS NULL OR credits_left >= 0),
  frozen_from DATE,
  frozen_until DATE,
  cancel_on DATE,
  cancel_reason TEXT CHECK (length(cancel_reason) <= 500),
  subscription_id UUID, -- optional link to a billing subscription that collects the dues
  last_invoice_id UUID REFERENCES accounting.invoices(id) ON DELETE SET NULL,
  notes TEXT CHECK (length(notes) <= 2000),
  created_by UUID REFERENCES auth.users(id) ON DELETE SET NULL,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS studio_memberships_contact ON scheduler.studio_memberships (tenant_id, contact_id);

CREATE TABLE IF NOT EXISTS scheduler.studio_classes (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  service_id UUID NOT NULL REFERENCES scheduler.services(id),
  staff_id UUID NOT NULL REFERENCES auth.users(id),
  starts_at TIMESTAMPTZ NOT NULL,
  room TEXT CHECK (length(room) <= 120),
  status TEXT NOT NULL DEFAULT 'scheduled' CHECK (status IN ('scheduled', 'cancelled')),
  created_by UUID REFERENCES auth.users(id) ON DELETE SET NULL,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (service_id, staff_id, starts_at)
);
CREATE INDEX IF NOT EXISTS studio_classes_when ON scheduler.studio_classes (tenant_id, starts_at);

CREATE TABLE IF NOT EXISTS scheduler.studio_waitlist (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  class_id UUID NOT NULL REFERENCES scheduler.studio_classes(id) ON DELETE CASCADE,
  contact_id UUID NOT NULL REFERENCES crm.contacts(id) ON DELETE CASCADE,
  membership_id UUID REFERENCES scheduler.studio_memberships(id) ON DELETE SET NULL,
  status TEXT NOT NULL DEFAULT 'waiting' CHECK (status IN ('waiting', 'promoted', 'removed')),
  booking_id UUID REFERENCES scheduler.bookings(id) ON DELETE SET NULL,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE UNIQUE INDEX IF NOT EXISTS studio_waitlist_once ON scheduler.studio_waitlist (class_id, contact_id) WHERE status = 'waiting';

CREATE TABLE IF NOT EXISTS scheduler.studio_credit_moves (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  membership_id UUID NOT NULL REFERENCES scheduler.studio_memberships(id) ON DELETE CASCADE,
  booking_id UUID REFERENCES scheduler.bookings(id) ON DELETE SET NULL,
  change INT NOT NULL,
  reason TEXT NOT NULL CHECK (length(reason) <= 200),
  created_by UUID REFERENCES auth.users(id) ON DELETE SET NULL,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS scheduler.studio_fees (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  booking_id UUID NOT NULL REFERENCES scheduler.bookings(id) ON DELETE CASCADE,
  kind TEXT NOT NULL CHECK (kind IN ('late_cancel', 'no_show')),
  amount NUMERIC(12,2) NOT NULL CHECK (amount > 0),
  invoice_id UUID REFERENCES accounting.invoices(id) ON DELETE SET NULL,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (booking_id, kind)
);

CREATE TABLE IF NOT EXISTS scheduler.booking_tips (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  booking_id UUID NOT NULL REFERENCES scheduler.bookings(id) ON DELETE CASCADE,
  staff_user UUID NOT NULL REFERENCES auth.users(id),
  amount NUMERIC(12,2) NOT NULL CHECK (amount > 0 AND amount <= 100000),
  method TEXT NOT NULL DEFAULT 'card' CHECK (method IN ('cash', 'card', 'online')),
  created_by UUID REFERENCES auth.users(id) ON DELETE SET NULL,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS booking_tips_tenant ON scheduler.booking_tips (tenant_id, created_at);

ALTER TABLE scheduler.bookings
  ADD COLUMN IF NOT EXISTS membership_id UUID REFERENCES scheduler.studio_memberships(id) ON DELETE SET NULL,
  ADD COLUMN IF NOT EXISTS deposit_invoice_id UUID REFERENCES accounting.invoices(id) ON DELETE SET NULL;

-- Only the RPCs below touch these tables
DO $$
DECLARE t TEXT;
BEGIN
  FOREACH t IN ARRAY ARRAY['studio_plans','studio_memberships','studio_classes','studio_waitlist','studio_credit_moves','studio_fees','booking_tips'] LOOP
    EXECUTE format('ALTER TABLE scheduler.%I ENABLE ROW LEVEL SECURITY', t);
    EXECUTE format('REVOKE ALL ON scheduler.%I FROM anon, authenticated', t);
  END LOOP;
END $$;

-- One invoice for a studio charge (fee, dues, deposit). Mirrors scheduler.draft_invoice.
CREATE OR REPLACE FUNCTION scheduler.studio_invoice(p_tenant UUID, p_contact UUID, p_line TEXT, p_amount NUMERIC, p_note TEXT)
RETURNS UUID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  q crm.quotes;
  next_number BIGINT;
  inv UUID;
BEGIN
  q.tenant_id := p_tenant;
  q.contact_id := p_contact;
  PERFORM pg_advisory_xact_lock(hashtextextended(p_tenant::text, 7));
  SELECT coalesce(max(substring(i.invoice_number FROM '^INV-(\d+)$')::bigint), 0) + 1 INTO next_number
    FROM accounting.invoices i WHERE i.tenant_id = p_tenant;
  INSERT INTO accounting.invoices (tenant_id, invoice_number, customer_id, due_date, amount, currency, line_items, description)
    VALUES (p_tenant, 'INV-' || lpad(next_number::text, 4, '0'), crm.customer_for_quote(q), current_date + 7, 0,
      accounting.base_currency(p_tenant),
      jsonb_build_array(jsonb_build_object('description', left(p_line, 500), 'quantity', 1, 'unit_price', round(p_amount, 2))),
      left(p_note, 500))
    RETURNING id INTO inv;
  RETURN inv;
END $$;
REVOKE ALL ON FUNCTION scheduler.studio_invoice(UUID, UUID, TEXT, NUMERIC, TEXT) FROM PUBLIC, anon, authenticated;
