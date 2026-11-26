import { NextApiRequest, NextApiResponse } from 'next';
import { supabase } from '@/lib/supabase';

export default async function handler(req: NextApiRequest, res: NextApiResponse) {
  const { tenantId } = req.query as { tenantId: string };
  const authHeader = req.headers.authorization;

  if (!authHeader || !tenantId) {
    return res.status(401).json({ error: 'Unauthorized' });
  }

  try {
    if (req.method === 'POST' && req.body.action === 'find_replacement') {
      // Find replacement suppliers when stockout detected
      const { inventoryItemId, quantity } = req.body;

      const { data, error } = await supabase.rpc('find_replacement_suppliers', {
        p_tenant: tenantId,
        p_inventory_item_id: inventoryItemId,
        p_quantity: quantity,
      });

      if (error) throw error;
      return res.status(200).json({ offers: data || [] });
    }

    if (req.method === 'POST' && req.body.action === 'auto_reroute') {
      // Auto-accept and reroute order to replacement
      const { replacementOfferId } = req.body;

      const { data, error } = await supabase.rpc('auto_reroute_order', {
        p_tenant: tenantId,
        p_replacement_offer_id: replacementOfferId,
      });

      if (error) throw error;
      return res.status(200).json({ order: data[0], status: 'rerouted' });
    }

    if (req.method === 'POST' && req.body.action === 'create_transfer') {
      // Create network inventory transfer
      const { sourceTenantId, targetTenantId, sku, quantity, sourcePrice, targetPrice } = req.body;

      const { data, error } = await supabase.rpc('create_network_transfer', {
        p_source_tenant: sourceTenantId,
        p_target_tenant: targetTenantId,
        p_sku: sku,
        p_quantity: quantity,
        p_source_price: sourcePrice,
        p_target_price: targetPrice,
      });

      if (error) throw error;
      return res.status(200).json({ transfer: data[0] });
    }

    if (req.method === 'POST' && req.body.action === 'accept_transfer') {
      // Accept network inventory transfer
      const { transferId } = req.body;

      const { data, error } = await supabase.rpc('accept_network_transfer', {
        p_tenant: tenantId,
        p_transfer_id: transferId,
      });

      if (error) throw error;
      return res.status(200).json({ transaction: data[0], status: 'confirmed' });
    }

    if (req.method === 'GET' && req.query.scorecards === 'true') {
      // Get supplier performance scorecards
      const { data, error } = await supabase.rpc('get_supplier_scorecards', {
        p_tenant: tenantId,
      });

      if (error) throw error;
      return res.status(200).json({ suppliers: data || [] });
    }

    res.status(405).json({ error: 'Method not allowed' });
  } catch (error) {
    console.error('Supplier Network API error:', error);
    res.status(500).json({ error: 'Internal server error' });
  }
}
