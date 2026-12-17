// Offline sync queue routes for public.mobile_sync_queue (migration 6415, NOT yet applied live).
// RLS on that table only grants SELECT, and only of the caller's own rows within their own tenant
// membership -- every write goes through the SECURITY DEFINER functions from the same migration,
// which re-check membership and ownership themselves. Conflict resolution between two devices'
// queued operations on the same entity is explicitly out of scope here (see the migration header);
// these routes only move a queued item through pending -> syncing -> synced/failed.
//
// GET  /mobile-sync/queue              -- list the caller's own queued items (any of the 4 roles)
// POST /mobile-sync/queue              -- enqueue an offline-made change
// POST /mobile-sync/queue/claim        -- claim a batch of the caller's own pending items
// POST /mobile-sync/queue/:id/ack      -- mark a claimed item synced or failed
const OPERATIONS = ['create', 'update', 'delete'];
const ACK_STATUSES = ['synced', 'failed'];

module.exports = function registerMobileSync(app, { sendError, UUID }) {
  // compliance-style SECURITY DEFINER functions here raise plain P0001 messages: a membership
  // refusal and a missing/foreign row both read as "Not found", everything else is a 400.
  const fromRpcError = (error) => {
    if (error?.code === 'P0001') {
      const status = /not found$/i.test(error.message || '') ? 404 : 400;
      return Object.assign(new Error(error.message), { status });
    }
    return error;
  };

  const callRpc = async (req, name, params = {}) => {
    const { data, error } = await req.db.rpc(name, { p_tenant: req.tenantId, ...params });
    if (error) throw fromRpcError(error);
    return data;
  };

  // Lists the caller's own queued items for this tenant, newest first. RLS already restricts this
  // to the caller's own rows, so no extra filtering is needed beyond the tenant itself.
  app.get('/mobile-sync/queue', async (req, res) => {
    try {
      let query = req.db
        .from('mobile_sync_queue')
        .select('*')
        .eq('tenant_id', req.tenantId)
        .order('created_at', { ascending: false });

      const { status } = req.query || {};
      if (status) query = query.eq('status', status);

      const { data, error } = await query;
      if (error) throw error;
      res.json(data || []);
    } catch (error) {
      sendError(res, error);
    }
  });

  // Enqueues one offline-made change. Always recorded under the caller's own user_id -- the RPC
  // itself ignores any attempt to set a different owner.
  app.post('/mobile-sync/queue', async (req, res) => {
    try {
      const { device_id, entity_type, entity_id, operation, payload } = req.body || {};
      if (!OPERATIONS.includes(operation)) {
        throw Object.assign(new Error('operation must be create, update or delete'), { status: 400 });
      }
      if (entity_id !== undefined && entity_id !== null && !UUID.test(entity_id)) {
        throw Object.assign(new Error('Invalid entity id'), { status: 400 });
      }
      const data = await callRpc(req, 'mobile_sync_enqueue', {
        p_device: device_id ?? null,
        p_entity_type: entity_type ?? null,
        p_entity_id: entity_id ?? null,
        p_operation: operation,
        p_payload: payload ?? null,
      });
      res.status(201).json(data);
    } catch (error) {
      sendError(res, error);
    }
  });

  // Claims a batch (default 20, capped at 100 inside the RPC) of the caller's own pending items and
  // marks them 'syncing', so a second device signed in as the same member never claims them too.
  app.post('/mobile-sync/queue/claim', async (req, res) => {
    try {
      const limit = req.body?.limit;
      const data = await callRpc(req, 'mobile_sync_claim', { p_limit: limit ?? null });
      res.json(data || []);
    } catch (error) {
      sendError(res, error);
    }
  });

  // Acknowledges one claimed ('syncing') item as synced or failed.
  app.post('/mobile-sync/queue/:id/ack', async (req, res) => {
    try {
      const { status, error_message } = req.body || {};
      if (!ACK_STATUSES.includes(status)) {
        throw Object.assign(new Error('status must be synced or failed'), { status: 400 });
      }
      const data = await callRpc(req, 'mobile_sync_ack', {
        p_id: req.params.id,
        p_status: status,
        p_error: error_message ?? null,
      });
      res.json(data);
    } catch (error) {
      sendError(res, error);
    }
  });
};
