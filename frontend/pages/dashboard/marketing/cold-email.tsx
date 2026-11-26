/**
 * Cold Email Campaigns Manager
 * Create, manage, and track multi-step cold email sequences for all 1,339 trades
 *
 * Features:
 * - 5-step sequences (opening, 3 follow-ups, soft re-engagement)
 * - Trade-specific personalization & templates
 * - Recipient management & import
 * - Real-time tracking (open, click, reply rates)
 * - A/B testing of subject lines & CTAs
 */

import React, { useEffect, useState } from 'react';
import { supabase } from '@/lib/supabase';
import { useRouter } from 'next/router';
import AppShell, { useAccount } from '@/components/AppShell';

interface ColdEmailCampaign {
  id: string;
  name: string;
  trade_code: string;
  trade_name: string;
  status: 'draft' | 'active' | 'paused' | 'completed';
  total_recipients: number;
  sent_count: number;
  opened_count: number;
  clicked_count: number;
  replied_count: number;
  created_at: string;
}

interface ColdEmailTemplate {
  step_number: number;
  delay_days: number;
  subject_line: string;
  preview_text: string;
  body: string;
  cta_text: string;
  personalization_tokens: string[];
}

function ColdEmailPageContent() {
  const router = useRouter();
  const { account } = useAccount();
  const [campaigns, setCampaigns] = useState<ColdEmailCampaign[]>([]);
  const [loading, setLoading] = useState(true);
  const [selectedCampaign, setSelectedCampaign] = useState<ColdEmailCampaign | null>(null);
  const [showNewCampaignModal, setShowNewCampaignModal] = useState(false);
  const [templates, setTemplates] = useState<ColdEmailTemplate[]>([]);
  const [newCampaign, setNewCampaign] = useState({
    name: '',
    trade_code: '',
    trade_name: '',
    sequence_type: 'standard',
  });

  useEffect(() => {
    if (account?.tenant) {
      loadCampaigns();
    }
  }, [account?.tenant]);

  async function loadCampaigns() {
    setLoading(true);
    try {
      const { data, error } = await supabase
        .from('marketing.cold_email_campaigns')
        .select('*')
        .eq('tenant_id', account?.tenant)
        .order('created_at', { ascending: false });

      if (error) throw error;
      setCampaigns(data || []);
    } catch (err) {
      console.error('Error loading campaigns:', err);
    } finally {
      setLoading(false);
    }
  }

  async function loadTemplatesForTrade(tradeCode: string) {
    try {
      const { data, error } = await supabase.rpc(
        'marketing.get_cold_email_templates_for_trade',
        { p_trade_code: tradeCode, p_sequence_type: 'standard' }
      );

      if (error) throw error;
      setTemplates(data || []);
    } catch (err) {
      console.error('Error loading templates:', err);
    }
  }

  async function createCampaign() {
    if (!newCampaign.trade_code || !newCampaign.name) {
      alert('Please fill in all fields');
      return;
    }

    try {
      const { data, error } = await supabase
        .from('marketing.cold_email_campaigns')
        .insert([
          {
            tenant_id: account?.tenant,
            name: newCampaign.name,
            trade_code: newCampaign.trade_code,
            trade_name: newCampaign.trade_name,
            status: 'draft',
            created_by: account?.id,
          },
        ])
        .select()
        .single();

      if (error) throw error;

      // Create sequence with steps from templates
      if (data && templates.length > 0) {
        const { data: seqData, error: seqError } = await supabase
          .from('marketing.cold_email_sequences')
          .insert([
            {
              campaign_id: data.id,
              sequence_name: `${newCampaign.trade_name} - Standard`,
              sequence_type: 'standard',
              total_steps: templates.length,
            },
          ])
          .select()
          .single();

        if (seqError) throw seqError;

        // Insert steps
        const steps = templates.map((t) => ({
          sequence_id: seqData.id,
          step_number: t.step_number,
          delay_days: t.delay_days,
          subject_line: t.subject_line,
          preview_text: t.preview_text,
          body: t.body,
          cta_text: t.cta_text,
          cta_url: '',
          personalization_tokens: t.personalization_tokens,
        }));

        const { error: stepsError } = await supabase
          .from('marketing.cold_email_steps')
          .insert(steps);

        if (stepsError) throw stepsError;
      }

      setShowNewCampaignModal(false);
      setNewCampaign({ name: '', trade_code: '', trade_name: '', sequence_type: 'standard' });
      loadCampaigns();
    } catch (err) {
      console.error('Error creating campaign:', err);
      alert('Failed to create campaign');
    }
  }

  if (loading) {
    return <div className="p-8 text-center">Loading campaigns...</div>;
  }

  return (
    <div className="p-8 max-w-6xl mx-auto">
      <div className="flex justify-between items-center mb-8">
        <div>
          <h1 className="text-3xl font-bold">Cold Email Campaigns</h1>
          <p className="text-gray-600 mt-2">Multi-step sequences for all 1,339 trades</p>
        </div>
        <button
          onClick={() => setShowNewCampaignModal(true)}
          className="px-4 py-2 bg-blue-600 text-white rounded-lg hover:bg-blue-700"
        >
          + New Campaign
        </button>
      </div>

      {/* Stats */}
      <div className="grid grid-cols-4 gap-4 mb-8">
        <div className="bg-white p-4 rounded-lg border">
          <div className="text-2xl font-bold">{campaigns.length}</div>
          <div className="text-sm text-gray-600">Total Campaigns</div>
        </div>
        <div className="bg-white p-4 rounded-lg border">
          <div className="text-2xl font-bold">
            {campaigns.reduce((sum, c) => sum + c.sent_count, 0).toLocaleString()}
          </div>
          <div className="text-sm text-gray-600">Total Sent</div>
        </div>
        <div className="bg-white p-4 rounded-lg border">
          <div className="text-2xl font-bold">
            {campaigns.length > 0
              ? (
                  (campaigns.reduce((sum, c) => sum + c.opened_count, 0) /
                    campaigns.reduce((sum, c) => sum + c.sent_count, 1)) *
                  100
                ).toFixed(1)
              : 0}
            %
          </div>
          <div className="text-sm text-gray-600">Avg Open Rate</div>
        </div>
        <div className="bg-white p-4 rounded-lg border">
          <div className="text-2xl font-bold">
            {campaigns.length > 0
              ? (
                  (campaigns.reduce((sum, c) => sum + c.replied_count, 0) /
                    campaigns.reduce((sum, c) => sum + c.sent_count, 1)) *
                  100
                ).toFixed(1)
              : 0}
            %
          </div>
          <div className="text-sm text-gray-600">Avg Reply Rate</div>
        </div>
      </div>

      {/* Campaigns List */}
      <div className="bg-white rounded-lg border overflow-hidden">
        <table className="w-full">
          <thead className="bg-gray-50 border-b">
            <tr>
              <th className="text-left px-4 py-3">Campaign Name</th>
              <th className="text-left px-4 py-3">Trade</th>
              <th className="text-left px-4 py-3">Status</th>
              <th className="text-left px-4 py-3">Recipients</th>
              <th className="text-left px-4 py-3">Open Rate</th>
              <th className="text-left px-4 py-3">Click Rate</th>
              <th className="text-left px-4 py-3">Reply Rate</th>
              <th className="text-left px-4 py-3">Actions</th>
            </tr>
          </thead>
          <tbody>
            {campaigns.map((campaign) => (
              <tr key={campaign.id} className="border-b hover:bg-gray-50">
                <td className="px-4 py-3 font-medium">{campaign.name}</td>
                <td className="px-4 py-3">{campaign.trade_name}</td>
                <td className="px-4 py-3">
                  <span className={`px-2 py-1 rounded text-xs font-medium ${
                    campaign.status === 'active' ? 'bg-green-100 text-green-800' :
                    campaign.status === 'paused' ? 'bg-yellow-100 text-yellow-800' :
                    campaign.status === 'completed' ? 'bg-blue-100 text-blue-800' :
                    'bg-gray-100 text-gray-800'
                  }`}>
                    {campaign.status}
                  </span>
                </td>
                <td className="px-4 py-3">{campaign.total_recipients}</td>
                <td className="px-4 py-3">
                  {campaign.sent_count > 0
                    ? ((campaign.opened_count / campaign.sent_count) * 100).toFixed(1)
                    : 0}%
                </td>
                <td className="px-4 py-3">
                  {campaign.sent_count > 0
                    ? ((campaign.clicked_count / campaign.sent_count) * 100).toFixed(1)
                    : 0}%
                </td>
                <td className="px-4 py-3">
                  {campaign.sent_count > 0
                    ? ((campaign.replied_count / campaign.sent_count) * 100).toFixed(1)
                    : 0}%
                </td>
                <td className="px-4 py-3">
                  <button
                    onClick={() => {
                      setSelectedCampaign(campaign);
                      loadTemplatesForTrade(campaign.trade_code);
                    }}
                    className="text-blue-600 hover:underline"
                  >
                    View
                  </button>
                </td>
              </tr>
            ))}
          </tbody>
        </table>
      </div>

      {/* New Campaign Modal */}
      {showNewCampaignModal && (
        <div className="fixed inset-0 bg-black bg-opacity-50 flex items-center justify-center">
          <div className="bg-white rounded-lg p-8 max-w-md w-full">
            <h2 className="text-2xl font-bold mb-4">New Cold Email Campaign</h2>

            <div className="mb-4">
              <label className="block text-sm font-medium mb-2">Campaign Name</label>
              <input
                type="text"
                value={newCampaign.name}
                onChange={(e) => setNewCampaign({ ...newCampaign, name: e.target.value })}
                placeholder="e.g., Q1 Accountant Outreach"
                className="w-full px-3 py-2 border rounded-lg"
              />
            </div>

            <div className="mb-4">
              <label className="block text-sm font-medium mb-2">Select Trade</label>
              <input
                type="text"
                value={newCampaign.trade_code}
                onChange={(e) => {
                  const code = e.target.value;
                  setNewCampaign({
                    ...newCampaign,
                    trade_code: code,
                    trade_name: code.split('_').map(w => w.charAt(0).toUpperCase() + w.slice(1)).join(' ')
                  });
                }}
                placeholder="e.g., accountant"
                className="w-full px-3 py-2 border rounded-lg"
              />
              <p className="text-xs text-gray-500 mt-1">1,339 trades available</p>
            </div>

            <div className="flex gap-2">
              <button
                onClick={() => setShowNewCampaignModal(false)}
                className="flex-1 px-4 py-2 border rounded-lg hover:bg-gray-50"
              >
                Cancel
              </button>
              <button
                onClick={createCampaign}
                className="flex-1 px-4 py-2 bg-blue-600 text-white rounded-lg hover:bg-blue-700"
              >
                Create Campaign
              </button>
            </div>
          </div>
        </div>
      )}
    </div>
  );
}

export default function ColdEmailPage() {
  return <AppShell><ColdEmailPageContent /></AppShell>;
}
