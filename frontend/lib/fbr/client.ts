import { api } from '@/lib/api';
import { currentTenantId, rpc } from '@/lib/db';

// Browser side of FBR POS (Pakistan): after a till sale, or before printing a receipt, report the
// sale to FBR if it is still waiting, then load the order again so the receipt has the FBR number.
// Does nothing for companies without FBR POS (get_order has no "fbr" key for them).

export async function orderWithFbr(orderId: string): Promise<any> {
  const detail = await rpc('commerce', 'get_order', { p_order: orderId });
  const fbr = detail?.fbr;
  if (!fbr || fbr.kind !== 'pos' || !['queued', 'failed'].includes(fbr.status)) return detail;
  try {
    const tenant = await currentTenantId();
    await api.post('/api/fbr/send', { tenant, kind: 'pos', source_id: orderId });
  } catch {
    return detail; // offline or FBR down: the queue reports it later
  }
  return rpc('commerce', 'get_order', { p_order: orderId });
}
