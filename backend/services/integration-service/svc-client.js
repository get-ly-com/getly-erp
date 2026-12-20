// Server only. Database access without the service-role key (ZERO-ACCESS-AUDIT.md gap 5, migration 3214).
// Calls go out with the public (anon) key plus this service's own key, through public.svc_call, which runs a
// function only if it is on this service's allow-list (sysadmin.server_key_functions).
// Shaped like a supabase-js client for .schema(s).rpc(name, args) and .rpc(name, args).
// Keep the copies in brain-service/lib, discovery-service, integration-service, accounting-service and registration-detector the same.
const { createClient } = require('@supabase/supabase-js');

const MIN_KEY = 32;

// supabase-js's realtime client needs a WebSocket on Node 20; services that ship ws hand it over
let transport = null;
try { transport = require('ws'); } catch { transport = null; }

// envName: the variable holding this service's key, e.g. 'SERVER_KEY_BRAIN'. Returns null when not set up.
const svcClient = (envName, defaultSchema = 'public') => {
  const url = process.env.SUPABASE_URL;
  const anon = process.env.SUPABASE_ANON_KEY;
  const key = process.env[envName] || '';
  if (!url || !anon || key.length < MIN_KEY) return null;
  const db = createClient(url, anon, {
    auth: { persistSession: false, autoRefreshToken: false },
    ...(transport ? { realtime: { transport } } : {})
  });
  const inSchema = (schema) => ({
    rpc: async (name, args = {}) => {
      const { data, error, status } = await db.rpc('svc_call', { p_key: key, p_fn: `${schema}.${name}`, p_args: args || {} });
      return { data, error, status };
    }
  });
  return { schema: inSchema, rpc: (name, args) => inSchema(defaultSchema).rpc(name, args) };
};

module.exports = { svcClient };
