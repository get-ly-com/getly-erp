import Link from 'next/link';
import { FormEvent, useEffect, useState } from 'react';
import AppShell from '@/components/AppShell';
import { confirmDialog } from '@/components/ConfirmDialog';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import HrNav from '@/components/HrNav';
import Modal from '@/components/Modal';
import { SkeletonStats, SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { formatDate, money, today } from '@/lib/api';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';

// Training budget: a yearly amount for the company or each department, and the training spend logged against it.
// Warns at 80% used and when over (migration 8131).
export default function TrainingBudget() {
  return <AppShell><BudgetApp /></AppShell>;
}

const STATE: Record<string, { label: string; badge: string }> = {
  ok: { label: 'On track', badge: 'active' },
  warning: { label: '80% or more used', badge: 'due' },
  over: { label: 'Over budget', badge: 'overdue' },
  no_budget: { label: 'No budget set', badge: 'draft' }
};

function BudgetApp() {
  const [year, setYear] = useState(new Date().getFullYear());
  const [data, setData] = useState<any>(null);
  const [error, setError] = useState('');
  const [setting, setSetting] = useState<any>(null);
  const [adding, setAdding] = useState(false);
  const { busy, run } = useSubmit();

  const load = async (y = year) => {
    try {
      setData(await rpc('learning', 'budget_overview', { p_year: y }));
      setError('');
    } catch (err: any) {
      setError(err.message);
    }
  };
  useEffect(() => { load(year); }, [year]);

  const remove = async (line: any) => {
    if (!(await confirmDialog(`Delete "${line.description}" (${money(line.amount)})?`))) return;
    run(async () => {
      try {
        await rpc('learning', 'spend_delete', { p_id: line.id });
        toast.success('Spend deleted');
        await load();
      } catch (err: any) {
        toast.error(err.message);
      }
    });
  };

  const total = (key: 'budget' | 'spent') => (data?.lines || []).reduce((sum: number, l: any) => sum + Number(l[key] || 0), 0);

  return (
    <div className="stack">
      <HrNav />
      <div className="page-head">
        <div>
          <h1>Training budget</h1>
          <p className="muted">How much you planned to spend on training this year, what has gone out, and what is left.</p>
        </div>
        <div className="row-actions">
          <label className="inline">Year
            <select value={year} onChange={(e) => setYear(Number(e.target.value))}>
              {[0, 1, 2, 3].map((n) => new Date().getFullYear() + 1 - n).map((y) => <option key={y} value={y}>{y}</option>)}
            </select>
          </label>
          <Link className="button" href="/dashboard/hr/learning">All training</Link>
          <button onClick={() => setSetting({ department_id: '' })}>Set a budget</button>
          <button className="primary" onClick={() => setAdding(true)}>Log spend</button>
        </div>
      </div>
      {error && <ErrorNotice message={error} onRetry={() => load()} />}

      {!data ? <><SkeletonStats count={3} /><SkeletonTable rows={4} columns={5} /></> : (
        <>
          <div className="stats">
            <div className="card"><div className="stat-label">Budget for {data.year}</div><div className="stat-value">{money(total('budget'))}</div></div>
            <div className="card"><div className="stat-label">Spent</div><div className="stat-value">{money(total('spent'))}</div></div>
            <div className="card"><div className="stat-label">Left</div><div className="stat-value">{money(total('budget') - total('spent'))}</div></div>
          </div>

          <div className="card">
            <h2>By department</h2>
            {data.lines.length === 0 ? (
              <EmptyState icon="check" title="No budget or spend this year" line="Set a budget for the company or a department to start tracking."
                action={{ label: 'Set a budget', onClick: () => setSetting({ department_id: '' }) }} />
            ) : (
              <div className="table-wrap">
                <table>
                  <thead><tr><th>Department</th><th className="num">Budget</th><th className="num">Spent</th><th className="num">Left</th><th>Status</th><th /></tr></thead>
                  <tbody>
                    {data.lines.map((l: any) => (
                      <tr key={l.department_id || 'company'}>
                        <td>{l.department}</td>
                        <td className="num">{l.budget === null ? '-' : money(l.budget)}</td>
                        <td className="num">{money(l.spent)}</td>
                        <td className="num">{l.left === null ? '-' : money(l.left)}</td>
                        <td><span className={`badge ${STATE[l.state].badge}`}>{STATE[l.state].label}{l.used_pct !== null ? ` · ${l.used_pct}%` : ''}</span></td>
                        <td className="row-actions">
                          <button className="ghost small" onClick={() => setSetting({ department_id: l.department_id || '', amount: l.budget ?? '' })}>Change budget</button>
                        </td>
                      </tr>
                    ))}
                  </tbody>
                </table>
              </div>
            )}
          </div>

          <div className="card">
            <h2>Spend in {data.year}</h2>
            {data.spend.length === 0 ? <p className="muted">Nothing logged yet.</p> : (
              <div className="table-wrap">
                <table>
                  <thead><tr><th>Date</th><th>What for</th><th>Department</th><th>Person</th><th>Course</th><th className="num">Amount</th><th /></tr></thead>
                  <tbody>
                    {data.spend.map((s: any) => (
                      <tr key={s.id}>
                        <td>{formatDate(s.spent_on)}</td>
                        <td>{s.description}</td>
                        <td>{s.department || '-'}</td>
                        <td>{s.person || '-'}</td>
                        <td>{s.course || '-'}</td>
                        <td className="num">{money(s.amount)}</td>
                        <td className="row-actions"><button className="ghost small danger" disabled={busy} aria-label={`Delete ${s.description}`} onClick={() => remove(s)}>Delete</button></td>
                      </tr>
                    ))}
                  </tbody>
                </table>
              </div>
            )}
          </div>
        </>
      )}

      {setting && data && <BudgetForm year={year} initial={setting} departments={data.departments}
        onClose={() => setSetting(null)} onSaved={() => { setSetting(null); load(); }} />}
      {adding && data && <SpendForm data={data} onClose={() => setAdding(false)} onSaved={() => { setAdding(false); load(); }} />}
    </div>
  );
}

function BudgetForm({ year, initial, departments, onClose, onSaved }: { year: number; initial: any; departments: any[]; onClose: () => void; onSaved: () => void }) {
  const [department, setDepartment] = useState<string>(initial.department_id || '');
  const [amount, setAmount] = useState<string>(initial.amount === undefined || initial.amount === null ? '' : String(initial.amount));
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const submit = (event: FormEvent) => {
    event.preventDefault();
    return run(async () => {
      try {
        await rpc('learning', 'budget_set', { p_year: year, p_department: department || null, p_amount: amount === '' ? null : Number(amount) });
        toast.success(amount === '' ? 'Budget removed' : 'Budget saved');
        onSaved();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };
  return (
    <Modal title={`Training budget for ${year}`} onClose={onClose}>
      <form onSubmit={submit}>
        <label>For
          <select value={department} onChange={(e) => setDepartment(e.target.value)}>
            <option value="">Whole company / no department</option>
            {departments.map((d) => <option key={d.id} value={d.id}>{d.name}</option>)}
          </select>
        </label>
        <label style={{ marginTop: 12 }}>Amount<input type="number" min={0} step="0.01" value={amount} onChange={(e) => setAmount(e.target.value)} placeholder="Leave empty to remove" /></label>
        {error && <p className="error" role="alert">{error}</p>}
        <div className="row-actions" style={{ marginTop: 16 }}>
          <button type="button" className="ghost" onClick={onClose}>Cancel</button>
          <button className="primary" disabled={busy}>{busy ? 'Saving' : 'Save'}</button>
        </div>
      </form>
    </Modal>
  );
}

function SpendForm({ data, onClose, onSaved }: { data: any; onClose: () => void; onSaved: () => void }) {
  const [form, setForm] = useState({ spent_on: today(), description: '', amount: '', department: '', employee: '', course: '' });
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const set = (key: keyof typeof form, value: string) => setForm({ ...form, [key]: value });
  const submit = (event: FormEvent) => {
    event.preventDefault();
    return run(async () => {
      try {
        await rpc('learning', 'spend_add', {
          p_spent_on: form.spent_on, p_description: form.description, p_amount: Number(form.amount),
          p_department: form.department || null, p_employee: form.employee || null, p_course: form.course || null
        });
        toast.success('Spend logged');
        onSaved();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };
  return (
    <Modal title="Log training spend" onClose={onClose}>
      <form onSubmit={submit}>
        <label>What it was for<input required maxLength={200} value={form.description} onChange={(e) => set('description', e.target.value)} placeholder="For example First aid course fee" /></label>
        <label style={{ marginTop: 12 }}>Amount<input required type="number" min={0.01} step="0.01" value={form.amount} onChange={(e) => set('amount', e.target.value)} /></label>
        <label style={{ marginTop: 12 }}>Date<input required type="date" value={form.spent_on} onChange={(e) => set('spent_on', e.target.value)} /></label>
        <label style={{ marginTop: 12 }}>Person (optional)
          <select value={form.employee} onChange={(e) => set('employee', e.target.value)}>
            <option value="">Nobody in particular</option>
            {data.people.map((p: any) => <option key={p.id} value={p.id}>{p.name}</option>)}
          </select>
        </label>
        <label style={{ marginTop: 12 }}>Department (optional, taken from the person if left empty)
          <select value={form.department} onChange={(e) => set('department', e.target.value)}>
            <option value="">Whole company / from the person</option>
            {data.departments.map((d: any) => <option key={d.id} value={d.id}>{d.name}</option>)}
          </select>
        </label>
        <label style={{ marginTop: 12 }}>Course (optional)
          <select value={form.course} onChange={(e) => set('course', e.target.value)}>
            <option value="">No course</option>
            {data.courses.map((c: any) => <option key={c.id} value={c.id}>{c.title}</option>)}
          </select>
        </label>
        {error && <p className="error" role="alert">{error}</p>}
        <div className="row-actions" style={{ marginTop: 16 }}>
          <button type="button" className="ghost" onClick={onClose}>Cancel</button>
          <button className="primary" disabled={busy}>{busy ? 'Saving' : 'Log spend'}</button>
        </div>
      </form>
    </Modal>
  );
}
