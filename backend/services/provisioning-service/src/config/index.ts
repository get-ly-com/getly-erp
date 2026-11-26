export interface Config {
  node_env: string;
  port: number;
  log_level: string;

  // API Keys
  provisioning_api_key: string;

  // Supabase
  supabase_url: string;
  supabase_service_key: string;
  database_url: string;

  // Vercel
  vercel_api_token: string;
  vercel_team_id?: string;

  // Railway
  railway_api_token: string;
  railway_project_id: string;

  // Stripe
  stripe_secret_key: string;
  stripe_publishable_key: string;
  stripe_webhook_secret?: string;

  // Namecheap
  namecheap_api_key?: string;
  namecheap_api_user?: string;

  // URLs
  cors_origin: string;
  dashboard_url: string;
  provisioning_api_url: string;

  // Rate Limiting
  rate_limit_requests: number;
  rate_limit_window_ms: number;

  // JWT
  jwt_secret: string;

  // Frontend
  next_public_supabase_url: string;
  next_public_supabase_anon_key: string;
}

function getConfig(): Config {
  const requiredEnvVars = [
    'PROVISIONING_API_KEY',
    'SUPABASE_URL',
    'SUPABASE_SERVICE_KEY',
    'DATABASE_URL',
    'VERCEL_API_TOKEN',
    'RAILWAY_API_TOKEN',
    'RAILWAY_PROJECT_ID',
    'STRIPE_SECRET_KEY',
    'STRIPE_PUBLISHABLE_KEY',
  ];

  // Check required environment variables
  const missing = requiredEnvVars.filter((envVar) => !process.env[envVar]);
  if (missing.length > 0) {
    console.warn(
      `Warning: Missing environment variables: ${missing.join(', ')}`
    );
  }

  const config: Config = {
    node_env: process.env.NODE_ENV || 'development',
    port: parseInt(process.env.PORT || '3001', 10),
    log_level: process.env.LOG_LEVEL || 'info',

    // API Keys
    provisioning_api_key: process.env.PROVISIONING_API_KEY || '',

    // Supabase
    supabase_url: process.env.SUPABASE_URL || '',
    supabase_service_key: process.env.SUPABASE_SERVICE_KEY || '',
    database_url: process.env.DATABASE_URL || '',

    // Vercel
    vercel_api_token: process.env.VERCEL_API_TOKEN || '',
    vercel_team_id: process.env.VERCEL_TEAM_ID,

    // Railway
    railway_api_token: process.env.RAILWAY_API_TOKEN || '',
    railway_project_id: process.env.RAILWAY_PROJECT_ID || '',

    // Stripe
    stripe_secret_key: process.env.STRIPE_SECRET_KEY || '',
    stripe_publishable_key: process.env.STRIPE_PUBLISHABLE_KEY || '',
    stripe_webhook_secret: process.env.STRIPE_WEBHOOK_SECRET,

    // Namecheap
    namecheap_api_key: process.env.NAMECHEAP_API_KEY,
    namecheap_api_user: process.env.NAMECHEAP_API_USER,

    // URLs
    cors_origin: process.env.CORS_ORIGIN || '*',
    dashboard_url: process.env.DASHBOARD_URL || 'http://localhost:3000',
    provisioning_api_url: process.env.PROVISIONING_API_URL || 'http://localhost:3001',

    // Rate Limiting
    rate_limit_requests: parseInt(process.env.RATE_LIMIT_REQUESTS || '100', 10),
    rate_limit_window_ms: parseInt(process.env.RATE_LIMIT_WINDOW_MS || '60000', 10),

    // JWT
    jwt_secret: process.env.JWT_SECRET || 'dev-secret-key',

    // Frontend
    next_public_supabase_url: process.env.NEXT_PUBLIC_SUPABASE_URL || '',
    next_public_supabase_anon_key: process.env.NEXT_PUBLIC_SUPABASE_ANON_KEY || '',
  };

  return config;
}

const config = getConfig();

export default config;

// Environment-specific defaults
export const developmentConfig: Partial<Config> = {
  log_level: 'debug',
};

export const productionConfig: Partial<Config> = {
  log_level: 'warn',
};

export const testConfig: Partial<Config> = {
  log_level: 'error',
  rate_limit_requests: 1000, // Higher limit for tests
};

// Get environment-specific config
export function getEnvironmentConfig(): Partial<Config> {
  switch (config.node_env) {
    case 'production':
      return productionConfig;
    case 'test':
      return testConfig;
    default:
      return developmentConfig;
  }
}
