import { FormEvent, useEffect, useState } from 'react';
import ErrorNotice from '@/components/ErrorNotice';
import AccountingNav from '@/components/AccountingNav';
import { DrawerActions, DrawerSection, Facts, PageHead, StatusPill, rowOpener } from '@/components/AccountingKit';
import AppShell from '@/components/AppShell';
import Drawer from '@/components/Drawer';
import EmptyState from '@/components/EmptyState';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { confirmDialog } from '@/components/ConfirmDialog';
import { money, today } from '@/lib/api';
import { rows, rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';

export default function InternalOrders() {
  return <AppShell><InternalOrdersApp /></AppShell>;
}

type Order = { id: string; code: string; name: string; budget: number; status: 'open' | 'closed'; cost_center_id: string | null;
  start_date: string | null; end_date: string | null; notes: string | null; spent: number; left: number; used_pct: number | null; docs: number;
  settled_at: string | null; settled_to: { kind: 'cost_centre' | 'asset_account'; id: string; label: string; amount: number; date: string } | null };
type AssetAccount = { id: string; code: string | null; name: string };
type Settle = { kind: 'cost_centre' | 'asset_account'; target: string; date: string };
type Doc = { kind: 'expense' | 'bill'; id: string; date: string; ref: string | null; description: string | null; amount: number };
type Detail = { docs: Doc[]; available: Doc[] };
type CostCenter = { id: string; code: string; name: string };
type Form = { id?: string; code: string; name: string; budget: string; cost_center_id: string; start_date: string; end_date: string; notes: string };

const EMPTY_FORM: Form = { code: '', name: '', budget: '', cost_center_id: '', start_date: '', end_date: '', notes: '' };
const toForm = (o: Order): Form => ({ id: o.id, code: o.code, name: o.name, budget: String(o.budget ?? ''), cost_center_id: o.cost_center_id || '',
  start_date: o.start_date || '', end_date: o.end_date || '', notes: o.notes || '' });

function UsedBar({ pct }: { pct: number | null }) {
  const v = Number(pct || 0);
  const over = v > 100;
  return (
    <div style={{ display: 'flex', alignItems: 'center', gap: 8 }} role="img" aria-label={`${Math.round(v)}% of budget used`}>
      <div style={{ width: 80, height: 6, borderRadius: 3, background: 'var(--border, #e5e7eb)', overflow: 'hidden' }}>
        <div style={{ width: `${Math.min(100, Math.max(0, v))}%`, height: '100%', background: over ? 'var(--danger, #c0392b)' : 'var(--accent, #2563eb)' }} />
      </div>
      <span className="muted" style={over ? { color: 'var(--danger, #c0392b)' } : undefined}>{Math.round(v)}%</span>
    </div>
  );
}

function DocTable({ docs, onAdd, busy }: { docs: Doc[]; onAdd?: (d: Doc) => void; busy?: boolean }) {
  return (
    <div className="table-wrap">
      <table>
        <thead><tr><th>Date</th><th>Type</th><th>Ref</th><th>Description</th><th className="num">Amount</th>{onAdd && <th />}</tr></thead>
        <tbody>
          {docs.map((d) => (
            <tr key={`${d.kind}-${d.id}`}>
              <td>{d.date}</td>
              <td>{d.kind === 'bill' ? 'Bill' : 'Expense'}</td>
              <td>{d.ref || '—'}</td>
              <td>{d.description || '—'}</td>
              <td className="num">{money(d.amount)}</td>
              {onAdd && <td className="num"><button type="button" className="ghost small" disabled={busy} onClick={() => onAdd(d)}>Add</button></td>}
            </tr>
          ))}
        </tbody>
      </table>
    </div>
  );
}

function InternalOrdersApp() {
  const [orders, setOrders] = useState<Order[] | null>(null);
  const [centers, setCenters] = useState<CostCenter[]>([]);
  const [form, setForm] = useState<Form | null>(null);
  const [openId, setOpenId] = useState<string | null>(null);
  const [detail, setDetail] = useState<Detail | null>(null);
  const [error, setError] = useState('');
  const [drawerError, setDrawerError] = useState('');
  const [assets, setAssets] = useState<AssetAccount[]>([]);
  const [settle, setSettle] = useState<Settle | null>(null);
  const { busy, run } = useSubmit();

  const load = async () => {
    try {
      setOrders((await rpc<Order[]>('accounting', 'io_list', {})) || []);
      setError('');
    } catch (err: any) {
      setError(err.message);
    }
  };
  const loadCenters = async () => {
    try {
      const r = await rpc<{ cost_centers: CostCenter[] }>('accounting', 'segment_report', { p_from: today(), p_to: today() });
      setCenters(r?.cost_centers || []);
    } catch {
      setCenters([]); // cost centre is optional; the form still works without the list
    }
  };
  const loadAssets = async () => {
    try {
      setAssets(await rows<AssetAccount>('accounting', 'accounts', (q) => q.eq('type', 'asset').eq('is_active', true).order('code')));
    } catch {
      setAssets([]); // only needed to capitalise an order
    }
  };
  const loadDetail = async (id: string) => {
    try {
      setDetail(await rpc<Detail>('accounting', 'io_detail', { p_id: id }));
      setDrawerError('');
    } catch (err: any) {
      setDrawerError(err.message);
    }
  };

  useEffect(() => { load(); loadCenters(); loadAssets(); }, []);
  useEffect(() => { setDetail(null); setSettle(null); if (openId) loadDetail(openId); }, [openId]);

  const open = orders?.find((o) => o.id === openId) || null;
  const centerName = (id: string | null) => { const c = centers.find((x) => x.id === id); return c ? `${c.code} ${c.name}` : null; };

  const save = (event: FormEvent) => {
    event.preventDefault();
    if (!form) return;
    return run(async () => {
      try {
        await rpc('accounting', 'io_save', { p_data: {
          ...(form.id ? { id: form.id } : {}),
          code: form.code.trim(), name: form.name.trim(), budget: Number(form.budget || 0),
          cost_center_id: form.cost_center_id || null, start_date: form.start_date || null, end_date: form.end_date || null,
          notes: form.notes.trim() || null,
        } });
        toast.success('Order saved');
        setForm(null);
        await load();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };

  const setStatus = (o: Order) => run(async () => {
    const closing = o.status === 'open';
    if (closing && !(await confirmDialog(`Close ${o.code}? It will take no new costs.`))) return;
    try {
      await rpc('accounting', 'io_set_status', { p_id: o.id, p_open: !closing });
      toast.success(closing ? 'Order closed' : 'Order reopened');
      await load();
    } catch (err: any) {
      setDrawerError(err.message);
    }
  });

  const doSettle = () => run(async () => {
    if (!open || !settle) return;
    if (!settle.target) { setDrawerError(settle.kind === 'cost_centre' ? 'Choose a cost centre' : 'Choose an asset account'); return; }
    const where = settle.kind === 'cost_centre' ? `cost centre ${centerName(settle.target) || ''}`
      : `asset account ${assets.find((a) => a.id === settle.target)?.name || ''}`;
    if (!(await confirmDialog(`Settle ${money(open.spent)} from ${open.code} to ${where} on ${settle.date} and close the order? This posts a journal entry and can't be undone.`))) return;
    try {
      const r = await rpc<{ amount: number; settled_to: string }>('accounting', 'io_settle', {
        p_id: open.id, p_target_kind: settle.kind, p_target: settle.target, p_date: settle.date });
      toast.success(`${money(r?.amount ?? 0)} settled to ${r?.settled_to ?? where}`);
      setSettle(null);
      setDrawerError('');
      await load();
    } catch (err: any) {
      setDrawerError(err.message);
    }
  });

  const assign = (d: Doc) => run(async () => {
    if (!open) return;
    if (!(await confirmDialog("Its posted lines will be tagged to this order. This can't be undone."))) return;
    try {
      const r = await rpc<{ lines: number }>('accounting', 'io_assign', { p_kind: d.kind, p_doc: d.id, p_order: open.id });
      toast.success(`${r?.lines ?? 0} ${r?.lines === 1 ? 'line' : 'lines'} tagged`);
      await Promise.all([loadDetail(open.id), load()]);
    } catch (err: any) {
      setDrawerError(err.message);
    }
  });

  if (!orders) {
    return <div className="stack"><AccountingNav />{error ? <ErrorNotice title="Internal orders didn’t load" message={error} onRetry={() => { load(); }} /> : <SkeletonTable rows={4} columns={7} />}</div>;
  }

  return (
    <div className="stack">
      <AccountingNav />
      <PageHead title="Internal orders" line="Charge expenses and bills to a job and watch spending against its budget. Closed orders take no new costs.">
        <button className="primary" onClick={() => setForm({ ...EMPTY_FORM })}>New order</button>
      </PageHead>

      <ErrorNotice message={error} onRetry={() => { load(); }} />

      {form && (
        <form className="card" onSubmit={save}>
          <h2>{form.id ? 'Edit order' : 'New order'}</h2>
          <p className="muted">A budget for a one-off job, like a fit-out, an event or a repair.</p>
          <div className="form-grid">
            <label>Code<input required maxLength={30} placeholder="IO-001" value={form.code} onChange={(e) => setForm({ ...form, code: e.target.value })} /></label>
            <label>Name<input required maxLength={120} placeholder="Shop fit-out" value={form.name} onChange={(e) => setForm({ ...form, name: e.target.value })} /></label>
            <label>Budget<input required type="number" min="0" step="0.01" value={form.budget} onChange={(e) => setForm({ ...form, budget: e.target.value })} /></label>
            <label>Cost centre (optional)
              <select value={form.cost_center_id} onChange={(e) => setForm({ ...form, cost_center_id: e.target.value })}>
                <option value="">None</option>
                {centers.map((c) => <option key={c.id} value={c.id}>{c.code} {c.name}</option>)}
              </select>
            </label>
            <label>Start date<input type="date" value={form.start_date} onChange={(e) => setForm({ ...form, start_date: e.target.value })} /></label>
            <label>End date<input type="date" min={form.start_date || undefined} value={form.end_date} onChange={(e) => setForm({ ...form, end_date: e.target.value })} /></label>
            <label>Notes<textarea maxLength={500} value={form.notes} onChange={(e) => setForm({ ...form, notes: e.target.value })} /></label>
          </div>
          <div className="form-actions">
            <button type="button" className="ghost" onClick={() => setForm(null)}>Cancel</button>
            <button className="primary" disabled={busy}>Save</button>
          </div>
        </form>
      )}

      {orders.length === 0 ? (
        <div className="card">
          <EmptyState icon="item" title="No internal orders yet" line="Make one for each job you want to budget, then add its costs."
            action={{ label: 'New order', onClick: () => setForm({ ...EMPTY_FORM }) }} />
        </div>
      ) : (
        <div className="card table-wrap" aria-live="polite">
          <table>
            <thead>
              <tr><th>Code</th><th>Name</th><th className="num">Budget</th><th className="num">Spent</th><th className="num">Left</th><th>Used</th><th>Status</th></tr>
            </thead>
            <tbody>
              {orders.map((o) => (
                <tr key={o.id} {...rowOpener(() => setOpenId(o.id))}>
                  <td><strong>{o.code}</strong></td>
                  <td>{o.name}</td>
                  <td className="num">{money(o.budget)}</td>
                  <td className="num">{money(o.spent)}</td>
                  <td className="num" style={Number(o.left) < 0 ? { color: 'var(--danger, #c0392b)' } : undefined}>{money(o.left)}</td>
                  <td><UsedBar pct={o.used_pct} /></td>
                  <td><StatusPill status={o.status} />{o.settled_to && <span className="muted"> settled to {o.settled_to.label}</span>}</td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      )}

      <Drawer open={!!open} title={open ? `${open.code} ${open.name}` : ''} subtitle={open ? `${money(open.spent)} spent of ${money(open.budget)}` : undefined}
        width={680} onClose={() => { setOpenId(null); setDrawerError(''); }}>
        {open && (
          <>
            <ErrorNotice message={drawerError} />
            <Facts items={[
              ['Budget', money(open.budget)],
              ['Spent', money(open.spent)],
              ['Left', money(open.left)],
              ['Used', <UsedBar key="u" pct={open.used_pct} />],
              ['Status', <StatusPill key="s" status={open.status} />],
              ['Cost centre', centerName(open.cost_center_id)],
              ['Dates', open.start_date || open.end_date ? `${open.start_date || '…'} to ${open.end_date || '…'}` : null],
              ['Settled', open.settled_to ? `${money(open.settled_to.amount)} to ${open.settled_to.label} on ${open.settled_to.date}` : null],
              ['Notes', open.notes],
            ]} />
            <DrawerActions>
              <button type="button" className="ghost" onClick={() => { setForm(toForm(open)); setOpenId(null); }}>Edit</button>
              {!open.settled_at && (
                <button type="button" className={open.status === 'open' ? 'ghost danger' : 'primary'} disabled={busy} onClick={() => setStatus(open)}>
                  {open.status === 'open' ? 'Close' : 'Reopen'}
                </button>
              )}
              {!open.settled_at && Number(open.spent) > 0 && !settle && (
                <button type="button" className="primary" disabled={busy}
                  onClick={() => setSettle({ kind: 'cost_centre', target: open.cost_center_id || '', date: today() })}>Settle and close</button>
              )}
            </DrawerActions>

            {settle && (
              <DrawerSection title="Settle and close">
                <p className="muted">Moves the order's net spend of {money(open.spent)} off the order in one journal entry, then closes it.</p>
                <div className="form-grid">
                  <label>Settle to
                    <select value={settle.kind} onChange={(e) => setSettle({ ...settle, kind: e.target.value as Settle['kind'], target: '' })}>
                      <option value="cost_centre">A cost centre (same expense accounts)</option>
                      <option value="asset_account">An asset account (capitalise)</option>
                    </select>
                  </label>
                  {settle.kind === 'cost_centre' ? (
                    <label>Cost centre
                      <select value={settle.target} onChange={(e) => setSettle({ ...settle, target: e.target.value })}>
                        <option value="">Choose…</option>
                        {centers.map((c) => <option key={c.id} value={c.id}>{c.code} {c.name}</option>)}
                      </select>
                    </label>
                  ) : (
                    <label>Asset account
                      <select value={settle.target} onChange={(e) => setSettle({ ...settle, target: e.target.value })}>
                        <option value="">Choose…</option>
                        {assets.map((a) => <option key={a.id} value={a.id}>{a.code ? `${a.code} ` : ''}{a.name}</option>)}
                      </select>
                    </label>
                  )}
                  <label>Date<input type="date" required value={settle.date} onChange={(e) => setSettle({ ...settle, date: e.target.value })} /></label>
                </div>
                <div className="form-actions">
                  <button type="button" className="ghost" onClick={() => setSettle(null)}>Cancel</button>
                  <button type="button" className="primary" disabled={busy} onClick={doSettle}>Settle and close</button>
                </div>
              </DrawerSection>
            )}

            <DrawerSection title="Costs on this order">
              {!detail ? <SkeletonTable rows={2} columns={5} /> : detail.docs.length === 0
                ? <p className="muted">No costs yet. Add expenses or bills below.</p>
                : <DocTable docs={detail.docs} />}
            </DrawerSection>

            <DrawerSection title="Add costs">
              {open.settled_at ? <p className="muted">This order is settled and closed.</p>
                : open.status === 'closed' ? <p className="muted">This order is closed. Reopen it to add costs.</p>
                : !detail ? <SkeletonTable rows={2} columns={6} />
                : detail.available.length === 0 ? <p className="muted">No recent expenses or bills are free to add.</p>
                : <DocTable docs={detail.available} onAdd={assign} busy={busy} />}
            </DrawerSection>
          </>
        )}
      </Drawer>
    </div>
  );
}
