// Shared labels and types for the data sync screens (planning.sync_* functions, migrations 8410-8411).

export type CatalogueItem = { key: string; name: string; category: string; entities: string[]; directions: string[]; how: string };
export type FieldMap = { our_field: string; their_field: string; transform: string; is_key: boolean };
export type SyncRun = {
  id: string; job_id: string; trigger: string; status: string; read_count: number; written: number; skipped: number;
  failed: number; conflicts: number; message: string | null; queued_at: string; started_at: string | null; finished_at: string | null;
};
export type SyncJob = {
  id: string; name: string; connector: string; entity: string; direction: string; schedule: string; run_at_hour: number;
  conflict_rule: string; active: boolean; next_run_at: string | null; maps: FieldMap[]; last_run: SyncRun | null;
  open_conflicts: number; waiting_retries: number;
};

export const ENTITY_LABEL: Record<string, string> = {
  customers: 'Customers', suppliers: 'Suppliers', items: 'Products and services', invoices: 'Sales invoices', bills: 'Bills',
  payments: 'Payments', orders: 'Orders', stock: 'Stock levels', contacts: 'Contacts', deals: 'Deals', employees: 'Employees',
  shipments: 'Shipments'
};
export const DIRECTION_LABEL: Record<string, string> = {
  pull: 'Bring into ErpJoy', push: 'Send from ErpJoy', both: 'Both ways'
};
export const SCHEDULE_LABEL: Record<string, string> = {
  manual: 'Only when I press Run', every_15_min: 'Every 15 minutes', hourly: 'Every hour', daily: 'Every day', weekly: 'Every Monday'
};
export const RULE_LABEL: Record<string, string> = {
  newest_wins: 'Newest change wins', ours_wins: 'ErpJoy always wins', theirs_wins: 'The other system always wins', ask_me: 'Ask me each time'
};
export const TRANSFORM_LABEL: Record<string, string> = {
  none: 'Copy as is', trim: 'Remove extra spaces', upper: 'CAPITALS', lower: 'lower case', number: 'As a number', date: 'As a date', yes_no: 'As yes / no'
};
export const RUN_STATUS: Record<string, [string, string]> = {
  queued: ['Waiting to run', 'pending'], running: ['Running', 'pending'], done: ['Done', 'active'],
  partial: ['Done with problems', 'pending'], failed: ['Failed', 'failed']
};
export const TRIGGER_LABEL: Record<string, string> = { schedule: 'On schedule', manual: 'Run by hand', retry: 'Retry' };

// The fields we suggest on our side for each kind of record
export const OUR_FIELDS: Record<string, string[]> = {
  customers: ['name', 'email', 'phone', 'tax_number', 'address', 'city', 'country', 'credit_limit', 'external_id'],
  suppliers: ['name', 'email', 'phone', 'tax_number', 'address', 'country', 'external_id'],
  items: ['sku', 'name', 'description', 'unit_price', 'cost', 'barcode', 'category', 'external_id'],
  invoices: ['number', 'customer', 'invoice_date', 'due_date', 'amount', 'currency', 'status', 'external_id'],
  bills: ['number', 'supplier', 'bill_date', 'due_date', 'amount', 'currency', 'status', 'external_id'],
  payments: ['reference', 'date', 'amount', 'currency', 'invoice', 'external_id'],
  orders: ['number', 'customer', 'order_date', 'total', 'currency', 'status', 'external_id'],
  stock: ['sku', 'location', 'quantity'],
  contacts: ['first_name', 'last_name', 'email', 'phone', 'company', 'external_id'],
  deals: ['title', 'contact', 'value', 'stage', 'close_date', 'external_id'],
  employees: ['employee_number', 'first_name', 'last_name', 'email', 'job_title', 'start_date', 'external_id'],
  shipments: ['tracking_number', 'order', 'carrier', 'status', 'shipped_at']
};

export const when = (value: string | null | undefined) => (value ? new Date(value).toLocaleString() : '—');
