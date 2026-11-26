import { useCallback, useEffect, useMemo, useState } from 'react';
import Link from 'next/link';
import AppShell, { useAccount } from '@/components/AppShell';
import { Card, Stat } from '@/components/FinanceKit';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import { SkeletonStats, SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';

export default function SupplyChainRevenue() {
  return (
    <AppShell>
      <SupplyChainRevenueApp />
    </AppShell>
  );
}

interface RevenueEntry {
  id: string;
  transaction_id: string;
  buyer_id: string;
  revenue_type: string;
  base_transaction_amount: number;
  fee_percentage: number;
  revenue_amount: number;
  currency: string;
  status: string;
  transaction_date: string;
  revenue_recognition_date: string;
  payment_date: string | null;
}

const TITLE = 'Supply Chain Revenue Tracking';
const LINE = 'All revenue sources from supply chain operations: procurement, financing, marketplace, tariff and logistics.';

function SupplyChainRevenueApp() {
  const account = useAccount();
  const canEdit = account?.canEdit !== false;
  const [revenues, setRevenues] = useState<RevenueEntry[] | null>(null);
  const [filteredRevenues, setFilteredRevenues] = useState<RevenueEntry[] | null>(null);
  const [selectedFilter, setSelectedFilter] = useState<string | null>(null);
  const [error, setError] = useState('');
  const [loading, setLoading] = useState(true);
  const [dateRange, setDateRange] = useState({ start: '', end: '' });

  const load = useCallback(async () => {
    try {
      setLoading(true);
      setError('');

      // Fetch revenue tracking data
      // In a real implementation, you would call:
      // const data = await rpc<RevenueEntry[]>('supply_chain', 'get_revenue_tracking', { dateStart: dateRange.start, dateEnd: dateRange.end });

      setRevenues([]);
      setFilteredRevenues([]);
    } catch (err: any) {
      setError(err.message || 'Failed to load revenue data');
      toast({ type: 'error', message: err.message });
    } finally {
      setLoading(false);
    }
  }, [dateRange]);

  useEffect(() => {
    load();
  }, [load]);

  useEffect(() => {
    if (!revenues) return;

    if (selectedFilter) {
      setFilteredRevenues(revenues.filter(r => r.revenue_type === selectedFilter));
    } else {
      setFilteredRevenues(revenues);
    }
  }, [revenues, selectedFilter]);

  const totalRevenue = useMemo(() => {
    return filteredRevenues?.reduce((sum, r) => sum + r.revenue_amount, 0) || 0;
  }, [filteredRevenues]);

  const revenueByType = useMemo(() => {
    const result: Record<string, number> = {};
    revenues?.forEach(r => {
      result[r.revenue_type] = (result[r.revenue_type] || 0) + r.revenue_amount;
    });
    return result;
  }, [revenues]);

  const revenueByStatus = useMemo(() => {
    const result: Record<string, number> = {};
    revenues?.forEach(r => {
      result[r.status] = (result[r.status] || 0) + r.revenue_amount;
    });
    return result;
  }, [revenues]);

  const revenueTypes = [
    { key: 'procurement_fee', label: 'Procurement Fees', color: '#3b82f6' },
    { key: 'financing_fee', label: 'Financing Fees', color: '#10b981' },
    { key: 'marketplace_fee', label: 'Marketplace Fees', color: '#f59e0b' },
    { key: 'tariff_savings', label: 'Tariff Savings', color: '#8b5cf6' },
    { key: 'logistics_savings', label: 'Logistics Savings', color: '#ec4899' },
  ];

  return (
    <div style={{ padding: '20px' }}>
      <div style={{ marginBottom: '30px' }}>
        <h1 style={{ marginBottom: '8px' }}>{TITLE}</h1>
        <p style={{ color: '#666', marginBottom: '20px' }}>{LINE}</p>
      </div>

      {error && <ErrorNotice message={error} />}

      {/* Top Metrics */}
      <div style={{ display: 'grid', gridTemplateColumns: 'repeat(auto-fit, minmax(250px, 1fr))', gap: '20px', marginBottom: '30px' }}>
        {loading ? (
          <SkeletonStats count={4} />
        ) : (
          <>
            <Card>
              <Stat label="Total Revenue" value={`$${(totalRevenue || 0).toLocaleString('en-US', { maximumFractionDigits: 0 })}`} />
            </Card>
            <Card>
              <Stat label="Transactions Tracked" value={`${filteredRevenues?.length || 0}`} />
            </Card>
            <Card>
              <Stat label="Confirmed" value={`$${(revenueByStatus['confirmed'] || 0).toLocaleString('en-US', { maximumFractionDigits: 0 })}`} />
            </Card>
            <Card>
              <Stat label="Paid" value={`$${(revenueByStatus['paid'] || 0).toLocaleString('en-US', { maximumFractionDigits: 0 })}`} />
            </Card>
          </>
        )}
      </div>

      {/* Revenue Type Breakdown */}
      <Card style={{ marginBottom: '30px' }}>
        <h2 style={{ marginBottom: '20px' }}>Revenue by Type</h2>
        <div style={{ display: 'grid', gridTemplateColumns: 'repeat(auto-fit, minmax(150px, 1fr))', gap: '15px' }}>
          {revenueTypes.map((type) => (
            <div
              key={type.key}
              onClick={() => setSelectedFilter(selectedFilter === type.key ? null : type.key)}
              style={{
                padding: '15px',
                border: `2px solid ${selectedFilter === type.key ? type.color : '#e5e7eb'}`,
                borderRadius: '8px',
                cursor: 'pointer',
                backgroundColor: selectedFilter === type.key ? `${type.color}10` : 'transparent',
              }}
            >
              <div style={{ fontSize: '12px', color: '#666', marginBottom: '8px' }}>{type.label}</div>
              <div style={{ fontSize: '18px', fontWeight: 'bold', color: type.color }}>
                ${(revenueByType[type.key] || 0).toLocaleString('en-US', { maximumFractionDigits: 0 })}
              </div>
            </div>
          ))}
        </div>
      </Card>

      {/* Revenue List */}
      <Card>
        <h2 style={{ marginBottom: '20px' }}>Revenue Entries</h2>
        {loading ? (
          <SkeletonTable rows={5} />
        ) : filteredRevenues && filteredRevenues.length > 0 ? (
          <div style={{ overflowX: 'auto' }}>
            <table style={{ width: '100%', borderCollapse: 'collapse' }}>
              <thead>
                <tr style={{ borderBottom: '2px solid #e5e7eb' }}>
                  <th style={{ textAlign: 'left', padding: '12px', fontWeight: 'bold' }}>Type</th>
                  <th style={{ textAlign: 'right', padding: '12px', fontWeight: 'bold' }}>Transaction Amount</th>
                  <th style={{ textAlign: 'right', padding: '12px', fontWeight: 'bold' }}>Fee %</th>
                  <th style={{ textAlign: 'right', padding: '12px', fontWeight: 'bold' }}>Revenue</th>
                  <th style={{ textAlign: 'center', padding: '12px', fontWeight: 'bold' }}>Status</th>
                  <th style={{ textAlign: 'left', padding: '12px', fontWeight: 'bold' }}>Date</th>
                </tr>
              </thead>
              <tbody>
                {filteredRevenues.map((r) => (
                  <tr key={r.id} style={{ borderBottom: '1px solid #e5e7eb' }}>
                    <td style={{ padding: '12px', fontWeight: '500' }}>
                      {revenueTypes.find(t => t.key === r.revenue_type)?.label || r.revenue_type}
                    </td>
                    <td style={{ textAlign: 'right', padding: '12px' }}>
                      ${r.base_transaction_amount.toLocaleString('en-US', { maximumFractionDigits: 2 })}
                    </td>
                    <td style={{ textAlign: 'right', padding: '12px' }}>{r.fee_percentage.toFixed(2)}%</td>
                    <td style={{ textAlign: 'right', padding: '12px', fontWeight: 'bold' }}>
                      ${r.revenue_amount.toLocaleString('en-US', { maximumFractionDigits: 2 })}
                    </td>
                    <td style={{ textAlign: 'center', padding: '12px' }}>
                      <span
                        style={{
                          padding: '4px 12px',
                          borderRadius: '4px',
                          fontSize: '12px',
                          backgroundColor: r.status === 'paid' ? '#d1fae5' : r.status === 'confirmed' ? '#dbeafe' : '#f3f4f6',
                          color: r.status === 'paid' ? '#065f46' : r.status === 'confirmed' ? '#1e40af' : '#374151',
                        }}
                      >
                        {r.status}
                      </span>
                    </td>
                    <td style={{ padding: '12px', fontSize: '14px', color: '#666' }}>
                      {new Date(r.transaction_date).toLocaleDateString()}
                    </td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
        ) : (
          <EmptyState message="No revenue entries found" />
        )}
      </Card>

      {/* Navigation */}
      <div style={{ marginTop: '30px', display: 'flex', gap: '15px' }}>
        <Link href="/dashboard/supply-chain/analytics">
          <a style={{ padding: '10px 20px', backgroundColor: '#3b82f6', color: 'white', borderRadius: '6px', textDecoration: 'none' }}>
            Back to Analytics
          </a>
        </Link>
        <Link href="/dashboard/supply-chain/flywheel">
          <a style={{ padding: '10px 20px', backgroundColor: '#10b981', color: 'white', borderRadius: '6px', textDecoration: 'none' }}>
            View Flywheel Metrics
          </a>
        </Link>
      </div>
    </div>
  );
}
