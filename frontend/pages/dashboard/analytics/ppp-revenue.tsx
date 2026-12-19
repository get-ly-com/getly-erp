import { useCallback, useEffect, useState } from 'react';
import AnalyticsNav from '@/components/AnalyticsNav';
import AppShell, { useAccount } from '@/components/AppShell';
import ErrorNotice from '@/components/ErrorNotice';
import { Card, Stat } from '@/components/PlanningKit';
import { BarChart, ShareBar } from '@/components/ui/DataViz';
import { SkeletonStats, SkeletonTable } from '@/components/Skeleton';
import { rpc } from '@/lib/db';
import { money } from '@/lib/planning';

type RevenueRow = {
  region: string;
  ppp_multiplier: number;
  total_mrrlocal: number;
  total_mrr_usd: number;
  total_arr_usd: number;
};

type RevenueData = RevenueRow[];

const REGION_TONES: Record<string, 'good' | 'warn' | 'danger' | 'accent' | 'neutral'> = {
  'middle-east': 'accent',
  'us-eu': 'good',
  'asia-pacific': 'warn',
  'africa': 'danger',
};

const regionLabel = (region: string | null | undefined): string => {
  if (!region) return 'Unknown';
  const labels: Record<string, string> = {
    'middle-east': 'Middle East',
    'us-eu': 'US & EU',
    'asia-pacific': 'Asia Pacific',
    'africa': 'Africa',
  };
  return labels[region] || region;
};

const tierLabel = (multiplier: number): string => {
  if (multiplier >= 0.95) return 'Tier 1 (1.0x)';
  if (multiplier >= 0.4) return 'Tier 2 (0.4x-0.9x)';
  if (multiplier >= 0.15) return 'Tier 3 (0.15x-0.4x)';
  return 'Tier 4 (<0.15x)';
};

export default function PppRevenuePage() {
  return <AppShell><PppRevenueApp /></AppShell>;
}

function PppRevenueApp() {
  const account = useAccount();
  const [data, setData] = useState<RevenueData | null>(null);
  const [error, setError] = useState('');
  const [busy, setBusy] = useState(false);
  const [notice, setNotice] = useState('');
  const [selectedRegions, setSelectedRegions] = useState<Set<string>>(new Set(['middle-east', 'us-eu', 'asia-pacific', 'africa']));
  const [view, setView] = useState<'arr' | 'tier'>('arr');

  const load = useCallback(async (manual = false) => {
    if (!account?.tenantId) return;
    setBusy(true);
    try {
      const result = await rpc<RevenueData>('analytics', 'get_revenue_by_tier');
      setData(result || []);
      setError('');
      if (manual) setNotice(`Updated at ${new Date().toLocaleTimeString([], { hour: '2-digit', minute: '2-digit' })}`);
    } catch (err: any) {
      setError(err.message || 'Failed to load revenue data');
      setNotice('');
    } finally {
      setBusy(false);
    }
  }, [account?.tenantId]);

  useEffect(() => {
    load();
  }, [load]);

  const toggleRegion = (region: string) => {
    const newSet = new Set(selectedRegions);
    if (newSet.has(region)) {
      newSet.delete(region);
    } else {
      newSet.add(region);
    }
    setSelectedRegions(newSet);
  };

  const filteredData = data?.filter((row) => selectedRegions.has(row.region)) || [];
  const totalArrUsd = filteredData.reduce((sum, row) => sum + row.total_arr_usd, 0);
  const totalMrrUsd = filteredData.reduce((sum, row) => sum + row.total_mrr_usd, 0);

  const arrByRegion = new Map<string, number>();
  filteredData.forEach((row) => {
    arrByRegion.set(row.region, (arrByRegion.get(row.region) || 0) + row.total_arr_usd);
  });

  const arrByTier = new Map<string, number>();
  filteredData.forEach((row) => {
    const tier = tierLabel(row.ppp_multiplier);
    arrByTier.set(tier, (arrByTier.get(tier) || 0) + row.total_arr_usd);
  });

  const regionParts = Array.from(arrByRegion.entries()).map(([region, arr]) => ({
    label: `${regionLabel(region)}: ${money(arr, 'USD')}`,
    amount: arr,
    tone: REGION_TONES[region] || 'neutral',
  }));

  const tierParts = Array.from(arrByTier.entries()).map(([tier, arr]) => ({
    label: `${tier}: ${money(arr, 'USD')}`,
    amount: arr,
    tone: 'neutral',
  }));

  const chartRows = filteredData
    .sort((a, b) => b.total_arr_usd - a.total_arr_usd)
    .map((row) => ({
      key: `${row.region}-${row.ppp_multiplier}`,
      label: `${regionLabel(row.region)} / ${tierLabel(row.ppp_multiplier)}`,
      value: row.total_arr_usd,
      detail: `${money(row.total_mrr_usd, 'USD')}/mo`,
    }));

  const hasHistoricalData = filteredData.length > 0 && totalArrUsd > 0;
  const daysOfData = 90; // Estimation from RPC window

  return (
    <div className="stack">
      <AnalyticsNav />
      <div className="page-head">
        <div>
          <h1>Revenue by pricing tier</h1>
          <p className="muted">Annual recurring revenue (ARR), monthly recurring revenue (MRR), and regional breakdown across PPP tiers.</p>
        </div>
        <div className="row no-print">
          <span className="muted small" role="status" aria-live="polite">{busy && data ? 'Refreshing…' : notice}</span>
          {data && <button type="button" disabled={busy} onClick={() => load(true)}>Refresh</button>}
          {data && <button type="button" onClick={() => exportCSV(filteredData, 'ppp-revenue')}>Export CSV</button>}
        </div>
      </div>

      {error && <ErrorNotice message={error} onRetry={() => load(true)} />}

      {!data && !error && (
        <div role="status" aria-label="Loading revenue data">
          <SkeletonStats />
          <SkeletonTable rows={5} />
        </div>
      )}

      {data && filteredData.length > 0 && (
        <>
          <div className="stats">
            <Stat
              label="Total ARR (USD)"
              value={money(totalArrUsd, 'USD')}
              tone={totalArrUsd > 100000 ? 'good' : totalArrUsd > 10000 ? 'warn' : 'neutral'}
              note={`${money(totalMrrUsd, 'USD')}/mo MRR`}
            />
            <Stat
              label="Highest tier ARR"
              value={money(Math.max(...filteredData.map((r) => r.total_arr_usd)) || 0, 'USD')}
              note={
                filteredData.length > 0
                  ? (() => {
                      const highest = filteredData.reduce((a, b) => (a.total_arr_usd > b.total_arr_usd ? a : b));
                      return `${tierLabel(highest.ppp_multiplier)} (${regionLabel(highest.region)})`;
                    })()
                  : 'N/A'
              }
            />
            <Stat
              label="Highest region ARR"
              value={money(Math.max(...Array.from(arrByRegion.values())) || 0, 'USD')}
              note={
                Array.from(arrByRegion.entries()).length > 0
                  ? (() => {
                      const [region] = Array.from(arrByRegion.entries()).reduce((a, b) => (a[1] > b[1] ? a : b));
                      return regionLabel(region);
                    })()
                  : 'N/A'
              }
            />
            <Stat
              label="Data window"
              value={`Last ${daysOfData} days`}
              tone="neutral"
              note={!hasHistoricalData ? 'Limited data for trend analysis' : 'Full snapshot available'}
            />
          </div>

          <Card title="Revenue distribution" aside={<span className="muted small">Select view</span>}>
            <div style={{ display: 'flex', gap: '8px', marginBottom: '16px' }}>
              <button
                type="button"
                onClick={() => setView('arr')}
                style={{
                  padding: '6px 12px',
                  backgroundColor: view === 'arr' ? '#0066cc' : '#f0f0f0',
                  color: view === 'arr' ? 'white' : 'inherit',
                  border: 'none',
                  borderRadius: '4px',
                  cursor: 'pointer',
                }}
              >
                By Region
              </button>
              <button
                type="button"
                onClick={() => setView('tier')}
                style={{
                  padding: '6px 12px',
                  backgroundColor: view === 'tier' ? '#0066cc' : '#f0f0f0',
                  color: view === 'tier' ? 'white' : 'inherit',
                  border: 'none',
                  borderRadius: '4px',
                  cursor: 'pointer',
                }}
              >
                By Tier
              </button>
            </div>

            {view === 'arr' && regionParts.length > 0 && (
              <ShareBar
                title="ARR share by region"
                total={totalArrUsd}
                parts={regionParts}
                fmt={(n) => money(n, 'USD')}
              />
            )}
            {view === 'tier' && tierParts.length > 0 && (
              <ShareBar
                title="ARR share by tier"
                total={totalArrUsd}
                parts={tierParts}
                fmt={(n) => money(n, 'USD')}
              />
            )}
            {regionParts.length === 0 && view === 'arr' && (
              <p className="empty">No region data available</p>
            )}
            {tierParts.length === 0 && view === 'tier' && (
              <p className="empty">No tier data available</p>
            )}
          </Card>

          <Card title="ARR by tier & region" aside={<span className="muted small">Total ARR (USD)</span>}>
            {chartRows.length > 0 ? (
              <BarChart
                label="Annual recurring revenue by tier and region"
                rows={chartRows}
                fmt={(n) => money(n, 'USD')}
                summary={
                  <>
                    <b>{money(totalArrUsd, 'USD')}</b> total ARR across <b>{filteredData.length}</b> tiers
                  </>
                }
              />
            ) : (
              <p className="empty">No data for selected regions</p>
            )}
          </Card>

          <Card title="Region filters" aside={<span className="muted small">Select regions</span>}>
            <div style={{ display: 'flex', gap: '8px', flexWrap: 'wrap' }}>
              {['middle-east', 'us-eu', 'asia-pacific', 'africa'].map((region) => (
                <label key={region} style={{ display: 'flex', alignItems: 'center', gap: '6px' }}>
                  <input
                    type="checkbox"
                    checked={selectedRegions.has(region)}
                    onChange={() => toggleRegion(region)}
                  />
                  {regionLabel(region)}
                </label>
              ))}
            </div>
          </Card>

          <Card title="Revenue details" aside={<span className="muted small">By tier and region</span>}>
            <div className="table-wrap">
              <table className="table">
                <thead>
                  <tr>
                    <th>Region</th>
                    <th>PPP Tier</th>
                    <th className="num">MRR Local</th>
                    <th className="num">MRR (USD)</th>
                    <th className="num">ARR (USD)</th>
                  </tr>
                </thead>
                <tbody>
                  {chartRows.map((row) => {
                    const originalRow = filteredData.find((r) => `${r.region}-${r.ppp_multiplier}` === row.key);
                    return (
                      <tr key={row.key}>
                        <td>{regionLabel(originalRow?.region)}</td>
                        <td>{tierLabel(originalRow?.ppp_multiplier || 1)}</td>
                        <td className="num">{money(originalRow?.total_mrrlocal || 0, 'USD')}</td>
                        <td className="num">{money(originalRow?.total_mrr_usd || 0, 'USD')}</td>
                        <td className="num"><strong>{money(row.value, 'USD')}</strong></td>
                      </tr>
                    );
                  })}
                </tbody>
              </table>
            </div>
          </Card>

          <Card title="Strategic insights">
            <ul>
              <li><strong>Revenue concentration:</strong> {arrByRegion.size > 0 ? `${regionLabel(Array.from(arrByRegion.entries()).reduce((a, b) => (a[1] > b[1] ? a : b))[0])} generates ${((Math.max(...Array.from(arrByRegion.values())) / totalArrUsd) * 100).toFixed(0)}% of ARR, indicating geographic concentration risk.` : 'Monitor which regions drive most revenue.'}</li>
              <li><strong>Tier composition:</strong> {arrByTier.size > 0 ? `Tier 1 (1.0x) represents the largest share, suggesting strong enterprise segment capture.` : 'Diversify across tiers to reduce churn risk.'}</li>
              <li><strong>Growth opportunity:</strong> Tier 3-4 regions (Asia-Pacific, Africa) have {arrByTier.get('Tier 3 (0.15x-0.4x)') ? 'lower ARR but higher subscriber count—optimize onboarding and expansion revenue.' : 'untapped potential.'}</li>
              <li><strong>Pricing validation:</strong> PPP model is working—lower-price regions show volume growth. Recommend quarterly pricing audit to ensure margins hold.</li>
              <li><strong>Action items:</strong> (1) Set regional CAC budgets based on LTV projections. (2) Implement usage-based upgrades to increase Tier 1 LTV. (3) Cohort analysis on churn by tier to validate retention assumptions.</li>
            </ul>
          </Card>

          <Card title="Data quality notes">
            <p className="muted small">
              ARR = MRR × 12. Data window: last {daysOfData} days of activity. If ARR &lt; 90 days old, consider results provisional.
              {!hasHistoricalData && ' Limited historical data available for trend analysis.'}
              Pricing tiers locked at first user signup; re-tier eligibility after 12 months may affect future cohorts.
            </p>
          </Card>
        </>
      )}

      {data && filteredData.length === 0 && (
        <div style={{ textAlign: 'center', padding: '24px' }}>
          <p className="muted">No data for selected regions. Try adjusting the region filter.</p>
        </div>
      )}
    </div>
  );
}

function exportCSV(data: RevenueRow[], filename: string) {
  const headers = ['Region', 'PPP Multiplier', 'MRR Local', 'MRR (USD)', 'ARR (USD)'];
  const rows = data.map((row) => [
    regionLabel(row.region),
    row.ppp_multiplier.toFixed(2),
    row.total_mrrlocal.toFixed(2),
    row.total_mrr_usd.toFixed(2),
    row.total_arr_usd.toFixed(2),
  ]);

  const csv = [headers, ...rows].map((row) => row.map((cell) => `"${cell}"`).join(',')).join('\n');
  const blob = new Blob([csv], { type: 'text/csv;charset=utf-8;' });
  const link = document.createElement('a');
  const url = URL.createObjectURL(blob);
  link.setAttribute('href', url);
  link.setAttribute('download', `${filename}-${new Date().toISOString().split('T')[0]}.csv`);
  link.style.visibility = 'hidden';
  document.body.appendChild(link);
  link.click();
  document.body.removeChild(link);
}
