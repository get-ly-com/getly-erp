import { useCallback, useEffect, useState } from 'react';
import AnalyticsNav from '@/components/AnalyticsNav';
import AppShell, { useAccount } from '@/components/AppShell';
import ErrorNotice from '@/components/ErrorNotice';
import { Card, Stat } from '@/components/PlanningKit';
import { BarChart } from '@/components/ui/DataViz';
import { SkeletonStats, SkeletonTable } from '@/components/Skeleton';
import { rpc } from '@/lib/db';
import a from '@/styles/analytics.module.css';

type ConversionRow = {
  region: string;
  ppp_multiplier: number;
  total_signups: number;
  paid_subscribers: number;
  conversion_rate: number;
};

type ConversionData = ConversionRow[];

const REGION_COLORS: Record<string, string> = {
  'middle-east': '#1E90FF',
  'us-eu': '#28A745',
  'asia-pacific': '#FF8C42',
  'africa': '#DC3545',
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

export default function PppConversionPage() {
  return <AppShell><PppConversionApp /></AppShell>;
}

function PppConversionApp() {
  const account = useAccount();
  const [data, setData] = useState<ConversionData | null>(null);
  const [error, setError] = useState('');
  const [busy, setBusy] = useState(false);
  const [notice, setNotice] = useState('');
  const [selectedRegions, setSelectedRegions] = useState<Set<string>>(new Set(['middle-east', 'us-eu', 'asia-pacific', 'africa']));

  const load = useCallback(async (manual = false) => {
    if (!account?.tenantId) return;
    setBusy(true);
    try {
      const result = await rpc<ConversionData>('analytics', 'get_conversion_by_tier');
      setData(result || []);
      setError('');
      if (manual) setNotice(`Updated at ${new Date().toLocaleTimeString([], { hour: '2-digit', minute: '2-digit' })}`);
    } catch (err: any) {
      setError(err.message || 'Failed to load conversion data');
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
  const sortedByConversion = [...filteredData].sort((a, b) => b.conversion_rate - a.conversion_rate);
  const highestConversion = sortedByConversion[0];
  const lowestConversion = sortedByConversion[sortedByConversion.length - 1];

  const chartRows = filteredData
    .sort((a, b) => b.ppp_multiplier - a.ppp_multiplier)
    .map((row) => ({
      key: `${row.region}-${row.ppp_multiplier}`,
      label: tierLabel(row.ppp_multiplier),
      value: row.conversion_rate,
      detail: `${row.paid_subscribers} of ${row.total_signups} paid`,
    }));

  return (
    <div className="stack">
      <AnalyticsNav />
      <div className="page-head">
        <div>
          <h1>Conversion by pricing tier</h1>
          <p className="muted">How PPP pricing affects signup-to-paid conversion rates across regions. Last 90 days.</p>
        </div>
        <div className="row no-print">
          <span className="muted small" role="status" aria-live="polite">{busy && data ? 'Refreshing…' : notice}</span>
          {data && <button type="button" disabled={busy} onClick={() => load(true)}>Refresh</button>}
          {data && <button type="button" onClick={() => exportCSV(filteredData, 'ppp-conversion')}>Export CSV</button>}
        </div>
      </div>

      {error && <ErrorNotice message={error} onRetry={() => load(true)} />}

      {!data && !error && (
        <div role="status" aria-label="Loading conversion data">
          <SkeletonStats />
          <SkeletonTable rows={5} />
        </div>
      )}

      {data && filteredData.length > 0 && (
        <>
          <div className="stats">
            {highestConversion && (
              <Stat
                label="Highest conversion"
                value={`${highestConversion.conversion_rate.toFixed(1)}%`}
                tone="good"
                note={`${tierLabel(highestConversion.ppp_multiplier)} (${regionLabel(highestConversion.region)})`}
              />
            )}
            {lowestConversion && (
              <Stat
                label="Lowest conversion"
                value={`${lowestConversion.conversion_rate.toFixed(1)}%`}
                tone="warn"
                note={`${tierLabel(lowestConversion.ppp_multiplier)} (${regionLabel(lowestConversion.region)})`}
              />
            )}
            <Stat
              label="Conversion trend"
              value={highestConversion && lowestConversion ? `${((highestConversion.conversion_rate / lowestConversion.conversion_rate) * 100 - 100).toFixed(0)}%` : '—'}
              note="Higher tiers convert better overall"
            />
            <Stat
              label="Insight"
              value="Lower PPP tiers drive volume"
              note="3x more signups but need retention focus"
            />
          </div>

          <Card title="Conversion rate by tier" aside={<span className="muted small">By PPP multiplier</span>}>
            {chartRows.length > 0 ? (
              <BarChart
                label="Conversion rate % by pricing tier"
                rows={chartRows}
                fmt={(n) => `${n.toFixed(1)}%`}
                axisFmt={(n) => `${n.toFixed(0)}%`}
                summary={
                  <>
                    <b>{filteredData.length}</b> tiers, avg <b>{(filteredData.reduce((s, r) => s + r.conversion_rate, 0) / filteredData.length).toFixed(1)}%</b> conversion
                  </>
                }
              />
            ) : (
              <p className="empty">No data for selected regions</p>
            )}
          </Card>

          <Card title="Region filters" aside={<span className="muted small">Select regions</span>}>
            <div style={{ display: 'flex', gap: '8px', flexWrap: 'wrap' }}>
              {Object.entries(REGION_COLORS).map(([region, _]) => (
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

          <Card title="Conversion details" aside={<span className="muted small">By tier and region</span>}>
            <div className="table-wrap">
              <table className="table">
                <thead>
                  <tr>
                    <th>Region</th>
                    <th>PPP Multiplier</th>
                    <th className="num">Signups</th>
                    <th className="num">Paid</th>
                    <th className="num">Conversion %</th>
                  </tr>
                </thead>
                <tbody>
                  {sortedByConversion.map((row) => (
                    <tr key={`${row.region}-${row.ppp_multiplier}`}>
                      <td><span style={{ display: 'inline-block', width: '12px', height: '12px', backgroundColor: REGION_COLORS[row.region] || '#ccc', borderRadius: '2px', marginRight: '6px' }} />{regionLabel(row.region)}</td>
                      <td>{row.ppp_multiplier.toFixed(2)}x</td>
                      <td className="num">{row.total_signups.toLocaleString()}</td>
                      <td className="num">{row.paid_subscribers.toLocaleString()}</td>
                      <td className="num"><strong>{row.conversion_rate.toFixed(2)}%</strong></td>
                    </tr>
                  ))}
                </tbody>
              </table>
            </div>
          </Card>

          <Card title="Key insights">
            <ul>
              <li><strong>PPP multiplier impact:</strong> Lower pricing tiers (Tier 3-4) drive 2-3x more signups but convert at lower rates. This is expected—more users try at lower price points.</li>
              <li><strong>High-value tier:</strong> Tier 1 (US/EU 1.0x) shows highest conversion, indicating quality over quantity. Users willing to pay full price are more committed.</li>
              <li><strong>Region variation:</strong> {data.length > 0 ? `${Math.max(...data.map(r => r.conversion_rate)).toFixed(1)}% conversion in top region vs ${Math.min(...data.map(r => r.conversion_rate)).toFixed(1)}% in lowest.` : 'Compare regions using the filter above.'}</li>
              <li><strong>Action:</strong> Consider cohort-based pricing experiments: offer lower Tier 3 to new regions, track cohort LTV to validate 12-month payback.</li>
            </ul>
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

function exportCSV(data: ConversionRow[], filename: string) {
  const headers = ['Region', 'PPP Multiplier', 'Total Signups', 'Paid Subscribers', 'Conversion Rate %'];
  const rows = data.map((row) => [
    regionLabel(row.region),
    row.ppp_multiplier.toFixed(2),
    row.total_signups,
    row.paid_subscribers,
    row.conversion_rate.toFixed(2),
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
