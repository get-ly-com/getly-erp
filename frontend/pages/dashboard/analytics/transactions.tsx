import React, { useEffect, useState } from 'react';
import Head from 'next/head';
import Link from 'next/link';
import { useAuth } from '@/lib/auth';
import { supabaseClient } from '@/lib/supabase';
import { TrendingUp, Download, Calendar, AlertCircle } from 'lucide-react';

interface TransactionStatus {
  plan: string;
  used: number;
  limit: number;
  percent_used: number;
  breakdown: {
    invoices: number;
    pos: number;
    payroll: number;
    receipts: number;
  };
  this_month: string;
  can_proceed: boolean;
}

interface MonthlyUsage {
  month: string;
  total: number;
  invoices: number;
  pos: number;
  payroll: number;
  receipts: number;
  limit: number;
  percent_used: number;
}

export default function TransactionsAnalytics() {
  const { user, tenantId } = useAuth();
  const [status, setStatus] = useState<TransactionStatus | null>(null);
  const [history, setHistory] = useState<MonthlyUsage[]>([]);
  const [loading, setLoading] = useState(true);
  const [error, setError] = useState<string | null>(null);

  useEffect(() => {
    if (!tenantId) return;

    async function fetchData() {
      try {
        setLoading(true);

        // Get current status
        const { data: statusData, error: statusError } = await supabaseClient.rpc(
          'get_transaction_status',
          { p_tenant_id: tenantId }
        );

        if (statusError) throw statusError;
        setStatus(statusData);

        // Get history
        const { data: historyData, error: historyError } = await supabaseClient.rpc(
          'get_transaction_history',
          { p_tenant_id: tenantId }
        );

        if (historyError) throw historyError;
        setHistory(historyData || []);
      } catch (err) {
        console.error('Error fetching transaction data:', err);
        setError('Failed to load transaction data');
      } finally {
        setLoading(false);
      }
    }

    fetchData();
  }, [tenantId]);

  const exportData = () => {
    if (!status || !history) return;

    const csv = [
      ['Month', 'Total', 'Invoices', 'POS', 'Payroll', 'Receipts', 'Limit', '% Used'].join(','),
      ...history.map((m) =>
        [m.month, m.total, m.invoices, m.pos, m.payroll, m.receipts, m.limit, m.percent_used].join(',')
      ),
    ].join('\n');

    const blob = new Blob([csv], { type: 'text/csv' });
    const url = URL.createObjectURL(blob);
    const a = document.createElement('a');
    a.href = url;
    a.download = `transactions-${new Date().toISOString().split('T')[0]}.csv`;
    a.click();
  };

  if (loading) {
    return (
      <div className="flex items-center justify-center h-screen">
        <div className="text-gray-600">Loading transaction data...</div>
      </div>
    );
  }

  if (error || !status) {
    return (
      <div className="p-6">
        <div className="bg-red-50 border border-red-200 rounded-lg p-4">
          <p className="text-red-800">{error || 'Failed to load transaction data'}</p>
        </div>
      </div>
    );
  }

  const remaining = status.limit - status.used;
  const alertLevel =
    status.percent_used >= 110
      ? 'critical'
      : status.percent_used >= 95
      ? 'urgent'
      : status.percent_used >= 85
      ? 'warning'
      : 'info';

  return (
    <>
      <Head>
        <title>Transaction Analytics - ErpJoy</title>
      </Head>

      <div className="p-6">
        {/* Header */}
        <div className="mb-8">
          <h1 className="text-3xl font-bold mb-2">Transaction Usage</h1>
          <p className="text-gray-600">Monitor your transaction consumption across modules</p>
        </div>

        {/* Current Status Card */}
        <div className="bg-white rounded-lg border border-gray-200 p-6 mb-6">
          <div className="grid grid-cols-1 md:grid-cols-4 gap-6 mb-6">
            {/* Plan Info */}
            <div>
              <p className="text-gray-600 text-sm mb-1">Current Plan</p>
              <p className="text-2xl font-bold capitalize">{status.plan}</p>
              {status.limit && (
                <p className="text-gray-600 text-sm mt-1">
                  {status.limit.toLocaleString()}/month limit
                </p>
              )}
            </div>

            {/* Usage Summary */}
            <div>
              <p className="text-gray-600 text-sm mb-1">This Month</p>
              <p className="text-2xl font-bold">{status.used.toLocaleString()}</p>
              <p className="text-gray-600 text-sm mt-1">transactions used</p>
            </div>

            {/* Percentage */}
            <div>
              <p className="text-gray-600 text-sm mb-1">Usage</p>
              <p className="text-2xl font-bold">{status.percent_used}%</p>
              <p className="text-gray-600 text-sm mt-1">of monthly limit</p>
            </div>

            {/* Remaining */}
            <div>
              <p className="text-gray-600 text-sm mb-1">Remaining</p>
              <p className={`text-2xl font-bold ${remaining < 0 ? 'text-red-600' : ''}`}>
                {remaining > 0 ? remaining.toLocaleString() : 'Over limit'}
              </p>
              <p className="text-gray-600 text-sm mt-1">this month</p>
            </div>
          </div>

          {/* Usage Bar */}
          <div>
            <div className="flex justify-between text-sm mb-2">
              <span className="text-gray-600">Progress</span>
              <span className="font-semibold">{status.percent_used}% / 100%</span>
            </div>
            <div className="w-full bg-gray-200 rounded-full h-3">
              <div
                className={`h-3 rounded-full transition-all ${
                  alertLevel === 'critical'
                    ? 'bg-red-600'
                    : alertLevel === 'urgent'
                    ? 'bg-orange-600'
                    : alertLevel === 'warning'
                    ? 'bg-yellow-600'
                    : 'bg-blue-600'
                }`}
                style={{ width: `${Math.min(status.percent_used, 100)}%` }}
              />
            </div>
          </div>

          {/* Alert */}
          {status.percent_used >= 70 && (
            <div className={`mt-4 p-3 rounded flex items-center gap-2 ${
              alertLevel === 'critical'
                ? 'bg-red-50 text-red-800 border border-red-200'
                : alertLevel === 'urgent'
                ? 'bg-orange-50 text-orange-800 border border-orange-200'
                : alertLevel === 'warning'
                ? 'bg-yellow-50 text-yellow-800 border border-yellow-200'
                : 'bg-blue-50 text-blue-800 border border-blue-200'
            }`}>
              <AlertCircle size={18} />
              <span>
                {alertLevel === 'critical'
                  ? 'You have exceeded your transaction limit. Upgrade to continue.'
                  : `You're at ${status.percent_used}% of your monthly limit. Consider upgrading.`}
              </span>
            </div>
          )}
        </div>

        {/* Breakdown */}
        <div className="bg-white rounded-lg border border-gray-200 p-6 mb-6">
          <h2 className="text-xl font-bold mb-4">Transaction Breakdown</h2>
          <div className="grid grid-cols-2 md:grid-cols-4 gap-4">
            {[
              { label: 'Invoices', value: status.breakdown.invoices, color: 'bg-blue-100 text-blue-900' },
              { label: 'POS Transactions', value: status.breakdown.pos, color: 'bg-green-100 text-green-900' },
              { label: 'Payroll Runs', value: status.breakdown.payroll, color: 'bg-purple-100 text-purple-900' },
              { label: 'Inventory Receipts', value: status.breakdown.receipts, color: 'bg-orange-100 text-orange-900' },
            ].map((item) => (
              <div key={item.label} className={`${item.color} rounded-lg p-4`}>
                <p className="text-sm opacity-75 mb-1">{item.label}</p>
                <p className="text-2xl font-bold">{item.value.toLocaleString()}</p>
              </div>
            ))}
          </div>
        </div>

        {/* History */}
        <div className="bg-white rounded-lg border border-gray-200 p-6">
          <div className="flex justify-between items-center mb-4">
            <h2 className="text-xl font-bold">Last 3 Months</h2>
            <button
              onClick={exportData}
              className="flex items-center gap-2 px-3 py-2 bg-gray-100 hover:bg-gray-200 rounded font-semibold text-sm"
            >
              <Download size={16} /> Export CSV
            </button>
          </div>

          <div className="overflow-x-auto">
            <table className="w-full text-sm">
              <thead>
                <tr className="border-b border-gray-200">
                  <th className="text-left py-2 px-2 font-semibold">Month</th>
                  <th className="text-right py-2 px-2 font-semibold">Total</th>
                  <th className="text-right py-2 px-2 font-semibold">Invoices</th>
                  <th className="text-right py-2 px-2 font-semibold">POS</th>
                  <th className="text-right py-2 px-2 font-semibold">Payroll</th>
                  <th className="text-right py-2 px-2 font-semibold">Receipts</th>
                  <th className="text-right py-2 px-2 font-semibold">Limit</th>
                  <th className="text-right py-2 px-2 font-semibold">% Used</th>
                </tr>
              </thead>
              <tbody>
                {history.map((month) => (
                  <tr key={month.month} className="border-b border-gray-100 hover:bg-gray-50">
                    <td className="py-2 px-2">{new Date(month.month).toLocaleString('default', { month: 'long', year: 'numeric' })}</td>
                    <td className="text-right py-2 px-2 font-semibold">{month.total.toLocaleString()}</td>
                    <td className="text-right py-2 px-2">{month.invoices.toLocaleString()}</td>
                    <td className="text-right py-2 px-2">{month.pos.toLocaleString()}</td>
                    <td className="text-right py-2 px-2">{month.payroll.toLocaleString()}</td>
                    <td className="text-right py-2 px-2">{month.receipts.toLocaleString()}</td>
                    <td className="text-right py-2 px-2">{month.limit?.toLocaleString() || 'Unlimited'}</td>
                    <td className="text-right py-2 px-2">
                      <span className={month.percent_used > 100 ? 'text-red-600 font-semibold' : ''}>
                        {month.percent_used}%
                      </span>
                    </td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
        </div>

        {/* CTA */}
        {status.percent_used >= 70 && status.plan !== 'pro' && (
          <div className="mt-6 bg-gradient-to-r from-blue-50 to-indigo-50 border border-blue-200 rounded-lg p-6 text-center">
            <h3 className="text-lg font-bold mb-2">Need more transactions?</h3>
            <p className="text-gray-600 mb-4">
              Upgrade to Pro to get 500,000 transactions per month—that's up to 7x more than Starter.
            </p>
            <Link href="/dashboard/billing/plans?targetPlan=pro">
              <button className="bg-blue-600 hover:bg-blue-700 text-white px-6 py-2 rounded font-semibold">
                Upgrade to Pro
              </button>
            </Link>
          </div>
        )}
      </div>
    </>
  );
}
