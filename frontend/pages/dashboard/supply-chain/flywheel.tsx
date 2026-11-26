import { useCallback, useEffect, useMemo, useState } from 'react';
import Link from 'next/link';
import AppShell, { useAccount } from '@/components/AppShell';
import { Card, Stat, Meter } from '@/components/FinanceKit';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import { SkeletonStats, SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';

export default function SupplyChainFlywheel() {
  return (
    <AppShell>
      <SupplyChainFlywheelApp />
    </AppShell>
  );
}

interface FlywheelMetrics {
  id: string;
  network_id: string;
  buyer_id: string;
  metric_period: string;
  period_type: string;
  total_procurement_fees: number;
  total_financing_fees: number;
  total_marketplace_fees: number;
  total_tariff_savings: number;
  total_logistics_savings: number;
  total_revenue: number;
  transaction_count: number;
  total_transaction_value: number;
  active_suppliers: number;
  supply_chain_tier_depth: number;
  average_days_to_payment: number;
  revenue_growth_pct: number;
  volume_growth_pct: number;
  status: string;
}

const TITLE = 'Supply Chain Flywheel Metrics';
const LINE = 'Monthly revenue trends, supplier engagement, and flywheel multiplier showing how revenue compounds across procurement, financing, and marketplace.';

function SupplyChainFlywheelApp() {
  const account = useAccount();
  const canEdit = account?.canEdit !== false;
  const [metrics, setMetrics] = useState<FlywheelMetrics[] | null>(null);
  const [selectedMonth, setSelectedMonth] = useState<string | null>(null);
  const [error, setError] = useState('');
  const [loading, setLoading] = useState(true);

  const load = useCallback(async () => {
    try {
      setLoading(true);
      setError('');

      // Fetch flywheel metrics
      // In a real implementation, you would call:
      // const data = await rpc<FlywheelMetrics[]>('supply_chain', 'get_flywheel_metrics', { limit: 12 });

      setMetrics([]);
    } catch (err: any) {
      setError(err.message || 'Failed to load flywheel metrics');
      toast({ type: 'error', message: err.message });
    } finally {
      setLoading(false);
    }
  }, []);

  useEffect(() => {
    load();
  }, [load]);

  const selectedData = useMemo(() => {
    if (!selectedMonth || !metrics) return null;
    return metrics.find(m => m.metric_period === selectedMonth) || null;
  }, [selectedMonth, metrics]);

  const latestMetrics = useMemo(() => {
    return metrics?.[0] || null;
  }, [metrics]);

  const totalRevenue = useMemo(() => {
    return metrics?.reduce((sum, m) => sum + m.total_revenue, 0) || 0;
  }, [metrics]);

  const averageMonthlyGrowth = useMemo(() => {
    if (!metrics || metrics.length < 2) return 0;
    const growths = metrics.map(m => m.revenue_growth_pct || 0);
    return growths.reduce((a, b) => a + b, 0) / growths.length;
  }, [metrics]);

  const flywheelMultiplier = useMemo(() => {
    if (!latestMetrics) return 1;
    // Flywheel multiplier: how much revenue compounds from multiple sources
    return (latestMetrics.total_revenue / latestMetrics.total_transaction_value) * 100;
  }, [latestMetrics]);

  const topMetrics = [
    {
      label: 'Total Annual Revenue',
      value: `$${(totalRevenue || 0).toLocaleString('en-US', { maximumFractionDigits: 0 })}`,
    },
    {
      label: 'Avg Monthly Growth',
      value: `${(averageMonthlyGrowth || 0).toFixed(1)}%`,
    },
    {
      label: 'Flywheel Multiplier',
      value: `${(flywheelMultiplier || 1).toFixed(2)}x`,
    },
    {
      label: 'Latest Active Suppliers',
      value: `${latestMetrics?.active_suppliers || 0}`,
    },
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
          topMetrics.map((metric, idx) => (
            <Card key={idx}>
              <Stat label={metric.label} value={metric.value} />
            </Card>
          ))
        )}
      </div>

      {/* Detailed Metrics */}
      {latestMetrics && (
        <Card style={{ marginBottom: '30px' }}>
          <h2 style={{ marginBottom: '20px' }}>Latest Month Breakdown</h2>
          <div style={{ display: 'grid', gridTemplateColumns: 'repeat(auto-fit, minmax(200px, 1fr))', gap: '20px' }}>
            <div>
              <div style={{ display: 'flex', justifyContent: 'space-between', marginBottom: '12px' }}>
                <span style={{ fontSize: '14px', color: '#666' }}>Total Revenue</span>
                <span style={{ fontWeight: 'bold' }}>
                  ${(latestMetrics.total_revenue || 0).toLocaleString('en-US', { maximumFractionDigits: 0 })}
                </span>
              </div>
              <div style={{ fontSize: '12px', color: '#999' }}>From {latestMetrics.transaction_count} transactions</div>
            </div>

            <div>
              <div style={{ display: 'flex', justifyContent: 'space-between', marginBottom: '12px' }}>
                <span style={{ fontSize: '14px', color: '#666' }}>Procurement Fees</span>
                <span style={{ fontWeight: 'bold' }}>
                  ${(latestMetrics.total_procurement_fees || 0).toLocaleString('en-US', { maximumFractionDigits: 0 })}
                </span>
              </div>
              <Meter
                value={latestMetrics.total_procurement_fees || 0}
                max={latestMetrics.total_revenue || 100}
                color="#3b82f6"
                height="8px"
              />
            </div>

            <div>
              <div style={{ display: 'flex', justifyContent: 'space-between', marginBottom: '12px' }}>
                <span style={{ fontSize: '14px', color: '#666' }}>Financing Fees</span>
                <span style={{ fontWeight: 'bold' }}>
                  ${(latestMetrics.total_financing_fees || 0).toLocaleString('en-US', { maximumFractionDigits: 0 })}
                </span>
              </div>
              <Meter
                value={latestMetrics.total_financing_fees || 0}
                max={latestMetrics.total_revenue || 100}
                color="#10b981"
                height="8px"
              />
            </div>

            <div>
              <div style={{ display: 'flex', justifyContent: 'space-between', marginBottom: '12px' }}>
                <span style={{ fontSize: '14px', color: '#666' }}>Marketplace Fees</span>
                <span style={{ fontWeight: 'bold' }}>
                  ${(latestMetrics.total_marketplace_fees || 0).toLocaleString('en-US', { maximumFractionDigits: 0 })}
                </span>
              </div>
              <Meter
                value={latestMetrics.total_marketplace_fees || 0}
                max={latestMetrics.total_revenue || 100}
                color="#f59e0b"
                height="8px"
              />
            </div>

            <div>
              <div style={{ display: 'flex', justifyContent: 'space-between', marginBottom: '12px' }}>
                <span style={{ fontSize: '14px', color: '#666' }}>Tariff Savings</span>
                <span style={{ fontWeight: 'bold' }}>
                  ${(latestMetrics.total_tariff_savings || 0).toLocaleString('en-US', { maximumFractionDigits: 0 })}
                </span>
              </div>
              <Meter
                value={latestMetrics.total_tariff_savings || 0}
                max={latestMetrics.total_revenue || 100}
                color="#8b5cf6"
                height="8px"
              />
            </div>

            <div>
              <div style={{ display: 'flex', justifyContent: 'space-between', marginBottom: '12px' }}>
                <span style={{ fontSize: '14px', color: '#666' }}>Logistics Savings</span>
                <span style={{ fontWeight: 'bold' }}>
                  ${(latestMetrics.total_logistics_savings || 0).toLocaleString('en-US', { maximumFractionDigits: 0 })}
                </span>
              </div>
              <Meter
                value={latestMetrics.total_logistics_savings || 0}
                max={latestMetrics.total_revenue || 100}
                color="#ec4899"
                height="8px"
              />
            </div>
          </div>
        </Card>
      )}

      {/* Performance Indicators */}
      {latestMetrics && (
        <Card>
          <h2 style={{ marginBottom: '20px' }}>Performance Indicators</h2>
          <div style={{ display: 'grid', gridTemplateColumns: 'repeat(auto-fit, minmax(200px, 1fr))', gap: '20px' }}>
            <div>
              <div style={{ fontSize: '14px', color: '#666', marginBottom: '8px' }}>Active Suppliers</div>
              <div style={{ fontSize: '24px', fontWeight: 'bold' }}>{latestMetrics.active_suppliers || 0}</div>
            </div>
            <div>
              <div style={{ fontSize: '14px', color: '#666', marginBottom: '8px' }}>Supply Chain Depth</div>
              <div style={{ fontSize: '24px', fontWeight: 'bold' }}>{latestMetrics.supply_chain_tier_depth || 1} tiers</div>
            </div>
            <div>
              <div style={{ fontSize: '14px', color: '#666', marginBottom: '8px' }}>Avg Days to Payment</div>
              <div style={{ fontSize: '24px', fontWeight: 'bold' }}>{latestMetrics.average_days_to_payment || 0} days</div>
            </div>
            <div>
              <div style={{ fontSize: '14px', color: '#666', marginBottom: '8px' }}>Revenue Growth</div>
              <div style={{ fontSize: '24px', fontWeight: 'bold', color: (latestMetrics.revenue_growth_pct || 0) > 0 ? '#10b981' : '#ef4444' }}>
                {(latestMetrics.revenue_growth_pct || 0).toFixed(1)}%
              </div>
            </div>
          </div>
        </Card>
      )}

      {/* Historical Data Table */}
      {metrics && metrics.length > 0 && (
        <Card style={{ marginTop: '30px' }}>
          <h2 style={{ marginBottom: '20px' }}>Historical Metrics</h2>
          <div style={{ overflowX: 'auto' }}>
            <table style={{ width: '100%', borderCollapse: 'collapse' }}>
              <thead>
                <tr style={{ borderBottom: '2px solid #e5e7eb' }}>
                  <th style={{ textAlign: 'left', padding: '12px', fontWeight: 'bold' }}>Period</th>
                  <th style={{ textAlign: 'right', padding: '12px', fontWeight: 'bold' }}>Total Revenue</th>
                  <th style={{ textAlign: 'right', padding: '12px', fontWeight: 'bold' }}>Transactions</th>
                  <th style={{ textAlign: 'right', padding: '12px', fontWeight: 'bold' }}>Suppliers</th>
                  <th style={{ textAlign: 'right', padding: '12px', fontWeight: 'bold' }}>Growth %</th>
                </tr>
              </thead>
              <tbody>
                {metrics.slice(0, 12).map((m) => (
                  <tr key={m.id} style={{ borderBottom: '1px solid #e5e7eb' }}>
                    <td style={{ padding: '12px' }}>
                      {new Date(m.metric_period).toLocaleDateString('en-US', { year: 'numeric', month: 'long' })}
                    </td>
                    <td style={{ textAlign: 'right', padding: '12px', fontWeight: 'bold' }}>
                      ${(m.total_revenue || 0).toLocaleString('en-US', { maximumFractionDigits: 0 })}
                    </td>
                    <td style={{ textAlign: 'right', padding: '12px' }}>{m.transaction_count || 0}</td>
                    <td style={{ textAlign: 'right', padding: '12px' }}>{m.active_suppliers || 0}</td>
                    <td style={{ textAlign: 'right', padding: '12px', color: (m.revenue_growth_pct || 0) > 0 ? '#10b981' : '#ef4444' }}>
                      {(m.revenue_growth_pct || 0).toFixed(1)}%
                    </td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
        </Card>
      )}

      {/* Navigation */}
      <div style={{ marginTop: '30px', display: 'flex', gap: '15px' }}>
        <Link href="/dashboard/supply-chain/analytics">
          <a style={{ padding: '10px 20px', backgroundColor: '#3b82f6', color: 'white', borderRadius: '6px', textDecoration: 'none' }}>
            View Analytics
          </a>
        </Link>
        <Link href="/dashboard/supply-chain/revenue">
          <a style={{ padding: '10px 20px', backgroundColor: '#10b981', color: 'white', borderRadius: '6px', textDecoration: 'none' }}>
            View Revenue Tracking
          </a>
        </Link>
      </div>
    </div>
  );
}
