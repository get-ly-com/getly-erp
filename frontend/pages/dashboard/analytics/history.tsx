import { useEffect, useState } from 'react';
import AnalyticsNav, { Attention, ChartTable, Sparkline } from '@/components/AnalyticsNav';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import AppShell from '@/components/AppShell';
import Icon from '@/components/Icon';
import Skeleton from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import Segmented from '@/components/ui/Segmented';
import a from '@/styles/analytics.module.css';
import { api, formatDate, money, today } from '@/lib/api';
import { downloadCsv } from '@/lib/csv';

export default function History() {
  return <AppShell><HistoryApp /></AppShell>;
}

// Numbers that only exist "as of today", so a copy is kept each day.
// upIsGood says which way is good news; undefined means neither way needs action.
const NUMBERS: { key: string; label: string; money: boolean; upIsGood?: boolean }[] = [
  { key: 'outstanding', label: 'Still to collect from customers', money: true },
  { key: 'overdue', label: 'Overdue from customers', money: true, upIsGood: false },
  { key: 'pipeline', label: 'Open pipeline', money: true, upIsGood: true },
  { key: 'pipeline_weighted', label: 'Pipeline, weighted by chance', money: true, upIsGood: true },
  { key: 'open_deals', label: 'Open deals', money: false, upIsGood: true },
  { key: 'open_leads', label: 'Open leads', money: false, upIsGood: true },
  { key: 'stock_value', label: 'Stock value', money: true },
  { key: 'low_stock', label: 'Items low or out of stock', money: false, upIsGood: false },
  { key: 'headcount', label: 'People employed', money: false },
  { key: 'open_chats', label: 'Open chats', money: false, upIsGood: false }
];

const RANGES = [
  { value: '30', label: '30 days' },
  { value: '90', label: '90 days' },
  { value: '180', label: '6 months' },
  { value: '365', label: '1 year' }
];

function HistoryApp() {
  const [days, setDays] = useState(90);
  const [data, setData] = useState<any>(null);
  const [error, setError] = useState('');
  const [attempt, setAttempt] = useState(0);
  const [loading, setLoading] = useState(true);
  const [view, setView] = useState<'all' | 'worse'>('all');

  useEffect(() => {
    let live = true;
    setLoading(true);
    api.get(`/api/analytics/history?days=${days}`)
      .then((result) => {
        if (!live) return;
        setData(result);
        setError('');
      })
      .catch((err) => live && setError(err.message))
      .finally(() => live && setLoading(false));
    return () => { live = false; };
  }, [days, attempt]);

  if (!data) return <div className={`stack ${a.touch}`}><AnalyticsNav />{error ? <ErrorNotice message={error} onRetry={() => { setError(''); setAttempt((n) => n + 1); }} /> : <div className="chart-grid" aria-busy="true" aria-label="Loading history">{[0, 1, 2, 3].map((n) => <div key={n} className="card"><Skeleton width="55%" height={12} /><Skeleton width="40%" height={24} style={{ marginTop: 8 }} /><Skeleton height={60} radius={8} style={{ marginTop: 10 }} /></div>)}</div>}</div>;

  // Stored days plus today's live numbers at the end
  const points = [...data.days, { day: today(), numbers: data.today }];
  const show = (item: typeof NUMBERS[number], value: number) =>
    (item.money ? money(value, data.currency) : Number(value).toLocaleString());

  const download = () => { saveCsv(); toast.success('CSV downloaded'); };
  const saveCsv = () => downloadCsv(`daily-numbers-${today()}.csv`, [
    ['Day', ...NUMBERS.map((item) => item.label)],
    ...points.map((point: any) => [point.day, ...NUMBERS.map((item) => Number(point.numbers[item.key] ?? 0))])
  ]);

  // How each number moved over the range, and whether that was the wrong way
  const moves = NUMBERS.map((item) => {
    const series = points.map((point: any) => ({ day: point.day, value: Number(point.numbers[item.key] ?? 0) }));
    const first = series[0]?.value ?? 0;
    const now = series[series.length - 1]?.value ?? 0;
    const moved = now - first;
    const worse = series.length > 1 && item.upIsGood !== undefined && moved !== 0 && (moved > 0) !== item.upIsGood;
    return { item, series, first, now, moved, worse };
  });
  const worse = moves.filter((m) => m.worse);
  const shown = view === 'worse' ? worse : moves;
  const since = points.length > 1 ? formatDate(points[0].day) : null;

  return (
    <div className={`stack ${a.touch}`}>
      <AnalyticsNav />
      <div className="page-head">
        <div>
          <h1>History</h1>
          {since ? (
            <p className={a.headline}>
              <span>Since {since}</span>
              <strong>{worse.length ? `${worse.length} of ${NUMBERS.length} moved the wrong way` : 'Nothing moved the wrong way'}</strong>
              <span>A copy of these numbers is saved every night, so you can see how they moved.</span>
            </p>
          ) : (
            <p className="muted">
              Some numbers, like money owed or the open pipeline, only exist as of today. A copy is saved every night so you can
              see how they moved. History starts on the day this was turned on.
            </p>
          )}
        </div>
        <div className="report-filters">
          <Segmented label="Range" value={String(days)} onChange={(v) => setDays(Number(v))} options={RANGES} />
          <button onClick={download}><Icon name="import" size={14} />Download CSV</button>
        </div>
      </div>
      {error && <ErrorNotice message={error} onRetry={() => setAttempt((n) => n + 1)} />}
      <p className="sr-only" role="status" aria-live="polite">{loading ? 'Loading…' : `Showing the last ${days} days.`}</p>
      {loading && <p className={a.busy} aria-hidden="true">Updating…</p>}

      {since && (
        <Attention clear="Every number held steady or moved the right way in this range."
          items={worse.map((m) => ({
            key: m.item.key, tone: 'warn', flag: m.moved > 0 ? 'Up' : 'Down',
            text: <>{m.item.label}: {m.moved > 0 ? 'up' : 'down'} <b className="tabular">{show(m.item, Math.abs(m.moved))}</b> to {show(m.item, m.now)}</>
          }))} />
      )}

      <Segmented label="Show numbers" value={view} onChange={setView}
        options={[{ value: 'all', label: `All ${moves.length}` }, { value: 'worse', label: `Wrong way ${worse.length}` }]} />

      {shown.length === 0 ? (
        <div className="card"><EmptyState compact tone="done" icon="inbox" title="Nothing moved the wrong way" line="Every number held steady or improved in this range." action={{ label: 'Show all numbers', onClick: () => setView('all') }} /></div>
      ) : (
        <div className="chart-grid">
          {shown.map(({ item, series, moved, now, worse: bad }) => (
            <div key={item.key} className="card">
              <div className="stat-label">{item.label}</div>
              <div className="stat-value tabular">{show(item, now)}</div>
              {series.length > 1 && (
                <div className={a.tileFoot}>
                  <span className={`${a.delta} ${bad ? a.bad : ''}`}>{moved === 0 ? 'No change' : `${moved > 0 ? '↑' : '↓'} ${show(item, Math.abs(moved))}`}</span>
                  since {formatDate(series[0].day)}{bad && <span className={a.word}>Wrong way</span>}
                </div>
              )}
              <Sparkline points={series} label={`${item.label} over the last ${days} days`} format={(n) => show(item, n)} />
            </div>
          ))}
        </div>
      )}
      <ChartTable caption="Daily numbers" head={['Day', ...NUMBERS.map((n) => n.label)]}
        rows={points.slice().reverse().map((point: any) => [formatDate(point.day), ...NUMBERS.map((item) => show(item, Number(point.numbers[item.key] ?? 0)))])} />
      <p className="muted">{data.days.length} saved {data.days.length === 1 ? 'day' : 'days'} in this range, plus today. Amounts are in {data.currency}.</p>
    </div>
  );
}
