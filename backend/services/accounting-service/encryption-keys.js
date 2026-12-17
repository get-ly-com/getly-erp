// Encryption key rotation automation routes (gap register category 57 "Data Encryption", migration
// 6403). security.enc_keys/enc_key_rotate/enc_key_save already existed but had no reachable route;
// this adds only the two routes the gap asks for (detect overdue, run the sweep now). Mirrors
// sox-controls.js's /sox-controls/overdue pair for compliance.sox_control_overdue (migration 6393).
const { rankOverdueKeys } = require('./encryption-keys-calc');

const todayIso = () => new Date().toISOString().slice(0, 10);

module.exports = function registerEncryptionKeys(app, { sendError }) {
  const schema = (req) => req.db.schema('security');

  // security.enc_key_overdue / enc_key_rotation_alerts_run raise a plain message via
  // security.require_role (errcode 42501) when the signed-in member is not owner/admin, or when the
  // tenant membership itself is missing. Mirrors sox-controls.js's fromRpcError shape.
  const fromRpcError = (error) => {
    if (error?.code === '42501') return Object.assign(new Error(error.message), { status: 403 });
    return error;
  };

  const callRpc = async (req, name, params = {}) => {
    const { data, error } = await schema(req).rpc(name, { p_tenant: req.tenantId, ...params });
    if (error) throw fromRpcError(error);
    return data;
  };

  // Which active encryption keys have gone past their own rotation_days cadence, ranked most-overdue
  // first. Owner/admin only (enforced in security.enc_key_overdue itself).
  app.get('/encryption-keys/rotation-overdue', async (req, res) => {
    try {
      const rows = await callRpc(req, 'enc_key_overdue');
      res.json(rankOverdueKeys(rows || [], todayIso()));
    } catch (error) {
      sendError(res, error);
    }
  });

  // Runs the overdue-rotation notification sweep for this tenant right now, instead of waiting for
  // the nightly cron job (security.enc_key_rotation_alerts(), migration 6403).
  app.post('/encryption-keys/rotation-overdue/alerts/run', async (req, res) => {
    try {
      const summary = await callRpc(req, 'enc_key_rotation_alerts_run');
      res.json(summary);
    } catch (error) {
      sendError(res, error);
    }
  });
};
