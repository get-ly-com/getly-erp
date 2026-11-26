import { useCallback, useEffect, useMemo, useState } from 'react';
import Link from 'next/link';
import AppShell, { useAccount } from '@/components/AppShell';
import { Card, Stat, Meter } from '@/components/FinanceKit';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import { SkeletonStats, SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';

export default function SupplyChainAnalytics() {
  return (
    <AppShell>
      <SupplyChainAnalyticsApp />
    </AppShell>
  );
}

interface ROIMetrics {
  buyer_id: string;
  buyer_name: string;
  fiscal_year: number;
  roi_percentage: number;
  total_revenue_earned: number;
  procurement_fees_earned: number;
  financing_fees_earned: number;
  marketplace_fees_earned: number;
  tariff_savings_share: number;
  logistics_savings_share: number;
  total_procurement_value: number;
  total_transactions: number;
  engagement_score: number;
  retention_risk_level: string;
}

interface FlywheelSnapshot {
  metric_period: string;
  total_revenue: number;
  total_procurement_fees: number;
  total_financing_fees: number;
  total_marketplace_fees: number;
  total_tariff_savings: number;
  total_logistics_savings: number;
  transaction_count: number;
  active_suppliers: number;
  revenue_growth_pct: number;
}

const TITLE = 'Supply Chain Revenue Flywheel';
const LINE = 'Annual ROI per customer and revenue from procurement, financing, marketplace, tariffs and logistics.';

function SupplyChainAnalyticsApp() {
  const account = useAccount();
  const canEdit = account?.canEdit !== false;
  const [roiMetrics, setROIMetrics] = useState<ROIMetrics[] | null>(null);
  const [flywheelData, setFlywheelData] = useState<FlywheelSnapshot[] | null>(null);
  const [selectedYear, setSelectedYear] = useState(new Date().getFullYear());
  const [error, setError] = useState('');
  const [loading, setLoading] = useState(true);

  const load = useCallback(async () => {
    try {
      setLoading(true);
      setError('');

      // Fetch ROI analytics and flywheel metrics
      // In a real implementation, you would call RPCs like:
      // const roi = await rpc<ROIMetrics[]>('supply_chain', 'get_annual_roi_metrics', { fiscal_year: selectedYear });
      // const flywheel = await rpc<FlywheelSnapshot[]>('supply_chain', 'get_flywheel_metrics', { period: selectedYear });

      // For now, we'll set placeholder data
      setROIMetrics([]);
      setFlywheelData([]);
    } catch (err: any) {
      setError(err.message || 'Failed to load analytics');
      toast({ type: 'error', message: err.message });
    } finally {
      setLoading(false);
    }
  }, [selectedYear]);

  useEffect(() => {
    load();
  }, [load]);

  const totalRevenue = useMemo(() => {
    return roiMetrics?.reduce((sum, m) => sum + m.total_revenue_earned, 0) || 0;
  }, [roiMetrics]);

  const totalROI = useMemo(() => {
    if (!roiMetrics || roiMetrics.length === 0) return 0;
    return roiMetrics.reduce((sum, m) => sum + m.roi_percentage, 0) / roiMetrics.length;
  }, [roiMetrics]);

  const revenueBreakdown = useMemo(() => {
    return {
      procurement: roiMetrics?.reduce((sum, m) => sum + m.procurement_fees_earned, 0) || 0,
      financing: roiMetrics?.reduce((sum, m) => sum + m.financing_fees_earned, 0) || 0,
      marketplace: roiMetrics?.reduce((sum, m) => sum + m.marketplace_fees_earned, 0) || 0,
      tariff: roiMetrics?.reduce((sum, m) => sum + m.tariff_savings_share, 0) || 0,
      logistics: roiMetrics?.reduce((sum, m) => sum + m.logistics_savings_share, 0) || 0,
    };
  }, [roiMetrics]);

  return (
    <div style={{ padding: '20px' }}>
      <div style={{ marginBottom: '30px' }}>
        <h1 style={{ marginBottom: '8px' }}>{TITLE}</h1>
        <p style={{ color: '#666', marginBottom: '20px' }}>{LINE}</p>
      </div>

      {error && <ErrorNotice message={error} />}

      {/* Key Metrics */}
      <div style={{ display: 'grid', gridTemplateColumns: 'repeat(auto-fit, minmax(250px, 1fr))', gap: '20px', marginBottom: '30px' }}>
        {loading ? (
          <SkeletonStats count={4} />
        ) : (
          <>
            <Card>
              <Stat label="Total Annual Revenue" value={`$${(totalRevenue || 0).toLocaleString('en-US', { maximumFractionDigits: 0 })}`} />
            </Card>
            <Card>
              <Stat label="Average Customer ROI" value={`${(totalROI || 0).toFixed(1)}%`} />
            </Card>
            <Card>
              <Stat label="Customers Tracked" value={`${roiMetrics?.length || 0}`} />
            </Card>
            <Card>
              <Stat label="Fiscal Year" value={selectedYear.toString()} />
            </Card>
          </>
        )}
      </div>

      {/* Revenue Breakdown */}
      <Card>
        <h2 style={{ marginBottom: '20px' }}>Revenue Sources</h2>
        <div style={{ display: 'grid', gridTemplateColumns: 'repeat(auto-fit, minmax(200px, 1fr))', gap: '15px' }}>
          <div>
            <div style={{ display: 'flex', justifyContent: 'space-between', marginBottom: '8px' }}>
              <span style={{ fontSize: '14px', color: '#666' }}>Procurement Fees (0.5%)</span>
              <span style={{ fontWeight: 'bold' }}>
                ${(revenueBreakdown.procurement || 0).toLocaleString('en-US', { maximumFractionDigits: 0 })}
              </span>
            </div>
            <Meter
              value={revenueBreakdown.procurement || 0}
              max={totalRevenue || 100}
              color="#3b82f6"
              height="8px"
            />
          </div>
          <div>
            <div style={{ display: 'flex', justifyContent: 'space-between', marginBottom: '8px' }}>
              <span style={{ fontSize: '14px', color: '#666' }}>Financing Fees (1-2%)</span>
              <span style={{ fontWeight: 'bold' }}>
                ${(revenueBreakdown.financing || 0).toLocaleString('en-US', { maximumFractionDigits: 0 })}
              </span>
            </div>
            <Meter
              value={revenueBreakdown.financing || 0}
              max={totalRevenue || 100}
              color="#10b981"
              height="8px"
            />
          </div>
          <div>
            <div style={{ display: 'flex', justifyContent: 'space-between', marginBottom: '8px' }}>
              <span style={{ fontSize: '14px', color: '#666' }}>Marketplace Fees (2-3%)</span>
              <span style={{ fontWeight: 'bold' }}>
                ${(revenueBreakdown.marketplace || 0).toLocaleString('en-US', { maximumFractionDigits: 0 })}
              </span>
            </div>
            <Meter
              value={revenueBreakdown.marketplace || 0}
              max={totalRevenue || 100}
              color="#f59e0b"
              height="8px"
            />
          </div>
          <div>
            <div style={{ display: 'flex', justifyContent: 'space-between', marginBottom: '8px' }}>
              <span style={{ fontSize: '14px', color: '#666' }}>Tariff Savings Share</span>
              <span style={{ fontWeight: 'bold' }}>
                ${(revenueBreakdown.tariff || 0).toLocaleString('en-US', { maximumFractionDigits: 0 })}
              </span>
            </div>
            <Meter
              value={revenueBreakdown.tariff || 0}
              max={totalRevenue || 100}
              color="#8b5cf6"
              height="8px"
            />
          </div>
          <div>
            <div style={{ display: 'flex', justifyContent: 'space-between', marginBottom: '8px' }}>
              <span style={{ fontSize: '14px', color: '#666' }}>Logistics Savings Share</span>
              <span style={{ fontWeight: 'bold' }}>
                ${(revenueBreakdown.logistics || 0).toLocaleString('en-US', { maximumFractionDigits: 0 })}
              </span>
            </div>
            <Meter
              value={revenueBreakdown.logistics || 0}
              max={totalRevenue || 100}
              color="#ec4899"
              height="8px"
            />
          </div>
        </div>
      </Card>

      {/* Navigation */}
      <div style={{ marginTop: '30px', display: 'flex', gap: '15px' }}>
        <Link href="/dashboard/supply-chain/revenue">
          <a style={{ padding: '10px 20px', backgroundColor: '#3b82f6', color: 'white', borderRadius: '6px', textDecoration: 'none' }}>
            View Revenue Tracking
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
