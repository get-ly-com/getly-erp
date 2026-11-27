import React, { useState } from 'react';
import { supabase } from '@/lib/supabase';

export default function GenesisDashboard() {
  const [formData, setFormData] = useState({
    name: '',
    country: 'US',
    industry: 'tech',
  });
  const [loading, setLoading] = useState(false);
  const [company, setCompany] = useState<any>(null);
  const [progress, setProgress] = useState({
    legalFiling: 0,
    taxSetup: 0,
    bankAccount: 0,
    branding: 0,
    revenue: 0,
  });

  const handleSubmit = async (e: React.FormEvent) => {
    e.preventDefault();
    setLoading(true);

    try {
      const response = await fetch('/api/autonomous/companies/create', {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify(formData),
      });

      const data = await response.json();
      setCompany(data.company);
      setProgress(data.progress);
    } catch (error) {
      console.error('Error creating company:', error);
    } finally {
      setLoading(false);
    }
  };

  return (
    <div className="min-h-screen bg-gradient-to-br from-slate-900 to-slate-800 p-8">
      <div className="max-w-6xl mx-auto">
        <h1 className="text-4xl font-bold text-white mb-8">🚀 Company Genesis</h1>

        <div className="grid grid-cols-1 lg:grid-cols-2 gap-8">
          {/* Form */}
          <div className="bg-slate-800 rounded-lg p-6 shadow-lg border border-slate-700">
            <h2 className="text-2xl font-semibold text-white mb-6">Create New Company</h2>
            <form onSubmit={handleSubmit} className="space-y-4">
              <div>
                <label className="block text-sm font-medium text-gray-300 mb-2">
                  Company Name
                </label>
                <input
                  type="text"
                  value={formData.name}
                  onChange={(e) => setFormData({ ...formData, name: e.target.value })}
                  className="w-full px-4 py-2 bg-slate-700 border border-slate-600 rounded text-white focus:outline-none focus:border-blue-500"
                  placeholder="Enter company name"
                />
              </div>

              <div>
                <label className="block text-sm font-medium text-gray-300 mb-2">Country</label>
                <select
                  value={formData.country}
                  onChange={(e) => setFormData({ ...formData, country: e.target.value })}
                  className="w-full px-4 py-2 bg-slate-700 border border-slate-600 rounded text-white focus:outline-none focus:border-blue-500"
                >
                  <option value="US">United States</option>
                  <option value="UK">United Kingdom</option>
                  <option value="EU">European Union</option>
                  <option value="CA">Canada</option>
                </select>
              </div>

              <div>
                <label className="block text-sm font-medium text-gray-300 mb-2">Industry</label>
                <select
                  value={formData.industry}
                  onChange={(e) => setFormData({ ...formData, industry: e.target.value })}
                  className="w-full px-4 py-2 bg-slate-700 border border-slate-600 rounded text-white focus:outline-none focus:border-blue-500"
                >
                  <option value="tech">Technology</option>
                  <option value="finance">Finance</option>
                  <option value="manufacturing">Manufacturing</option>
                  <option value="healthcare">Healthcare</option>
                </select>
              </div>

              <button
                type="submit"
                disabled={loading}
                className="w-full bg-blue-600 hover:bg-blue-700 disabled:opacity-50 text-white font-semibold py-2 px-4 rounded transition"
              >
                {loading ? 'Creating...' : 'Create Company'}
              </button>
            </form>
          </div>

          {/* Progress Tracker */}
          <div className="bg-slate-800 rounded-lg p-6 shadow-lg border border-slate-700">
            <h2 className="text-2xl font-semibold text-white mb-6">Genesis Progress</h2>
            <div className="space-y-4">
              {Object.entries(progress).map(([key, value]) => (
                <div key={key}>
                  <div className="flex justify-between mb-2">
                    <span className="text-gray-300 capitalize">
                      {key.replace(/([A-Z])/g, ' $1')}
                    </span>
                    <span className="text-blue-400 font-semibold">{value}%</span>
                  </div>
                  <div className="w-full bg-slate-700 rounded-full h-2">
                    <div
                      className="bg-gradient-to-r from-blue-500 to-cyan-500 h-2 rounded-full transition-all"
                      style={{ width: `${value}%` }}
                    />
                  </div>
                </div>
              ))}
            </div>
          </div>
        </div>

        {/* Company Details */}
        {company && (
          <div className="mt-8 bg-slate-800 rounded-lg p-6 shadow-lg border border-slate-700">
            <h2 className="text-2xl font-semibold text-white mb-6">Generated Company Details</h2>
            <div className="grid grid-cols-1 md:grid-cols-2 gap-4">
              <div className="bg-slate-700 p-4 rounded">
                <p className="text-gray-400 text-sm">Legal Entity Name</p>
                <p className="text-white font-semibold text-lg">{company.name}</p>
              </div>
              <div className="bg-slate-700 p-4 rounded">
                <p className="text-gray-400 text-sm">Tax ID</p>
                <p className="text-white font-semibold text-lg">{company.tax_id}</p>
              </div>
              <div className="bg-slate-700 p-4 rounded">
                <p className="text-gray-400 text-sm">Bank Account</p>
                <p className="text-white font-semibold text-lg">{company.bank_account}</p>
              </div>
              <div className="bg-slate-700 p-4 rounded">
                <p className="text-gray-400 text-sm">Website</p>
                <p className="text-white font-semibold text-lg">{company.website}</p>
              </div>
              <div className="bg-slate-700 p-4 rounded md:col-span-2">
                <p className="text-gray-400 text-sm">Status</p>
                <p className="text-green-400 font-semibold text-lg">{company.status}</p>
              </div>
            </div>
          </div>
        )}
      </div>
    </div>
  );
}
