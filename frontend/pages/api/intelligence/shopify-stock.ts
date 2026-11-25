import type { NextApiRequest, NextApiResponse } from 'next';
import { registerShopifyHooks, shopify } from '@/lib/connectorSync';
import { RouteError, appOrigin, call, limit, sendError, signedIn, subOf } from '@/lib/serverDb';

// POST /api/intelligence/shopify-stock { tenant }
// Reads the store's locations and every product variant, and matches variants to Get-ly stock items by SKU.
// Nothing is saved: the page shows the matches and saves them with planning.shopify_stock_save.
// It also makes sure the "order cancelled" webhook is there, so cancelled orders put stock back.

const norm = (v: unknown) => String(v ?? '').trim().toLowerCase();

export default async function handler(req: NextApiRequest, res: NextApiResponse) {
  if (req.method !== 'POST') return res.status(405).json({ error: 'Use POST' });
  try {
    const { token, tenant, db } = signedIn(req);
    limit(`shopify-stock:${subOf(token) || token.slice(-16)}`, 6);
    const creds = await call<any>(db, 'connector_credentials', { p_tenant: tenant, p_provider: 'shopify' });
    const access = creds.tokens?.access_token;
    if (!access || !creds.shop) throw new RouteError('Connect Shopify first');

    const locations = await shopify(creds.shop, access, 'locations.json').catch((err: any) => {
      if (/40[13]/.test(String(err?.message))) throw new RouteError('Shopify needs new permissions for stock. Press Connect on the Shopify card again and allow inventory and locations.', 403);
      throw err;
    });

    // Every variant, 250 products a page (up to 20 pages)
    const variants: any[] = [];
    let since = 0;
    for (let page = 0; page < 20; page += 1) {
      const out = await shopify(creds.shop, access, `products.json?limit=250&since_id=${since}&fields=id,title,variants`);
      const list = out.products || [];
      for (const p of list) for (const v of p.variants || []) {
        variants.push({ variant_id: v.id, inventory_item_id: v.inventory_item_id, sku: v.sku || '',
          shopify_name: (p.variants || []).length > 1 && v.title && v.title !== 'Default Title' ? `${p.title} (${v.title})` : p.title,
          shopify_quantity: v.inventory_quantity ?? null });
      }
      if (list.length < 250) break;
      since = list[list.length - 1].id;
    }

    const { data: items, error } = await db.schema('inventory').from('items').select('id, sku, name, quantity').eq('tenant_id', tenant).limit(10000);
    if (error) throw new RouteError(error.message || 'Stock items couldn’t be read');
    const bySku = new Map<string, any>();
    for (const it of items || []) if (norm(it.sku)) bySku.set(norm(it.sku), it);

    const matched: any[] = []; const unmatched: any[] = []; const used = new Set<string>();
    for (const v of variants) {
      const it = norm(v.sku) ? bySku.get(norm(v.sku)) : null;
      if (it && !used.has(it.id)) { used.add(it.id); matched.push({ ...v, item_id: it.id, item_name: it.name, quantity: it.quantity }); }
      else unmatched.push({ shopify_name: v.shopify_name, sku: v.sku, reason: !norm(v.sku) ? 'No SKU in Shopify' : it ? 'Another variant has the same SKU' : 'No Get-ly item with this SKU' });
    }

    // Older connections were made before the cancelled-order webhook existed
    await registerShopifyHooks(creds.shop, access, `${appOrigin(req)}/api/intelligence/hooks/shopify?c=${creds.connection_id}`, null).catch(() => null);

    res.json({
      locations: (locations.locations || []).filter((l: any) => l.active !== false).map((l: any) => ({ id: l.id, name: l.name })),
      matched, unmatched: unmatched.slice(0, 300), unmatched_count: unmatched.length, variants: variants.length
    });
  } catch (err) {
    sendError(res, err);
  }
}
