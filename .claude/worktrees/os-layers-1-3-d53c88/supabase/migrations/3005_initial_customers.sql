-- Initial customer setup for new companies
-- Migration: 3005

CREATE TABLE genesis.initial_customers (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  company_id uuid NOT NULL REFERENCES genesis.companies(id) ON DELETE CASCADE,
  customer_id uuid NOT NULL,
  acquisition_date timestamptz NOT NULL DEFAULT now(),
  revenue_generated numeric(15,2) DEFAULT 0,
  created_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE(company_id, customer_id)
);

CREATE INDEX idx_initial_customers_company ON genesis.initial_customers(company_id);
CREATE INDEX idx_initial_customers_customer ON genesis.initial_customers(customer_id);
CREATE INDEX idx_initial_customers_acquisition ON genesis.initial_customers(acquisition_date);
