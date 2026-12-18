// Shapes returned by the outgoing-events RPCs (core.bus_* in migrations 3010 and 8500-8503)

export type Condition = { field: string; op: ConditionOp; value: string };

export type ConditionOp = 'equals' | 'not_equals' | 'contains' | 'greater_than' | 'less_than' | 'is_set' | 'is_empty';

export const CONDITION_OPS: { op: ConditionOp; label: string; needsValue: boolean }[] = [
  { op: 'equals', label: 'is', needsValue: true },
  { op: 'not_equals', label: 'is not', needsValue: true },
  { op: 'contains', label: 'contains', needsValue: true },
  { op: 'greater_than', label: 'is more than', needsValue: true },
  { op: 'less_than', label: 'is less than', needsValue: true },
  { op: 'is_set', label: 'has a value', needsValue: false },
  { op: 'is_empty', label: 'is empty', needsValue: false }
];

export type Connection = {
  id: string; name: string; event_types: string[]; target: 'handler' | 'webhook'; webhook_id: string | null;
  enabled: boolean; match: 'all' | 'any'; conditions: Condition[];
  webhook_name: string | null; webhook_enabled: boolean | null; webhook_url: string | null; handler_label: string | null;
  waiting: number; delivered_7: number; failed_7: number; last_at: string | null;
};

export type CatalogEntry = {
  event_type: string; module: string; label: string; description: string; entity_table: string | null;
  fields: string[] | null; sample: unknown; last_30_days: number;
};

export type DeliveryStatus = 'pending' | 'sent' | 'delivered' | 'failed' | 'skipped';

export type Delivery = {
  id: string; subscription_id: string; subscription_name: string; event_id: string; event_type: string;
  entity_table: string | null; entity_id: string | null; occurred_at: string; idempotency_key: string; replay: boolean;
  status: DeliveryStatus; attempts: number; max_attempts: number; next_attempt_at: string | null; last_error: string | null;
  created_at: string; finished_at: string | null; status_code: number | null; duration_ms: number | null;
  request_body: unknown; response_body: string | null;
};

export const STATUS_LABEL: Record<DeliveryStatus, { label: string; badge: string }> = {
  pending: { label: 'Waiting', badge: 'pending' },
  sent: { label: 'Sending', badge: 'pending' },
  delivered: { label: 'Delivered', badge: 'active' },
  failed: { label: 'Failed', badge: 'inactive' },
  skipped: { label: 'Skipped', badge: 'inactive' }
};
