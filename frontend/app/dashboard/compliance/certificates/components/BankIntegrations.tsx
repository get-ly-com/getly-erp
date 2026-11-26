'use client';

import React from 'react';

interface BankData {
  bank_id: string;
  bank_name: string;
  bank_code: string;
  revenue_share_percent: number;
  total_transactions: number;
  total_loan_amount: number;
  total_revenue_earned: number;
  active_loans: number;
}

interface Props {
  data: BankData[] | null;
}

export function BankIntegrations({ data }: Props) {
  if (!data || data.length === 0) {
    return (
      <div className="text-center py-12">
        <p className="text-slate-400">No bank transactions yet. Banks will appear here as they verify certificates.</p>
      </div>
    );
  }

  return (
    <div className="grid grid-cols-1 md:grid-cols-2 gap-6">
      {data.map((bank) => (
        <div key={bank.bank_id} className="bg-slate-700 rounded-lg p-6 border border-slate-600">
          <h3 className="text-lg font-bold text-white mb-4">{bank.bank_name}</h3>
          <div className="space-y-3 text-sm">
            <div className="flex justify-between">
              <span className="text-slate-400">Code</span>
              <span className="text-white font-semibold">{bank.bank_code}</span>
            </div>
            <div className="flex justify-between">
              <span className="text-slate-400">Revenue Share</span>
              <span className="text-green-400">{bank.revenue_share_percent}%</span>
            </div>
            <div className="flex justify-between">
              <span className="text-slate-400">Loans Verified</span>
              <span className="text-white">{bank.total_transactions}</span>
            </div>
            <div className="flex justify-between">
              <span className="text-slate-400">Total Loan Amount</span>
              <span className="text-white font-semibold">${(bank.total_loan_amount / 1000000).toFixed(1)}M</span>
            </div>
            <div className="border-t border-slate-600 pt-3 mt-3">
              <div className="flex justify-between">
                <span className="text-slate-400">Getly Revenue</span>
                <span className="text-blue-400 font-bold">${(bank.total_revenue_earned / 1000).toFixed(1)}K</span>
              </div>
            </div>
            <div className="flex justify-between">
              <span className="text-slate-400">Active Loans</span>
              <span className="text-green-400 font-semibold">{bank.active_loans}</span>
            </div>
          </div>
        </div>
      ))}
    </div>
  );
}
