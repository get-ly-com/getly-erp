'use client';

import React from 'react';

interface InsuranceData {
  insurer_id: string;
  insurance_name: string;
  insurance_code: string;
  premium_reduction_percent: number;
  revenue_share_percent: number;
  total_policies: number;
  total_premiums_after_discount: number;
  total_revenue_earned: number;
  active_policies: number;
}

interface Props {
  data: InsuranceData[] | null;
}

export function InsuranceIntegrations({ data }: Props) {
  if (!data || data.length === 0) {
    return (
      <div className="text-center py-12">
        <p className="text-slate-400">No insurance policies yet. Insurers will appear here as they issue policies.</p>
      </div>
    );
  }

  return (
    <div className="grid grid-cols-1 md:grid-cols-2 gap-6">
      {data.map((insurer) => (
        <div key={insurer.insurer_id} className="bg-slate-700 rounded-lg p-6 border border-slate-600">
          <h3 className="text-lg font-bold text-white mb-4">{insurer.insurance_name}</h3>
          <div className="space-y-3 text-sm">
            <div className="flex justify-between">
              <span className="text-slate-400">Code</span>
              <span className="text-white font-semibold">{insurer.insurance_code}</span>
            </div>
            <div className="flex justify-between">
              <span className="text-slate-400">Discount</span>
              <span className="text-green-400">{insurer.premium_reduction_percent}%</span>
            </div>
            <div className="flex justify-between">
              <span className="text-slate-400">Revenue Share</span>
              <span className="text-blue-400">{insurer.revenue_share_percent}%</span>
            </div>
            <div className="flex justify-between">
              <span className="text-slate-400">Policies Issued</span>
              <span className="text-white">{insurer.total_policies}</span>
            </div>
            <div className="flex justify-between">
              <span className="text-slate-400">Total Premiums (After Discount)</span>
              <span className="text-white font-semibold">${(insurer.total_premiums_after_discount / 1000).toFixed(1)}K</span>
            </div>
            <div className="border-t border-slate-600 pt-3 mt-3">
              <div className="flex justify-between">
                <span className="text-slate-400">Getly Revenue</span>
                <span className="text-blue-400 font-bold">${(insurer.total_revenue_earned / 1000).toFixed(1)}K</span>
              </div>
            </div>
            <div className="flex justify-between">
              <span className="text-slate-400">Active Policies</span>
              <span className="text-green-400 font-semibold">{insurer.active_policies}</span>
            </div>
          </div>
        </div>
      ))}
    </div>
  );
}
