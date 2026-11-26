import dotenv from 'dotenv';

dotenv.config();

export interface AppConfig {
  port: number;
  nodeEnv: string;
  logLevel: string;
  corsOrigins: string[];
  supabase: {
    url: string;
    anonKey: string;
    serviceKey: string;
  };
  services: {
    provisioningUrl: string;
    subscriptionUrl: string;
  };
  webhook: {
    secret: string;
    timeout: number;
  };
  api: {
    version: string;
    prefix: string;
  };
  rateLimit: {
    windowMs: number;
    maxRequests: number;
  };
}

function getEnvVar(key: string, defaultValue?: string): string {
  const value = process.env[key];
  if (!value && defaultValue === undefined) {
    throw new Error(`Missing environment variable: ${key}`);
  }
  return value || defaultValue || '';
}

function getEnvVarAsNumber(key: string, defaultValue?: number): number {
  const value = process.env[key];
  if (value === undefined && defaultValue === undefined) {
    throw new Error(`Missing environment variable: ${key}`);
  }
  return value ? parseInt(value, 10) : defaultValue || 0;
}

function getEnvVarAsArray(key: string, defaultValue?: string[]): string[] {
  const value = process.env[key];
  if (!value && (!defaultValue || defaultValue.length === 0)) {
    throw new Error(`Missing environment variable: ${key}`);
  }
  return value ? value.split(',').map((s) => s.trim()) : defaultValue || [];
}

function getEnvVarAsBoolean(key: string, defaultValue?: boolean): boolean {
  const value = process.env[key];
  if (value === undefined && defaultValue === undefined) {
    throw new Error(`Missing environment variable: ${key}`);
  }
  return value ? value.toLowerCase() === 'true' : defaultValue || false;
}

export const config: AppConfig = {
  port: getEnvVarAsNumber('PORT', 3002),
  nodeEnv: getEnvVar('NODE_ENV', 'development'),
  logLevel: getEnvVar('LOG_LEVEL', 'info'),
  corsOrigins: getEnvVarAsArray('CORS_ORIGINS', [
    'http://localhost:3000',
    'http://localhost:3001',
    'http://localhost:3002',
  ]),
  supabase: {
    url: getEnvVar('SUPABASE_URL'),
    anonKey: getEnvVar('SUPABASE_ANON_KEY', ''),
    serviceKey: getEnvVar('SUPABASE_SERVICE_KEY'),
  },
  services: {
    provisioningUrl: getEnvVar('PROVISIONING_SERVICE_URL', 'http://provisioning-service:3001'),
    subscriptionUrl: getEnvVar('SUBSCRIPTION_SERVICE_URL', 'http://subscription-service:3003'),
  },
  webhook: {
    secret: getEnvVar('WEBHOOK_SECRET', 'dev-webhook-secret'),
    timeout: getEnvVarAsNumber('WEBHOOK_TIMEOUT', 10000),
  },
  api: {
    version: 'v1',
    prefix: '/api/v1',
  },
  rateLimit: {
    windowMs: 15 * 60 * 1000, // 15 minutes
    maxRequests: 100,
  },
};

export default config;
