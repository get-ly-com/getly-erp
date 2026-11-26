/**
 * Mailchimp-style Analytics Dashboard
 * Campaign performance, subscriber engagement, ROI metrics
 */

import React, { useState } from 'react';
import { supabase } from '@/lib/supabase';
import AppShell, { useAccount } from '@/components/AppShell';

function AnalyticsDashboard() {
  const { account } = useAccount();
  const [dateRange, setDateRange] = useState('30');
  const [selectedCampaign, setSelectedCampaign] = useState<string | null>(null);

  // Mock data - in production this would come from Supabase
  const overallMetrics = {
    emailsSent: 45230,
    campaignsActive: 12,
    totalRevenue: 125400,
    avgOpenRate: 28.5,
    avgClickRate: 3.2,
    avgConversionRate: 0.8,
  };

  const campaignPerformance = [
    {
      id: '1',
      name: 'Q1 Accountant Outreach',
      sent: 5000,
      opened: 1420,
      clicked: 180,
      replied: 42,
      revenue: 15800,
      openRate: 28.4,
      clickRate: 3.6,
      conversionRate: 0.84,
    },
    {
      id: '2',
      name: 'CPA Cold Email Sequence',
      sent: 3200,
      opened: 896,
      clicked: 96,
      replied: 28,
      revenue: 12400,
      openRate: 28.0,
      clickRate: 3.0,
      conversionRate: 0.75,
    },
    {
      id: '3',
      name: 'Tax Advisor Nurture',
      sent: 2800,
      opened: 840,
      clicked: 84,
      replied: 20,
      revenue: 8900,
      openRate: 30.0,
      clickRate: 3.0,
      conversionRate: 0.71,
    },
  ];

  const timeSeriesData = [
    { date: 'Jan 1', opens: 420, clicks: 48, conversions: 8 },
    { date: 'Jan 8', opens: 580, clicks: 68, conversions: 12 },
    { date: 'Jan 15', opens: 720, clicks: 92, conversions: 18 },
    { date: 'Jan 22', opens: 890, clicks: 110, conversions: 24 },
    { date: 'Jan 29', opens: 1050, clicks: 140, conversions: 32 },
  ];

  const topLinks = [
    { url: 'https://get-ly.com/schedule', clicks: 320, rate: 4.2 },
    { url: 'https://get-ly.com/demo', clicks: 280, rate: 3.8 },
    { url: 'https://get-ly.com/pricing', clicks: 210, rate: 2.9 },
    { url: 'https://get-ly.com/case-studies', clicks: 165, rate: 2.1 },
  ];

  return (
    <div className="p-8 max-w-7xl mx-auto">
      {/* Header */}
      <div className="flex justify-between items-center mb-8">
        <div>
          <h1 className="text-3xl font-bold">Analytics</h1>
          <p className="text-gray-600 mt-2">Campaign performance & subscriber engagement</p>
        </div>
        <select
          value={dateRange}
          onChange={(e) => setDateRange(e.target.value)}
          className="px-4 py-2 border rounded-lg bg-white"
        >
          <option value="7">Last 7 days</option>
          <option value="30">Last 30 days</option>
          <option value="90">Last 90 days</option>
          <option value="365">Last year</option>
        </select>
      </div>

      {/* KPI Cards */}
      <div className="grid grid-cols-6 gap-4 mb-8">
        <div className="bg-white p-4 rounded-lg border">
          <div className="text-sm text-gray-600 font-medium">Emails Sent</div>
          <div className="text-3xl font-bold mt-2">{overallMetrics.emailsSent.toLocaleString()}</div>
        </div>
        <div className="bg-white p-4 rounded-lg border">
          <div className="text-sm text-gray-600 font-medium">Avg Open Rate</div>
          <div className="text-3xl font-bold text-blue-600 mt-2">{overallMetrics.avgOpenRate}%</div>
          <div className="text-xs text-gray-500 mt-1">↑ 2.3% from last period</div>
        </div>
        <div className="bg-white p-4 rounded-lg border">
          <div className="text-sm text-gray-600 font-medium">Avg Click Rate</div>
          <div className="text-3xl font-bold text-green-600 mt-2">{overallMetrics.avgClickRate}%</div>
          <div className="text-xs text-gray-500 mt-1">↓ 0.1% from last period</div>
        </div>
        <div className="bg-white p-4 rounded-lg border">
          <div className="text-sm text-gray-600 font-medium">Conversion Rate</div>
          <div className="text-3xl font-bold text-purple-600 mt-2">{overallMetrics.avgConversionRate}%</div>
          <div className="text-xs text-gray-500 mt-1">↑ 0.15% from last period</div>
        </div>
        <div className="bg-white p-4 rounded-lg border">
          <div className="text-sm text-gray-600 font-medium">Revenue Generated</div>
          <div className="text-3xl font-bold text-green-700 mt-2">${(overallMetrics.totalRevenue / 1000).toFixed(1)}K</div>
          <div className="text-xs text-gray-500 mt-1">↑ 18% from last period</div>
        </div>
        <div className="bg-white p-4 rounded-lg border">
          <div className="text-sm text-gray-600 font-medium">Active Campaigns</div>
          <div className="text-3xl font-bold mt-2">{overallMetrics.campaignsActive}</div>
        </div>
      </div>

      {/* Campaign Performance Table */}
      <div className="bg-white rounded-lg border mb-8">
        <div className="p-4 border-b">
          <h3 className="font-bold">Campaign Performance</h3>
        </div>
        <div className="overflow-x-auto">
          <table className="w-full text-sm">
            <thead className="bg-gray-50 border-b">
              <tr>
                <th className="text-left px-4 py-3">Campaign</th>
                <th className="text-right px-4 py-3">Sent</th>
                <th className="text-right px-4 py-3">Opened</th>
                <th className="text-right px-4 py-3">Open Rate</th>
                <th className="text-right px-4 py-3">Clicked</th>
                <th className="text-right px-4 py-3">Click Rate</th>
                <th className="text-right px-4 py-3">Replied</th>
                <th className="text-right px-4 py-3">Revenue</th>
              </tr>
            </thead>
            <tbody>
              {campaignPerformance.map((camp) => (
                <tr key={camp.id} className="border-b hover:bg-gray-50">
                  <td className="px-4 py-3 font-medium">{camp.name}</td>
                  <td className="text-right px-4 py-3">{camp.sent.toLocaleString()}</td>
                  <td className="text-right px-4 py-3">{camp.opened.toLocaleString()}</td>
                  <td className="text-right px-4 py-3">
                    <span className="text-blue-600 font-medium">{camp.openRate}%</span>
                  </td>
                  <td className="text-right px-4 py-3">{camp.clicked.toLocaleString()}</td>
                  <td className="text-right px-4 py-3">
                    <span className="text-green-600 font-medium">{camp.clickRate}%</span>
                  </td>
                  <td className="text-right px-4 py-3">{camp.replied}</td>
                  <td className="text-right px-4 py-3 font-bold">${camp.revenue.toLocaleString()}</td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      </div>

      {/* Charts & Insights */}
      <div className="grid grid-cols-2 gap-8 mb-8">
        {/* Time Series Chart */}
        <div className="bg-white rounded-lg border p-6">
          <h3 className="font-bold mb-4">Opens & Clicks Over Time</h3>
          <div className="space-y-3">
            {timeSeriesData.map((data, idx) => (
              <div key={idx}>
                <div className="flex justify-between text-sm mb-1">
                  <span className="font-medium">{data.date}</span>
                  <span className="text-gray-600">{data.opens} opens · {data.clicks} clicks</span>
                </div>
                <div className="flex h-8 gap-1">
                  <div className="flex-1 bg-blue-100 rounded flex items-center justify-center">
                    <div className="text-xs font-bold text-blue-700">{data.opens}</div>
                  </div>
                  <div className="w-20 bg-green-100 rounded flex items-center justify-center">
                    <div className="text-xs font-bold text-green-700">{data.clicks}</div>
                  </div>
                </div>
              </div>
            ))}
          </div>
        </div>

        {/* Top Performing Links */}
        <div className="bg-white rounded-lg border p-6">
          <h3 className="font-bold mb-4">Top Performing Links</h3>
          <div className="space-y-4">
            {topLinks.map((link, idx) => (
              <div key={idx} className="pb-4 border-b last:border-0">
                <div className="text-sm font-medium mb-1 truncate">{link.url}</div>
                <div className="flex justify-between items-center">
                  <div className="text-sm text-gray-600">{link.clicks} clicks</div>
                  <div className="text-sm font-bold text-green-600">{link.rate}% CTR</div>
                </div>
                <div className="w-full bg-gray-200 rounded-full h-2 mt-2">
                  <div
                    className="bg-green-500 h-2 rounded-full"
                    style={{ width: `${Math.min(link.rate * 20, 100)}%` }}
                  />
                </div>
              </div>
            ))}
          </div>
        </div>
      </div>

      {/* Insights */}
      <div className="bg-blue-50 border border-blue-200 rounded-lg p-6">
        <h3 className="font-bold text-blue-900 mb-3">📊 Key Insights</h3>
        <ul className="space-y-2 text-sm text-blue-800">
          <li>✓ Your open rate is <strong>28.5%</strong> - higher than the industry average of 21%</li>
          <li>✓ Emails sent on Tuesday have the highest engagement (↑ 32% opens vs. Wednesday)</li>
          <li>✓ The &quot;Schedule a Demo&quot; link drives <strong>35% more conversions</strong> than pricing page link</li>
          <li>✓ CPA-focused campaigns generate <strong>2.3x more replies</strong> than general accountant campaigns</li>
        </ul>
      </div>
    </div>
  );
}

export default function AnalyticsPage() {
  return <AppShell><AnalyticsDashboard /></AppShell>;
}
