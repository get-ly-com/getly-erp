/**
 * API Constants
 */

export const API_VERSION = 'v1';
export const API_PREFIX = `/api/${API_VERSION}`;

/**
 * Rate Limiting
 */
export const RATE_LIMITS = {
  GLOBAL: {
    windowMs: 15 * 60 * 1000, // 15 minutes
    max: 100,
  },
  AUTH: {
    windowMs: 15 * 60 * 1000,
    max: 50,
  },
  WEBHOOK: {
    windowMs: 60 * 1000, // 1 minute
    max: 1000,
  },
};

/**
 * SaaS Plans
 */
export const SAAS_PLANS = {
  STARTER: 'starter',
  PROFESSIONAL: 'professional',
  ENTERPRISE: 'enterprise',
} as const;

export const PLAN_LIMITS = {
  [SAAS_PLANS.STARTER]: {
    apiCallsPerDay: 10000,
    maxUsers: 10,
    storage: 1, // GB
    monthlyPrice: 29,
  },
  [SAAS_PLANS.PROFESSIONAL]: {
    apiCallsPerDay: 100000,
    maxUsers: 100,
    storage: 100, // GB
    monthlyPrice: 199,
  },
  [SAAS_PLANS.ENTERPRISE]: {
    apiCallsPerDay: Infinity,
    maxUsers: Infinity,
    storage: Infinity,
    monthlyPrice: null, // Custom pricing
  },
} as const;

/**
 * SaaS Statuses
 */
export const SAAS_STATUSES = {
  PENDING: 'pending',
  PROVISIONING: 'provisioning',
  ACTIVE: 'active',
  FAILED: 'failed',
  SUSPENDED: 'suspended',
  DELETED: 'deleted',
} as const;

/**
 * Environments
 */
export const ENVIRONMENTS = {
  DEVELOPMENT: 'development',
  STAGING: 'staging',
  PRODUCTION: 'production',
} as const;

/**
 * Revenue Share
 */
export const REVENUE_SHARE = {
  DEFAULT_SHARE_PERCENTAGE: 30,
  MINIMUM_PAYOUT: 100, // USD
  PAYOUT_FREQUENCY: 'monthly',
} as const;

/**
 * Transaction Types
 */
export const TRANSACTION_TYPES = {
  SUBSCRIPTION: 'subscription',
  TRANSACTION_FEE: 'transaction_fee',
  API_CALL: 'api_call',
} as const;

/**
 * Revenue Statuses
 */
export const REVENUE_STATUSES = {
  PENDING: 'pending',
  PROCESSED: 'processed',
  PAID: 'paid',
} as const;

/**
 * Payout Statuses
 */
export const PAYOUT_STATUSES = {
  PENDING: 'pending',
  PROCESSING: 'processing',
  PAID: 'paid',
  FAILED: 'failed',
} as const;

/**
 * Webhook Events
 */
export const WEBHOOK_EVENTS = {
  SAAS_PENDING: 'saas.pending',
  SAAS_PROVISIONING: 'saas.provisioning',
  SAAS_ACTIVE: 'saas.active',
  SAAS_FAILED: 'saas.failed',
  SAAS_SUSPENDED: 'saas.suspended',
  SAAS_DELETED: 'saas.deleted',
  REVENUE_RECORDED: 'revenue.recorded',
  PAYOUT_PROCESSED: 'payout.processed',
  API_KEY_ROTATED: 'api_key.rotated',
  API_KEY_REVOKED: 'api_key.revoked',
} as const;

/**
 * API Key Defaults
 */
export const API_KEY = {
  PREFIX: 'dev',
  HASH_ALGORITHM: 'sha256',
  DEFAULT_EXPIRY_DAYS: 365,
} as const;

/**
 * Pagination
 */
export const PAGINATION = {
  DEFAULT_LIMIT: 50,
  MAX_LIMIT: 500,
  DEFAULT_OFFSET: 0,
} as const;

/**
 * Validation
 */
export const VALIDATION = {
  NAME_MIN_LENGTH: 1,
  NAME_MAX_LENGTH: 255,
  SUBDOMAIN_MIN_LENGTH: 3,
  SUBDOMAIN_MAX_LENGTH: 63,
  EMAIL_MAX_LENGTH: 254,
} as const;

/**
 * Timeouts (in milliseconds)
 */
export const TIMEOUTS = {
  WEBHOOK_DELIVERY: 10000,
  DATABASE_QUERY: 30000,
  PROVISIONING: 5 * 60 * 1000, // 5 minutes
} as const;

/**
 * Cache TTL (in seconds)
 */
export const CACHE_TTL = {
  API_KEY: 60 * 60, // 1 hour
  SAAS_INSTANCE: 60 * 5, // 5 minutes
  REVENUE_DASHBOARD: 60 * 60, // 1 hour
} as const;

/**
 * Error Messages
 */
export const ERROR_MESSAGES = {
  INVALID_API_KEY: 'Invalid or missing API key',
  EXPIRED_API_KEY: 'API key has expired',
  INVALID_REQUEST: 'Invalid request parameters',
  RESOURCE_NOT_FOUND: 'Resource not found',
  PERMISSION_DENIED: 'Permission denied',
  CONFLICT: 'Resource already exists',
  INTERNAL_ERROR: 'Internal server error',
  RATE_LIMITED: 'Rate limit exceeded',
  SERVICE_UNAVAILABLE: 'Service temporarily unavailable',
} as const;

/**
 * Log Levels
 */
export const LOG_LEVELS = {
  DEBUG: 'debug',
  INFO: 'info',
  WARN: 'warn',
  ERROR: 'error',
} as const;

/**
 * Header Names
 */
export const HEADERS = {
  API_KEY: 'x-api-key',
  REQUEST_ID: 'x-request-id',
  WEBHOOK_SIGNATURE: 'x-webhook-signature',
  WEBHOOK_EVENT: 'x-webhook-event',
} as const;
