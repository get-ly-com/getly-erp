import React, { useState, useEffect } from 'react';
import { Plus, Eye, TrendingUp, DollarSign, Zap } from 'lucide-react';

export default function DeveloperDashboard() {
  const [saasInstances, setSaasInstances] = useState<any[]>([]);
  const [loading, setLoading] = useState(true);
  const [activeTab, setActiveTab] = useState('overview');

  useEffect(() => {
    // Fetch SaaS instances
    async function fetchInstances() {
      try {
        const response = await fetch('/api/v1/saas-generator/list', {
          headers: {
            'Authorization': `Bearer ${localStorage.getItem('developerApiKey')}`
          }
        });
        setSaasInstances(await response.json());
      } catch (error) {
        console.error('Failed to fetch instances', error);
      } finally {
        setLoading(false);
      }
    }
    fetchInstances();
  }, []);

  return (
    <div className="min-h-screen bg-gradient-to-br from-slate-900 via-slate-800 to-slate-900 text-white">
      {/* Header */}
      <div className="border-b border-slate-700 bg-slate-900/50 backdrop-blur-xl sticky top-0 z-50">
        <div className="max-w-7xl mx-auto px-4 sm:px-6 lg:px-8 py-4">
          <div className="flex items-center justify-between">
            <div>
              <h1 className="text-3xl font-bold bg-gradient-to-r from-cyan-400 to-blue-500 bg-clip-text text-transparent">
                Developer Dashboard
              </h1>
              <p className="text-slate-400 mt-1">Create and manage your SaaS instances</p>
            </div>
            <button className="bg-gradient-to-r from-cyan-500 to-blue-600 hover:from-cyan-600 hover:to-blue-700 px-6 py-2 rounded-lg font-semibold flex items-center gap-2 transition-all">
              <Plus size={20} />
              Create SaaS
            </button>
          </div>
        </div>
      </div>

      {/* Tabs */}
      <div className="border-b border-slate-700 bg-slate-800/30 sticky top-16 z-40">
        <div className="max-w-7xl mx-auto px-4 sm:px-6 lg:px-8">
          <div className="flex gap-8">
            {['Overview', 'SaaS Instances', 'Benchmarks', 'Autonomous', 'Revenue Share', 'Settings'].map((tab) => (
              <button
                key={tab}
                onClick={() => setActiveTab(tab.toLowerCase().replace(' ', '-'))}
                className={`py-4 px-1 border-b-2 font-medium transition-colors ${
                  activeTab === tab.toLowerCase().replace(' ', '-')
                    ? 'border-cyan-500 text-cyan-400'
                    : 'border-transparent text-slate-400 hover:text-slate-300'
                }`}
              >
                {tab}
              </button>
            ))}
          </div>
        </div>
      </div>

      {/* Content */}
      <div className="max-w-7xl mx-auto px-4 sm:px-6 lg:px-8 py-12">
        {activeTab === 'overview' && (
          <div className="grid grid-cols-1 md:grid-cols-4 gap-6 mb-12">
            {/* Stats */}
            <StatCard
              icon={<Zap className="text-cyan-400" />}
              label="Active SaaS"
              value={saasInstances.filter((s) => s.status === 'active').length}
            />
            <StatCard
              icon={<DollarSign className="text-green-400" />}
              label="Monthly Revenue"
              value={`$${(Math.random() * 50000).toFixed(0)}`}
            />
            <StatCard
              icon={<TrendingUp className="text-blue-400" />}
              label="Growth (30d)"
              value="+23%"
            />
            <StatCard
              icon={<Eye className="text-purple-400" />}
              label="Total Users"
              value={Math.floor(Math.random() * 10000)}
            />
          </div>
        )}

        {activeTab === 'saas-instances' && (
          <div className="space-y-6">
            <h2 className="text-2xl font-bold">Your SaaS Instances</h2>
            {loading ? (
              <div className="text-slate-400">Loading...</div>
            ) : (
              <div className="grid grid-cols-1 gap-6">
                {saasInstances.map((saas) => (
                  <SaasCard key={saas.id} saas={saas} />
                ))}
              </div>
            )}
          </div>
        )}

        {activeTab === 'benchmarks' && (
          <div className="space-y-6">
            <h2 className="text-2xl font-bold">Industry Benchmarks</h2>
            <div className="bg-slate-800 border border-slate-700 rounded-lg p-8 text-center">
              <p className="text-slate-400">Select a SaaS instance to view benchmarks</p>
            </div>
          </div>
        )}

        {activeTab === 'autonomous' && (
          <div className="space-y-6">
            <h2 className="text-2xl font-bold">Autonomous Services</h2>
            <div className="grid grid-cols-1 md:grid-cols-2 gap-6">
              <AutoServiceCard
                title="Compliance Automation"
                description="189-country compliance, payroll, tax filing"
                price="$499/month"
                status="available"
              />
              <AutoServiceCard
                title="Growth Optimization"
                description="AI-powered revenue strategies & recommendations"
                price="$299/month"
                status="available"
              />
            </div>
          </div>
        )}

        {activeTab === 'revenue-share' && (
          <div className="space-y-6">
            <h2 className="text-2xl font-bold">Revenue Share Dashboard</h2>
            <div className="grid grid-cols-1 md:grid-cols-3 gap-6">
              <div className="bg-gradient-to-br from-slate-700 to-slate-800 border border-slate-600 rounded-lg p-6">
                <p className="text-slate-400 text-sm">Total Earnings</p>
                <p className="text-3xl font-bold text-cyan-400 mt-2">$0.00</p>
                <p className="text-slate-500 text-sm mt-4">This month</p>
              </div>
              <div className="bg-gradient-to-br from-slate-700 to-slate-800 border border-slate-600 rounded-lg p-6">
                <p className="text-slate-400 text-sm">SaaS Instances</p>
                <p className="text-3xl font-bold text-green-400 mt-2">{saasInstances.length}</p>
                <p className="text-slate-500 text-sm mt-4">Active</p>
              </div>
              <div className="bg-gradient-to-br from-slate-700 to-slate-800 border border-slate-600 rounded-lg p-6">
                <p className="text-slate-400 text-sm">Avg per SaaS</p>
                <p className="text-3xl font-bold text-blue-400 mt-2">$0.00</p>
                <p className="text-slate-500 text-sm mt-4">Monthly</p>
              </div>
            </div>
          </div>
        )}
      </div>
    </div>
  );
}

function StatCard({ icon, label, value }: { icon: React.ReactNode; label: string; value: any }) {
  return (
    <div className="bg-gradient-to-br from-slate-700 to-slate-800 border border-slate-600 rounded-lg p-6 hover:border-slate-500 transition-all">
      <div className="flex items-center justify-between">
        <div>
          <p className="text-slate-400 text-sm">{label}</p>
          <p className="text-2xl font-bold mt-2">{value}</p>
        </div>
        <div className="text-3xl">{icon}</div>
      </div>
    </div>
  );
}

function SaasCard({ saas }: { saas: any }) {
  return (
    <div className="bg-slate-800 border border-slate-700 rounded-lg p-6 hover:border-slate-600 transition-all">
      <div className="flex items-start justify-between">
        <div>
          <h3 className="text-xl font-bold">{saas.brand_name}</h3>
          <p className="text-slate-400 mt-1">{saas.domain}</p>
          <div className="flex gap-4 mt-4 text-sm">
            <span className="bg-slate-700 px-3 py-1 rounded">{saas.industry_name}</span>
            <span className="bg-slate-700 px-3 py-1 rounded">{saas.countries?.length || 0} countries</span>
            <span
              className={`px-3 py-1 rounded ${
                saas.status === 'active'
                  ? 'bg-green-900 text-green-200'
                  : 'bg-yellow-900 text-yellow-200'
              }`}
            >
              {saas.status}
            </span>
          </div>
        </div>
        <button className="bg-slate-700 hover:bg-slate-600 px-4 py-2 rounded font-medium transition-colors">
          Manage
        </button>
      </div>
    </div>
  );
}

function AutoServiceCard({
  title,
  description,
  price,
  status
}: {
  title: string;
  description: string;
  price: string;
  status: string;
}) {
  return (
    <div className="bg-slate-800 border border-slate-700 rounded-lg p-6 hover:border-slate-600 transition-all">
      <h3 className="text-xl font-bold">{title}</h3>
      <p className="text-slate-400 mt-2">{description}</p>
      <div className="flex items-end justify-between mt-6">
        <div className="text-2xl font-bold text-cyan-400">{price}</div>
        <button className="bg-cyan-600 hover:bg-cyan-700 px-4 py-2 rounded font-medium transition-colors">
          Enable
        </button>
      </div>
    </div>
  );
}
