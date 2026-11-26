// API Request/Response types
export interface CreateSaasRequest {
  name: string;
  plan: 'starter' | 'professional' | 'enterprise';
  environment: 'development' | 'staging' | 'production';
  subdomain?: string;
  metadata?: Record<string, any>;
}

export interface CreateSaasResponse {
  id: string;
  status: string;
  subdomain: string;
  name: string;
  plan: string;
  environment: string;
  message: string;
  createdAt: string;
}

export interface ListSaasRequest {
  limit?: number;
  offset?: number;
}

export interface SaasStatusResponse {
  id: string;
  name: string;
  status: string;
  url: string | null;
  subdomain: string;
  plan: string;
  environment: string;
  errorMessage: string | null;
  createdAt: string;
  updatedAt: string;
}

export interface GenerateApiKeyRequest {
  name: string;
  expiresIn?: number;
}

export interface GenerateApiKeyResponse {
  id: string;
  name: string;
  key: string;
  message: string;
  expiresAt: string | null;
  createdAt: string;
}

export interface ApiKeyResponse {
  id: string;
  name: string;
  prefix: string;
  lastUsedAt: string | null;
  expiresAt: string | null;
  isActive: boolean;
  createdAt: string;
  revokedAt: string | null;
}

export interface RevenueEntry {
  id: string;
  developer_id: string;
  saas_id: string | null;
  amount: number;
  revenue_share_percentage: number;
  payout_amount: number;
  transaction_type: 'subscription' | 'transaction_fee' | 'api_call';
  status: 'pending' | 'processed' | 'paid';
  period_start: string;
  period_end: string;
  created_at: string;
  processed_at: string | null;
  paid_at: string | null;
}

export interface RevenueDashboard {
  totalRevenue: number;
  totalPayout: number;
  pendingRevenue: number;
  paidRevenue: number;
  averageSharePercentage: number;
  breakdown: Record<string, number>;
  monthlyData: Record<string, any>;
  transactionCount: number;
}

export interface MonthlyRevenueResponse {
  month: string;
  totalRevenue: number;
  totalPayout: number;
  transactionCount: number;
  byType: Record<string, any>;
  byStatus: Record<string, any>;
  entries: RevenueEntry[];
}

export interface PayoutHistoryResponse {
  total: number;
  payoutCount: number;
  limit: number;
  offset: number;
  items: Payout[];
}

export interface Payout {
  id: string;
  developer_id: string;
  amount: number;
  status: 'pending' | 'processing' | 'paid' | 'failed';
  paid_at: string | null;
  method: string;
  created_at: string;
}

export interface WebhookPayload {
  saasId: string;
  status: string;
  url?: string;
  error?: string;
  metadata?: Record<string, any>;
}

export interface BillingWebhookPayload {
  saasId: string;
  developerId: string;
  amount: number;
  type: 'subscription' | 'transaction_fee' | 'api_call';
  description?: string;
}

export interface DeveloperWebhookEvent {
  event: string;
  saasId: string;
  url?: string;
  error?: string;
  timestamp: string;
}

// Error response types
export interface ErrorResponse {
  error: string;
  message: string;
  details?: any;
  timestamp: string;
  requestId?: string;
}

export interface ListResponse<T> {
  total: number;
  limit?: number;
  offset?: number;
  items: T[];
}

// Database types
export interface DeveloperAccount {
  id: string;
  email: string;
  company_name: string;
  created_at: string;
  updated_at: string;
}

export interface ApiKey {
  id: string;
  developer_id: string;
  key_hash: string;
  name: string;
  last_used_at: string | null;
  expires_at: string | null;
  is_active: boolean;
  created_at: string;
  revoked_at: string | null;
}

export interface SaasInstance {
  id: string;
  developer_id: string;
  name: string;
  status: 'pending' | 'provisioning' | 'active' | 'failed' | 'suspended' | 'deleted';
  url: string | null;
  subdomain: string;
  plan: 'starter' | 'professional' | 'enterprise';
  environment: 'development' | 'staging' | 'production';
  created_at: string;
  updated_at: string;
  deleted_at: string | null;
  error_message: string | null;
  metadata: Record<string, any>;
}

export interface WebhookEvent {
  id: string;
  developer_id: string;
  event_type: string;
  data: Record<string, any>;
  delivered_at: string | null;
  retry_count: number;
  created_at: string;
}

// Service configuration types
export interface ServiceConfig {
  port: number;
  nodeEnv: string;
  logLevel: string;
  corsOrigins: string[];
  supabaseUrl: string;
  supabaseServiceKey: string;
  webhookSecret: string;
  provisioningServiceUrl: string;
}

// Request types with authentication
export interface AuthenticatedRequest {
  developerId: string;
  apiKeyId: string;
}
