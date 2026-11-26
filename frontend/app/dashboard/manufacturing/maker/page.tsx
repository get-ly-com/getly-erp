'use client';

import React, { useState, useEffect } from 'react';
import { supabase } from '@/lib/supabase';
import { useAuth } from '@/lib/auth-context';

interface MakerStats {
  id: string;
  name: string;
  capacity_units_per_month: number;
  quality_score: number;
  production_lead_time_days: number;
  orders_pending: number;
  revenue_this_month: number;
  avg_margin_pct: number;
}

interface IncomingOrder {
  id: string;
  order_number: string;
  quantity: number;
  dynamic_price: number;
  buyer_name: string;
  est_delivery_date: string;
  financing_available: boolean;
}

export default function MakerDashboard() {
  const { user } = useAuth();
  const [maker, setMaker] = useState<MakerStats | null>(null);
  const [incomingOrders, setIncomingOrders] = useState<IncomingOrder[]>([]);
  const [loading, setLoading] = useState(true);
  const [acceptingOrder, setAcceptingOrder] = useState<string | null>(null);

  useEffect(() => {
    fetchMakerProfile();
    fetchIncomingOrders();
  }, [user?.id]);

  const fetchMakerProfile = async () => {
    try {
      const { data, error } = await supabase
        .from('mfg.makers')
        .select('*')
        .eq('id', user?.id)
        .single();

      if (error && error.code !== 'PGRST116') throw error;

      if (!data) {
        // Create maker profile if doesn't exist
        const { data: newMaker } = await supabase
          .from('mfg.makers')
          .insert([
            {
              id: user?.id,
              tenant_id: user?.id,
              name: user?.user_metadata?.full_name || 'My Factory',
              slug: `maker-${user?.id?.slice(0, 8)}`,
              country: 'US',
              capacity_units_per_month: 10000,
              production_lead_time_days: 14,
              quality_score: 0.95,
              price_multiplier: 1.0,
            },
          ])
          .select()
          .single();
        setMaker(newMaker);
      } else {
        setMaker(data);
      }
    } catch (error) {
      console.error('Error fetching maker profile:', error);
    }
  };

  const fetchIncomingOrders = async () => {
    try {
      const { data, error } = await supabase
        .from('mfg.orders')
        .select('*')
        .eq('maker_id', user?.id)
        .in('status', ['quote_routed', 'ordered', 'production'])
        .order('created_at', { ascending: false });

      if (error) throw error;

      const incoming = (data || []).map((order: any) => ({
        id: order.id,
        order_number: order.order_number,
        quantity: order.quantity,
        dynamic_price: order.dynamic_price,
        buyer_name: `Buyer #${order.buyer_id?.slice(0, 8)}`,
        est_delivery_date: order.est_delivery_date,
        financing_available: !order.is_financed,
      }));

      setIncomingOrders(incoming);
    } catch (error) {
      console.error('Error fetching incoming orders:', error);
    } finally {
      setLoading(false);
    }
  };

  const handleAcceptOrder = async (orderId: string) => {
    setAcceptingOrder(orderId);
    try {
      // Update order status
      await supabase
        .from('mfg.orders')
        .update({ status: 'production' })
        .eq('id', orderId);

      // Auto-approve financing if not already financed
      await supabase.rpc('auto_approve_financing', {
        p_tenant_id: user?.id,
        p_order_id: orderId,
        p_maker_id: user?.id,
        p_order_value: 10000, // Would come from order
      });

      fetchIncomingOrders();
    } catch (error) {
      console.error('Error accepting order:', error);
    } finally {
      setAcceptingOrder(null);
    }
  };

  if (loading) return <div className="p-8">Loading...</div>;

  return (
    <div className="p-8 space-y-8">
      <div className="max-w-7xl">
        <div className="mb-8">
          <h1 className="text-3xl font-bold mb-2">Maker Dashboard</h1>
          <p className="text-gray-600">
            Get guaranteed orders from global buyers. Capital-free production. Instant payment.
          </p>
        </div>

        {/* Maker Profile Card */}
        {maker && (
          <div className="bg-white p-6 rounded-lg border mb-8">
            <div className="grid grid-cols-5 gap-4">
              <div>
                <div className="text-sm text-gray-600">Factory Name</div>
                <div className="text-xl font-bold">{maker.name}</div>
              </div>
              <div>
                <div className="text-sm text-gray-600">Monthly Capacity</div>
                <div className="text-xl font-bold">{maker.capacity_units_per_month.toLocaleString()} units</div>
              </div>
              <div>
                <div className="text-sm text-gray-600">Quality Score</div>
                <div className="text-xl font-bold">{(maker.quality_score * 100).toFixed(0)}%</div>
              </div>
              <div>
                <div className="text-sm text-gray-600">Lead Time</div>
                <div className="text-xl font-bold">{maker.production_lead_time_days} days</div>
              </div>
              <div>
                <div className="text-sm text-gray-600">This Month Revenue</div>
                <div className="text-xl font-bold">${(maker.revenue_this_month || 0).toLocaleString()}</div>
              </div>
            </div>
          </div>
        )}

        {/* Incoming Orders */}
        <div className="mb-8">
          <h2 className="text-2xl font-bold mb-4">Incoming Orders</h2>
          <div className="bg-white rounded-lg border overflow-hidden">
            {incomingOrders.length === 0 ? (
              <div className="p-8 text-center text-gray-500">
                No incoming orders yet. Increase your quality score and lead time to attract buyers.
              </div>
            ) : (
              <table className="w-full">
                <thead className="bg-gray-50 border-b">
                  <tr>
                    <th className="px-6 py-3 text-left text-sm font-semibold">Order #</th>
                    <th className="px-6 py-3 text-left text-sm font-semibold">Quantity</th>
                    <th className="px-6 py-3 text-left text-sm font-semibold">Total Value</th>
                    <th className="px-6 py-3 text-left text-sm font-semibold">Your Margin</th>
                    <th className="px-6 py-3 text-left text-sm font-semibold">Est. Delivery</th>
                    <th className="px-6 py-3 text-left text-sm font-semibold">Financing</th>
                    <th className="px-6 py-3 text-left text-sm font-semibold">Action</th>
                  </tr>
                </thead>
                <tbody>
                  {incomingOrders.map((order) => (
                    <tr key={order.id} className="border-t hover:bg-gray-50">
                      <td className="px-6 py-3 text-sm font-medium">{order.order_number}</td>
                      <td className="px-6 py-3 text-sm">{order.quantity} units</td>
                      <td className="px-6 py-3 text-sm font-mono font-bold">
                        ${order.dynamic_price.toLocaleString()}
                      </td>
                      <td className="px-6 py-3 text-sm text-green-600 font-semibold">
                        ~${(order.dynamic_price * 0.03).toLocaleString()}
                      </td>
                      <td className="px-6 py-3 text-sm text-gray-600">
                        {new Date(order.est_delivery_date).toLocaleDateString()}
                      </td>
                      <td className="px-6 py-3 text-sm">
                        {order.financing_available ? (
                          <span className="bg-green-100 text-green-800 px-2 py-1 rounded text-xs font-medium">
                            Available
                          </span>
                        ) : (
                          <span className="bg-gray-100 text-gray-800 px-2 py-1 rounded text-xs font-medium">
                            Not available
                          </span>
                        )}
                      </td>
                      <td className="px-6 py-3 text-sm">
                        <button
                          onClick={() => handleAcceptOrder(order.id)}
                          disabled={acceptingOrder === order.id}
                          className="px-3 py-1 bg-blue-600 text-white rounded hover:bg-blue-700 disabled:bg-gray-400 text-xs font-medium"
                        >
                          {acceptingOrder === order.id ? 'Accepting...' : 'Accept'}
                        </button>
                      </td>
                    </tr>
                  ))}
                </tbody>
              </table>
            )}
          </div>
        </div>

        {/* Key Metrics */}
        <div className="grid grid-cols-3 gap-4">
          <div className="bg-blue-50 p-6 rounded-lg border border-blue-200">
            <div className="text-sm text-blue-700 font-medium mb-2">💡 Tip: Increase Quality</div>
            <p className="text-sm text-gray-700">
              Makers with quality score &gt; 0.98 get 3x more orders routed to them. Invest in process improvements.
            </p>
          </div>
          <div className="bg-green-50 p-6 rounded-lg border border-green-200">
            <div className="text-sm text-green-700 font-medium mb-2">💰 Instant Financing</div>
            <p className="text-sm text-gray-700">
              Accept order → Getly finances production → You get paid before shipping. Zero working capital.
            </p>
          </div>
          <div className="bg-purple-50 p-6 rounded-lg border border-purple-200">
            <div className="text-sm text-purple-700 font-medium mb-2">🌍 Global Scale</div>
            <p className="text-sm text-gray-700">
              Orders come from 189 countries. Hyperlocal hubs make sure delivery times stay competitive.
            </p>
          </div>
        </div>
      </div>
    </div>
  );
}
