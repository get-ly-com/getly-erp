/**
 * Audiences Manager - Mailchimp-style
 * Manage email lists, subscribers, segments, and automations
 */

import React, { useEffect, useState } from 'react';
import { supabase } from '@/lib/supabase';
import { useRouter } from 'next/router';
import AppShell, { useAccount } from '@/components/AppShell';

interface Audience {
  id: string;
  name: string;
  description: string;
  default_from_email: string;
  stats: {
    subscribed: number;
    unsubscribed: number;
    cleaned: number;
    pending: number;
  };
  created_at: string;
}

function AudiencesPageContent() {
  const router = useRouter();
  const { account } = useAccount();
  const [audiences, setAudiences] = useState<Audience[]>([]);
  const [loading, setLoading] = useState(true);
  const [showNewAudience, setShowNewAudience] = useState(false);
  const [newAudience, setNewAudience] = useState({
    name: '',
    description: '',
    default_from_name: '',
    default_from_email: '',
    reply_to_email: '',
  });

  useEffect(() => {
    if (account?.tenant) {
      loadAudiences();
    }
  }, [account?.tenant]);

  async function loadAudiences() {
    setLoading(true);
    try {
      const { data, error } = await supabase
        .from('marketing.audiences')
        .select('*')
        .eq('tenant_id', account?.tenant)
        .order('created_at', { ascending: false });

      if (error) throw error;
      setAudiences(data || []);
    } catch (err) {
      console.error('Error loading audiences:', err);
    } finally {
      setLoading(false);
    }
  }

  async function createAudience() {
    if (!newAudience.name || !newAudience.default_from_email) {
      alert('Please fill in required fields');
      return;
    }

    try {
      const { error } = await supabase
        .from('marketing.audiences')
        .insert([
          {
            tenant_id: account?.tenant,
            ...newAudience,
            stats: {
              subscribed: 0,
              unsubscribed: 0,
              cleaned: 0,
              pending: 0,
            },
          },
        ]);

      if (error) throw error;
      setShowNewAudience(false);
      setNewAudience({
        name: '',
        description: '',
        default_from_name: '',
        default_from_email: '',
        reply_to_email: '',
      });
      loadAudiences();
    } catch (err) {
      console.error('Error creating audience:', err);
      alert('Failed to create audience');
    }
  }

  if (loading) {
    return <div className="p-8 text-center">Loading audiences...</div>;
  }

  return (
    <div className="p-8 max-w-7xl mx-auto">
      {/* Header */}
      <div className="flex justify-between items-center mb-8">
        <div>
          <h1 className="text-3xl font-bold">Audiences</h1>
          <p className="text-gray-600 mt-2">Manage your email lists and subscribers</p>
        </div>
        <button
          onClick={() => setShowNewAudience(true)}
          className="px-4 py-2 bg-blue-600 text-white rounded-lg hover:bg-blue-700 font-medium"
        >
          + Create Audience
        </button>
      </div>

      {/* Stats Summary */}
      <div className="grid grid-cols-4 gap-4 mb-8">
        <div className="bg-white p-4 rounded-lg border">
          <div className="text-3xl font-bold text-green-600">
            {audiences.reduce((sum, a) => sum + a.stats.subscribed, 0).toLocaleString()}
          </div>
          <div className="text-sm text-gray-600 mt-1">Total Subscribed</div>
        </div>
        <div className="bg-white p-4 rounded-lg border">
          <div className="text-3xl font-bold">{audiences.length}</div>
          <div className="text-sm text-gray-600 mt-1">Total Audiences</div>
        </div>
        <div className="bg-white p-4 rounded-lg border">
          <div className="text-3xl font-bold">
            {audiences.reduce((sum, a) => sum + a.stats.pending, 0)}
          </div>
          <div className="text-sm text-gray-600 mt-1">Pending Confirmations</div>
        </div>
        <div className="bg-white p-4 rounded-lg border">
          <div className="text-3xl font-bold text-red-600">
            {audiences.reduce((sum, a) => sum + a.stats.cleaned, 0)}
          </div>
          <div className="text-sm text-gray-600 mt-1">Cleaned Addresses</div>
        </div>
      </div>

      {/* Audiences List */}
      <div className="grid grid-cols-1 gap-4">
        {audiences.map((audience) => (
          <div
            key={audience.id}
            onClick={() => router.push(`/dashboard/marketing/audiences/${audience.id}`)}
            className="bg-white p-6 rounded-lg border hover:border-blue-500 hover:shadow-lg transition cursor-pointer"
          >
            <div className="flex justify-between items-start mb-4">
              <div>
                <h3 className="text-lg font-bold">{audience.name}</h3>
                <p className="text-sm text-gray-600 mt-1">{audience.description}</p>
                <p className="text-xs text-gray-500 mt-2">From: {audience.default_from_email}</p>
              </div>
              <span className="text-xs bg-gray-100 px-3 py-1 rounded-full">
                {audience.stats.subscribed + audience.stats.pending} contacts
              </span>
            </div>

            <div className="grid grid-cols-4 gap-4">
              <div className="text-center">
                <div className="text-2xl font-bold text-green-600">{audience.stats.subscribed}</div>
                <div className="text-xs text-gray-600">Subscribed</div>
              </div>
              <div className="text-center">
                <div className="text-2xl font-bold">{audience.stats.pending}</div>
                <div className="text-xs text-gray-600">Pending</div>
              </div>
              <div className="text-center">
                <div className="text-2xl font-bold text-yellow-600">{audience.stats.unsubscribed}</div>
                <div className="text-xs text-gray-600">Unsubscribed</div>
              </div>
              <div className="text-center">
                <div className="text-2xl font-bold text-red-600">{audience.stats.cleaned}</div>
                <div className="text-xs text-gray-600">Cleaned</div>
              </div>
            </div>

            <div className="flex gap-2 mt-4">
              <button className="text-sm text-blue-600 hover:underline">Manage Contacts</button>
              <span className="text-gray-300">•</span>
              <button className="text-sm text-blue-600 hover:underline">Create Campaign</button>
              <span className="text-gray-300">•</span>
              <button className="text-sm text-blue-600 hover:underline">Automations</button>
            </div>
          </div>
        ))}
      </div>

      {/* New Audience Modal */}
      {showNewAudience && (
        <div className="fixed inset-0 bg-black bg-opacity-50 flex items-center justify-center z-50">
          <div className="bg-white rounded-lg p-8 max-w-md w-full">
            <h2 className="text-2xl font-bold mb-6">Create New Audience</h2>

            <div className="space-y-4">
              <div>
                <label className="block text-sm font-medium mb-2">Audience Name *</label>
                <input
                  type="text"
                  value={newAudience.name}
                  onChange={(e) => setNewAudience({ ...newAudience, name: e.target.value })}
                  placeholder="e.g., Accountants Q1 2026"
                  className="w-full px-3 py-2 border rounded-lg"
                />
              </div>

              <div>
                <label className="block text-sm font-medium mb-2">Description</label>
                <textarea
                  value={newAudience.description}
                  onChange={(e) => setNewAudience({ ...newAudience, description: e.target.value })}
                  placeholder="What is this audience for?"
                  rows={3}
                  className="w-full px-3 py-2 border rounded-lg"
                />
              </div>

              <div>
                <label className="block text-sm font-medium mb-2">Default From Name</label>
                <input
                  type="text"
                  value={newAudience.default_from_name}
                  onChange={(e) => setNewAudience({ ...newAudience, default_from_name: e.target.value })}
                  placeholder="Your Name"
                  className="w-full px-3 py-2 border rounded-lg"
                />
              </div>

              <div>
                <label className="block text-sm font-medium mb-2">From Email Address *</label>
                <input
                  type="email"
                  value={newAudience.default_from_email}
                  onChange={(e) => setNewAudience({ ...newAudience, default_from_email: e.target.value })}
                  placeholder="campaigns@yourcompany.com"
                  className="w-full px-3 py-2 border rounded-lg"
                />
              </div>

              <div>
                <label className="block text-sm font-medium mb-2">Reply-To Email</label>
                <input
                  type="email"
                  value={newAudience.reply_to_email}
                  onChange={(e) => setNewAudience({ ...newAudience, reply_to_email: e.target.value })}
                  placeholder="support@yourcompany.com"
                  className="w-full px-3 py-2 border rounded-lg"
                />
              </div>
            </div>

            <div className="flex gap-2 mt-6">
              <button
                onClick={() => setShowNewAudience(false)}
                className="flex-1 px-4 py-2 border rounded-lg hover:bg-gray-50"
              >
                Cancel
              </button>
              <button
                onClick={createAudience}
                className="flex-1 px-4 py-2 bg-blue-600 text-white rounded-lg hover:bg-blue-700 font-medium"
              >
                Create
              </button>
            </div>
          </div>
        </div>
      )}
    </div>
  );
}

export default function AudiencesPage() {
  return <AppShell><AudiencesPageContent /></AppShell>;
}
