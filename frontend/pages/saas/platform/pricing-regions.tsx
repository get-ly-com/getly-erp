import { useState, useEffect } from 'react';
import AppShell, { useAccount } from '@/components/AppShell';
import ErrorNotice from '@/components/ErrorNotice';
import { toast } from '@/components/Toast';
import { SkeletonStats, SkeletonTable } from '@/components/Skeleton';
import { formatDate } from '@/lib/api';
import { rpc } from '@/lib/db';
import styles from '@/styles/core.module.css';
import EmptyState from '@/components/EmptyState';
import Link from 'next/link';

export default function PricingRegions() {
  return <AppShell><PricingRegionsApp /></AppShell>;
}

type RegionData = {
  region: string;
  country_code: string;
  plan_key: string;
  local_currency: string;
  local_price: number;
  ppp_multiplier: number;
  total_subscribers: number;
  conversion_rate: number;
  avg_lifetime_value_usd: number;
};

type ConversionMetric = {
  region: string;
  ppp_multiplier: number;
  total_signups: number;
  paid_subscribers: number;
  conversion_rate: number;
};

type LtvMetric = {
  region: string;
  ppp_multiplier: number;
  total_subscribers: number;
  avg_lifetime_value_usd: number;
  avg_mrr_local_currency: number;
  currency_code: string;
};

const REGIONS = ['middle-east', 'us-eu', 'asia-pacific', 'africa'];
const REGION_LABELS: Record<string, string> = {
  'middle-east': '🌍 Middle East',
  'us-eu': '🌎 US & EU',
  'asia-pacific': '🌏 Asia-Pacific',
  'africa': '🌍 Africa'
};

const REGION_COLORS: Record<string, string> = {
  'middle-east': '#10b981',
  'us-eu': '#3b82f6',
  'asia-pacific': '#f59e0b',
  'africa': '#ef4444'
};

function PricingRegionsApp() {
  const account = useAccount();
  const [selectedRegion, setSelectedRegion] = useState<string | null>(null);
  const [conversionMetrics, setConversionMetrics] = useState<ConversionMetric[] | null>(null);
  const [ltvMetrics, setLtvMetrics] = useState<LtvMetric[] | null>(null);
  const [error, setError] = useState('');

  const canManage = !!account?.isManager;

  const loadData = async () => {
    try {
      setError('');
      const conversions = await rpc<ConversionMetric[]>('sysadmin', 'get_conversion_by_tier') || [];
      setConversionMetrics(conversions);

      const ltv = await rpc<LtvMetric[]>('sysadmin', 'get_ltv_by_tier') || [];
      setLtvMetrics(ltv);
    } catch (err: any) {
      setError(err.message);
    }
  };

  useEffect(() => {
    loadData();
  }, []);

  if (!canManage) {
    return (
      <div className="stack">
        <ErrorNotice
          title="Access denied"
          message="Only managers can access pricing insights"
        />
      </div>
    );
  }

  const regionMetrics = conversionMetrics?.filter(m => !selectedRegion || m.region === selectedRegion) || [];
  const regionLtv = ltvMetrics?.filter(m => !selectedRegion || m.region === selectedRegion) || [];

  return (
    <div className="stack">
      <div className="page-head">
        <div>
          <h1>PPP Pricing by Region</h1>
          <p className="muted">Regional pricing analysis with conversion and LTV metrics. Click to drill down.</p>
        </div>
        <Link href="/saas/platform/pricing-management">
          <button className="ghost">← Pricing Management</button>
        </Link>
      </div>

      {error && <ErrorNotice title="Load error" message={error} onRetry={loadData} />}

      {!conversionMetrics || !ltvMetrics ? (
        <SkeletonStats count={4} />
      ) : (
        <>
          {/* Region Overview Cards */}
          <div style={{
            display: 'grid',
            gridTemplateColumns: 'repeat(auto-fit, minmax(250px, 1fr))',
            gap: '1rem'
          }}>
            {selectedRegion === null ? (
              REGIONS.map(region => {
                const conversion = conversionMetrics?.find(m => m.region === region);
                const ltv = ltvMetrics?.find(m => m.region === region);
                return (
                  <div
                    key={region}
                    className="card"
                    onClick={() => setSelectedRegion(region)}
                    style={{
                      cursor: 'pointer',
                      borderLeft: `4px solid ${REGION_COLORS[region]}`,
                      transition: 'all 0.2s ease'
                    }}
                    onMouseEnter={(e) => {
                      (e.currentTarget as HTMLElement).style.boxShadow = '0 4px 12px rgba(0,0,0,0.1)';
                    }}
                    onMouseLeave={(e) => {
                      (e.currentTarget as HTMLElement).style.boxShadow = '';
                    }}
                  >
                    <div style={{ marginBottom: '0.5rem' }}>
                      <strong>{REGION_LABELS[region]}</strong>
                    </div>
                    <div style={{
                      display: 'grid',
                      gridTemplateColumns: '1fr 1fr',
                      gap: '1rem',
                      marginTop: '1rem'
                    }}>
                      <div>
                        <div className="muted small">Conversion</div>
                        <div style={{ fontSize: '1.25rem', fontWeight: 'bold', color: REGION_COLORS[region] }}>
                          {conversion?.conversion_rate.toFixed(1)}%
                        </div>
                      </div>
                      <div>
                        <div className="muted small">Avg LTV</div>
                        <div style={{ fontSize: '1.25rem', fontWeight: 'bold', color: REGION_COLORS[region] }}>
                          ${ltv?.avg_lifetime_value_usd.toFixed(0)}
                        </div>
                      </div>
                    </div>
                    <div className="muted small" style={{ marginTop: '0.75rem' }}>
                      {conversion?.total_signups} signups • {conversion?.paid_subscribers} paid
                    </div>
                  </div>
                );
              })
            ) : (
              <>
                <div
                  className="card"
                  onClick={() => setSelectedRegion(null)}
                  style={{
                    cursor: 'pointer',
                    borderLeft: `4px solid #9ca3af`,
                    background: '#f3f4f6'
                  }}
                >
                  <strong>← Back to regions</strong>
                </div>
                {(() => {
                  const conversion = conversionMetrics?.find(m => m.region === selectedRegion);
                  const ltv = ltvMetrics?.find(m => m.region === selectedRegion);
                  return (
                    <>
                      <div className="card" style={{ borderLeft: `4px solid ${REGION_COLORS[selectedRegion!]}` }}>
                        <div className="muted small">Conversion Rate</div>
                        <div style={{ fontSize: '1.5rem', fontWeight: 'bold', color: REGION_COLORS[selectedRegion!] }}>
                          {conversion?.conversion_rate.toFixed(1)}%
                        </div>
                        <div className="muted small" style={{ marginTop: '0.5rem' }}>
                          {conversion?.paid_subscribers} / {conversion?.total_signups} signups
                        </div>
                      </div>
                      <div className="card" style={{ borderLeft: `4px solid ${REGION_COLORS[selectedRegion!]}` }}>
                        <div className="muted small">Avg Lifetime Value</div>
                        <div style={{ fontSize: '1.5rem', fontWeight: 'bold', color: REGION_COLORS[selectedRegion!] }}>
                          ${ltv?.avg_lifetime_value_usd.toFixed(0)}
                        </div>
                        <div className="muted small" style={{ marginTop: '0.5rem' }}>
                          {ltv?.total_subscribers} active subscribers
                        </div>
                      </div>
                    </>
                  );
                })()}
              </>
            )}
          </div>

          {/* Regional Tier Analysis */}
          <div className="card">
            <div className={styles.head}>
              <div>
                <h2>
                  {selectedRegion ? `${REGION_LABELS[selectedRegion]} Tier Analysis` : 'All Tiers Analysis'}
                </h2>
                <p className="muted small">PPP multiplier performance across all countries in this region.</p>
              </div>
            </div>

            {regionMetrics.length === 0 ? (
              <EmptyState icon="chart" title="No data available" line="Pricing data will appear as users adopt plans" />
            ) : (
              <div style={{ overflowX: 'auto' }}>
                <table style={{ width: '100%', borderCollapse: 'collapse', fontSize: '0.875rem' }}>
                  <thead>
                    <tr style={{ borderBottom: '1px solid #e5e7eb' }}>
                      <th style={{ padding: '0.75rem', textAlign: 'left' }}>PPP Multiplier</th>
                      <th style={{ padding: '0.75rem', textAlign: 'left' }}>Total Signups</th>
                      <th style={{ padding: '0.75rem', textAlign: 'left' }}>Paid Subscribers</th>
                      <th style={{ padding: '0.75rem', textAlign: 'left' }}>Conversion Rate</th>
                      <th style={{ padding: '0.75rem', textAlign: 'left' }}>Health</th>
                    </tr>
                  </thead>
                  <tbody>
                    {regionMetrics
                      .sort((a, b) => b.ppp_multiplier - a.ppp_multiplier)
                      .map((metric) => {
                        const isHealthy = metric.conversion_rate > 5;
                        const isWeak = metric.conversion_rate < 2;
                        return (
                          <tr key={`${metric.region}-${metric.ppp_multiplier}`} style={{ borderBottom: '1px solid #f3f4f6' }}>
                            <td style={{ padding: '0.75rem' }}>
                              <strong>{metric.ppp_multiplier.toFixed(2)}x</strong>
                            </td>
                            <td style={{ padding: '0.75rem' }}>{metric.total_signups}</td>
                            <td style={{ padding: '0.75rem' }}>{metric.paid_subscribers}</td>
                            <td style={{ padding: '0.75rem' }}>
                              <strong style={{
                                color: isHealthy ? '#10b981' : isWeak ? '#ef4444' : '#f59e0b'
                              }}>
                                {metric.conversion_rate.toFixed(1)}%
                              </strong>
                            </td>
                            <td style={{ padding: '0.75rem' }}>
                              <span className={`badge ${isHealthy ? '' : isWeak ? 'danger' : 'warning'}`}>
                                {isHealthy ? '✓ Good' : isWeak ? '⚠ At Risk' : '◐ Monitor'}
                              </span>
                            </td>
                          </tr>
                        );
                      })}
                  </tbody>
                </table>
              </div>
            )}
          </div>

          {/* LTV Analysis */}
          <div className="card">
            <div className={styles.head}>
              <div>
                <h2>Lifetime Value Analysis</h2>
                <p className="muted small">Average revenue per subscriber by tier (12-month window).</p>
              </div>
            </div>

            {regionLtv.length === 0 ? (
              <EmptyState icon="chart" title="No LTV data" line="LTV data appears as subscribers accrue" />
            ) : (
              <div style={{
                display: 'grid',
                gridTemplateColumns: 'repeat(auto-fit, minmax(200px, 1fr))',
                gap: '1rem'
              }}>
                {regionLtv
                  .sort((a, b) => b.avg_lifetime_value_usd - a.avg_lifetime_value_usd)
                  .map((metric) => (
                    <div key={`ltv-${metric.ppp_multiplier}`} className="card" style={{ background: '#f9fafb' }}>
                      <div style={{ marginBottom: '0.5rem' }}>
                        <strong>{metric.ppp_multiplier.toFixed(2)}x</strong> ({metric.currency_code})
                      </div>
                      <div style={{ fontSize: '1.25rem', fontWeight: 'bold', color: '#8b5cf6', marginBottom: '0.5rem' }}>
                        ${metric.avg_lifetime_value_usd.toFixed(0)}
                      </div>
                      <div className="muted small">
                        {metric.total_subscribers} subscribers
                        <br />
                        {metric.avg_mrr_local_currency.toFixed(0)} {metric.currency_code} MRR
                      </div>
                    </div>
                  ))}
              </div>
            )}
          </div>

          {/* Export and Actions */}
          <div className="card" style={{ display: 'flex', gap: '0.5rem', justifyContent: 'flex-end' }}>
            <Link href="/saas/platform/pricing-management">
              <button className="primary">
                Go to Pricing Management
              </button>
            </Link>
          </div>
        </>
      )}
    </div>
  );
}
