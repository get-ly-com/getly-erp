/**
 * Hiring Godmode - DNA Engine Dashboard
 * Layer 1-4: DNA Discovery → Matching → Execution → Arbitrage
 * Production-level autonomous hiring system
 */

import { useEffect, useState } from 'react';
import { useAuth } from '@/lib/auth';
import { supabase } from '@/lib/supabase';
import { toast } from 'sonner';

// Components
const DNAGodemoDashboard = () => {
  const { user } = useAuth();
  const [activeTab, setActiveTab] = useState('dna-library');
  const [loading, setLoading] = useState(false);
  const [data, setData] = useState({
    dnaLibrary: [],
    founderMatches: [],
    executions: [],
    opportunities: []
  });

  // Layer 1: DNA Library
  const loadDNALibrary = async () => {
    setLoading(true);
    try {
      const { data: profiles } = await supabase
        .from('industry_dna_profiles')
        .select('*')
        .order('data_confidence_score', { ascending: false })
        .limit(20);

      setData(prev => ({ ...prev, dnaLibrary: profiles || [] }));
    } catch (err) {
      toast.error('Failed to load DNA library');
    } finally {
      setLoading(false);
    }
  };

  // Layer 2: Founder Matching
  const matchFounderToDNA = async (founderId: string, industryCode: string, countryCode: string) => {
    try {
      const { data: match } = await supabase
        .rpc('match_founder_to_dna', {
          p_founder_profile_id: founderId,
          p_industry_code: industryCode,
          p_country_code: countryCode
        });

      if (match) {
        toast.success(`Match created with ${(match[0].match_score * 100).toFixed(0)}% confidence`);
        await predictBusinessSuccess(match[0].match_id);
      }
    } catch (err) {
      toast.error('Matching failed');
    }
  };

  // Layer 2: Success Prediction
  const predictBusinessSuccess = async (matchId: string) => {
    try {
      const { data: prediction } = await supabase
        .rpc('predict_business_success', {
          p_dna_match_id: matchId
        });

      if (prediction) {
        toast.success(`Success probability: ${(prediction[0].confidence_score * 100).toFixed(0)}%`);
      }
    } catch (err) {
      toast.error('Prediction failed');
    }
  };

  // Layer 3: Start Execution
  const startExecution = async (matchId: string, businessName: string) => {
    try {
      const { data: execution } = await supabase
        .rpc('start_dna_execution', {
          p_dna_match_id: matchId,
          p_business_name: businessName
        });

      if (execution) {
        toast.success('Business execution started');
        // Start autonomous processes
        await runWeeklyAudit(execution[0].execution_id);
      }
    } catch (err) {
      toast.error('Execution start failed');
    }
  };

  // Layer 3: Weekly Audit
  const runWeeklyAudit = async (executionId: string) => {
    try {
      const { data: audit } = await supabase
        .rpc('execute_weekly_audit', {
          p_execution_id: executionId
        });

      if (audit) {
        toast.success(`Weekly audit: ${audit[0].rank_vs_peers} vs peers`);
      }
    } catch (err) {
      toast.error('Audit failed');
    }
  };

  // Layer 3: Pricing Optimization
  const optimizePricing = async (executionId: string) => {
    try {
      const { data: optimization } = await supabase
        .rpc('recommend_pricing_adjustment', {
          p_execution_id: executionId
        });

      if (optimization) {
        toast.success(`Pricing +${((optimization[0].recommended_price - optimization[0].current_price) / optimization[0].current_price * 100).toFixed(1)}% → +$${(optimization[0].revenue_impact / 1000).toFixed(0)}K ARR`);
      }
    } catch (err) {
      toast.error('Pricing optimization failed');
    }
  };

  // Layer 2: Hiring Campaign
  const startHiringCampaign = async (matchId: string, roleName: string) => {
    try {
      const { data: campaign } = await supabase
        .rpc('start_autonomous_hiring_campaign', {
          p_dna_match_id: matchId,
          p_role_name: roleName
        });

      if (campaign) {
        toast.success(`Hiring campaign launched for ${roleName}`);
      }
    } catch (err) {
      toast.error('Campaign launch failed');
    }
  };

  // Layer 3: Churn Prediction
  const predictChurn = async (executionId: string) => {
    try {
      const { data: churnRisks } = await supabase
        .rpc('predict_employee_churn', {
          p_execution_id: executionId
        });

      if (churnRisks && churnRisks.length > 0) {
        toast.warning(`${churnRisks.length} employees at risk. Staging replacements...`);
        // Auto-stage replacements
        for (const risk of churnRisks) {
          await stageReplacements(executionId, risk.role_name, risk.churn_probability_12m);
        }
      } else {
        toast.success('No churn risks detected');
      }
    } catch (err) {
      toast.error('Churn prediction failed');
    }
  };

  // Layer 3: Stage Replacements
  const stageReplacements = async (executionId: string, roleName: string, churnProb: number) => {
    try {
      const { data: candidates } = await supabase
        .rpc('stage_replacement_candidates', {
          p_execution_id: executionId,
          p_role_name: roleName,
          p_churn_probability: churnProb
        });

      if (candidates && candidates.length > 0) {
        toast.success(`Staged ${candidates.length} replacement candidates for ${roleName}`);
      }
    } catch (err) {
      toast.error('Staging replacements failed');
    }
  };

  // Layer 4: Cross-Industry Talent Moves
  const findTalentArbitrage = async (fromIndustry: string, toIndustry: string, country: string) => {
    try {
      const { data: moves } = await supabase
        .rpc('find_cross_industry_talent_moves', {
          p_from_industry: fromIndustry,
          p_to_industry: toIndustry,
          p_country: country
        });

      if (moves) {
        toast.success(`Found ${moves[0].candidate_pool_size} transferable talents (${(moves[0].success_rate * 100).toFixed(0)}% success)`);
      }
    } catch (err) {
      toast.error('Arbitrage search failed');
    }
  };

  // Layer 4: Opportunities
  const identifyOpportunities = async () => {
    try {
      const { data: opportunities } = await supabase
        .rpc('identify_founding_opportunities');

      if (opportunities) {
        setData(prev => ({ ...prev, opportunities: opportunities || [] }));
        toast.success(`Found ${opportunities.length} founding opportunities`);
      }
    } catch (err) {
      toast.error('Opportunity search failed');
    }
  };

  // Layer 4: Launch Autonomous Business
  const launchAutonomousBusiness = async (opportunityId: string, businessName: string, capital: number) => {
    try {
      const { data: launchPlan } = await supabase
        .rpc('create_autonomous_launch_plan', {
          p_opportunity_id: opportunityId,
          p_business_name: businessName,
          p_initial_capital: capital
        });

      if (launchPlan) {
        toast.success(`Business launch: ${businessName} (${launchPlan[0].milestones_count} milestones)`);
      }
    } catch (err) {
      toast.error('Business launch failed');
    }
  };

  useEffect(() => {
    if (user) {
      loadDNALibrary();
    }
  }, [user]);

  return (
    <div className="min-h-screen bg-gradient-to-br from-slate-900 via-purple-900 to-slate-900 p-6">
      <div className="max-w-7xl mx-auto">
        {/* Header */}
        <div className="mb-12">
          <h1 className="text-5xl font-black bg-gradient-to-r from-cyan-400 via-blue-400 to-purple-400 bg-clip-text text-transparent mb-2">
            Hiring Godmode
          </h1>
          <p className="text-xl text-gray-300">
            Autonomous DNA Engine × 1,350 Industries × 189 Countries
          </p>
        </div>

        {/* Navigation Tabs */}
        <div className="flex gap-2 mb-8 overflow-x-auto pb-2">
          {[
            { id: 'dna-library', label: 'Layer 1: DNA Library', icon: '🧬' },
            { id: 'matching', label: 'Layer 2: Founder Matching', icon: '🎯' },
            { id: 'execution', label: 'Layer 3: Execution', icon: '🚀' },
            { id: 'arbitrage', label: 'Layer 4: Arbitrage', icon: '💎' }
          ].map(tab => (
            <button
              key={tab.id}
              onClick={() => setActiveTab(tab.id)}
              className={`whitespace-nowrap px-6 py-3 rounded-lg font-semibold transition-all ${
                activeTab === tab.id
                  ? 'bg-gradient-to-r from-cyan-500 to-blue-500 text-white shadow-lg shadow-cyan-500/50'
                  : 'bg-slate-800 text-gray-300 hover:bg-slate-700'
              }`}
            >
              {tab.icon} {tab.label}
            </button>
          ))}
        </div>

        {/* Content Panels */}
        {activeTab === 'dna-library' && (
          <DNALibraryPanel data={data.dnaLibrary} loading={loading} />
        )}

        {activeTab === 'matching' && (
          <FounderMatchingPanel
            onMatch={matchFounderToDNA}
            dnaLibrary={data.dnaLibrary}
          />
        )}

        {activeTab === 'execution' && (
          <ExecutionPanel
            onStartExecution={startExecution}
            onAudit={runWeeklyAudit}
            onPricing={optimizePricing}
            onChurn={predictChurn}
          />
        )}

        {activeTab === 'arbitrage' && (
          <ArbitragePanel
            opportunities={data.opportunities}
            onIdentifyOpportunities={identifyOpportunities}
            onLaunch={launchAutonomousBusiness}
          />
        )}
      </div>
    </div>
  );
};

// DNA Library Panel
const DNALibraryPanel = ({ data, loading }: any) => (
  <div className="grid grid-cols-1 md:grid-cols-2 lg:grid-cols-3 gap-4">
    {loading && <p className="text-gray-400">Loading...</p>}
    {data.map((profile: any) => (
      <div key={profile.id} className="bg-slate-800/50 border border-cyan-500/20 rounded-lg p-4 hover:border-cyan-500/50 transition-all">
        <h3 className="font-bold text-cyan-400 mb-2">{profile.industry_name}</h3>
        <p className="text-sm text-gray-400 mb-3">{profile.country_name}</p>
        <div className="space-y-2 text-sm">
          <div>Revenue (p50): <span className="text-green-400">${(profile.revenue_p50_annual / 1000).toFixed(0)}K</span></div>
          <div>Margin: <span className="text-blue-400">{profile.margin_p50_pct?.toFixed(1)}%</span></div>
          <div>Growth: <span className="text-purple-400">{profile.growth_rate_annual?.toFixed(1)}%</span></div>
          <div>Confidence: <span className="text-yellow-400">{(profile.data_confidence_score * 100).toFixed(0)}%</span></div>
        </div>
      </div>
    ))}
  </div>
);

// Founder Matching Panel
const FounderMatchingPanel = ({ onMatch, dnaLibrary }: any) => (
  <div className="space-y-6">
    <div className="bg-slate-800/50 border border-purple-500/20 rounded-lg p-6">
      <h2 className="text-2xl font-bold text-purple-400 mb-4">🎯 Match Founder to DNA</h2>
      <div className="grid grid-cols-1 md:grid-cols-3 gap-4">
        <input type="text" placeholder="Founder ID" className="bg-slate-700 border border-slate-600 rounded px-4 py-2 text-white" />
        <select className="bg-slate-700 border border-slate-600 rounded px-4 py-2 text-white">
          <option>Select Industry</option>
        </select>
        <button onClick={() => toast.success('Matching...')} className="bg-gradient-to-r from-purple-500 to-pink-500 hover:from-purple-600 hover:to-pink-600 text-white font-bold py-2 px-6 rounded transition-all">
          Match & Predict
        </button>
      </div>
    </div>
  </div>
);

// Execution Panel
const ExecutionPanel = ({ onStartExecution, onAudit, onPricing, onChurn }: any) => (
  <div className="space-y-6">
    <div className="grid grid-cols-1 md:grid-cols-2 gap-4">
      <button onClick={() => onAudit('exec_123')} className="bg-gradient-to-r from-green-500 to-emerald-500 hover:from-green-600 hover:to-emerald-600 text-white font-bold py-4 px-6 rounded-lg transition-all">
        📊 Weekly Audit
      </button>
      <button onClick={() => onPricing('exec_123')} className="bg-gradient-to-r from-blue-500 to-cyan-500 hover:from-blue-600 hover:to-cyan-600 text-white font-bold py-4 px-6 rounded-lg transition-all">
        💰 Pricing Optimization
      </button>
      <button onClick={() => onChurn('exec_123')} className="bg-gradient-to-r from-orange-500 to-red-500 hover:from-orange-600 hover:to-red-600 text-white font-bold py-4 px-6 rounded-lg transition-all">
        ⚠️ Churn Prediction
      </button>
      <button className="bg-gradient-to-r from-indigo-500 to-purple-500 hover:from-indigo-600 hover:to-purple-600 text-white font-bold py-4 px-6 rounded-lg transition-all">
        🚀 Expansion Opportunity
      </button>
    </div>
  </div>
);

// Arbitrage Panel
const ArbitragePanel = ({ opportunities, onIdentifyOpportunities, onLaunch }: any) => (
  <div className="space-y-6">
    <button onClick={onIdentifyOpportunities} className="bg-gradient-to-r from-diamond-400 to-cyan-400 text-slate-900 font-bold py-3 px-6 rounded-lg hover:shadow-lg hover:shadow-cyan-500/50 transition-all">
      ✨ Identify Founding Opportunities
    </button>
    <div className="grid grid-cols-1 md:grid-cols-2 gap-4">
      {opportunities.map((opp: any) => (
        <div key={opp.opportunity_id} className="bg-slate-800/50 border border-cyan-500/20 rounded-lg p-4">
          <h3 className="font-bold text-cyan-400">{opp.candidate_name}</h3>
          <p className="text-sm text-gray-400 mb-3">{opp.target_industry} • {opp.target_country}</p>
          <div className="space-y-1 text-sm mb-4">
            <div>Potential: <span className="text-green-400">${(opp.revenue_potential_12m / 1000000).toFixed(1)}M</span></div>
            <div>Success: <span className="text-blue-400">{(opp.success_probability * 100).toFixed(0)}%</span></div>
          </div>
          <button onClick={() => onLaunch(opp.opportunity_id, 'New Venture', 500000)} className="w-full bg-cyan-500 hover:bg-cyan-600 text-white font-bold py-2 rounded">
            Launch Business
          </button>
        </div>
      ))}
    </div>
  </div>
);

export default DNAGodemoDashboard;
