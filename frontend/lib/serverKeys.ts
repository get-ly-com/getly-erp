// Server only. One key per service (migration 3212). Each SERVER_KEY_<SERVICE> env var opens only that
// service's database functions. The shared EINVOICE_SERVER_KEY no longer opens any database function
// (migration 3213); it is only the wake-up token pg_cron sends to API routes.
export type ServerService = 'einvoice' | 'messaging' | 'automations' | 'payments' | 'logistics' | 'discovery' | 'docs' | 'guard' | 'backups';

const MIN = 32;

// The shared key pg_cron sends in the X-Einvoice-Key header to wake API routes. Only for checking that header.
export const wakeKey = (): string => {
  const k = process.env.EINVOICE_SERVER_KEY || '';
  return k.length >= MIN ? k : '';
};

// The key to pass as p_key to a service's database functions; '' when that service has no key on this server
export const serviceKey = (service: ServerService): string => {
  const own = process.env[`SERVER_KEY_${service.toUpperCase()}`] || '';
  return own.length >= MIN ? own : '';
};

const ALL: ServerService[] = ['payments', 'messaging', 'automations', 'einvoice', 'logistics', 'discovery', 'docs', 'guard', 'backups'];

// For public.srv_rate_hit, which every service key may call: the first service key set on this server, or ''
export const anyServiceKey = (): string => {
  for (const s of ALL) { const k = serviceKey(s); if (k) return k; }
  return '';
};
