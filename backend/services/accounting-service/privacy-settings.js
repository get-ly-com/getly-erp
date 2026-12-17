// Routes for the per-tenant privacy toggle panel. public.privacy_get/public.privacy_set already
// exist live and already enforce everything (owner/admin for the write, membership for both); this
// file only gives them a route. See migration 6432's header for the read-only findings on why
// core.privacy_settings itself needed no RLS change: every access goes through these two RPCs.
//
// GET /privacy/settings -- any tenant member (public.privacy_get checks membership itself)
// PUT /privacy/settings -- body { key, value }; owner/admin only (public.privacy_set checks this)
const { validateSettingUpdate } = require('./privacy-settings-calc');

module.exports = function registerPrivacySettings(app, { sendError }) {
  // public.privacy_get/privacy_set raise a plain message (Postgres error P0001) for both "you are
  // not a member" and "only an owner or admin can do that" -- the same shape mobile-sync.js and
  // sox-controls.js already wrap, so a role refusal reads as 400 and there is no "not found" case
  // for a single-row-per-tenant table.
  const fromRpcError = (error) => (error?.code === 'P0001' ? Object.assign(new Error(error.message), { status: 400 }) : error);

  const callRpc = async (req, name, params = {}) => {
    const { data, error } = await req.db.rpc(name, { p_tenant: req.tenantId, ...params });
    if (error) throw fromRpcError(error);
    return data;
  };

  app.get('/privacy/settings', async (req, res) => {
    try {
      res.json(await callRpc(req, 'privacy_get'));
    } catch (error) {
      sendError(res, error);
    }
  });

  app.put('/privacy/settings', async (req, res) => {
    try {
      const body = req.body || {};
      const errors = validateSettingUpdate({ key: body.key, value: body.value });
      if (errors.length) throw Object.assign(new Error(errors.join('; ')), { status: 400 });
      res.json(await callRpc(req, 'privacy_set', { p_key: body.key, p_value: body.value }));
    } catch (error) {
      sendError(res, error);
    }
  });
};
