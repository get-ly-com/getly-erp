import React, { useState } from 'react';
import { supabase } from '@/lib/supabase';

interface ExcessInventoryListingsProps {
  tenantId: string;
  networkId: string;
  nodeId: string;
  onListingCreated?: () => void;
}

export default function ExcessInventoryListings({
  tenantId,
  networkId,
  nodeId,
  onListingCreated,
}: ExcessInventoryListingsProps) {
  const [showForm, setShowForm] = useState(false);
  const [loading, setLoading] = useState(false);
  const [formData, setFormData] = useState({
    product_name: '',
    product_category: '',
    sku: '',
    quantity_available: '',
    quantity_unit: 'units',
    original_unit_cost: '',
    asking_price_per_unit: '',
    currency: 'USD',
    condition: 'new',
    description: '',
  });
  const [message, setMessage] = useState<{ type: 'success' | 'error'; text: string } | null>(null);

  const handleChange = (e: React.ChangeEvent<HTMLInputElement | HTMLTextAreaElement | HTMLSelectElement>) => {
    const { name, value } = e.target;
    setFormData(prev => ({ ...prev, [name]: value }));
  };

  const handleSubmit = async (e: React.FormEvent) => {
    e.preventDefault();
    setLoading(true);
    setMessage(null);

    try {
      const { data, error } = await supabase.rpc('post_excess_inventory', {
        p_tenant: tenantId,
        p_network_id: networkId,
        p_node_id: nodeId,
        p_product_name: formData.product_name,
        p_product_category: formData.product_category || null,
        p_sku: formData.sku || null,
        p_quantity_available: parseFloat(formData.quantity_available),
        p_quantity_unit: formData.quantity_unit,
        p_original_unit_cost: parseFloat(formData.original_unit_cost),
        p_asking_price_per_unit: parseFloat(formData.asking_price_per_unit),
        p_currency: formData.currency,
        p_condition: formData.condition,
        p_description: formData.description || null,
      });

      if (error) {
        setMessage({ type: 'error', text: `Error: ${error.message}` });
      } else if (data) {
        setMessage({ type: 'success', text: 'Excess inventory listing posted successfully!' });
        setFormData({
          product_name: '',
          product_category: '',
          sku: '',
          quantity_available: '',
          quantity_unit: 'units',
          original_unit_cost: '',
          asking_price_per_unit: '',
          currency: 'USD',
          condition: 'new',
          description: '',
        });
        setShowForm(false);
        onListingCreated?.();
      }
    } catch (err) {
      setMessage({ type: 'error', text: `Error: ${err instanceof Error ? err.message : 'Unknown error'}` });
    } finally {
      setLoading(false);
    }
  };

  return (
    <div className="space-y-6">
      <div className="flex justify-between items-center">
        <h2 className="text-2xl font-bold text-white">Post Excess Inventory</h2>
        <button
          onClick={() => setShowForm(!showForm)}
          className="px-4 py-2 bg-blue-600 hover:bg-blue-700 text-white rounded-lg font-semibold transition-colors"
        >
          {showForm ? 'Cancel' : '+ New Listing'}
        </button>
      </div>

      {message && (
        <div
          className={`p-4 rounded-lg ${
            message.type === 'success'
              ? 'bg-green-900/30 border border-green-700 text-green-300'
              : 'bg-red-900/30 border border-red-700 text-red-300'
          }`}
        >
          {message.text}
        </div>
      )}

      {showForm && (
        <form onSubmit={handleSubmit} className="bg-slate-700/50 p-6 rounded-lg border border-slate-600 space-y-4">
          <div className="grid grid-cols-1 md:grid-cols-2 gap-4">
            <div>
              <label className="block text-sm font-medium text-slate-300 mb-1">Product Name *</label>
              <input
                type="text"
                name="product_name"
                value={formData.product_name}
                onChange={handleChange}
                required
                className="w-full px-3 py-2 bg-slate-600 border border-slate-500 rounded-lg text-white placeholder-slate-400 focus:outline-none focus:border-blue-400"
                placeholder="e.g., Widget Type A"
              />
            </div>
            <div>
              <label className="block text-sm font-medium text-slate-300 mb-1">Category</label>
              <input
                type="text"
                name="product_category"
                value={formData.product_category}
                onChange={handleChange}
                className="w-full px-3 py-2 bg-slate-600 border border-slate-500 rounded-lg text-white placeholder-slate-400 focus:outline-none focus:border-blue-400"
                placeholder="e.g., Electronics"
              />
            </div>
            <div>
              <label className="block text-sm font-medium text-slate-300 mb-1">SKU</label>
              <input
                type="text"
                name="sku"
                value={formData.sku}
                onChange={handleChange}
                className="w-full px-3 py-2 bg-slate-600 border border-slate-500 rounded-lg text-white placeholder-slate-400 focus:outline-none focus:border-blue-400"
                placeholder="e.g., SKU-001"
              />
            </div>
            <div>
              <label className="block text-sm font-medium text-slate-300 mb-1">Condition *</label>
              <select
                name="condition"
                value={formData.condition}
                onChange={handleChange}
                className="w-full px-3 py-2 bg-slate-600 border border-slate-500 rounded-lg text-white focus:outline-none focus:border-blue-400"
              >
                <option value="new">New</option>
                <option value="like_new">Like New</option>
                <option value="excellent">Excellent</option>
                <option value="good">Good</option>
                <option value="fair">Fair</option>
              </select>
            </div>
            <div>
              <label className="block text-sm font-medium text-slate-300 mb-1">Quantity Available *</label>
              <input
                type="number"
                name="quantity_available"
                value={formData.quantity_available}
                onChange={handleChange}
                required
                min="1"
                step="0.01"
                className="w-full px-3 py-2 bg-slate-600 border border-slate-500 rounded-lg text-white placeholder-slate-400 focus:outline-none focus:border-blue-400"
                placeholder="e.g., 100"
              />
            </div>
            <div>
              <label className="block text-sm font-medium text-slate-300 mb-1">Unit</label>
              <select
                name="quantity_unit"
                value={formData.quantity_unit}
                onChange={handleChange}
                className="w-full px-3 py-2 bg-slate-600 border border-slate-500 rounded-lg text-white focus:outline-none focus:border-blue-400"
              >
                <option value="units">Units</option>
                <option value="kg">Kilograms</option>
                <option value="l">Liters</option>
                <option value="m">Meters</option>
                <option value="box">Boxes</option>
              </select>
            </div>
            <div>
              <label className="block text-sm font-medium text-slate-300 mb-1">Original Cost per Unit *</label>
              <input
                type="number"
                name="original_unit_cost"
                value={formData.original_unit_cost}
                onChange={handleChange}
                required
                min="0"
                step="0.01"
                className="w-full px-3 py-2 bg-slate-600 border border-slate-500 rounded-lg text-white placeholder-slate-400 focus:outline-none focus:border-blue-400"
                placeholder="e.g., 50"
              />
            </div>
            <div>
              <label className="block text-sm font-medium text-slate-300 mb-1">Asking Price per Unit *</label>
              <input
                type="number"
                name="asking_price_per_unit"
                value={formData.asking_price_per_unit}
                onChange={handleChange}
                required
                min="0"
                step="0.01"
                className="w-full px-3 py-2 bg-slate-600 border border-slate-500 rounded-lg text-white placeholder-slate-400 focus:outline-none focus:border-blue-400"
                placeholder="e.g., 35"
              />
            </div>
            <div>
              <label className="block text-sm font-medium text-slate-300 mb-1">Currency</label>
              <select
                name="currency"
                value={formData.currency}
                onChange={handleChange}
                className="w-full px-3 py-2 bg-slate-600 border border-slate-500 rounded-lg text-white focus:outline-none focus:border-blue-400"
              >
                <option value="USD">USD</option>
                <option value="EUR">EUR</option>
                <option value="GBP">GBP</option>
                <option value="AED">AED</option>
                <option value="INR">INR</option>
              </select>
            </div>
          </div>

          <div>
            <label className="block text-sm font-medium text-slate-300 mb-1">Description</label>
            <textarea
              name="description"
              value={formData.description}
              onChange={handleChange}
              className="w-full px-3 py-2 bg-slate-600 border border-slate-500 rounded-lg text-white placeholder-slate-400 focus:outline-none focus:border-blue-400"
              placeholder="Describe the condition, any defects, or special notes..."
              rows={3}
            />
          </div>

          <div className="flex gap-2 justify-end">
            <button
              type="button"
              onClick={() => setShowForm(false)}
              className="px-4 py-2 bg-slate-600 hover:bg-slate-700 text-white rounded-lg font-semibold transition-colors"
            >
              Cancel
            </button>
            <button
              type="submit"
              disabled={loading}
              className="px-6 py-2 bg-green-600 hover:bg-green-700 disabled:bg-slate-600 text-white rounded-lg font-semibold transition-colors"
            >
              {loading ? 'Posting...' : 'Post Listing'}
            </button>
          </div>
        </form>
      )}

      <div className="bg-blue-900/20 border border-blue-700/50 p-4 rounded-lg">
        <p className="text-sm text-slate-300">
          📦 Post your excess inventory here. The AI marketplace will automatically match it with suppliers looking for these items.
          You'll earn 2-3% lower platform fees by being the seller.
        </p>
      </div>
    </div>
  );
}
