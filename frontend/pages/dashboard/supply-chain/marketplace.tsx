import React, { useState, useEffect } from 'react';
import { supabase } from '@/lib/supabase';
import SupplyChainMarketplace from '@/components/supply-chain/SupplyChainMarketplace';

export default function SupplyChainMarketplacePage() {
  const [tenantId, setTenantId] = useState<string>('');
  const [networkId, setNetworkId] = useState<string>('');
  const [nodeId, setNodeId] = useState<string>('');
  const [loading, setLoading] = useState(true);
  const [error, setError] = useState<string>('');

  useEffect(() => {
    async function init() {
      try {
        const session = await supabase.auth.getSession();
        if (!session?.data?.session?.user) {
          setError('Not authenticated');
          return;
        }

        const tid = session.data.session.user.user_metadata?.tenant_id || '';
        setTenantId(tid);

        // Get user's network and node
        const { data: userData, error: userError } = await supabase
          .from('auth.tenants')
          .select('id')
          .eq('id', tid)
          .single();

        if (userError) {
          console.error('Error fetching tenant:', userError);
          setError('Failed to load tenant information');
          return;
        }

        // Get the first network for this tenant
        const { data: networks, error: networkError } = await supabase
          .from('supply_chain.networks')
          .select('id')
          .eq('tenant_id', tid)
          .limit(1);

        if (networkError) {
          console.error('Error fetching networks:', networkError);
          setError('Failed to load supply chain networks');
          return;
        }

        if (networks && networks.length > 0) {
          setNetworkId(networks[0].id);

          // Get the first node for this network
          const { data: nodes, error: nodeError } = await supabase
            .from('supply_chain.nodes')
            .select('id')
            .eq('network_id', networks[0].id)
            .eq('tenant_id', tid)
            .limit(1);

          if (nodeError) {
            console.error('Error fetching nodes:', nodeError);
          } else if (nodes && nodes.length > 0) {
            setNodeId(nodes[0].id);
          }
        }
      } catch (err) {
        console.error('Initialization error:', err);
        setError('An error occurred during initialization');
      } finally {
        setLoading(false);
      }
    }

    init();
  }, []);

  if (loading) {
    return (
      <div className="min-h-screen bg-gradient-to-br from-slate-900 to-slate-800 p-6 flex items-center justify-center">
        <div className="text-center">
          <div className="inline-block animate-spin rounded-full h-12 w-12 border-t-2 border-b-2 border-blue-400 mb-4"></div>
          <p className="text-slate-300">Loading Supply Chain Marketplace...</p>
        </div>
      </div>
    );
  }

  if (error) {
    return (
      <div className="min-h-screen bg-gradient-to-br from-slate-900 to-slate-800 p-6">
        <div className="max-w-2xl mx-auto">
          <div className="bg-red-900/30 border border-red-700 rounded-lg p-6">
            <h2 className="text-xl font-bold text-red-400 mb-2">Error</h2>
            <p className="text-slate-300">{error}</p>
          </div>
        </div>
      </div>
    );
  }

  if (!tenantId || !networkId) {
    return (
      <div className="min-h-screen bg-gradient-to-br from-slate-900 to-slate-800 p-6">
        <div className="max-w-2xl mx-auto">
          <div className="bg-blue-900/30 border border-blue-700 rounded-lg p-6">
            <h2 className="text-xl font-bold text-blue-400 mb-2">Setup Required</h2>
            <p className="text-slate-300">Please set up your supply chain network first before accessing the marketplace.</p>
          </div>
        </div>
      </div>
    );
  }

  return (
    <div className="min-h-screen bg-gradient-to-br from-slate-900 to-slate-800 p-6">
      <div className="max-w-7xl mx-auto">
        {/* Header */}
        <div className="mb-8">
          <h1 className="text-4xl font-bold text-white mb-2">Supply Chain Marketplace</h1>
          <p className="text-slate-300">AI-powered circular economy: buy excess inventory, sell surplus stock, reduce waste</p>
        </div>

        {/* Marketplace Component */}
        <SupplyChainMarketplace
          tenantId={tenantId}
          networkId={networkId}
          nodeId={nodeId}
        />
      </div>
    </div>
  );
}
