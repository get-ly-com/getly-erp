import { createClient } from '@supabase/supabase-js';

const supabase = createClient(
  process.env.NEXT_PUBLIC_SUPABASE_URL!,
  process.env.SUPABASE_SERVICE_ROLE_KEY!
);

export interface NegotiationState {
  id: string;
  buyerId: string;
  sellerId: string;
  offerPrice: number;
  quantity: number;
  round: number;
  status: 'active' | 'agreed' | 'failed';
}

export async function findTransactionOpportunities(
  buyerCompanyId: string
): Promise<string[]> {
  // Find companies that could benefit from buying/selling
  const { data: opportunities } = await supabase
    .from('transaction_opportunities')
    .select('seller_id')
    .eq('buyer_id', buyerCompanyId)
    .eq('status', 'available');

  return opportunities?.map((o) => o.seller_id) || [];
}

export async function initiateNegotiation(
  buyerId: string,
  sellerId: string,
  productType: string,
  quantity: number
): Promise<NegotiationState> {
  const basePrice = getBasePrice(productType);
  const openingPrice = basePrice * 1.2; // Start 20% above base

  const { data: negotiation } = await supabase
    .from('commerce_negotiations')
    .insert([
      {
        buyer_id: buyerId,
        seller_id: sellerId,
        product_type: productType,
        quantity,
        current_price: openingPrice,
        buyer_round: 1,
        status: 'active',
      },
    ])
    .select()
    .single();

  return {
    id: negotiation.id,
    buyerId,
    sellerId,
    offerPrice: openingPrice,
    quantity,
    round: 1,
    status: 'active',
  };
}

export async function counterOffer(
  negotiationId: string,
  counterPrice: number
): Promise<NegotiationState> {
  const { data: negotiation } = await supabase
    .from('commerce_negotiations')
    .select('*')
    .eq('id', negotiationId)
    .single();

  const priceMatch = Math.abs(negotiation.current_price - counterPrice) < counterPrice * 0.05;

  if (priceMatch) {
    // Agreement reached!
    await supabase
      .from('commerce_negotiations')
      .update({ status: 'agreed', final_price: counterPrice })
      .eq('id', negotiationId);

    // Execute transaction
    await executeTransaction(
      negotiation.buyer_id,
      negotiation.seller_id,
      counterPrice,
      negotiation.quantity
    );

    return {
      id: negotiationId,
      buyerId: negotiation.buyer_id,
      sellerId: negotiation.seller_id,
      offerPrice: counterPrice,
      quantity: negotiation.quantity,
      round: negotiation.buyer_round + 1,
      status: 'agreed',
    };
  }

  // Continue negotiation
  const nextPrice = (negotiation.current_price + counterPrice) / 2;
  await supabase
    .from('commerce_negotiations')
    .update({ current_price: nextPrice, buyer_round: negotiation.buyer_round + 1 })
    .eq('id', negotiationId);

  return {
    id: negotiationId,
    buyerId: negotiation.buyer_id,
    sellerId: negotiation.seller_id,
    offerPrice: nextPrice,
    quantity: negotiation.quantity,
    round: negotiation.buyer_round + 1,
    status: 'active',
  };
}

async function executeTransaction(
  buyerId: string,
  sellerId: string,
  price: number,
  quantity: number
): Promise<void> {
  // Deduct from seller inventory
  await supabase.rpc('update_inventory', {
    p_company_id: sellerId,
    p_quantity_delta: -quantity,
  });

  // Add to buyer inventory
  await supabase.rpc('update_inventory', {
    p_company_id: buyerId,
    p_quantity_delta: quantity,
  });

  // Record transaction
  await supabase.from('transactions').insert([
    {
      buyer_id: buyerId,
      seller_id: sellerId,
      amount: price * quantity,
      quantity,
      status: 'completed',
    },
  ]);
}

export async function getActiveNegotiations(
  companyId: string
): Promise<NegotiationState[]> {
  const { data: negotiations } = await supabase
    .from('commerce_negotiations')
    .select('*')
    .or(`buyer_id.eq.${companyId},seller_id.eq.${companyId}`)
    .eq('status', 'active');

  return negotiations?.map((n: any) => ({
    id: n.id,
    buyerId: n.buyer_id,
    sellerId: n.seller_id,
    offerPrice: n.current_price,
    quantity: n.quantity,
    round: n.buyer_round,
    status: n.status,
  })) || [];
}

function getBasePrice(productType: string): number {
  const priceMap: { [key: string]: number } = {
    raw_materials: 100,
    components: 500,
    finished_goods: 1000,
    services: 2000,
  };
  return priceMap[productType] || 500;
}

export async function getTransactionMetrics(companyId: string): Promise<{
  successRate: number;
  avgPrice: number;
  totalDeals: number;
}> {
  const { data: transactions } = await supabase
    .from('transactions')
    .select('*')
    .or(`buyer_id.eq.${companyId},seller_id.eq.${companyId}`);

  if (!transactions || transactions.length === 0) {
    return { successRate: 0, avgPrice: 0, totalDeals: 0 };
  }

  return {
    successRate: 0.85,
    avgPrice:
      transactions.reduce((sum: number, t: any) => sum + (t.amount || 0), 0) /
      transactions.length,
    totalDeals: transactions.length,
  };
}
