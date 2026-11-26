import { FormEvent, useState } from 'react';
import AppShell from '@/components/AppShell';
import CompNav from '@/components/CompNav';
import Drawer from '@/components/Drawer';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import { SkeletonStats, SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { formatDate, money, today } from '@/lib/api';
import { rpc } from '@/lib/db';
import { Grant, useComp } from '@/lib/comp';
import useSubmit from '@/lib/useSubmit';
import Segmented from '@/components/ui/Segmented';
import k from '@/styles/compensation.module.css';
import { confirmDialog } from '@/components/ConfirmDialog';

export default function CompEquity() {
  return <AppShell><Equity /></AppShell>;
}

const KIND: Record<string, string> = { options: 'Options', rsu: 'RSUs', shares: 'Shares' };
const units = (n: number) => Number(n).toLocaleString();

function Equity() {
  const { data, error, setError, load } = useComp();
  const [form, setForm] = useState<null | { employee: string; kind: string; units: string; strike: string; grant_date: string; vesting_start: string; cliff: string; months: string; note: string }>(null);
  const [price, setPrice] = useState('');
  const { busy, run } = useSubmit();
  const [openId, setOpenId] = useState<string | null>(null);
  const [q, setQ] = useState('');
  const [show, setShow] = useState<'active' | 'all'>('active');

  const save = (event: FormEvent) => {
    event.preventDefault();
    if (!form) return;
    return run(async () => {
      try {
        await rpc('comp', 'save_grant', {
          p_employee: form.employee, p_kind: form.kind, p_units: Number(form.units),
          p_strike: form.kind === 'options' ? Number(form.strike) : null, p_grant_date: form.grant_date,
          p_vesting_start: form.vesting_start || form.grant_date, p_cliff: Number(form.cliff), p_months: Number(form.months), p_note: form.note
        });
        toast.success('Grant added');
        setForm(null);
        await load();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };

  const savePrice = (event: FormEvent) => {
    event.preventDefault();
    return run(async () => {
      try {
        await rpc('comp', 'save_share_price', { p_price: Number(price), p_date: today() });
        toast.success('Share price saved');
        setPrice('');
        await load();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };

  const cancel = async (g: Grant) => {
    if (!(await confirmDialog(`Cancel ${g.person}'s grant? Vesting stops today.`))) return;
    return run(async () => {
      try {
        await rpc('comp', 'cancel_grant', { p_grant: g.id, p_date: today() });
        toast.success('Grant cancelled');
        await load();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };

  if (!data) {
    return <div className="stack"><CompNav />{error ? <ErrorNotice title="Could not load compensation" message={error} onRetry={() => load()} /> : <><SkeletonStats count={3} /><SkeletonTable rows={4} columns={6} /></>}</div>;
  }

  const cur = data.currency;
  const active = data.grants.filter((g) => g.status === 'active');
  const totalValue = active.reduce((s, g) => s + Number(g.value || 0), 0);

  return (
    <div className="stack">
      <CompNav />
      <div className="page-head">
        <div>
          <h1>Equity</h1>
          <p className="muted">Option, RSU and share grants with monthly vesting after a cliff.</p>
        </div>
        {data.can_edit && data.people.length > 0 && (
          <button className="primary" onClick={() => setForm({ employee: data.people[0].employee_id, kind: 'options', units: '', strike: '', grant_date: today(), vesting_start: '', cliff: '12', months: '48', note: '' })}>Add grant</button>
        )}
      </div>

      <ErrorNotice message={error} />
      {(() => {
        const soon = new Date(Date.now() + 60 * 864e5).toISOString().slice(0, 10);
        const cliffOf = (g: Grant) => { const d = new Date(`${g.vesting_start}T00:00:00`); d.setMonth(d.getMonth() + Number(g.cliff_months)); return d.toISOString().slice(0, 10); };
        const cliffs = active.filter((g) => { const c = cliffOf(g); return c >= today() && c <= soon; });
        return cliffs.length > 0 && (
          <div className={`card ${k.attention}`} role="note" aria-label="Coming up">
            <strong>Coming up</strong>
            <ul><li>{cliffs.map((g) => `${g.person} (${formatDate(cliffOf(g))})`).join(', ')} {cliffs.length === 1 ? 'reaches a vesting cliff' : 'reach vesting cliffs'} in the next 60 days. Their first block of units vests then.</li></ul>
          </div>
        );
      })()}

      <div className="card">
        <p>Share price: <strong>{data.share_price === null ? 'not set' : money(data.share_price, cur)}</strong>
          {data.share_price_date && <span className="muted"> on {formatDate(data.share_price_date)}</span>}
          {' · '}value of active grants: <strong>{data.share_price === null ? '—' : money(totalValue, cur)}</strong></p>
        {data.can_edit && (
          <form className="report-filters" onSubmit={savePrice}>
            <label>New share price ({cur})<input required type="number" min="0" step="any" value={price} onChange={(e) => setPrice(e.target.value)} /></label>
            <button className="small" disabled={busy}>Save price</button>
          </form>
        )}
      </div>

      {form && (
        <form className="card" onSubmit={save}>
          <h2>Add a grant</h2>
          <div className="form-grid">
            <label>Employee
              <select required value={form.employee} onChange={(e) => setForm({ ...form, employee: e.target.value })}>
                {data.people.map((p) => <option key={p.employee_id} value={p.employee_id}>{p.name}</option>)}
              </select>
            </label>
            <label>Type
              <select value={form.kind} onChange={(e) => setForm({ ...form, kind: e.target.value })}>
                <option value="options">Options</option><option value="rsu">RSUs</option><option value="shares">Shares</option>
              </select>
            </label>
            <label>Units<input required type="number" min="1" step="any" value={form.units} onChange={(e) => setForm({ ...form, units: e.target.value })} /></label>
            {form.kind === 'options' && (
              <label>Strike price ({cur})<input required type="number" min="0" step="any" value={form.strike} onChange={(e) => setForm({ ...form, strike: e.target.value })} /></label>
            )}
            <label>Grant date<input required type="date" value={form.grant_date} onChange={(e) => setForm({ ...form, grant_date: e.target.value })} /></label>
            <label>Vesting starts<input type="date" value={form.vesting_start} onChange={(e) => setForm({ ...form, vesting_start: e.target.value })} /></label>
            <label>Cliff (months)<input required type="number" min="0" max="120" value={form.cliff} onChange={(e) => setForm({ ...form, cliff: e.target.value })} /></label>
            <label>Vesting period (months)<input required type="number" min="1" max="240" value={form.months} onChange={(e) => setForm({ ...form, months: e.target.value })} /></label>
            <label>Note<input maxLength={300} value={form.note} onChange={(e) => setForm({ ...form, note: e.target.value })} /></label>
          </div>
          <div className="form-actions">
            <button type="button" onClick={() => setForm(null)}>Cancel</button>
            <button className="primary" disabled={busy}>Add grant</button>
          </div>
        </form>
      )}

      <div className="card table-wrap">
        {data.grants.length === 0 ? (
          <EmptyState compact icon="money" title="No equity grants yet" line="Grants and their vesting appear here." />
        ) : (
          <>
          <div className={k.listBar}>
            <label className={k.search}><span className="sr-only">Search grants</span>
              <input type="search" placeholder="Search employee" value={q} onChange={(e) => setQ(e.target.value)} /></label>
            <Segmented label="Show grants" size="sm" value={show} onChange={setShow} options={[{ value: 'active', label: `Active ${active.length}` }, { value: 'all', label: `All ${data.grants.length}` }]} />
          </div>
          <table className={k.collapse}>
            <thead><tr><th>Employee</th><th className={k.lo}>Type</th><th className="num">Units</th><th className="num">Vested</th><th className={k.lo}>Schedule</th><th className="num">Value</th><th>Status</th><th /></tr></thead>
            <tbody>
              {data.grants.filter((g) => (show === 'all' || g.status === 'active') && g.person.toLowerCase().includes(q.trim().toLowerCase())).map((g) => (
                <tr key={g.id} className={g.status === 'active' ? '' : 'muted'} tabIndex={0} style={{ cursor: 'pointer' }} aria-label={`Open ${g.person}'s grant`} onClick={(e) => { if (!(e.target as HTMLElement).closest('button, a, input, select')) { setOpenId(g.id); } }} onKeyDown={(e) => { if ((e.key === 'Enter' || e.key === ' ') && e.target === e.currentTarget) { e.preventDefault(); setOpenId(g.id); } }}>
                  <td>{g.person}</td>
                  <td className={k.lo}>{KIND[g.kind] || g.kind}{g.strike_price !== null && <span className="muted"> @ {money(g.strike_price, cur)}</span>}</td>
                  <td className="num">{units(g.units)}</td>
                  <td className="num">{units(g.vested)} <span className="muted">({Math.round((Number(g.vested) / Number(g.units)) * 100)}%)</span></td>
                  <td className={k.lo}>{formatDate(g.vesting_start)} · {g.cliff_months}-month cliff · {g.vesting_months} months</td>
                  <td className="num">{g.value === null ? '—' : money(g.value, cur)}</td>
                  <td><span className={`badge ${g.status === 'active' ? 'active' : 'cancelled'}`}>{g.status === 'active' ? 'Active' : 'Cancelled'}</span></td>
                  <td className="num">{data.can_edit && g.status === 'active' && <button type="button" className="ghost small" disabled={busy} onClick={() => cancel(g)}>Cancel</button>}</td>
                </tr>
              ))}
            </tbody>
          </table>
          </>
        )}
      </div>

      {(() => {
        const open = data.grants.find((g) => g.id === openId) || null;
        return (
          <Drawer open={!!open} title={open?.person || ''} subtitle={open ? `${KIND[open.kind] || open.kind} grant` : undefined} onClose={() => setOpenId(null)}
            footer={open && <a className="button" href={`/dashboard/hr/employee/${open.employee_id}`}>Open employee</a>}>
            {open && (
              <dl className="stack">
                <div><dt className="stat-label">Units</dt><dd className="stat-value">{units(open.units)}</dd></div>
                <div><dt className="stat-label">Vested</dt><dd>{units(open.vested)} ({Math.round((Number(open.vested) / Number(open.units)) * 100)}%)</dd></div>
                {open.strike_price !== null && <div><dt className="stat-label">Strike price</dt><dd>{money(open.strike_price, cur)}</dd></div>}
                <div><dt className="stat-label">Vesting</dt><dd>{formatDate(open.vesting_start)} · {open.cliff_months}-month cliff · {open.vesting_months} months</dd></div>
                <div><dt className="stat-label">Value</dt><dd>{open.value === null ? '—' : money(open.value, cur)}</dd></div>
                <div><dt className="stat-label">Status</dt><dd>{open.status === 'active' ? 'Active' : 'Cancelled'}</dd></div>
              </dl>
            )}
          </Drawer>
        );
      })()}
    </div>
  );
}
