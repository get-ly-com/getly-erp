// CRUD for the four orphaned channel-campaign tables: marketing.sms_campaigns, wa_campaigns,
// mms_campaigns, push_campaigns. All four existed live, seeded with real columns and (for sms/wa)
// CHECK constraints, but no backend route anywhere read or wrote any of them before this file.
//
// Out of scope on purpose, same as the rest of this wave: no outbound call to any SMS/WhatsApp/
// push/MMS provider. /:id/launch and /:id/finish only flip the table's own status column and a
// timestamp column that already existed -- see multi-channel-campaigns-fields.js for exactly
// which ones and why.
const { CHANNELS, launchFields, finishFields } = require('./multi-channel-campaigns-fields');

const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const httpError = (status, message) => Object.assign(new Error(message), { status });

module.exports = function register(app, { sendError }) {
  const route = (handler) => async (req, res) => {
    try {
      await handler(req, res);
    } catch (error) {
      sendError(res, error);
    }
  };

  const requireId = (req) => {
    const id = req.params.id;
    if (!UUID.test(id)) throw httpError(404, 'Campaign not found');
    return id;
  };

  Object.entries(CHANNELS).forEach(([channel, config]) => {
    const prefix = `/${channel}-campaigns`;
    const table = (req) => req.db.schema('marketing').from(config.table);

    const loadOne = async (req, id) => {
      const { data, error } = await table(req).select('*').eq('id', id).eq(config.tenantColumn, req.tenantId).maybeSingle();
      if (error) throw error;
      if (!data) throw httpError(404, 'Campaign not found');
      return data;
    };

    // GET /:channel-campaigns -> every campaign for the tenant, newest first
    app.get(prefix, route(async (req, res) => {
      const { data, error } = await table(req)
        .select('*')
        .eq(config.tenantColumn, req.tenantId)
        .order('created_at', { ascending: false });
      if (error) throw error;
      res.json(data || []);
    }));

    // GET /:channel-campaigns/:id
    app.get(`${prefix}/:id`, route(async (req, res) => {
      res.json(await loadOne(req, requireId(req)));
    }));

    // POST /:channel-campaigns -> create a draft campaign record (no sending)
    app.post(prefix, route(async (req, res) => {
      const fields = config.createFields(req.body || {});
      const { data, error } = await table(req).insert([{ [config.tenantColumn]: req.tenantId, ...fields }]).select('*');
      if (error) throw error;
      res.status(201).json(data[0]);
    }));

    // PUT /:channel-campaigns/:id -> patch a campaign's own content fields
    app.put(`${prefix}/:id`, route(async (req, res) => {
      const id = requireId(req);
      const fields = config.updateFields(req.body || {});
      const { data, error } = await table(req).update(fields).eq('id', id).eq(config.tenantColumn, req.tenantId).select('*');
      if (error) throw error;
      if (!data.length) throw httpError(404, 'Campaign not found');
      res.json(data[0]);
    }));

    // DELETE /:channel-campaigns/:id -> removes the campaign record
    app.delete(`${prefix}/:id`, route(async (req, res) => {
      const id = requireId(req);
      const { data, error } = await table(req).delete().eq('id', id).eq(config.tenantColumn, req.tenantId).select('id');
      if (error) throw error;
      if (!data.length) throw httpError(404, 'Campaign not found');
      res.json({ success: true });
    }));

    // POST /:channel-campaigns/:id/launch -> flips status (and a timestamp) toward sent. No
    // provider call: this only records that the tenant asked to dispatch it.
    app.post(`${prefix}/:id/launch`, route(async (req, res) => {
      const id = requireId(req);
      const current = await loadOne(req, id);
      const { data, error } = await table(req)
        .update(launchFields(channel, current.status))
        .eq('id', id)
        .eq(config.tenantColumn, req.tenantId)
        .select('*');
      if (error) throw error;
      res.json(data[0]);
    }));
  });

  // Only sms/wa have a distinct in-flight 'sending' state (and so a second /finish step);
  // mms/push go straight from draft to sent in launchFields, see the module for why.
  ['sms', 'wa'].forEach((channel) => {
    const config = CHANNELS[channel];
    const prefix = `/${channel}-campaigns`;
    const table = (req) => req.db.schema('marketing').from(config.table);

    app.post(`${prefix}/:id/finish`, route(async (req, res) => {
      const id = requireId(req);
      const { data: current, error: loadError } = await table(req).select('status').eq('id', id).eq(config.tenantColumn, req.tenantId).maybeSingle();
      if (loadError) throw loadError;
      if (!current) throw httpError(404, 'Campaign not found');
      const { data, error } = await table(req)
        .update(finishFields(current.status))
        .eq('id', id)
        .eq(config.tenantColumn, req.tenantId)
        .select('*');
      if (error) throw error;
      res.json(data[0]);
    }));
  });
};
