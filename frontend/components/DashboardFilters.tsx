import { useRouter } from 'next/router';
import { FormEvent, useCallback, useEffect, useMemo, useState } from 'react';
import ErrorNotice from '@/components/ErrorNotice';
import Modal from '@/components/Modal';
import Skeleton from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { confirmDialog } from '@/components/ConfirmDialog';
import { formatCell, formatValue, Pick, TILE_PERIODS } from '@/lib/dashboardTiles';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import s from '@/styles/dashboards.module.css';

// Page-wide filters for one dashboard: a period that every tile uses, and values picked by
// clicking a bar or a row. Kept in the address so a link shows exactly the same view.
export type Filters = { period: string; pick: Pick[] };
export type SavedView = { id: string; name: string; state: Filters; shared: boolean; mine: boolean };

const PERIODS = TILE_PERIODS.filter((p) => p.id !== 'saved');
const MAX_PICKS = 5;

const readPick = (raw: unknown): Pick[] => {
  if (typeof raw !== 'string' || !raw) return [];
  try {
    const list = JSON.parse(raw);
    return Array.isArray(list)
      ? list.filter((p) => p && typeof p.group === 'string' && typeof p.value === 'string').slice(0, MAX_PICKS)
      : [];
  } catch {
    return [];
  }
};

export function useDashboardFilters() {
  const router = useRouter();
  const period = typeof router.query.period === 'string' && PERIODS.some((p) => p.id === router.query.period) ? router.query.period : 'saved';
  const pickRaw = typeof router.query.pick === 'string' ? router.query.pick : '';
  const pick = useMemo(() => readPick(pickRaw), [pickRaw]);

  const setFilters = useCallback((next: Filters) => {
    const query: Record<string, string> = {};
    Object.entries(router.query).forEach(([k, v]) => { if (typeof v === 'string' && k !== 'period' && k !== 'pick') query[k] = v; });
    if (next.period && next.period !== 'saved') query.period = next.period;
    if (next.pick.length) query.pick = JSON.stringify(next.pick.slice(0, MAX_PICKS));
    router.replace({ pathname: router.pathname, query }, undefined, { shallow: true, scroll: false });
  }, [router]);

  // Clicking a value again clears it; a new value for the same field replaces the old one
  const togglePick = useCallback((group: string, value: string, label?: string) => {
    const same = pick.find((p) => p.group === group);
    const rest = pick.filter((p) => p.group !== group);
    const next = same && same.value === value ? rest : [...rest, { group, value, label }].slice(-MAX_PICKS);
    setFilters({ period, pick: next });
  }, [pick, period, setFilters]);

  return { filters: { period, pick } as Filters, setFilters, togglePick };
}

export function SlicerBar({ dashboardId, filters, onChange }: { dashboardId: string; filters: Filters; onChange: (f: Filters) => void }) {
  const [views, setViews] = useState<SavedView[]>([]);
  const [saving, setSaving] = useState(false);
  const loadViews = useCallback(() => rpc<SavedView[]>('analytics', 'list_dashboard_views', { p_dashboard: dashboardId })
    .then(setViews).catch(() => setViews([])), [dashboardId]);
  useEffect(() => { loadViews(); }, [loadViews]);

  const active = views.find((v) => v.state.period === filters.period && JSON.stringify(v.state.pick.map(({ group, value }) => ({ group, value })))
    === JSON.stringify(filters.pick.map(({ group, value }) => ({ group, value }))));
  const dirty = filters.period !== 'saved' || filters.pick.length > 0;

  const apply = (id: string) => {
    const view = views.find((v) => v.id === id);
    if (view) onChange({ period: view.state.period || 'saved', pick: view.state.pick || [] });
  };
  const removeView = async (view: SavedView) => {
    if (!(await confirmDialog(`Delete the saved view "${view.name}"?`))) return;
    try {
      await rpc('analytics', 'delete_dashboard_view', { p_view: view.id });
      toast.success('View deleted');
      loadViews();
    } catch (err: any) {
      toast.error('The view wasn’t deleted', { detail: err.message });
    }
  };

  return (
    <div className={s.slicers} role="region" aria-label="Filters for every tile">
      <label className="small" style={{ display: 'flex', alignItems: 'center', gap: 6, margin: 0 }}>
        Period
        <select value={filters.period} onChange={(e) => onChange({ ...filters, period: e.target.value })}>
          <option value="saved">Each tile’s own</option>
          {PERIODS.map((p) => <option key={p.id} value={p.id}>{p.name}</option>)}
        </select>
      </label>
      {filters.pick.length === 0
        ? <span className="muted small">Click a bar or a table row to filter every tile by it</span>
        : filters.pick.map((p) => (
          <span key={p.group} className={s.chip}>
            {p.label || p.group}: <strong>{p.value}</strong>
            <button type="button" aria-label={`Remove the filter ${p.value}`}
              onClick={() => onChange({ ...filters, pick: filters.pick.filter((x) => x.group !== p.group) })}>×</button>
          </span>
        ))}
      {dirty && <button type="button" className="small ghost" onClick={() => onChange({ period: 'saved', pick: [] })}>Clear all</button>}
      <span className={s.spacer} />
      {views.length > 0 && (
        <select aria-label="Saved views" value={active?.id || ''} onChange={(e) => apply(e.target.value)}>
          <option value="" disabled>{active ? active.name : 'Saved views'}</option>
          {views.map((v) => <option key={v.id} value={v.id}>{v.name}{v.shared && !v.mine ? ' (team)' : ''}</option>)}
        </select>
      )}
      {active?.mine && <button type="button" className="small ghost danger" onClick={() => removeView(active)}>Delete view</button>}
      {dirty && !active && <button type="button" className="small" onClick={() => setSaving(true)}>Save this view</button>}
      {saving && (
        <SaveViewForm dashboardId={dashboardId} filters={filters} onClose={() => setSaving(false)}
          onSaved={() => { setSaving(false); loadViews(); }} />
      )}
    </div>
  );
}

function SaveViewForm({ dashboardId, filters, onClose, onSaved }: { dashboardId: string; filters: Filters; onClose: () => void; onSaved: () => void }) {
  const [name, setName] = useState('');
  const [shared, setShared] = useState(false);
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const submit = (event: FormEvent) => {
    event.preventDefault();
    run(async () => {
      try {
        await rpc('analytics', 'save_dashboard_view', { p_dashboard: dashboardId, p_name: name, p_state: filters, p_shared: shared });
        toast.success('View saved', { detail: 'Pick it from Saved views any time.' });
        onSaved();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };
  return (
    <Modal title="Save this view" onClose={onClose}>
      <form onSubmit={submit}>
        <label>Name<input required autoFocus maxLength={80} value={name} placeholder="Like Monday meeting" onChange={(e) => setName(e.target.value)} /></label>
        <label className="check"><input type="checkbox" checked={shared} onChange={(e) => setShared(e.target.checked)} />Let everyone who can see this dashboard use it</label>
        <ErrorNotice message={error} />
        <div className="form-actions">
          <button type="button" onClick={onClose}>Cancel</button>
          <button className="primary" disabled={busy}>{busy ? 'Saving…' : 'Save view'}</button>
        </div>
      </form>
    </Modal>
  );
}

type Records = {
  count: number; rows: Record<string, any>[]; columns: { key: string; label: string }[];
  dataset: string; measure: string; money: boolean; currency: string; date_field: string | null;
  picked: Pick[]; from: string | null; to: string | null;
};

// The records behind a tile, with the page filters (and the clicked value) applied
export function DrillModal({ tileId, title, filters, onClose }: { tileId: string; title: string; filters: Filters; onClose: () => void }) {
  const [data, setData] = useState<Records | null>(null);
  const [error, setError] = useState('');
  useEffect(() => {
    let live = true;
    rpc<{ data: Records }>('analytics', 'run_tile', { p_tile: tileId, p_period: filters.period, p_pick: filters.pick, p_records: true })
      .then((r) => { if (live) setData(r.data); })
      .catch((err) => { if (live) setError(err.message); });
    return () => { live = false; };
  }, [tileId, filters.period, JSON.stringify(filters.pick)]);

  return (
    <Modal title={`Records behind ${title}`} onClose={onClose}>
      {error ? <ErrorNotice message={error} /> : !data ? <Skeleton height={200} radius={8} /> : (
        <>
          <p className="muted small" style={{ marginTop: 0 }}>
            {data.count.toLocaleString('en-US')} {data.dataset.toLowerCase()}
            {data.from ? `, ${data.from} to ${data.to}` : ''}
            {data.picked.length ? ` · ${data.picked.map((p) => `${p.label}: ${p.value}`).join(', ')}` : ''}
            {data.count > data.rows.length ? ` · showing the newest ${data.rows.length}` : ''}
          </p>
          {data.rows.length === 0 ? <p className="muted">No records match these filters.</p> : (
            <div className={`table-wrap ${s.drillTable}`}>
              <table>
                <thead><tr>
                  {data.date_field && <th>{data.date_field}</th>}
                  {data.columns.map((c) => <th key={c.key}>{c.label}</th>)}
                  <th className="num">{data.measure}</th>
                </tr></thead>
                <tbody>
                  {data.rows.map((row, i) => (
                    <tr key={i}>
                      {data.date_field && <td>{formatCell(row.date, 'date', data.currency)}</td>}
                      {data.columns.map((c) => <td key={c.key} className="wrap">{formatCell(row[c.key], 'text', data.currency)}</td>)}
                      <td className="num">{formatValue(row.value === null ? null : Number(row.value), data.money, data.currency)}</td>
                    </tr>
                  ))}
                </tbody>
              </table>
            </div>
          )}
        </>
      )}
      <div className="form-actions"><button type="button" onClick={onClose}>Close</button></div>
    </Modal>
  );
}
