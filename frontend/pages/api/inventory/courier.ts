import type { NextApiRequest, NextApiResponse } from 'next';
import { CarrierError, carrierFor, cleanAddress, guessAddress, parcelsFromCartons } from '@/lib/carriers';
import type { CarrierContext, LabelFormat } from '@/lib/carriers';
import { procureRpc, serverKey } from '@/lib/carrierServer';
import { RouteError, appOrigin, limit, sendError, signedIn, subOf } from '@/lib/serverDb';

// POST /api/inventory/courier, signed in, for one pick list or label:
//   { tenant, action: 'prepare', pick_list }          -> the delivery address we know and the cartons, nothing sent
//   { tenant, action: 'rates', pick_list, to }        -> rates from the company's courier connection
//   { tenant, action: 'buy', pick_list, rate, to }    -> buys the label, saves it and ships the pick list
//   { tenant, action: 'cancel', label }               -> cancels (refunds) the label, pick list back to packed
//   { tenant, action: 'track', label }                -> asks the courier where the parcel is now
// The provider key is read from Vault by procure.courier_server_context / courier_label_context, which only
// answer this server (server key) and check the person's membership and role.

const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

const keyOrFail = () => {
  const key = serverKey();
  if (!key) throw new RouteError('Courier labels aren’t switched on for this server yet', 503);
  return key;
};

export default async function handler(req: NextApiRequest, res: NextApiResponse) {
  res.setHeader('Cache-Control', 'no-store');
  if (req.method !== 'POST') { res.setHeader('Allow', 'POST'); return res.status(405).json({ error: 'Use POST' }); }
  try {
    const { token, tenant, db } = signedIn(req);
    const key = keyOrFail();
    limit(`courier:${subOf(token) || token.slice(-16)}`, 30);
    const body = req.body || {};
    const action = String(body.action || '');
    const origin = appOrigin(req);

    if (action === 'prepare' || action === 'rates' || action === 'buy') {
      const pickList = String(body.pick_list || '');
      if (!UUID.test(pickList)) throw new RouteError('Pick list not found', 404);
      const ctx = await procureRpc<any>(db, 'courier_server_context', { p_key: key, p_tenant: tenant, p_pick_list: pickList });
      const provider = carrierFor(ctx.provider);
      if (action === 'prepare') {
        return res.status(200).json({ provider: ctx.provider, provider_name: provider.name, mode: ctx.mode, status: ctx.pick_list.status,
          to: guessAddress(ctx.address_to), cartons: ctx.cartons, has_label: Boolean(ctx.active_label) });
      }
      if (ctx.pick_list.status !== 'packed') throw new RouteError('Pack the order before you buy a label');
      if (ctx.active_label) throw new RouteError('This order already has a label');
      const from = cleanAddress(ctx.ship_from, 'sender');
      const to = cleanAddress(body.to);
      const parcels = parcelsFromCartons(ctx.cartons);
      const cctx: CarrierContext = { secret: ctx.secret, mode: ctx.mode, origin, labelFormat: (ctx.label_format || 'PDF') as LabelFormat };

      if (action === 'rates') {
        const rates = await provider.rates(cctx, { from, to, parcels, currency: ctx.pick_list.currency });
        return res.status(200).json({ provider: ctx.provider, mode: ctx.mode, rates: rates.slice(0, 20) });
      }

      const rateId = String(body.rate || '');
      if (!rateId) throw new RouteError('Choose a rate first');
      const label = await provider.createLabel(cctx, { rateId, from, to, parcels, currency: ctx.pick_list.currency });
      try {
        const saved = await procureRpc<any>(db, 'courier_record_label', { p_key: key, p_tenant: tenant, p_pick_list: pickList, p_data: {
          ...label, provider: ctx.provider, address_to: to
        } });
        return res.status(200).json({ label: saved, mode: ctx.mode });
      } catch (err: any) {
        // the label exists at the courier but not here: cancel it so nobody pays for a label we can't see
        await provider.cancelLabel(cctx, { id: '', tracking_number: label.tracking_number, carrier: label.carrier, carrier_token: label.carrier_token,
          provider_label_id: label.provider_label_id, created_at: new Date().toISOString() }).catch(() => undefined);
        throw new RouteError(`The label was cancelled again because it couldn’t be saved: ${err?.message || 'unknown error'}`, 400);
      }
    }

    if (action === 'cancel' || action === 'track') {
      const labelId = String(body.label || '');
      if (!UUID.test(labelId)) throw new RouteError('Label not found', 404);
      const ctx = await procureRpc<any>(db, 'courier_label_context', { p_key: key, p_tenant: tenant, p_label: labelId });
      const provider = carrierFor(ctx.provider);
      const cctx: CarrierContext = { secret: ctx.secret, mode: ctx.mode, origin, labelFormat: 'PDF' };
      if (action === 'cancel') {
        if (!ctx.label.can_cancel) throw new RouteError(ctx.label.status === 'cancelled' ? 'This label is already cancelled' : 'The courier already has this parcel, so the label can’t be cancelled');
        const done = await provider.cancelLabel(cctx, ctx.label);
        const saved = await procureRpc<any>(db, 'courier_record_cancel', { p_key: key, p_tenant: tenant, p_label: labelId, p_data: done });
        return res.status(200).json({ label: saved });
      }
      if (ctx.label.status === 'cancelled') throw new RouteError('This label is cancelled');
      const result = await provider.track(cctx, ctx.label);
      const saved = await procureRpc<any>(db, 'courier_record_tracking', { p_key: key, p_tenant: tenant, p_label: labelId, p_data: result });
      return res.status(200).json({ label: saved });
    }

    throw new RouteError('Unknown action');
  } catch (err) {
    sendError(res, err instanceof CarrierError ? new RouteError(err.message, err.status) : err);
  }
}
