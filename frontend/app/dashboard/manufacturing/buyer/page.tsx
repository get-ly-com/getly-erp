'use client';

import React, { useState, useEffect } from 'react';
import { supabase } from '@/lib/supabase';
import { useAuth } from '@/lib/auth-context';

interface Order {
  id: string;
  order_number: string;
  product_name: string;
  quantity: number;
  dynamic_price: number;
  status: string;
  routing_score: number;
  maker_id?: string;
  hub_id?: string;
  est_delivery_date: string;
  digital_passport_id?: string;
}

interface QuoteRequest {
  product_sku: string;
  quantity: number;
  destination_country: string;
}

export default function BuyerDashboard() {
  const { user } = useAuth();
  const [orders, setOrders] = useState<Order[]>([]);
  const [loading, setLoading] = useState(true);
  const [quoteLoading, setQuoteLoading] = useState(false);
  const [showNewQuote, setShowNewQuote] = useState(false);
  const [quoteForm, setQuoteForm] = useState<QuoteRequest>({
    product_sku: '',
    quantity: 1,
    destination_country: 'US',
  });
  const [stats, setStats] = useState({
    total_orders: 0,
    total_value: 0,
    avg_routing_score: 0,
    financing_enabled: 0,
  });

  useEffect(() => {
    fetchOrders();
    fetchStats();
  }, [user?.id]);

  const fetchOrders = async () => {
    try {
      const { data, error } = await supabase
        .from('mfg.orders')
        .select('*')
        .eq('buyer_id', user?.id)
        .order('created_at', { ascending: false });

      if (error) throw error;
      setOrders(data || []);
    } catch (error) {
      console.error('Error fetching orders:', error);
    } finally {
      setLoading(false);
    }
  };

  const fetchStats = async () => {
    try {
      const { data, error } = await supabase
        .from('mfg.orders')
        .select('*')
        .eq('buyer_id', user?.id);

      if (error) throw error;

      const totalOrders = data?.length || 0;
      const totalValue = data?.reduce((sum: number, o: any) => sum + (o.total_value || 0), 0) || 0;
      const avgScore = data && data.length > 0
        ? data.reduce((sum: number, o: any) => sum + (o.routing_score || 0), 0) / data.length
        : 0;
      const financed = data?.filter((o: any) => o.is_financed).length || 0;

      setStats({
        total_orders: totalOrders,
        total_value: totalValue,
        avg_routing_score: avgScore,
        financing_enabled: financed,
      });
    } catch (error) {
      console.error('Error fetching stats:', error);
    }
  };

  const handleRequestQuote = async (e: React.FormEvent) => {
    e.preventDefault();
    setQuoteLoading(true);

    try {
      // Create order
      const { data: order, error: orderError } = await supabase
        .from('mfg.orders')
        .insert([
          {
            tenant_id: user?.id,
            buyer_id: user?.id,
            order_number: `ORD-${Date.now()}`,
            product_sku: quoteForm.product_sku,
            quantity: quoteForm.quantity,
            destination_country: quoteForm.destination_country,
            status: 'quote',
            unit_price: 100, // Placeholder
            total_value: quoteForm.quantity * 100,
          },
        ])
        .select()
        .single();

      if (orderError) throw orderError;

      // Call autonomous routing
      const { data: routing, error: routingError } = await supabase.rpc(
        'route_order_autonomous',
        {
          p_tenant_id: user?.id,
          p_order_id: order.id,
          p_product_sku: quoteForm.product_sku,
          p_quantity: quoteForm.quantity,
          p_destination_country: quoteForm.destination_country,
        }
      );

      if (routingError) throw routingError;

      // Update order with routing info
      await supabase
        .from('mfg.orders')
        .update({
          maker_id: routing[0]?.maker_id,
          hub_id: routing[0]?.hub_id,
          routing_score: routing[0]?.routing_score,
          status: 'quote_routed',
        })
        .eq('id', order.id);

      // Calculate dynamic price
      const { data: pricing } = await supabase.rpc(
        'calculate_dynamic_price',
        {
          p_tenant_id: user?.id,
          p_order_id: order.id,
          p_base_cost: quoteForm.quantity * 100,
          p_destination_country: quoteForm.destination_country,
          p_demand_signal: 1.0,
        }
      );

      if (pricing) {
        await supabase
          .from('mfg.orders')
          .update({
            dynamic_price: pricing[0]?.final_price,
            base_price: quoteForm.quantity * 100,
            tariff_estimate: pricing[0]?.tariff_adjustment,
            logistics_cost: pricing[0]?.logistics_adjustment,
            margin_pct: pricing[0]?.margin_pct,
          })
          .eq('id', order.id);
      }

      setQuoteForm({ product_sku: '', quantity: 1, destination_country: 'US' });
      setShowNewQuote(false);
      fetchOrders();
      fetchStats();
    } catch (error) {
      console.error('Error requesting quote:', error);
    } finally {
      setQuoteLoading(false);
    }
  };

  if (loading) return <div className="p-8">Loading...</div>;

  return (
    <div className="p-8 space-y-8">
      <div className="max-w-7xl">
        <div className="mb-8">
          <h1 className="text-3xl font-bold mb-2">Manufacturing Grid Buyer Dashboard</h1>
          <p className="text-gray-600">
            Global production network. Autonomous routing. 48-hour quotes. Capital-free ordering.
          </p>
        </div>

        {/* Stats Grid */}
        <div className="grid grid-cols-4 gap-4 mb-8">
          <div className="bg-white p-6 rounded-lg border">
            <div className="text-sm text-gray-600 mb-1">Total Orders</div>
            <div className="text-3xl font-bold">{stats.total_orders}</div>
            <div className="text-xs text-gray-500 mt-2">all time</div>
          </div>
          <div className="bg-white p-6 rounded-lg border">
            <div className="text-sm text-gray-600 mb-1">Total Value</div>
            <div className="text-3xl font-bold">${stats.total_value.toLocaleString()}</div>
            <div className="text-xs text-gray-500 mt-2">USD equivalent</div>
          </div>
          <div className="bg-white p-6 rounded-lg border">
            <div className="text-sm text-gray-600 mb-1">Avg Routing Score</div>
            <div className="text-3xl font-bold">{stats.avg_routing_score.toFixed(1)}</div>
            <div className="text-xs text-gray-500 mt-2">/100 quality + cost + speed</div>
          </div>
          <div className="bg-white p-6 rounded-lg border">
            <div className="text-sm text-gray-600 mb-1">Financed Orders</div>
            <div className="text-3xl font-bold">{stats.financing_enabled}</div>
            <div className="text-xs text-gray-500 mt-2">1.5% financing fee</div>
          </div>
        </div>

        {/* Request Quote Button */}
        <div className="mb-8">
          {!showNewQuote ? (
            <button
              onClick={() => setShowNewQuote(true)}
              className="px-6 py-3 bg-blue-600 text-white rounded-lg hover:bg-blue-700 font-medium"
            >
              + Request Quote for 48-Hour Production
            </button>
          ) : (
            <div className="bg-white p-6 rounded-lg border max-w-md">
              <h2 className="text-lg font-bold mb-4">New Quote Request</h2>
              <form onSubmit={handleRequestQuote} className="space-y-4">
                <input
                  type="text"
                  placeholder="Product SKU"
                  value={quoteForm.product_sku}
                  onChange={(e) => setQuoteForm({ ...quoteForm, product_sku: e.target.value })}
                  className="w-full px-3 py-2 border rounded"
                  required
                />
                <input
                  type="number"
                  placeholder="Quantity"
                  value={quoteForm.quantity}
                  onChange={(e) => setQuoteForm({ ...quoteForm, quantity: parseInt(e.target.value) })}
                  className="w-full px-3 py-2 border rounded"
                  required
                />
                <select
                  value={quoteForm.destination_country}
                  onChange={(e) => setQuoteForm({ ...quoteForm, destination_country: e.target.value })}
                  className="w-full px-3 py-2 border rounded"
                >
                  <option value="US">USA</option>
                  <option value="GB">UK</option>
                  <option value="DE">Germany</option>
                  <option value="IN">India</option>
                  <option value="CN">China</option>
                  <option value="SG">Singapore</option>
                </select>
                <div className="flex gap-2">
                  <button
                    type="submit"
                    disabled={quoteLoading}
                    className="flex-1 px-4 py-2 bg-green-600 text-white rounded hover:bg-green-700 disabled:bg-gray-400"
                  >
                    {quoteLoading ? 'Processing...' : 'Get Quote'}
                  </button>
                  <button
                    type="button"
                    onClick={() => setShowNewQuote(false)}
                    className="flex-1 px-4 py-2 bg-gray-200 rounded hover:bg-gray-300"
                  >
                    Cancel
                  </button>
                </div>
              </form>
            </div>
          )}
        </div>

        {/* Orders Table */}
        <div className="bg-white rounded-lg border overflow-hidden">
          <table className="w-full">
            <thead className="bg-gray-50 border-b">
              <tr>
                <th className="px-6 py-3 text-left text-sm font-semibold">Order #</th>
                <th className="px-6 py-3 text-left text-sm font-semibold">Product</th>
                <th className="px-6 py-3 text-left text-sm font-semibold">Qty</th>
                <th className="px-6 py-3 text-left text-sm font-semibold">Price</th>
                <th className="px-6 py-3 text-left text-sm font-semibold">Score</th>
                <th className="px-6 py-3 text-left text-sm font-semibold">Status</th>
                <th className="px-6 py-3 text-left text-sm font-semibold">Est. Delivery</th>
              </tr>
            </thead>
            <tbody>
              {orders.map((order) => (
                <tr key={order.id} className="border-t hover:bg-gray-50">
                  <td className="px-6 py-3 text-sm font-medium">{order.order_number}</td>
                  <td className="px-6 py-3 text-sm">{order.product_name || order.product_sku}</td>
                  <td className="px-6 py-3 text-sm">{order.quantity}</td>
                  <td className="px-6 py-3 text-sm font-mono">
                    ${(order.dynamic_price || 0).toLocaleString()}
                  </td>
                  <td className="px-6 py-3 text-sm">
                    <div className="inline-block bg-blue-100 text-blue-800 px-2 py-1 rounded text-xs font-medium">
                      {order.routing_score?.toFixed(1) || 'pending'}
                    </div>
                  </td>
                  <td className="px-6 py-3 text-sm">
                    <div className="inline-block bg-yellow-100 text-yellow-800 px-2 py-1 rounded text-xs font-medium capitalize">
                      {order.status}
                    </div>
                  </td>
                  <td className="px-6 py-3 text-sm text-gray-600">
                    {order.est_delivery_date
                      ? new Date(order.est_delivery_date).toLocaleDateString()
                      : 'TBD'}
                  </td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      </div>
    </div>
  );
}
