import { FormEvent, useEffect, useState } from 'react';
import AppShell from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import HrNav from '@/components/HrNav';
import Modal from '@/components/Modal';
import { SkeletonStats, SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { confirmDialog } from '@/components/ConfirmDialog';
import { formatDate } from '@/lib/api';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';

// Internal moves: promotions, transfers, sideways moves, secondments and projects, how many people moved, and who
// has been in the company 3+ years without a move. HR managers only.
export default function Moves() {
  return <AppShell><MovesApp /></AppShell>;
}

type Move = { id: string; employee_id: string; name: string; kind: string; from_title: string | null; to_title: string | null; from_department: string | null; to_department: string | null; effective_date: string; end_date: string | null; note: string | null; source: string };
type Data = {
  since: string; headcount: number; people_moved: number; rate: number | null; by_kind: Record<string, number>;
  by_department: { department: string; moves_in: number; moves_out: number }[]; moves: Move[];
  no_move: { employee_id: string; name: string; job_title: string | null; start_date: string; why: string }[];
  people: { id: string; name: string; job_title: string | null }[]; departments: { id: string; name: string }[];
};

const KIND: Record<string, string> = { promotion: 'Promotion', transfer: 'Transfer to another team', sideways: 'Sideways move', secondment: 'Secondment', project: 'Project' };
const blank = { employee_id: '', kind: 'promotion', to_title: '', to_department_id: '', effective_date: new Date().toISOString().slice(0, 10), end_date: '', note: '', apply: true };

function MovesApp() {
  const [data, setData] = useState<Data | null>(null);
  const [error, setError] = useState('');
  const [months, setMonths] = useState(12);
  const [form, setForm] = useState<any | null>(null);
  const { busy, run } = useSubmit();

  const load = async (m = months) => {
    try { setData(await rpc<Data>('hr', 'mobility_overview', { p_months: m })); setError(''); } catch (err: any) { setError(err.message); }
  };
  useEffect(() => { load(); }, []);

  const act = (fn: () => Promise<any>, done: string) => run(async () => {
    try { await fn(); toast.success(done); await load(); return true; }
    catch (err: any) { toast.error('That didn’t work', { detail: err.message }); return false; }
  });

  if (!data) return <div className="stack"><HrNav />{error ? <ErrorNotice title="Could not open internal moves" message={error} onRetry={() => load()} /> : <><SkeletonStats count={4} /><SkeletonTable rows={5} columns={5} /></>}</div>;

  const save = async (e: FormEvent) => {
    e.preventDefault();
    if (await act(() => rpc('hr', 'mobility_record', { p_data: form }), 'Move recorded')) setForm(null);
  };
  const changesRecord = ['promotion', 'transfer', 'sideways'].includes(form?.kind);

  return (
    <div className="stack">
      <HrNav />
      <div className="page-head">
        <div>
          <h1>Internal moves</h1>
          <p className="muted">Promotions, transfers, secondments and projects inside the company since {formatDate(data.since)}. Picks from Opportunities are added here by themselves.</p>
        </div>
        <div className="actions">
          <select aria-label="Period" value={months} onChange={(e) => { const m = Number(e.target.value); setMonths(m); load(m); }}>
            <option value={6}>Last 6 months</option><option value={12}>Last 12 months</option><option value={24}>Last 2 years</option><option value={60}>Last 5 years</option>
          </select>
          <button className="primary" onClick={() => setForm({ ...blank })}>Record a move</button>
        </div>
      </div>

      <div className="stats">
        <div className="card"><div className="stat-label">People who moved</div><div className="stat-value">{data.people_moved}</div><div className="muted small">of {data.headcount} active staff</div></div>
        <div className="card"><div className="stat-label">Internal move rate</div><div className="stat-value">{data.rate === null ? '—' : `${data.rate}%`}</div><div className="muted small">people moved / active staff</div></div>
        <div className="card"><div className="stat-label">Promotions</div><div className="stat-value">{data.by_kind.promotion || 0}</div></div>
        <div className="card"><div className="stat-label">No move in 3+ years</div><div className="stat-value">{data.no_move.length}</div></div>
      </div>

      <section className="card stack" aria-label="Moves">
        <h2 style={{ margin: 0 }}>Moves</h2>
        {data.moves.length === 0 ? <EmptyState icon="team" title="No moves in this period" line="Record promotions and transfers here, or pick people from Opportunities." compact /> : (
          <div className="table-wrap">
            <table>
              <thead><tr><th>Person</th><th>Move</th><th>From</th><th>To</th><th>When</th><th>Note</th><th /></tr></thead>
              <tbody>{data.moves.map((m) => (
                <tr key={m.id}>
                  <td>{m.name}</td>
                  <td>{KIND[m.kind]}{m.source === 'marketplace' && <span className="muted small" style={{ display: 'block' }}>from Opportunities</span>}</td>
                  <td className="small">{m.from_title || '—'}<span className="muted" style={{ display: 'block' }}>{m.from_department || ''}</span></td>
                  <td className="small">{m.to_title || '—'}<span className="muted" style={{ display: 'block' }}>{m.to_department || ''}</span></td>
                  <td className="small">{formatDate(m.effective_date)}{m.end_date ? ` to ${formatDate(m.end_date)}` : ''}</td>
                  <td className="small">{m.note || '—'}</td>
                  <td className="num"><button className="ghost small" disabled={busy} onClick={async () => { if (await confirmDialog(`Delete this move for ${m.name}? Their staff record is not changed back.`)) act(() => rpc('hr', 'mobility_delete', { p_id: m.id }), 'Move deleted'); }}>Delete</button></td>
                </tr>
              ))}</tbody>
            </table>
          </div>
        )}
      </section>

      {data.by_department.length > 0 && (
        <section className="card stack" aria-label="By team">
          <h2 style={{ margin: 0 }}>Moves between teams</h2>
          <div className="table-wrap"><table>
            <thead><tr><th>Team</th><th className="num">Moved in</th><th className="num">Moved out</th></tr></thead>
            <tbody>{data.by_department.map((d) => <tr key={d.department}><td>{d.department}</td><td className="num">{d.moves_in}</td><td className="num">{d.moves_out}</td></tr>)}</tbody>
          </table></div>
        </section>
      )}

      <section className="card stack" aria-label="No move in 3 years">
        <h2 style={{ margin: 0 }}>No move in 3+ years</h2>
        <p className="muted small" style={{ margin: 0 }}>A prompt for a career talk, not a judgement. Contractors are left out.</p>
        {data.no_move.length === 0 ? <p className="muted small">Nobody.</p> : (
          <div className="table-wrap"><table>
            <thead><tr><th>Person</th><th>Job</th><th>Why listed</th></tr></thead>
            <tbody>{data.no_move.map((p) => <tr key={p.employee_id}><td>{p.name}</td><td>{p.job_title || '—'}</td><td className="small">{p.why}</td></tr>)}</tbody>
          </table></div>
        )}
      </section>

      {form && (
        <Modal title="Record a move" onClose={() => setForm(null)}>
          <form className="stack" onSubmit={save}>
            <label>Person<select required value={form.employee_id} onChange={(e) => setForm({ ...form, employee_id: e.target.value })}>
              <option value="">Pick a person…</option>{data.people.map((p) => <option key={p.id} value={p.id}>{p.name}{p.job_title ? ` · ${p.job_title}` : ''}</option>)}</select></label>
            <label>Type of move<select value={form.kind} onChange={(e) => setForm({ ...form, kind: e.target.value })}>{Object.entries(KIND).map(([k, v]) => <option key={k} value={k}>{v}</option>)}</select></label>
            <label>New job title<input maxLength={100} value={form.to_title} onChange={(e) => setForm({ ...form, to_title: e.target.value })} placeholder="Leave blank to keep the current title" /></label>
            <label>New team<select value={form.to_department_id} onChange={(e) => setForm({ ...form, to_department_id: e.target.value })}><option value="">Same team</option>{data.departments.map((d) => <option key={d.id} value={d.id}>{d.name}</option>)}</select></label>
            <label>Takes effect<input type="date" required value={form.effective_date} onChange={(e) => setForm({ ...form, effective_date: e.target.value })} /></label>
            {!changesRecord && <label>Ends<input type="date" value={form.end_date} onChange={(e) => setForm({ ...form, end_date: e.target.value })} /></label>}
            <label>Note<textarea rows={2} maxLength={500} value={form.note} onChange={(e) => setForm({ ...form, note: e.target.value })} /></label>
            {changesRecord && <label className="small"><input type="checkbox" checked={form.apply} onChange={(e) => setForm({ ...form, apply: e.target.checked })} /> Also update their job title and team on their staff record</label>}
            <div className="actions"><button type="button" className="ghost" onClick={() => setForm(null)}>Cancel</button><button className="primary" disabled={busy}>Save</button></div>
          </form>
        </Modal>
      )}
    </div>
  );
}
