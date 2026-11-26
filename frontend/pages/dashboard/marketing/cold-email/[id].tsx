/**
 * Cold Email Campaign Detail & Editor
 * Edit sequences, templates, recipients, and monitor performance
 */

import React, { useEffect, useState } from 'react';
import { supabase } from '@/lib/supabase';
import { useRouter } from 'next/router';
import AppShell, { useAccount } from '@/components/AppShell';
import EmailTemplateSelector from '@/components/EmailTemplateSelector';
import { EmailTemplate } from '@/lib/email-templates';

interface Step {
  id: string;
  step_number: number;
  delay_days: number;
  subject_line: string;
  preview_text: string;
  body: string;
  cta_text: string;
  sent_count: number;
  open_count: number;
  click_count: number;
}

function ColdEmailDetailContent() {
  const router = useRouter();
  const { id } = router.query;
  const { account } = useAccount();
  const [campaign, setCampaign] = useState<any>(null);
  const [steps, setSteps] = useState<Step[]>([]);
  const [loading, setLoading] = useState(true);
  const [editing, setEditing] = useState<string | null>(null);
  const [editValues, setEditValues] = useState<Partial<Step>>({});
  const [showTemplateSelector, setShowTemplateSelector] = useState<number | null>(null);

  useEffect(() => {
    if (id && account?.tenant) {
      loadCampaign();
    }
  }, [id, account?.tenant]);

  async function loadCampaign() {
    setLoading(true);
    try {
      // Load campaign
      const { data: campaignData, error: campaignError } = await supabase
        .from('marketing.cold_email_campaigns')
        .select('*')
        .eq('id', id)
        .eq('tenant_id', account?.tenant)
        .single();

      if (campaignError) throw campaignError;
      setCampaign(campaignData);

      // Load sequences and steps
      const { data: seqData, error: seqError } = await supabase
        .from('marketing.cold_email_sequences')
        .select(`
          id,
          cold_email_steps (
            id,
            step_number,
            delay_days,
            subject_line,
            preview_text,
            body,
            cta_text
          )
        `)
        .eq('campaign_id', id);

      if (seqError) throw seqError;

      // Flatten steps
      const allSteps = seqData
        .flatMap((seq: any) => seq.cold_email_steps)
        .sort((a, b) => a.step_number - b.step_number);

      setSteps(allSteps || []);
    } catch (err) {
      console.error('Error loading campaign:', err);
    } finally {
      setLoading(false);
    }
  }

  async function updateStep(stepId: string, updates: Partial<Step>) {
    try {
      const { error } = await supabase
        .from('marketing.cold_email_steps')
        .update(updates)
        .eq('id', stepId);

      if (error) throw error;
      setEditing(null);
      loadCampaign();
    } catch (err) {
      console.error('Error updating step:', err);
      alert('Failed to update step');
    }
  }

  async function launchCampaign() {
    if (!confirm('Are you sure you want to launch this campaign? This cannot be undone.')) {
      return;
    }

    try {
      const { error } = await supabase
        .from('marketing.cold_email_campaigns')
        .update({ status: 'active' })
        .eq('id', id);

      if (error) throw error;
      setCampaign({ ...campaign, status: 'active' });
    } catch (err) {
      console.error('Error launching campaign:', err);
      alert('Failed to launch campaign');
    }
  }

  async function applyTemplate(template: EmailTemplate, stepId: string) {
    try {
      const { error } = await supabase
        .from('marketing.cold_email_steps')
        .update({
          subject_line: template.html.includes('{') ? template.html : template.name,
          body: template.html,
        })
        .eq('id', stepId);

      if (error) throw error;
      setShowTemplateSelector(null);
      loadCampaign();
    } catch (err) {
      console.error('Error applying template:', err);
      alert('Failed to apply template');
    }
  }

  if (loading) return <div className="p-8">Loading...</div>;
  if (!campaign) return <div className="p-8">Campaign not found</div>;

  const stepNames = [
    '📧 Opening Email',
    '📧 Follow-up 1 (Education)',
    '📧 Follow-up 2 (Social Proof)',
    '📧 Follow-up 3 (Urgency)',
    '📧 Follow-up 4 (Soft Re-engagement)',
  ];

  return (
    <div className="p-8 max-w-4xl mx-auto">
      {/* Header */}
      <div className="flex justify-between items-start mb-8">
        <div>
          <button onClick={() => router.back()} className="text-blue-600 hover:underline mb-2">
            ← Back
          </button>
          <h1 className="text-3xl font-bold">{campaign.name}</h1>
          <p className="text-gray-600 mt-2">{campaign.trade_name}</p>
          <span className={`inline-block mt-2 px-2 py-1 rounded text-xs font-medium ${
            campaign.status === 'active' ? 'bg-green-100 text-green-800' :
            campaign.status === 'draft' ? 'bg-gray-100 text-gray-800' :
            'bg-blue-100 text-blue-800'
          }`}>
            {campaign.status.toUpperCase()}
          </span>
        </div>
        {campaign.status === 'draft' && (
          <button
            onClick={launchCampaign}
            className="px-4 py-2 bg-green-600 text-white rounded-lg hover:bg-green-700"
          >
            🚀 Launch Campaign
          </button>
        )}
      </div>

      {/* Stats */}
      <div className="grid grid-cols-5 gap-3 mb-8">
        <div className="bg-white p-3 rounded-lg border text-center">
          <div className="text-2xl font-bold">{campaign.total_recipients}</div>
          <div className="text-xs text-gray-600">Recipients</div>
        </div>
        <div className="bg-white p-3 rounded-lg border text-center">
          <div className="text-2xl font-bold">{campaign.sent_count}</div>
          <div className="text-xs text-gray-600">Sent</div>
        </div>
        <div className="bg-white p-3 rounded-lg border text-center">
          <div className="text-2xl font-bold">
            {campaign.sent_count > 0 ? ((campaign.opened_count / campaign.sent_count) * 100).toFixed(1) : 0}%
          </div>
          <div className="text-xs text-gray-600">Open Rate</div>
        </div>
        <div className="bg-white p-3 rounded-lg border text-center">
          <div className="text-2xl font-bold">
            {campaign.sent_count > 0 ? ((campaign.clicked_count / campaign.sent_count) * 100).toFixed(1) : 0}%
          </div>
          <div className="text-xs text-gray-600">Click Rate</div>
        </div>
        <div className="bg-white p-3 rounded-lg border text-center">
          <div className="text-2xl font-bold">
            {campaign.sent_count > 0 ? ((campaign.replied_count / campaign.sent_count) * 100).toFixed(1) : 0}%
          </div>
          <div className="text-xs text-gray-600">Reply Rate</div>
        </div>
      </div>

      {/* Email Sequence */}
      <div className="bg-white rounded-lg border p-8">
        <h2 className="text-xl font-bold mb-6">Email Sequence (5 Steps)</h2>

        <div className="space-y-6">
          {steps.map((step, idx) => (
            <div key={step.id} className="border rounded-lg p-4 hover:bg-gray-50">
              <div className="flex justify-between items-start mb-3">
                <div>
                  <h3 className="font-bold">{stepNames[step.step_number - 1]}</h3>
                  <p className="text-sm text-gray-600">
                    Sent {step.step_number === 1 ? 'immediately' : `${step.delay_days} days after previous email`}
                  </p>
                </div>
                {editing === step.id ? (
                  <button
                    onClick={() => setEditing(null)}
                    className="text-gray-600 hover:text-gray-900"
                  >
                    ✕
                  </button>
                ) : (
                  <div className="flex gap-2">
                    <button
                      onClick={() => setShowTemplateSelector(step.step_number)}
                      className="text-blue-600 hover:underline text-sm"
                    >
                      Use Template
                    </button>
                    <button
                      onClick={() => {
                        setEditing(step.id);
                        setEditValues(step);
                      }}
                      className="text-blue-600 hover:underline text-sm"
                    >
                      Edit
                    </button>
                  </div>
                )}
              </div>

              {editing === step.id ? (
                <div className="space-y-3">
                  <div>
                    <label className="block text-sm font-medium mb-1">Subject Line</label>
                    <input
                      type="text"
                      value={editValues.subject_line || ''}
                      onChange={(e) => setEditValues({ ...editValues, subject_line: e.target.value })}
                      className="w-full px-3 py-2 border rounded-lg text-sm"
                    />
                  </div>
                  <div>
                    <label className="block text-sm font-medium mb-1">Preview Text</label>
                    <input
                      type="text"
                      value={editValues.preview_text || ''}
                      onChange={(e) => setEditValues({ ...editValues, preview_text: e.target.value })}
                      className="w-full px-3 py-2 border rounded-lg text-sm"
                    />
                  </div>
                  <div>
                    <label className="block text-sm font-medium mb-1">Body</label>
                    <textarea
                      value={editValues.body || ''}
                      onChange={(e) => setEditValues({ ...editValues, body: e.target.value })}
                      rows={5}
                      className="w-full px-3 py-2 border rounded-lg text-sm font-mono"
                    />
                  </div>
                  <div>
                    <label className="block text-sm font-medium mb-1">CTA Text</label>
                    <input
                      type="text"
                      value={editValues.cta_text || ''}
                      onChange={(e) => setEditValues({ ...editValues, cta_text: e.target.value })}
                      className="w-full px-3 py-2 border rounded-lg text-sm"
                    />
                  </div>
                  <button
                    onClick={() => updateStep(step.id, editValues)}
                    className="px-3 py-1 bg-blue-600 text-white text-sm rounded hover:bg-blue-700"
                  >
                    Save Changes
                  </button>
                </div>
              ) : (
                <div className="bg-gray-50 p-3 rounded text-sm">
                  <div className="font-medium mb-1">Subject: {step.subject_line}</div>
                  <div className="text-gray-600 text-xs mb-2">Preview: {step.preview_text}</div>
                  <div className="whitespace-pre-wrap font-mono text-xs">{step.body}</div>
                  <div className="mt-2 text-blue-600">→ {step.cta_text}</div>
                </div>
              )}

              {/* Performance */}
              {campaign.status === 'active' && (
                <div className="flex gap-4 mt-3 text-xs text-gray-600">
                  <div>Sent: {step.sent_count}</div>
                  <div>Opened: {step.open_count}</div>
                  <div>Clicked: {step.click_count}</div>
                </div>
              )}
            </div>
          ))}
        </div>
      </div>

      {/* Template Selector Modal */}
      {showTemplateSelector && (
        <EmailTemplateSelector
          stepNumber={showTemplateSelector}
          onSelectTemplate={(template) => {
            const step = steps.find(s => s.step_number === showTemplateSelector);
            if (step) {
              applyTemplate(template, step.id);
            }
          }}
          onClose={() => setShowTemplateSelector(null)}
        />
      )}
    </div>
  );
}

export default function ColdEmailCampaignDetailPage() {
  return <AppShell><ColdEmailDetailContent /></AppShell>;
}
