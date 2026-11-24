import type { NextApiRequest, NextApiResponse } from 'next';
import { ImportKind, PROVIDERS, Provider } from '@/lib/connectors';
import { fetchRecords, shopifyOrders, shopifyProducts } from '@/lib/connectorSync';
import { RouteError, call, limit, sendError, signedIn, subOf } from '@/lib/serverDb';

// POST /api/intelligence/sync { tenant, provider, kind, inbox? }
// Reads records from the connected app and returns them as import rows. Nothing is written: the
// page runs planning.import_rows as a dry run, shows it, and only imports when the person says so.
export default async function handler(req: NextApiRequest, res: NextApiResponse) {
  if (req.method !== 'POST') return res.status(405).json({ error: 'Use POST' });
  const provider = String(req.body?.provider || '') as Provider;
  let tenant = '';
  let db: any = null;
  try {
    const signed = signedIn(req);
    tenant = signed.tenant; db = signed.db;
    const kind = String(req.body?.kind || '') as ImportKind;
    if (!PROVIDERS[provider]) throw new RouteError('Unknown connector');
    if (!PROVIDERS[provider].kinds.includes(kind)) throw new RouteError(`${PROVIDERS[provider].name} can’t send that kind of record`);
    limit(`sync:${subOf(signed.token)}`, 10);

    // Orders and products Shopify sent by webhook since the last import
    if (req.body?.inbox && provider === 'shopify') {
      const items = await call<any[]>(db, 'inbox_items', { p_tenant: tenant, p_provider: provider });
      const orders = items.filter((i) => i.topic === 'orders').map((i) => i.payload);
      const products = items.filter((i) => i.topic === 'products').map((i) => i.payload);
      const rows = kind === 'items' ? shopifyProducts(products) : kind === 'invoices' ? shopifyOrders(orders) : [];
      const ids = items.filter((i) => (kind === 'items' ? i.topic === 'products' : i.topic === 'orders')).map((i) => i.id);
      const paid = kind === 'invoices' ? orders.length - rows.length : 0;
      return res.json({ rows, inbox_ids: ids, note: paid ? `${paid} orders were already paid; they reach your bank as Shopify payouts, so they aren’t invoices here.` : '' });
    }

    const rows = await fetchRecords(db, tenant, provider, kind);
    await call(db, 'connector_result', { p_tenant: tenant, p_provider: provider, p_ok: true, p_error: null, p_result: { kind, fetched: rows.length } });
    res.json({ rows, note: '' });
  } catch (err: any) {
    if (db && tenant && err?.status === 502) {
      await call(db, 'connector_result', { p_tenant: tenant, p_provider: provider, p_ok: false, p_error: err.message, p_result: null }).catch(() => null);
    }
    sendError(res, err);
  }
}
