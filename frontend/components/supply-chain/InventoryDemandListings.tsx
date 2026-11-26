import React, { useState } from 'react';
import { supabase } from '@/lib/supabase';

interface InventoryDemandListingsProps {
  tenantId: string;
  networkId: string;
  nodeId: string;
  onListingCreated?: () => void;
}

export default function InventoryDemandListings({
  tenantId,
  networkId,
  nodeId,
  onListingCreated,
}: InventoryDemandListingsProps) {
  const [showForm, setShowForm] = useState(false);
  const [loading, setLoading] = useState(false);
  const [formData, setFormData] = useState({
    product_name: '',
    product_category: '',
    sku: '',
    quantity_needed: '',
    quantity_unit: 'units',
    budget_per_unit: '',
    currency: 'USD',
    acceptable_condition: 'any',
    specifications: '',
    priority: '5',
    needed_by_date: '',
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
      const { data, error } = await supabase.rpc('post_inventory_demand', {
        p_tenant: tenantId,
        p_network_id: networkId,
        p_node_id: nodeId,
        p_product_name: formData.product_name,
        p_product_category: formData.product_category || null,
        p_sku: formData.sku || null,
        p_quantity_needed: parseFloat(formData.quantity_needed),
        p_quantity_unit: formData.quantity_unit,
        p_budget_per_unit: parseFloat(formData.budget_per_unit),
        p_currency: formData.currency,
        p_specifications: formData.specifications || null,
        p_acceptable_condition: formData.acceptable_condition,
        p_priority: parseInt(formData.priority),
        p_needed_by_date: formData.needed_by_date || null,
      });

      if (error) {
        setMessage({ type: 'error', text: `Error: ${error.message}` });
      } else if (data) {
        setMessage({ type: 'success', text: 'Demand listing posted successfully!' });
        setFormData({
          product_name: '',
          product_category: '',
          sku: '',
          quantity_needed: '',
          quantity_unit: 'units',
          budget_per_unit: '',
          currency: 'USD',
          acceptable_condition: 'any',
          specifications: '',
          priority: '5',
          needed_by_date: '',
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
        <h2 className="text-2xl font-bold text-white">Post Inventory Demand</h2>
        <button
          onClick={() => setShowForm(!showForm)}
          className="px-4 py-2 bg-blue-600 hover:bg-blue-700 text-white rounded-lg font-semibold transition-colors"
        >
          {showForm ? 'Cancel' : '+ New Demand'}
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
              <label className="block text-sm font-medium text-slate-300 mb-1">Acceptable Condition</label>
              <select
                name="acceptable_condition"
                value={formData.acceptable_condition}
                onChange={handleChange}
                className="w-full px-3 py-2 bg-slate-600 border border-slate-500 rounded-lg text-white focus:outline-none focus:border-blue-400"
              >
                <option value="any">Any Condition</option>
                <option value="like_new_or_better">Like New or Better</option>
                <option value="new_only">New Only</option>
              </select>
            </div>
            <div>
              <label className="block text-sm font-medium text-slate-300 mb-1">Quantity Needed *</label>
              <input
                type="number"
                name="quantity_needed"
                value={formData.quantity_needed}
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
              <label className="block text-sm font-medium text-slate-300 mb-1">Budget per Unit *</label>
              <input
                type="number"
                name="budget_per_unit"
                value={formData.budget_per_unit}
                onChange={handleChange}
                required
                min="0"
                step="0.01"
                className="w-full px-3 py-2 bg-slate-600 border border-slate-500 rounded-lg text-white placeholder-slate-400 focus:outline-none focus:border-blue-400"
                placeholder="e.g., 40"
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
            <div>
              <label className="block text-sm font-medium text-slate-300 mb-1">Priority (1-10)</label>
              <input
                type="number"
                name="priority"
                value={formData.priority}
                onChange={handleChange}
                min="1"
                max="10"
                className="w-full px-3 py-2 bg-slate-600 border border-slate-500 rounded-lg text-white placeholder-slate-400 focus:outline-none focus:border-blue-400"
              />
            </div>
            <div>
              <label className="block text-sm font-medium text-slate-300 mb-1">Needed By Date</label>
              <input
                type="date"
                name="needed_by_date"
                value={formData.needed_by_date}
                onChange={handleChange}
                className="w-full px-3 py-2 bg-slate-600 border border-slate-500 rounded-lg text-white placeholder-slate-400 focus:outline-none focus:border-blue-400"
              />
            </div>
          </div>

          <div>
            <label className="block text-sm font-medium text-slate-300 mb-1">Specifications</label>
            <textarea
              name="specifications"
              value={formData.specifications}
              onChange={handleChange}
              className="w-full px-3 py-2 bg-slate-600 border border-slate-500 rounded-lg text-white placeholder-slate-400 focus:outline-none focus:border-blue-400"
              placeholder="Describe your exact requirements, tolerances, certifications needed, etc..."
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
              {loading ? 'Posting...' : 'Post Demand'}
            </button>
          </div>
        </form>
      )}

      <div className="bg-blue-900/20 border border-blue-700/50 p-4 rounded-lg">
        <p className="text-sm text-slate-300">
          🔍 Post your inventory needs here. The AI will find suppliers with excess stock matching your requirements.
          Your demand will be automatically matched with the best deals from across the network.
        </p>
      </div>
    </div>
  );
}
