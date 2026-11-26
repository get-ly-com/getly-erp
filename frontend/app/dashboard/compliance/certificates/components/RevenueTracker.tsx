'use client';

import React from 'react';

interface RevenueData {
  bank_revenue?: number;
  insurance_revenue?: number;
  total_revenue?: number;
  active_certificates?: number;
  companies_with_active_certs?: number;
}

interface Props {
  revenueData: RevenueData | null;
}

export function RevenueTracker({ revenueData }: Props) {
  const bankRevenue = revenueData?.bank_revenue || 0;
  const insuranceRevenue = revenueData?.insurance_revenue || 0;
  const totalRevenue = revenueData?.total_revenue || 0;
  const totalPercentage = totalRevenue > 0 ? 100 : 0;
  const bankPercentage = totalRevenue > 0 ? (bankRevenue / totalRevenue) * 100 : 0;
  const insurancePercentage = totalRevenue > 0 ? (insuranceRevenue / totalRevenue) * 100 : 0;

  return (
    <div className="space-y-6">
      {/* Total Revenue */}
      <div className="bg-gradient-to-r from-green-900/50 to-emerald-900/50 rounded-lg p-8 border border-green-700">
        <p className="text-sm font-semibold text-green-400 uppercase tracking-wider">Total Revenue Earned</p>
        <p className="text-5xl font-bold text-white mt-3">${(totalRevenue / 1000).toFixed(1)}K</p>
        <p className="text-sm text-slate-300 mt-3">From bank interest (2%) + insurance premiums (1%)</p>
      </div>

      {/* Revenue Breakdown */}
      <div className="grid grid-cols-1 md:grid-cols-2 gap-6">
        {/* Bank Revenue */}
        <div className="bg-slate-700 rounded-lg p-6 border border-slate-600">
          <div className="flex justify-between items-start mb-4">
            <div>
              <p className="text-slate-400 text-sm font-medium">Bank Revenue (2% of Interest)</p>
              <p className="text-3xl font-bold text-green-400 mt-2">${(bankRevenue / 1000).toFixed(1)}K</p>
            </div>
            <span className="text-sm font-bold text-green-400 bg-green-900/50 px-3 py-1 rounded">{bankPercentage.toFixed(1)}%</span>
          </div>
          <div className="w-full bg-slate-600 rounded-full h-2">
            <div className="bg-green-400 h-2 rounded-full" style={{ width: `${bankPercentage}%` }}></div>
          </div>
          <p className="text-xs text-slate-500 mt-3">10 banks actively verifying certificates</p>
        </div>

        {/* Insurance Revenue */}
        <div className="bg-slate-700 rounded-lg p-6 border border-slate-600">
          <div className="flex justify-between items-start mb-4">
            <div>
              <p className="text-slate-400 text-sm font-medium">Insurance Revenue (1% of Premiums)</p>
              <p className="text-3xl font-bold text-blue-400 mt-2">${(insuranceRevenue / 1000).toFixed(1)}K</p>
            </div>
            <span className="text-sm font-bold text-blue-400 bg-blue-900/50 px-3 py-1 rounded">{insurancePercentage.toFixed(1)}%</span>
          </div>
          <div className="w-full bg-slate-600 rounded-full h-2">
            <div className="bg-blue-400 h-2 rounded-full" style={{ width: `${insurancePercentage}%` }}></div>
          </div>
          <p className="text-xs text-slate-500 mt-3">5 insurers issuing discounted policies</p>
        </div>
      </div>

      {/* Key Metrics */}
      <div className="grid grid-cols-1 md:grid-cols-2 gap-6">
        <div className="bg-slate-700 rounded-lg p-6 border border-slate-600">
          <p className="text-slate-400 text-sm font-medium">Active Certificates</p>
          <p className="text-4xl font-bold text-white mt-2">{revenueData?.active_certificates || 0}</p>
          <p className="text-xs text-slate-500 mt-2">Valid and in use</p>
        </div>

        <div className="bg-slate-700 rounded-lg p-6 border border-slate-600">
          <p className="text-slate-400 text-sm font-medium">Companies Verified</p>
          <p className="text-4xl font-bold text-white mt-2">{revenueData?.companies_with_active_certs || 0}</p>
          <p className="text-xs text-slate-500 mt-2">With active certificates</p>
        </div>
      </div>

      {/* Revenue by Month Projection */}
      <div className="bg-slate-700 rounded-lg p-6 border border-slate-600">
        <h3 className="text-lg font-bold text-white mb-4">Projected Monthly Revenue</h3>
        <div className="space-y-3">
          {['Bank Revenue', 'Insurance Revenue'].map((type, idx) => {
            const value = idx === 0 ? bankRevenue : insuranceRevenue;
            const monthlyProjection = (value / 100) * 12; // Simple projection
            return (
              <div key={type} className="flex items-center justify-between">
                <span className="text-slate-300">{type}</span>
                <span className="font-semibold text-white">${(monthlyProjection / 1000).toFixed(1)}K/month</span>
              </div>
            );
          })}
          <div className="border-t border-slate-600 pt-3 mt-3 flex items-center justify-between">
            <span className="text-slate-300 font-semibold">Annual Projection</span>
            <span className="font-bold text-green-400 text-lg">${((totalRevenue / 100) * 12 / 1000).toFixed(1)}K/year</span>
          </div>
        </div>
      </div>
    </div>
  );
}
