import Link from 'next/link';
import { useRouter } from 'next/router';
import { FormEvent, useEffect, useState } from 'react';
import AppShell, { useAccount } from '@/components/AppShell';
import CountVariance from '@/components/CountVariance';
import ErrorNotice from '@/components/ErrorNotice';
import EmptyState from '@/components/EmptyState';
import InventoryNav, { Attention, SearchBox } from '@/components/InventoryNav';
import Segmented from '@/components/ui/Segmented';
import Stat from '@/components/ui/Stat';
import Modal from '@/components/Modal';
import { SkeletonTable } from '@/components/Skeleton';
import styles from '@/styles/inventory.module.css';
import { api, formatDate, money } from '@/lib/api';
import useSubmit from '@/lib/useSubmit';

export default function Counts() {
  return <AppShell><CountsApp /></AppShell>;
}

function CountsApp() {
  const account = useAccount();
  const [counts, setCounts] = useState<any[] | null>(null);
  const [places, setPlaces] = useState<any[]>([]);
  const [categories, setCategories] = useState<any[]>([]);
  const [starting, setStarting] = useState(false);
  const [error, setError] = useState('');
  const [search, setSearch] = useState('');
  const [status, setStatus] = useState<'all' | 'open' | 'applied' | 'cancelled'>('all');

  const load = () => {
    setError('');
    Promise.all([
      api.get('/api/inventory/counts'),
      api.get('/api/inventory/locations'),
      api.get('/api/inventory/categories')
    ])
      .then(([countRows, placeRows, categoryRows]) => {
        setCounts(countRows);
        setPlaces(placeRows);
        setCategories(categoryRows);
      })
      .catch((err) => {
        setError(err.message);
        setCounts((prev) => prev || []);
      });
  };
  useEffect(() => { load(); }, []);

  const all = counts || [];
  const tally = (st: string) => all.filter((row) => row.status === st).length;
  const open = all.filter((row) => row.status === 'open');
  const stalled = open.filter((row) => Number(row.counted) < Number(row.lines));
  const ready = open.filter((row) => Number(row.lines) > 0 && Number(row.counted) >= Number(row.lines));
  const q = search.trim().toLowerCase();
  const visible = all.filter((row) => (status === 'all' || row.status === status)
    && (!q || `count ${row.number} ${row.location?.name || ''} ${row.category?.name || 'all items'} ${row.note || ''}`.toLowerCase().includes(q)));
  const netChange = all.filter((row) => row.status === 'applied').reduce((sum, row) => sum + Number(row.value_change || 0), 0);
  const filtered = Boolean(q) || status !== 'all';

  return (
    <div className={`stack ${styles.screen}`}>
      <div className="page-head">
        <div>
          <h1>Stock counts</h1>
          <p className="muted">Scan the shelves, then set stock to what is really there in one go.</p>
        </div>
        <div className="row-actions">
          <Link className="button" href="/dashboard/inventory/counts/scan">Count on a phone</Link>
          <button type="button" className="primary" onClick={() => setStarting(true)}>Start a count</button>
        </div>
      </div>
      <InventoryNav />
      <p className="muted small">
        Count what's really on the shelves, then apply the count: every counted item is set to what you found, in one go, and the
        difference in value goes to Stock Adjustments. Items you leave blank aren't changed.
      </p>
      {account?.isManager && account.tenantId && <CountVariance tenant={account.tenantId} />}
      <ErrorNotice title="Could not load counts" message={error} onRetry={load} />
      <p className="sr-only" role="status" aria-live="polite">{counts ? `${visible.length} ${visible.length === 1 ? 'count' : 'counts'} shown` : 'Loading counts'}</p>

      {counts && all.length > 0 && (
        <>
          <Attention clear="No count is waiting on you." points={[
            ready.length > 0 && { label: `${ready.length} fully counted and ready to apply`, action: 'Show', onClick: () => setStatus('open') },
            stalled.length > 0 && { label: `${stalled.length} still counting, ${stalled.reduce((n, r) => n + Number(r.lines) - Number(r.counted), 0)} items left`, action: 'Show', onClick: () => setStatus('open') }
          ]} />
          <div className={styles.statRow}>
            <Stat label="Open counts" value={open.length} tone={open.length ? 'warn' : 'good'} note={open.length ? 'Finish and apply them' : 'Nothing in progress'} />
            <Stat label="Applied" value={tally('applied')} note="Counts that set stock" />
            <Stat label="Net value change" value={money(netChange)} tone={netChange < 0 ? 'bad' : undefined} note="From applied counts, to Stock Adjustments" />
          </div>
          <div className={styles.toolbar}>
            <SearchBox value={search} onChange={setSearch} label="Search counts" placeholder="Number, place, category or note" />
            <Segmented label="Status" value={status} onChange={setStatus} options={[
              { value: 'all', label: `All ${all.length}` },
              { value: 'open', label: `Counting ${tally('open')}` },
              { value: 'applied', label: `Applied ${tally('applied')}` },
              { value: 'cancelled', label: `Cancelled ${tally('cancelled')}` }
            ]} />
          </div>
        </>
      )}

      {!counts ? <SkeletonTable rows={4} columns={6} /> : all.length > 0 && visible.length === 0 ? (
        <div className="card">
          <EmptyState compact icon="search" title="No counts match" line="Try another word or status."
            action={filtered ? { label: 'Clear filters', onClick: () => { setSearch(''); setStatus('all'); } } : undefined} />
        </div>
      ) : all.length === 0 ? (
        <div className="card">
          <EmptyState icon="inventory" title="No counts yet" line="Start one for a shelf, a category or the whole warehouse. Scanning makes it quick."
            action={{ label: 'Start a count', onClick: () => setStarting(true) }} />
        </div>
      ) : (
        <div className="card table-wrap">
          <table>
            <thead><tr><th>Count</th><th className={styles.hideSm}>Started</th><th>Where</th><th className={styles.hideMd}>Category</th><th>Status</th><th className={styles.hideSm}>Counted</th><th className={`num ${styles.hideSm}`}>Value change</th></tr></thead>
            <tbody>
              {visible.map((row) => {
                const share = Number(row.lines) ? Math.round((Number(row.counted) / Number(row.lines)) * 100) : 0;
                return (
                  <tr key={row.id}>
                    <td><Link href={`/dashboard/inventory/counts/${row.id}`}><strong>Count {row.number}</strong></Link></td>
                    <td className={styles.hideSm}>{formatDate(row.created_at)}</td>
                    <td>{row.location?.name}</td>
                    <td className={styles.hideMd}>{row.category?.name || 'All items'}</td>
                    <td><span className={`badge ${row.status === 'applied' ? 'applied' : row.status === 'open' ? 'pending' : 'cancelled'}`}>{row.status === 'open' ? 'Counting' : row.status === 'applied' ? 'Applied' : 'Cancelled'}</span></td>
                    <td className={styles.hideSm}>
                      <div className={styles.progress} style={{ minWidth: 120 }}>
                        <div className={styles.progressTop}><span>{row.counted} of {row.lines}</span><span className="muted">{share}%</span></div>
                        <div className={styles.progressTrack} style={{ height: 6 }} role="progressbar" aria-label={`Count ${row.number} progress`} aria-valuenow={share} aria-valuemin={0} aria-valuemax={100}><span className={share === 100 ? styles.full : ''} style={{ width: `${share}%` }} /></div>
                      </div>
                    </td>
                    <td className={`num ${styles.hideSm}`}>{row.value_change === null ? '—' : money(row.value_change)}</td>
                  </tr>
                );
              })}
            </tbody>
          </table>
        </div>
      )}

      {starting && <StartForm places={places.filter((place) => place.active)} categories={categories} onClose={() => setStarting(false)} />}
    </div>
  );
}

function StartForm({ places, categories, onClose }: { places: any[]; categories: any[]; onClose: () => void }) {
  const router = useRouter();
  const [location, setLocation] = useState(places.find((place) => place.is_main)?.id || places[0]?.id || '');
  const [category, setCategory] = useState('');
  const [note, setNote] = useState('');
  const [error, setError] = useState('');

  const { busy, run } = useSubmit();
  const submit = async (event: FormEvent) => {
    event.preventDefault();
    return run(async () => {
      try {
        const { id } = await api.post('/api/inventory/counts', { location_id: location, category_id: category, note });
        router.push(`/dashboard/inventory/counts/${id}`);
      } catch (err: any) {
        setError(err.message);
      }
    });
  };

  return (
    <Modal title="Start a count" onClose={onClose}>
      <form onSubmit={submit}>
        <div className="form-grid">
          <label>Where
            <select required value={location} onChange={(e) => setLocation(e.target.value)}>
              {places.map((place) => <option key={place.id} value={place.id}>{place.name}</option>)}
            </select>
          </label>
          <label>What
            <select value={category} onChange={(e) => setCategory(e.target.value)}>
              <option value="">All items</option>
              {categories.map((row) => <option key={row.id} value={row.id}>{row.name}</option>)}
            </select>
          </label>
          <label>Note<input maxLength={500} placeholder="Optional, e.g. Year end" value={note} onChange={(e) => setNote(e.target.value)} /></label>
        </div>
        <ErrorNotice message={error} />
        <div className="form-actions">
          <button disabled={busy} aria-busy={busy || undefined} className="primary">{busy ? 'Starting…' : 'Start'}</button>
          <button type="button" onClick={onClose}>Cancel</button>
        </div>
      </form>
    </Modal>
  );
}
