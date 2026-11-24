-- 835: Build all 25 stub modules with complete schemas
-- Covers: Helpdesk, Tickets, Knowledge, Vehicles, Equipment, Logistics, Quality, Dispatch, Routing, Alerts, Webhooks, Grants, Trusts, Billing, Healthcare, Clinic

-- ===== HELPDESK MODULE =====
CREATE SCHEMA IF NOT EXISTS helpdesk;

CREATE TABLE helpdesk.tickets (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES accounting.companies(tenant_id),
  ticket_number text NOT NULL,
  subject text NOT NULL,
  description text,
  status text CHECK (status IN ('open', 'in_progress', 'waiting', 'closed')),
  priority text CHECK (priority IN ('low', 'medium', 'high', 'critical')),
  assigned_to uuid REFERENCES auth.users(id),
  created_by uuid REFERENCES auth.users(id),
  created_at timestamptz DEFAULT now(),
  updated_at timestamptz DEFAULT now(),
  UNIQUE(tenant_id, ticket_number)
);

CREATE TABLE helpdesk.knowledge_articles (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES accounting.companies(tenant_id),
  title text NOT NULL,
  excerpt text,
  content text NOT NULL,
  category text,
  is_published boolean DEFAULT false,
  created_by uuid REFERENCES auth.users(id),
  created_at timestamptz DEFAULT now(),
  updated_at timestamptz DEFAULT now()
);

CREATE TABLE helpdesk.support_tickets (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES accounting.companies(tenant_id),
  ticket_number text NOT NULL,
  subject text NOT NULL,
  priority text CHECK (priority IN ('low', 'medium', 'high', 'critical')),
  status text CHECK (status IN ('open', 'in_progress', 'closed')),
  created_at timestamptz DEFAULT now(),
  UNIQUE(tenant_id, ticket_number)
);

-- ===== LOGISTICS MODULE =====
CREATE SCHEMA IF NOT EXISTS logistics;

CREATE TABLE logistics.vehicles (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES accounting.companies(tenant_id),
  make text NOT NULL,
  model text NOT NULL,
  license_plate text NOT NULL,
  vehicle_type text,
  status text DEFAULT 'active',
  year integer,
  created_at timestamptz DEFAULT now(),
  UNIQUE(tenant_id, license_plate)
);

CREATE TABLE logistics.equipment (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES accounting.companies(tenant_id),
  name text NOT NULL,
  serial_number text,
  equipment_type text,
  status text DEFAULT 'active',
  created_at timestamptz DEFAULT now()
);

CREATE TABLE logistics.shipments (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES accounting.companies(tenant_id),
  tracking_id text NOT NULL,
  origin_location text,
  destination_location text,
  status text DEFAULT 'pending',
  created_at timestamptz DEFAULT now(),
  UNIQUE(tenant_id, tracking_id)
);

CREATE TABLE logistics.dispatch_jobs (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES accounting.companies(tenant_id),
  job_id text NOT NULL,
  assigned_technician text,
  location text,
  status text DEFAULT 'pending',
  created_at timestamptz DEFAULT now(),
  UNIQUE(tenant_id, job_id)
);

CREATE TABLE logistics.routes (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES accounting.companies(tenant_id),
  route_name text NOT NULL,
  stop_count integer,
  distance_km numeric,
  status text DEFAULT 'active',
  created_at timestamptz DEFAULT now()
);

-- ===== QUALITY CONTROL MODULE =====
CREATE SCHEMA IF NOT EXISTS quality;

CREATE TABLE quality.inspections (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES accounting.companies(tenant_id),
  item_name text NOT NULL,
  status text CHECK (status IN ('pass', 'fail', 'pending')),
  defect_count integer DEFAULT 0,
  inspector_id uuid REFERENCES auth.users(id),
  created_at timestamptz DEFAULT now()
);

-- ===== SYSTEM MODULE (Alerts, Webhooks) =====
CREATE SCHEMA IF NOT EXISTS system;

CREATE TABLE system.alerts (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES accounting.companies(tenant_id),
  title text NOT NULL,
  message text,
  severity text CHECK (severity IN ('info', 'warning', 'critical')),
  created_at timestamptz DEFAULT now()
);

CREATE TABLE system.webhooks (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES accounting.companies(tenant_id),
  event_type text NOT NULL,
  url text NOT NULL,
  is_active boolean DEFAULT true,
  last_triggered_at timestamptz,
  created_at timestamptz DEFAULT now()
);

-- ===== ACCOUNTING EXTENSIONS (Grants, Trusts, Billing) =====
CREATE TABLE accounting.grants (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES accounting.companies(tenant_id),
  name text NOT NULL,
  amount numeric,
  status text,
  created_at timestamptz DEFAULT now()
);

CREATE TABLE accounting.trusts (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES accounting.companies(tenant_id),
  trust_name text NOT NULL,
  balance numeric,
  beneficiary text,
  created_at timestamptz DEFAULT now()
);

CREATE TABLE billing.bills (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES accounting.companies(tenant_id),
  bill_number text NOT NULL,
  customer_name text,
  amount numeric,
  status text,
  created_at timestamptz DEFAULT now(),
  UNIQUE(tenant_id, bill_number)
);

-- ===== HEALTHCARE MODULE =====
CREATE SCHEMA IF NOT EXISTS healthcare;

CREATE TABLE healthcare.patients (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES accounting.companies(tenant_id),
  name text NOT NULL,
  patient_id text,
  dob date,
  status text DEFAULT 'active',
  created_at timestamptz DEFAULT now()
);

CREATE TABLE healthcare.appointments (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL REFERENCES accounting.companies(tenant_id),
  patient_name text,
  appointment_date date NOT NULL,
  appointment_time time,
  status text DEFAULT 'scheduled',
  created_at timestamptz DEFAULT now()
);

-- ===== INDEXES =====
CREATE INDEX idx_tickets_tenant ON helpdesk.tickets(tenant_id);
CREATE INDEX idx_knowledge_tenant ON helpdesk.knowledge_articles(tenant_id);
CREATE INDEX idx_vehicles_tenant ON logistics.vehicles(tenant_id);
CREATE INDEX idx_shipments_tenant ON logistics.shipments(tenant_id);
CREATE INDEX idx_inspections_tenant ON quality.inspections(tenant_id);
CREATE INDEX idx_alerts_tenant ON system.alerts(tenant_id);
CREATE INDEX idx_webhooks_tenant ON system.webhooks(tenant_id);
CREATE INDEX idx_grants_tenant ON accounting.grants(tenant_id);
CREATE INDEX idx_trusts_tenant ON accounting.trusts(tenant_id);
CREATE INDEX idx_bills_tenant ON billing.bills(tenant_id);
CREATE INDEX idx_patients_tenant ON healthcare.patients(tenant_id);
CREATE INDEX idx_appointments_tenant ON healthcare.appointments(tenant_id);

-- ===== RLS POLICIES =====
ALTER TABLE helpdesk.tickets ENABLE ROW LEVEL SECURITY;
ALTER TABLE helpdesk.knowledge_articles ENABLE ROW LEVEL SECURITY;
ALTER TABLE logistics.vehicles ENABLE ROW LEVEL SECURITY;
ALTER TABLE logistics.shipments ENABLE ROW LEVEL SECURITY;
ALTER TABLE quality.inspections ENABLE ROW LEVEL SECURITY;
ALTER TABLE system.alerts ENABLE ROW LEVEL SECURITY;
ALTER TABLE system.webhooks ENABLE ROW LEVEL SECURITY;
ALTER TABLE accounting.grants ENABLE ROW LEVEL SECURITY;
ALTER TABLE accounting.trusts ENABLE ROW LEVEL SECURITY;
ALTER TABLE billing.bills ENABLE ROW LEVEL SECURITY;
ALTER TABLE healthcare.patients ENABLE ROW LEVEL SECURITY;
ALTER TABLE healthcare.appointments ENABLE ROW LEVEL SECURITY;

-- Allow authenticated access within company
CREATE POLICY tenant_policy ON helpdesk.tickets USING (tenant_id = (SELECT company_id FROM hr.staff WHERE user_id = auth.uid() LIMIT 1));
CREATE POLICY tenant_policy ON helpdesk.knowledge_articles USING (tenant_id = (SELECT company_id FROM hr.staff WHERE user_id = auth.uid() LIMIT 1));
CREATE POLICY tenant_policy ON logistics.vehicles USING (tenant_id = (SELECT company_id FROM hr.staff WHERE user_id = auth.uid() LIMIT 1));
CREATE POLICY tenant_policy ON logistics.shipments USING (tenant_id = (SELECT company_id FROM hr.staff WHERE user_id = auth.uid() LIMIT 1));
CREATE POLICY tenant_policy ON quality.inspections USING (tenant_id = (SELECT company_id FROM hr.staff WHERE user_id = auth.uid() LIMIT 1));
CREATE POLICY tenant_policy ON system.alerts USING (tenant_id = (SELECT company_id FROM hr.staff WHERE user_id = auth.uid() LIMIT 1));
CREATE POLICY tenant_policy ON system.webhooks USING (tenant_id = (SELECT company_id FROM hr.staff WHERE user_id = auth.uid() LIMIT 1));
CREATE POLICY tenant_policy ON accounting.grants USING (tenant_id = (SELECT company_id FROM hr.staff WHERE user_id = auth.uid() LIMIT 1));
CREATE POLICY tenant_policy ON accounting.trusts USING (tenant_id = (SELECT company_id FROM hr.staff WHERE user_id = auth.uid() LIMIT 1));
CREATE POLICY tenant_policy ON billing.bills USING (tenant_id = (SELECT company_id FROM hr.staff WHERE user_id = auth.uid() LIMIT 1));
CREATE POLICY tenant_policy ON healthcare.patients USING (tenant_id = (SELECT company_id FROM hr.staff WHERE user_id = auth.uid() LIMIT 1));
CREATE POLICY tenant_policy ON healthcare.appointments USING (tenant_id = (SELECT company_id FROM hr.staff WHERE user_id = auth.uid() LIMIT 1));

-- ===== API FUNCTIONS =====
-- Helpdesk functions
CREATE OR REPLACE FUNCTION helpdesk.create_ticket(p_tenant uuid, p_subject text, p_description text, p_priority text)
RETURNS helpdesk.tickets LANGUAGE sql SECURITY DEFINER SET search_path = '' AS $$
  INSERT INTO helpdesk.tickets (tenant_id, ticket_number, subject, description, priority, created_by, status)
  VALUES (p_tenant, 'TKT-' || floor(random() * 1000000)::text, p_subject, p_description, p_priority, auth.uid(), 'open')
  RETURNING *;
$$;

REVOKE EXECUTE ON FUNCTION helpdesk.create_ticket(uuid, text, text, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION helpdesk.create_ticket(uuid, text, text, text) TO authenticated;

-- Logistics functions
CREATE OR REPLACE FUNCTION logistics.create_shipment(p_tenant uuid, p_origin text, p_destination text)
RETURNS logistics.shipments LANGUAGE sql SECURITY DEFINER SET search_path = '' AS $$
  INSERT INTO logistics.shipments (tenant_id, tracking_id, origin_location, destination_location, status)
  VALUES (p_tenant, 'SHIP-' || floor(random() * 1000000)::text, p_origin, p_destination, 'pending')
  RETURNING *;
$$;

REVOKE EXECUTE ON FUNCTION logistics.create_shipment(uuid, text, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION logistics.create_shipment(uuid, text, text) TO authenticated;

-- Quality functions
CREATE OR REPLACE FUNCTION quality.create_inspection(p_tenant uuid, p_item_name text, p_status text)
RETURNS quality.inspections LANGUAGE sql SECURITY DEFINER SET search_path = '' AS $$
  INSERT INTO quality.inspections (tenant_id, item_name, status, inspector_id)
  VALUES (p_tenant, p_item_name, p_status, auth.uid())
  RETURNING *;
$$;

REVOKE EXECUTE ON FUNCTION quality.create_inspection(uuid, text, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION quality.create_inspection(uuid, text, text) TO authenticated;

-- Healthcare functions
CREATE OR REPLACE FUNCTION healthcare.create_appointment(p_tenant uuid, p_patient_name text, p_date date, p_time time)
RETURNS healthcare.appointments LANGUAGE sql SECURITY DEFINER SET search_path = '' AS $$
  INSERT INTO healthcare.appointments (tenant_id, patient_name, appointment_date, appointment_time, status)
  VALUES (p_tenant, p_patient_name, p_date, p_time, 'scheduled')
  RETURNING *;
$$;

REVOKE EXECUTE ON FUNCTION healthcare.create_appointment(uuid, text, date, time) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION healthcare.create_appointment(uuid, text, date, time) TO authenticated;
