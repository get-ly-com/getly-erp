import { useCallback, useEffect, useRef, useState } from 'react';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { Banner, errorText } from '@/components/admin/AdminKit';
import MarketDetail from '@/components/admin/trends/MarketDetail';
import MarketTable from '@/components/admin/trends/MarketTable';
import { type Filter, type Signal, type Trends as Data, SIGNAL, freshness, headline, pick, trendsApi } from '@/lib/platformTrends';

const LOOK_AGAIN_MS = 4_000;
const MAX_LOOKS = 50; // a little over the three minutes the database waits for an answer
const SHOWN = 25;
const FILTERS: (Signal | 'all')[] = ['all', 'go', 'prepare', 'watch', 'lawyer', 'unknown'];

export default function Trends() {
  const [data, setData] = useState<Data | null>(null);
  const [error, setError] = useState('');
  const [fetching, setFetching] = useState(false);
  const [filter, setFilter] = useState<Filter>({ signal: 'all', region: '', search: '' });
  const [all, setAll] = useState(false);
  const [open, setOpen] = useState<string | null>(null);
  const here = useRef(true);
  useEffect(() => { here.current = true; return () => { here.current = false; }; }, []);

  const load = useCallback(async (): Promise<Data | null> => {
    try {
      const next = await trendsApi.load();
      if (here.current) { setData(next); setError(''); }
      return next;
    } catch (err) {
      if (here.current) setError(errorText(err));
      return null;
    }
  }, []);

  // Asks for new figures, or only reads the ones already on their way, until all have come
  const getFigures = useCallback(async (start: boolean) => {
    setFetching(true);
    try {
      let left = await trendsApi.refresh(start);
      for (let look = 0; left > 0 && look < MAX_LOOKS && here.current; look += 1) {
        await new Promise((done) => { setTimeout(done, LOOK_AGAIN_MS); });
        if (here.current) left = await trendsApi.refresh(false);
      }
      if (!here.current) return;
      const next = await load();
      if (!here.current || !next) return;
      if (left > 0) toast.error('The World Bank is slow. Open this page again in a few minutes.');
      else if (next.fetches.some((f) => f.error)) toast.error('Some figures could not be updated');
      else toast.success('The figures are up to date');
    } catch (err) { if (here.current) toast.error(errorText(err)); } finally { if (here.current) setFetching(false); }
  }, [load]);

  // Someone may have left the page while figures were on their way: carry on reading them
  useEffect(() => { load().then((first) => { if (here.current && first?.fetches.some((f) => f.waiting)) getFigures(false); }); }, [load, getFigures]);

  if (!data) return error ? <ErrorNotice title="We couldn’t load Trends" message={error} onRetry={load} /> : <SkeletonTable rows={8} />;
  const fresh = freshness(data.fetches);
  if (!data.fetches.some((f) => f.ok_at)) return (
    <div className="stack">
      {fresh.problem && <Banner tone="warn">{fresh.problem}</Banner>}
      <EmptyState icon="analytics" title="No figures yet" line="Get the latest growth, new-company and economy figures for every country from the World Bank. It takes about half a minute."
        action={{ label: fetching ? 'Getting the figures' : 'Get the figures', onClick: () => { if (!fetching) getFigures(true); } }} />
    </div>
  );

  const rows = pick(data.markets, filter);
  const regions = [...new Set(data.markets.map((m) => m.region).filter(Boolean))].sort() as string[];
  const market = data.markets.find((m) => m.country === open);
  return (
    <div className="stack">
      {error && <Banner tone="danger">We couldn’t refresh this page: {error}. What you see may be old.</Banner>}
      <Banner>{headline(data.markets)}</Banner>
      {fresh.problem && <Banner tone="warn">{fresh.problem}</Banner>}
      <div style={{ display: 'flex', flexWrap: 'wrap', gap: 12, alignItems: 'center', justifyContent: 'space-between' }}>
        <span className="muted small">{fresh.text}</span>
        <button type="button" disabled={fetching} onClick={() => getFigures(true)}>{fetching ? 'Getting the figures' : 'Get new figures'}</button>
      </div>
      <div style={{ display: 'flex', flexWrap: 'wrap', gap: 12, alignItems: 'flex-end' }}>
        <label style={{ flex: '1 1 200px' }}>Country
          <input type="search" value={filter.search} placeholder="Search" onChange={(e) => setFilter({ ...filter, search: e.target.value })} />
        </label>
        <label style={{ flex: '0 1 180px' }}>Signal
          <select value={filter.signal} onChange={(e) => setFilter({ ...filter, signal: e.target.value as Filter['signal'] })}>
            {FILTERS.map((s) => <option key={s} value={s}>{s === 'all' ? 'All signals' : SIGNAL[s].text}</option>)}
          </select>
        </label>
        <label style={{ flex: '0 1 180px' }}>Region
          <select value={filter.region} onChange={(e) => setFilter({ ...filter, region: e.target.value })}>
            <option value="">All regions</option>
            {regions.map((r) => <option key={r}>{r}</option>)}
          </select>
        </label>
      </div>
      {rows.length ? <MarketTable markets={all ? rows : rows.slice(0, SHOWN)} onOpen={setOpen} /> : <p className="muted">No country matches. Try another signal or region.</p>}
      {rows.length > SHOWN && <div><button type="button" onClick={() => setAll(!all)}>{all ? `Show the first ${SHOWN}` : `Show all ${rows.length}`}</button></div>}
      <p className="muted small" style={{ margin: 0 }}>
        The score doesn’t know about competitors, language or the cost of entering.
        {data.signups_without_country > 0 && ` ${data.signups_without_country} recent live ${data.signups_without_country === 1 ? 'sign-up has' : 'sign-ups have'} no country set, so ${data.signups_without_country === 1 ? 'it isn’t' : 'they aren’t'} counted.`}
      </p>
      {market && <MarketDetail market={market} onClose={() => setOpen(null)} onSaved={async () => { setOpen(null); toast.success('Decision saved'); await load(); }} />}
    </div>
  );
}
