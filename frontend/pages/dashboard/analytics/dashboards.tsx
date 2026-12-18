import Link from 'next/link';
import { useRouter } from 'next/router';
import { FormEvent, useCallback, useEffect, useState } from 'react';
import AnalyticsNav, { Attention } from '@/components/AnalyticsNav';
import Segmented from '@/components/ui/Segmented';
import a from '@/styles/analytics.module.css';
import ErrorNotice from '@/components/ErrorNotice';
import AppShell from '@/components/AppShell';
import TileBody from '@/components/DashboardTile';
import AskData from '@/components/AskData';
import EmptyState from '@/components/EmptyState';
import { DrillModal, Filters, SlicerBar, useDashboardFilters } from '@/components/DashboardFilters';
import Modal from '@/components/Modal';
import Skeleton from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { QUESTIONS } from '@/lib/askCatalogue';
import { KINDS, shape, SIZES, TILE_PERIODS, TileKind, TileSize } from '@/lib/dashboardTiles';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import s from '@/styles/dashboards.module.css';
import { confirmDialog } from '@/components/ConfirmDialog';

export default function Dashboards() {
  return <AppShell><DashboardsApp /></AppShell>;
}

type Summary = { id: string; name: string; shared: boolean; mine: boolean; created_by: string; tiles: number; can_edit: boolean };
type Report = { id: string; name: string };
type Tile = {
  id: string; position: number; size: TileSize; kind: TileKind; title: string; source: 'report' | 'question';
  report_id: string | null; report_name: string | null; question: string | null; params: Record<string, any>;
};
type Dashboard = { id: string; name: string; shared: boolean; mine: boolean; created_by: string; can_edit: boolean; tiles: Tile[] };

function DashboardsApp() {
  const router = useRouter();
  const id = typeof router.query.id === 'string' ? router.query.id : '';
  const [list, setList] = useState<{ can_create: boolean; dashboards: Summary[]; reports: Report[] } | null>(null);
  const [error, setError] = useState('');
  const [creating, setCreating] = useState(false);
  const [query, setQuery] = useState('');
  const [who, setWho] = useState<'all' | 'mine' | 'shared'>('all');

  const load = useCallback(() => rpc('analytics', 'list_dashboards').then(setList).catch((err) => setError(err.message)), []);
  useEffect(() => { if (router.isReady) load(); }, [router.isReady, id, load]);

  if (id && list) return <DashboardView id={id} reports={list.reports} onChanged={load} />;

  const all = list?.dashboards || [];
  const needle = query.trim().toLowerCase();
  const shown = all.filter((d) => (who === 'all' || (who === 'mine' ? d.mine : d.shared)) && (!needle || d.name.toLowerCase().includes(needle)));
  const empty = all.filter((d) => d.tiles === 0 && d.can_edit);

  return (
    <div className={`stack ${a.touch}`}>
      <AnalyticsNav />
      <div className="page-head">
        <div>
          <h1>Dashboards</h1>
          {list && all.length ? (
            <p className={a.headline}>
              <span>Your dashboards</span>
              <strong>{all.length} {all.length === 1 ? 'dashboard' : 'dashboards'}, {all.reduce((s, d) => s + d.tiles, 0)} tiles</strong>
              <span>{all.filter((d) => d.shared).length} shared with the team</span>
            </p>
          ) : <p className="muted">Put the numbers you check most on one page: totals, charts and tables from your saved reports and the questions you can ask ErpJoy.</p>}
        </div>
        <div className="row-actions">
          <Link href="/dashboard/analytics/schedules" className="button">Scheduled emails</Link>
          {list?.can_create && <button className="primary" onClick={() => setCreating(true)}>New dashboard</button>}
        </div>
      </div>
      {error && <ErrorNotice message={error} onRetry={() => { setError(''); load(); }} />}
      <AskData />
      {list && all.length > 0 && empty.length > 0 && (
        <Attention clear="" items={empty.map((d) => ({
          key: d.id, flag: 'No tiles', text: <>{d.name} is empty</>,
          action: <Link href={`/dashboard/analytics/dashboards?id=${d.id}`}>Add a tile</Link>
        }))} />
      )}
      {list && all.length > 0 && (
        <div className={a.filters}>
          <input type="search" aria-label="Find a dashboard" placeholder="Find a dashboard" value={query} onChange={(e) => setQuery(e.target.value)} />
          <Segmented label="Whose dashboards" value={who} onChange={setWho} options={[
            { value: 'all', label: `All ${all.length}` },
            { value: 'mine', label: `Mine ${all.filter((d) => d.mine).length}` },
            { value: 'shared', label: `Shared ${all.filter((d) => d.shared).length}` }
          ]} />
        </div>
      )}
      {!list ? (error ? null : <div className={s.list} aria-busy="true" aria-label="Loading dashboards">{[0, 1, 2].map((n) => <Skeleton key={n} height={96} radius={12} />)}</div>) : all.length > 0 && shown.length === 0 ? (
        <div className="card"><EmptyState compact icon="search" title="No dashboards match" line="Try another name, or show every dashboard." action={{ label: 'Clear filters', onClick: () => { setQuery(''); setWho('all'); } }} /></div>
      ) : list.dashboards.length === 0 ? (
        <div className="card">
          <EmptyState icon="analytics" title="No dashboards yet"
            line={list.can_create ? 'Make one, then add tiles for the numbers you want to see each day.' : 'Dashboards your team shares will show here.'}
            action={list.can_create ? { label: 'New dashboard', onClick: () => setCreating(true) } : undefined} />
        </div>
      ) : (
        <div className={s.list}>
          {shown.map((d) => (
            <button key={d.id} className={s.card} onClick={() => router.push(`/dashboard/analytics/dashboards?id=${d.id}`)}>
              <strong>{d.name}</strong>
              <span className="muted small">{d.tiles} {d.tiles === 1 ? 'tile' : 'tiles'} · {d.mine ? 'Made by you' : `Made by ${d.created_by}`}</span>
              <span><span className={`badge ${d.shared ? 'active' : ''}`}>{d.shared ? 'Shared with the team' : 'Only you'}</span></span>
            </button>
          ))}
        </div>
      )}
      {creating && (
        <DashboardForm title="New dashboard" initial={{ name: '', shared: false }} canPrivate onClose={() => setCreating(false)}
          onSave={async (name, shared) => {
            const made = await rpc<{ id: string }>('analytics', 'save_dashboard', { p_id: null, p_name: name, p_shared: shared });
            setCreating(false);
            toast.success('Dashboard made', { detail: 'Now add a tile or two.' });
            router.push(`/dashboard/analytics/dashboards?id=${made.id}`);
          }} />
      )}
    </div>
  );
}

function DashboardForm({ title, initial, canPrivate, onSave, onClose }: {
  title: string; initial: { name: string; shared: boolean }; canPrivate: boolean;
  onSave: (name: string, shared: boolean) => Promise<void>; onClose: () => void;
}) {
  const [name, setName] = useState(initial.name);
  const [shared, setShared] = useState(initial.shared);
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const submit = (event: FormEvent) => {
    event.preventDefault();
    run(() => onSave(name, shared).catch((err) => setError(err.message)));
  };
  return (
    <Modal title={title} onClose={onClose}>
      <form onSubmit={submit}>
        <label>Name<input required autoFocus maxLength={80} value={name} placeholder="Like Monday numbers" onChange={(e) => setName(e.target.value)} /></label>
        <label className="check">
          <input type="checkbox" checked={shared} disabled={initial.shared && !canPrivate} onChange={(e) => setShared(e.target.checked)} />
          Share with everyone in the company
        </label>
        <p className="muted small">Everyone sees the numbers they are allowed to see. Someone who can't see payroll won't see payroll on a shared dashboard either.</p>
        <ErrorNotice message={error} />
        <div className="form-actions">
          <button type="button" onClick={onClose}>Cancel</button>
          <button className="primary" disabled={busy}>{busy ? 'Saving…' : 'Save'}</button>
        </div>
      </form>
    </Modal>
  );
}

function DashboardView({ id, reports, onChanged }: { id: string; reports: Report[]; onChanged: () => void }) {
  const router = useRouter();
  const [dash, setDash] = useState<Dashboard | null>(null);
  const [error, setError] = useState('');
  const [editing, setEditing] = useState<Tile | 'new' | null>(null);
  const [renaming, setRenaming] = useState(false);
  const [dragId, setDragId] = useState<string | null>(null);
  const [overId, setOverId] = useState<string | null>(null);
  const [version, setVersion] = useState(0);
  const [failed, setFailed] = useState<Record<string, string>>({});
  const [drill, setDrill] = useState<Tile | null>(null);
  const { filters, setFilters, togglePick } = useDashboardFilters();
  const report = useCallback((tileId: string, message: string) => setFailed((now) => {
    if ((now[tileId] || '') === message) return now;
    const next = { ...now };
    if (message) next[tileId] = message; else delete next[tileId];
    return next;
  }), []);

  const load = useCallback(() => rpc<Dashboard>('analytics', 'get_dashboard', { p_dashboard: id }).then((d) => { setDash(d); setError(''); }).catch((err) => setError(err.message)), [id]);
  useEffect(() => { load(); }, [load]);

  const saveOrder = async (tiles: Tile[]) => {
    if (!dash) return;
    setDash({ ...dash, tiles });
    try {
      await rpc('analytics', 'reorder_tiles', { p_dashboard: dash.id, p_ids: tiles.map((t) => t.id) });
    } catch (err: any) {
      toast.error('The new order wasn’t saved', { detail: err.message });
      load();
    }
  };

  const move = (from: string, to: string) => {
    if (!dash || from === to) return;
    const tiles = dash.tiles.slice();
    const i = tiles.findIndex((t) => t.id === from);
    const j = tiles.findIndex((t) => t.id === to);
    if (i < 0 || j < 0) return;
    const [item] = tiles.splice(i, 1);
    tiles.splice(j, 0, item);
    saveOrder(tiles);
  };

  const step = (tile: Tile, by: number) => {
    if (!dash) return;
    const i = dash.tiles.findIndex((t) => t.id === tile.id);
    const j = i + by;
    if (j < 0 || j >= dash.tiles.length) return;
    const tiles = dash.tiles.slice();
    [tiles[i], tiles[j]] = [tiles[j], tiles[i]];
    saveOrder(tiles);
  };

  const removeTile = async (tile: Tile) => {
    if (!(await confirmDialog(`Remove the tile "${tile.title}"?`))) return;
    try {
      await rpc('analytics', 'delete_tile', { p_tile: tile.id });
      load();
    } catch (err: any) {
      toast.error('The tile wasn’t removed', { detail: err.message });
    }
  };

  const removeDashboard = async () => {
    if (!dash || !(await confirmDialog(`Delete the dashboard "${dash.name}"? Its tiles go too. Your saved reports stay.`))) return;
    try {
      await rpc('analytics', 'delete_dashboard', { p_dashboard: dash.id });
      toast.success('Dashboard deleted');
      onChanged();
      router.push('/dashboard/analytics/dashboards');
    } catch (err: any) {
      setError(err.message);
    }
  };

  if (!dash) {
    return (
      <div className={`stack ${a.touch}`}>
        <AnalyticsNav />
        {error ? <><ErrorNotice message={error} onRetry={load} /><p><Link href="/dashboard/analytics/dashboards">Back to dashboards</Link></p></> : <><Skeleton width={220} height={28} /><div className={s.grid}>{[0, 1, 2].map((n) => <div key={n} className={s.medium}><Skeleton height={160} radius={12} /></div>)}</div></>}
      </div>
    );
  }

  const broken = dash.tiles.filter((t) => failed[t.id]);

  return (
    <div className={`stack ${a.touch}`}>
      <AnalyticsNav />
      <div className="page-head">
        <div>
          <p className="muted small"><Link href="/dashboard/analytics/dashboards">Dashboards</Link></p>
          <h1>{dash.name}</h1>
          <p className="muted">
            <span className={`badge ${dash.shared ? 'active' : ''}`}>{dash.shared ? 'Shared with the team' : 'Only you'}</span>
            {' '}{dash.mine ? 'Made by you' : `Made by ${dash.created_by}`}
            {dash.can_edit && dash.tiles.length > 1 && ' · Drag tiles to put them in order'}
          </p>
        </div>
        <div className="row-actions">
          <button onClick={() => setVersion((v) => v + 1)}>Refresh</button>
          <Link href={`/dashboard/analytics/schedules?dashboard=${dash.id}`} className="button">Email it on a schedule</Link>
          {dash.can_edit && <button onClick={() => setRenaming(true)}>Name and sharing</button>}
          {dash.can_edit && <button className="ghost danger" onClick={removeDashboard}>Delete</button>}
          {dash.can_edit && <button className="primary" onClick={() => setEditing('new')}>Add a tile</button>}
        </div>
      </div>
      <ErrorNotice message={error} onRetry={load} />
      <AskData dashboardId={dash.id} canPin={dash.can_edit} onPinned={() => { load(); setVersion((v) => v + 1); }} />
      {dash.tiles.length > 0 && <SlicerBar dashboardId={dash.id} filters={filters} onChange={setFilters} />}
      {broken.length > 0 && (
        <Attention title="Tiles that didn't load" clear="" items={broken.map((t) => ({
          key: t.id, tone: 'danger', flag: 'Not loaded', text: <>{t.title}: {failed[t.id]}</>,
          action: dash.can_edit ? <button type="button" className="link" onClick={() => setEditing(t)}>Fix the tile</button> : undefined
        }))} />
      )}

      {dash.tiles.length === 0 ? (
        <div className="card">
          <EmptyState icon="analytics" title="This dashboard is empty"
            line={dash.can_edit ? 'Add a tile: a total, a chart or a table from a saved report or a question.' : 'Tiles will show once someone adds them.'}
            action={dash.can_edit ? { label: 'Add a tile', onClick: () => setEditing('new') } : undefined} />
        </div>
      ) : (
        <div className={s.grid}>
          {dash.tiles.map((tile, index) => (
            <section key={tile.id}
              className={`${s.tile} ${s[tile.size]} ${dragId === tile.id ? s.dragging : ''} ${overId === tile.id && dragId !== tile.id ? s.over : ''}`}
              draggable={dash.can_edit}
              onDragStart={(e) => { setDragId(tile.id); e.dataTransfer.effectAllowed = 'move'; e.dataTransfer.setData('text/plain', tile.id); }}
              onDragOver={(e) => { if (dragId) { e.preventDefault(); setOverId(tile.id); } }}
              onDragLeave={() => setOverId((o) => (o === tile.id ? null : o))}
              onDrop={(e) => { e.preventDefault(); if (dragId) move(dragId, tile.id); setDragId(null); setOverId(null); }}
              onDragEnd={() => { setDragId(null); setOverId(null); }}
              aria-label={tile.title}>
              <div className={s.tileHead}>
                <h3 title={tile.title}>{dash.can_edit && <span className={s.handle} aria-hidden="true">⠿</span>}{tile.title}</h3>
                {!dash.can_edit && tile.source === 'report' && (
                  <div className={s.tileTools}><button className="small ghost" onClick={() => setDrill(tile)}>Records</button></div>
                )}
                {dash.can_edit && (
                  <div className={s.tileTools}>
                    <button className="small ghost" disabled={index === 0} onClick={() => step(tile, -1)} aria-label={`Move ${tile.title} earlier`}>←</button>
                    <button className="small ghost" disabled={index === dash.tiles.length - 1} onClick={() => step(tile, 1)} aria-label={`Move ${tile.title} later`}>→</button>
                    {tile.source === 'report' && <button className="small ghost" onClick={() => setDrill(tile)}>Records</button>}
                    <button className="small ghost" onClick={() => setEditing(tile)}>Edit</button>
                    <button className="small ghost danger" onClick={() => removeTile(tile)}>Remove</button>
                  </div>
                )}
              </div>
              <TileRunner tile={tile} version={version} onState={report} filters={filters} onPick={togglePick} />
            </section>
          ))}
        </div>
      )}

      {editing && (
        <TileForm dashboardId={dash.id} tile={editing === 'new' ? null : editing} reports={reports}
          onClose={() => setEditing(null)} onSaved={() => { setEditing(null); setVersion((v) => v + 1); load(); }} />
      )}
      {drill && <DrillModal tileId={drill.id} title={drill.title} filters={filters} onClose={() => setDrill(null)} />}
      {renaming && (
        <DashboardForm title="Name and sharing" initial={{ name: dash.name, shared: dash.shared }} canPrivate={dash.mine} onClose={() => setRenaming(false)}
          onSave={async (name, shared) => {
            await rpc('analytics', 'save_dashboard', { p_id: dash.id, p_name: name, p_shared: shared });
            setRenaming(false);
            onChanged();
            load();
          }} />
      )}
    </div>
  );
}

function TileRunner({ tile, version, onState, filters, onPick }: {
  tile: Tile; version: number; onState: (id: string, error: string) => void;
  filters: Filters; onPick: (group: string, value: string, label?: string) => void;
}) {
  const pickKey = JSON.stringify(filters.pick.map(({ group, value }) => ({ group, value })));
  const [result, setResult] = useState<any>(null);
  const [error, setError] = useState('');
  const [busy, setBusy] = useState(true);
  const [again, setAgain] = useState(0);
  useEffect(() => {
    let live = true;
    setError('');
    setBusy(true);
    rpc('analytics', 'run_tile', { p_tile: tile.id, p_period: filters.period, p_pick: filters.pick.length ? JSON.parse(pickKey) : null })
      .then((r) => { if (live) { setResult(r); onState(tile.id, ''); } })
      .catch((err) => { if (live) { setError(err.message); onState(tile.id, err.message); } })
      .finally(() => live && setBusy(false));
    return () => { live = false; };
  }, [tile.id, tile.kind, tile.params, tile.question, tile.report_id, version, again, onState, filters.period, pickKey]);
  const data = shape(result);
  // Filters this tile could not take: questions take none, reports only fields their data has
  const skipped = filters.pick.filter((p) => !data?.picked.some((x) => x.group === p.group));
  const mine = data?.groupKey ? filters.pick.find((p) => p.group === data.groupKey)?.value ?? null : null;
  return (
    <div aria-busy={busy || undefined}>
      {error ? <ErrorNotice title="This tile didn’t load" message={error} onRetry={() => setAgain((n) => n + 1)} /> : !data ? <Skeleton height={tile.kind === 'kpi' ? 56 : 140} radius={8} /> : <TileBody kind={tile.kind} data={data} picked={mine}
        onPick={data.groupKey ? (value) => onPick(data.groupKey!, value, data.groupLabel) : undefined} />}
      {data && skipped.length > 0 && <div className={s.notFiltered}>Not filtered by {skipped.map((p) => p.label || p.group).join(', ')}: this tile’s data has no such field</div>}
      <div className={s.tileFoot}>{tile.source === 'report' ? `From the saved report ${tile.report_name || ''}` : QUESTIONS.find((q) => q.key === tile.question)?.title}{data?.source ? ` · ${data.source}` : ''}</div>
    </div>
  );
}

function TileForm({ dashboardId, tile, reports, onClose, onSaved }: {
  dashboardId: string; tile: Tile | null; reports: Report[]; onClose: () => void; onSaved: () => void;
}) {
  const [title, setTitle] = useState(tile?.title || '');
  const [kind, setKind] = useState<TileKind>(tile?.kind || 'kpi');
  const [size, setSize] = useState<TileSize>(tile?.size || 'medium');
  const [source, setSource] = useState<'report' | 'question'>(tile?.source || (reports.length ? 'report' : 'question'));
  const [reportId, setReportId] = useState(tile?.report_id || reports[0]?.id || '');
  const [question, setQuestion] = useState(tile?.question || QUESTIONS[0].key);
  const [params, setParams] = useState<Record<string, any>>(tile?.params || { period: 'saved' });
  const [preview, setPreview] = useState<any>(null);
  const [previewError, setPreviewError] = useState('');
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();

  const q = QUESTIONS.find((item) => item.key === question);
  const takesDates = source === 'report' || !!q?.params.includes('from');
  const data = { title, kind, size, source, report_id: source === 'report' ? reportId : null, question: source === 'question' ? question : null, params };
  const setParam = (key: string, value: any) => setParams({ ...params, [key]: value });

  // Preview whenever the choices change
  useEffect(() => {
    if (source === 'report' && !reportId) return;
    let live = true;
    setPreviewError('');
    const timer = setTimeout(() => {
      rpc('analytics', 'preview_tile', { p_data: data })
        .then((r) => { if (live) setPreview(r); })
        .catch((err) => { if (live) { setPreview(null); setPreviewError(err.message); } });
    }, 250);
    return () => { live = false; clearTimeout(timer); };
  }, [source, reportId, question, JSON.stringify(params)]);

  const pickQuestion = (key: string) => {
    setQuestion(key);
    if (!tile && !title) setTitle(QUESTIONS.find((item) => item.key === key)?.title || '');
  };

  const submit = (event: FormEvent) => {
    event.preventDefault();
    run(async () => {
      try {
        await rpc('analytics', 'save_tile', { p_dashboard: dashboardId, p_id: tile?.id || null, p_data: data });
        toast.success(tile ? 'Tile saved' : 'Tile added');
        onSaved();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };

  const shaped = shape(preview);
  return (
    <Modal title={tile ? 'Edit tile' : 'Add a tile'} onClose={onClose}>
      <form onSubmit={submit}>
        <div className="form-grid">
          <label>Show numbers from
            <select value={source} onChange={(e) => setSource(e.target.value as any)}>
              <option value="report" disabled={!reports.length}>A saved report{reports.length ? '' : ' (none saved yet)'}</option>
              <option value="question">A question</option>
            </select>
          </label>
          {source === 'report' ? (
            <label>Saved report
              <select value={reportId} onChange={(e) => { setReportId(e.target.value); if (!tile && !title) setTitle(reports.find((r) => r.id === e.target.value)?.name || ''); }}>
                {reports.map((r) => <option key={r.id} value={r.id}>{r.name}</option>)}
              </select>
            </label>
          ) : (
            <label>Question
              <select value={question} onChange={(e) => pickQuestion(e.target.value)}>
                {QUESTIONS.map((item) => <option key={item.key} value={item.key}>{item.title}</option>)}
              </select>
            </label>
          )}
          <label>Title<input required maxLength={80} value={title} onChange={(e) => setTitle(e.target.value)} placeholder="Like Sales this month" /></label>
          <label>Show it as
            <select value={kind} onChange={(e) => setKind(e.target.value as TileKind)}>
              {KINDS.map((k) => <option key={k.key} value={k.key}>{k.label}</option>)}
            </select>
          </label>
          <label>Size
            <select value={size} onChange={(e) => setSize(e.target.value as TileSize)}>
              {SIZES.map((k) => <option key={k.key} value={k.key}>{k.label}</option>)}
            </select>
          </label>
          {takesDates && (
            <label>Period
              <select value={params.period || 'saved'} onChange={(e) => setParam('period', e.target.value)}>
                {TILE_PERIODS.map((p) => <option key={p.id} value={p.id}>{p.id === 'saved' && source === 'question' ? 'Whatever the question uses' : p.name}</option>)}
              </select>
            </label>
          )}
          {source === 'question' && q?.params.includes('group') && (
            <label>Group by
              <select value={params.group || 'month'} onChange={(e) => setParam('group', e.target.value)}>
                <option value="month">Month</option><option value="quarter">Quarter</option>
              </select>
            </label>
          )}
          {source === 'question' && q?.params.includes('limit') && (
            <label>How many rows<input type="number" min={1} max={25} value={params.limit ?? 10} onChange={(e) => setParam('limit', e.target.value)} /></label>
          )}
          {source === 'question' && q?.params.includes('min_days') && (
            <label>At least this many days late<input type="number" min={1} max={3650} value={params.min_days ?? ''} onChange={(e) => setParam('min_days', e.target.value)} /></label>
          )}
          {source === 'question' && q?.params.includes('days') && (
            <label>Due within (days)<input type="number" min={0} max={365} value={params.days ?? 30} onChange={(e) => setParam('days', e.target.value)} /></label>
          )}
        </div>
        <div className="card" style={{ marginTop: 12 }}>
          <p className="muted small" style={{ marginTop: 0 }}>Preview</p>
          {previewError ? <p className="muted">{previewError}</p> : shaped ? <TileBody kind={kind} data={shaped} /> : <Skeleton height={100} radius={8} />}
        </div>
        <ErrorNotice message={error} />
        <div className="form-actions">
          <button type="button" onClick={onClose}>Cancel</button>
          <button className="primary" disabled={busy}>{busy ? 'Saving…' : tile ? 'Save tile' : 'Add tile'}</button>
        </div>
      </form>
    </Modal>
  );
}
