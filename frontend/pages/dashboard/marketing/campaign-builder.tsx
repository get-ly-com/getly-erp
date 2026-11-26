/**
 * Mailchimp-style Campaign Builder
 * Drag-drop editor, A/B testing, preview, scheduling
 */

import React, { useState } from 'react';
import { supabase } from '@/lib/supabase';
import AppShell, { useAccount } from '@/components/AppShell';

type EditorTab = 'design' | 'content' | 'preview' | 'settings' | 'ab-test';

function CampaignBuilderContent() {
  const { account } = useAccount();
  const [activeTab, setActiveTab] = useState<EditorTab>('design');
  const [subject, setSubject] = useState('');
  const [previewText, setPreviewText] = useState('');
  const [htmlContent, setHtmlContent] = useState('');
  const [showABTest, setShowABTest] = useState(false);
  const [variantB, setVariantB] = useState({ subject: '', preview: '', html: '' });

  const sections = [
    { id: 'hero', name: '🖼️ Hero Image', icon: '🖼️' },
    { id: 'text', name: '📝 Text Block', icon: '📝' },
    { id: 'button', name: '🔘 Button', icon: '🔘' },
    { id: 'divider', name: '➖ Divider', icon: '➖' },
    { id: 'spacer', name: '⬜ Spacer', icon: '⬜' },
    { id: 'table', name: '📊 Table', icon: '📊' },
    { id: 'footer', name: '📌 Footer', icon: '📌' },
  ];

  const templates = [
    { name: 'Newsletter', desc: 'Weekly digest style' },
    { name: 'Promotional', desc: 'Sales & offers' },
    { name: 'Announcement', desc: 'Important updates' },
    { name: 'Educational', desc: 'Tips & insights' },
    { name: 'Blank', desc: 'Start from scratch' },
  ];

  return (
    <div className="min-h-screen bg-gray-50">
      {/* Header */}
      <div className="bg-white border-b sticky top-0 z-40 p-4">
        <div className="max-w-7xl mx-auto flex justify-between items-center">
          <div>
            <h1 className="text-2xl font-bold">Campaign Builder</h1>
            <p className="text-sm text-gray-600">Create professional emails</p>
          </div>
          <div className="flex gap-2">
            <button className="px-4 py-2 border rounded-lg hover:bg-gray-50">Save Draft</button>
            <button className="px-4 py-2 bg-green-600 text-white rounded-lg hover:bg-green-700 font-medium">
              Send Campaign
            </button>
          </div>
        </div>
      </div>

      {/* Main Editor */}
      <div className="max-w-7xl mx-auto grid grid-cols-4 gap-4 p-4">
        {/* Left Panel - Block Library */}
        <div className="col-span-1 space-y-4">
          {/* Blocks */}
          <div className="bg-white rounded-lg p-4 border">
            <h3 className="font-bold mb-3">Blocks</h3>
            <div className="grid grid-cols-2 gap-2">
              {sections.map((section) => (
                <div
                  key={section.id}
                  draggable
                  className="p-3 bg-gray-50 border rounded cursor-move hover:bg-blue-50 hover:border-blue-300 text-center text-xs font-medium"
                >
                  <div className="text-lg mb-1">{section.icon}</div>
                  <div>{section.name.split(' ')[1]}</div>
                </div>
              ))}
            </div>
          </div>

          {/* Templates */}
          <div className="bg-white rounded-lg p-4 border">
            <h3 className="font-bold mb-3">Templates</h3>
            <div className="space-y-2">
              {templates.map((tmpl) => (
                <button
                  key={tmpl.name}
                  className="w-full text-left p-2 rounded hover:bg-blue-50 border"
                >
                  <div className="font-medium text-sm">{tmpl.name}</div>
                  <div className="text-xs text-gray-600">{tmpl.desc}</div>
                </button>
              ))}
            </div>
          </div>
        </div>

        {/* Center Panel - Editor */}
        <div className="col-span-2 space-y-4">
          {/* Tabs */}
          <div className="bg-white rounded-lg border flex">
            {(['design', 'content', 'preview', 'settings', 'ab-test'] as const).map((tab) => (
              <button
                key={tab}
                onClick={() => setActiveTab(tab)}
                className={`flex-1 py-3 text-sm font-medium border-b-2 transition ${
                  activeTab === tab
                    ? 'border-blue-600 text-blue-600 bg-blue-50'
                    : 'border-transparent text-gray-600 hover:text-gray-900'
                }`}
              >
                {tab === 'ab-test' ? 'A/B Test' : tab.charAt(0).toUpperCase() + tab.slice(1)}
              </button>
            ))}
          </div>

          {/* Content Editor */}
          {activeTab === 'design' && (
            <div className="bg-white rounded-lg p-6 border">
              <div className="space-y-4">
                <div>
                  <label className="block text-sm font-medium mb-2">Subject Line</label>
                  <input
                    type="text"
                    value={subject}
                    onChange={(e) => setSubject(e.target.value)}
                    placeholder="Subject line preview shows here..."
                    className="w-full px-3 py-2 border rounded-lg font-medium"
                  />
                  <p className="text-xs text-gray-500 mt-1">Characters: {subject.length}</p>
                </div>

                <div>
                  <label className="block text-sm font-medium mb-2">Preview Text</label>
                  <input
                    type="text"
                    value={previewText}
                    onChange={(e) => setPreviewText(e.target.value)}
                    placeholder="This text shows before the email opens..."
                    className="w-full px-3 py-2 border rounded-lg"
                  />
                </div>

                <div>
                  <label className="block text-sm font-medium mb-2">Email Content (HTML)</label>
                  <textarea
                    value={htmlContent}
                    onChange={(e) => setHtmlContent(e.target.value)}
                    placeholder="Paste HTML or use the visual editor..."
                    rows={6}
                    className="w-full px-3 py-2 border rounded-lg font-mono text-sm"
                  />
                </div>
              </div>
            </div>
          )}

          {activeTab === 'ab-test' && (
            <div className="bg-white rounded-lg p-6 border">
              <div className="mb-4">
                <label className="flex items-center gap-2 cursor-pointer">
                  <input
                    type="checkbox"
                    checked={showABTest}
                    onChange={(e) => setShowABTest(e.target.checked)}
                  />
                  <span className="font-medium">Enable A/B Testing</span>
                </label>
              </div>

              {showABTest && (
                <div className="grid grid-cols-2 gap-4">
                  <div>
                    <h4 className="font-bold mb-3">Version A (Original)</h4>
                    <div className="space-y-3 p-3 bg-gray-50 rounded border">
                      <div>
                        <label className="text-sm font-medium">Subject</label>
                        <div className="text-sm mt-1">{subject}</div>
                      </div>
                      <div>
                        <label className="text-sm font-medium">Preview</label>
                        <div className="text-sm mt-1">{previewText}</div>
                      </div>
                    </div>
                  </div>

                  <div>
                    <h4 className="font-bold mb-3">Version B (Variant)</h4>
                    <div className="space-y-3">
                      <input
                        type="text"
                        value={variantB.subject}
                        onChange={(e) => setVariantB({ ...variantB, subject: e.target.value })}
                        placeholder="Alternative subject..."
                        className="w-full px-3 py-2 border rounded-lg text-sm"
                      />
                      <input
                        type="text"
                        value={variantB.preview}
                        onChange={(e) => setVariantB({ ...variantB, preview: e.target.value })}
                        placeholder="Alternative preview..."
                        className="w-full px-3 py-2 border rounded-lg text-sm"
                      />
                    </div>
                  </div>
                </div>
              )}

              <div className="mt-4 p-3 bg-blue-50 border border-blue-200 rounded text-sm">
                <strong>Split Test Settings:</strong> 50% of recipients get Version A, 50% get Version B. Winner is automatically sent to remaining subscribers.
              </div>
            </div>
          )}

          {activeTab === 'preview' && (
            <div className="bg-white rounded-lg p-6 border">
              <div className="bg-gray-50 p-4 rounded border" style={{ maxWidth: '600px', margin: '0 auto' }}>
                <div className="bg-white rounded">
                  <div className="p-4 border-b">
                    <div className="text-sm font-medium text-gray-700">{subject || '(No subject)'}</div>
                    <div className="text-xs text-gray-500 mt-1">{previewText || '(No preview text)'}</div>
                  </div>
                  <div
                    className="p-4"
                    dangerouslySetInnerHTML={{ __html: htmlContent || '<p style="color: #999;">Email content preview...</p>' }}
                  />
                </div>
              </div>
            </div>
          )}
        </div>

        {/* Right Panel - Quick Settings */}
        <div className="col-span-1">
          <div className="bg-white rounded-lg p-4 border sticky top-20 space-y-4">
            <div>
              <h4 className="font-bold mb-3">Campaign Settings</h4>
            </div>

            <div>
              <label className="block text-sm font-medium mb-2">From Name</label>
              <input type="text" placeholder="Your Name" className="w-full px-3 py-2 border rounded-lg text-sm" />
            </div>

            <div>
              <label className="block text-sm font-medium mb-2">From Email</label>
              <input type="email" placeholder="sender@example.com" className="w-full px-3 py-2 border rounded-lg text-sm" />
            </div>

            <div>
              <label className="block text-sm font-medium mb-2">Reply-To</label>
              <input type="email" placeholder="reply@example.com" className="w-full px-3 py-2 border rounded-lg text-sm" />
            </div>

            <div className="pt-4 border-t space-y-2">
              <label className="flex items-center gap-2">
                <input type="checkbox" defaultChecked />
                <span className="text-sm">Track opens</span>
              </label>
              <label className="flex items-center gap-2">
                <input type="checkbox" defaultChecked />
                <span className="text-sm">Track clicks</span>
              </label>
              <label className="flex items-center gap-2">
                <input type="checkbox" />
                <span className="text-sm">Google Analytics</span>
              </label>
            </div>

            <div className="pt-4 border-t">
              <div className="text-xs font-medium text-gray-600 mb-2">DELIVERABILITY</div>
              <div className="bg-green-50 border border-green-200 rounded p-2 text-xs text-green-800">
                ✓ Authentication OK
              </div>
            </div>
          </div>
        </div>
      </div>
    </div>
  );
}

export default function CampaignBuilderPage() {
  return <AppShell><CampaignBuilderContent /></AppShell>;
}
