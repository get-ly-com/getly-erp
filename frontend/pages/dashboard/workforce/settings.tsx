import { FormEvent, useEffect, useState } from 'react';
import AppShell, { useAccount } from '@/components/AppShell';
import { SkeletonText } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import WorkforceNav from '@/components/WorkforceNav';
import { api } from '@/lib/api';
import { rows, rpc, rpcMaybe } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import ErrorNotice from '@/components/ErrorNotice';
import s from '@/styles/workforce.module.css';

export default function WorkforceSettings() {
  return <AppShell><SettingsApp /></AppShell>;
}

// Accounts the database accepts for contractor bills
const usable = (row: any) => ['expense', 'asset'].includes(row.type) && !row.is_cash && !['1200', '1400', '1590'].includes(String(row.code));

function SettingsApp() {
  const isManager = useAccount()?.isManager;
  const [form, setForm] = useState<{ max_tenure_months: string; expiry_warning_days: string; expense_account_id: string } | null>(null);
  const [accounts, setAccounts] = useState<any[]>([]);
  const [questions, setQuestions] = useState<any[]>([]);
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const set = (key: string, value: string) => setForm((current) => (current ? { ...current, [key]: value } : current));

  const load = () => {
    setError('');
    rows('workforce', 'settings')
      .then((found) => {
        const row = found[0] || {};
        setForm({
          max_tenure_months: String(row.max_tenure_months ?? 18),
          expiry_warning_days: String(row.expiry_warning_days ?? 30),
          expense_account_id: row.expense_account_id || ''
        });
      })
      .catch((err) => setError(err.message));
    api.get('/api/accounting/accounts').then((list: any) => setAccounts((Array.isArray(list) ? list : []).filter(usable))).catch(() => setAccounts([]));
    rpcMaybe<any[]>('workforce', 'risk_questions', {}, false).then((q) => setQuestions(q || [])).catch(() => setQuestions([]));
  };

  useEffect(() => {
    load();
  }, []);

  const submit = (event: FormEvent) => {
    event.preventDefault();
    if (!form) return;
    return run(async () => {
      try {
        await rpc('workforce', 'save_settings', {
          p_data: {
            max_tenure_months: Number(form.max_tenure_months),
            expiry_warning_days: Number(form.expiry_warning_days),
            expense_account_id: form.expense_account_id || null
          }
        });
        toast.success('Hiring settings saved');
        setError('');
      } catch (err: any) {
        setError(err.message);
      }
    });
  };

  return (
    <div className="stack">
      <WorkforceNav />
      <div className="page-head">
        <div>
          <h1>Settings</h1>
          <p className="muted">Your rules for outside help: how long people can stay, when to warn you, and where their bills go in the books.</p>
        </div>
      </div>

      {!isManager && <p className="muted">Only owners and admins can change these.</p>}

      <form className="card" onSubmit={submit} aria-label="Hiring settings">
        {!form ? (error ? <ErrorNotice message={error} onRetry={load} /> : <SkeletonText lines={4} />) : (
          <>
            <fieldset disabled={!isManager} style={{ border: 0, padding: 0, margin: 0 }}>
              <div className="form-grid">
                <label>Longest stay (months)
                  <input type="number" min={1} max={120} required value={form.max_tenure_months} onChange={(e) => set('max_tenure_months', e.target.value)} />
                  <span className="muted" style={{ fontWeight: 400, fontSize: 'var(--text-sm)' }}>We warn you as a contractor gets close, since long stays can make them look like staff.</span>
                </label>
                <label>Warn before an end date (days)
                  <input type="number" min={1} max={365} required value={form.expiry_warning_days} onChange={(e) => set('expiry_warning_days', e.target.value)} />
                  <span className="muted" style={{ fontWeight: 400, fontSize: 'var(--text-sm)' }}>Engagements ending within this many days show on the overview.</span>
                </label>
                <label style={{ gridColumn: '1 / -1' }}>Expense account for contractor bills
                  <select value={form.expense_account_id} onChange={(e) => set('expense_account_id', e.target.value)}>
                    <option value="">Default (6000)</option>
                    {accounts.map((row) => <option key={row.id} value={row.id}>{row.code} · {row.name}</option>)}
                  </select>
                </label>
              </div>
            </fieldset>
            <ErrorNotice message={error} />
            {isManager && <div className="form-actions"><button disabled={busy} className="primary">Save settings</button></div>}
          </>
        )}
      </form>

      {questions.length > 0 && (
        <section className="card stack" aria-labelledby="wf-risk">
          <div>
            <h2 id="wf-risk" style={{ margin: 0, fontSize: 'var(--text-lg)' }}>How the employee risk check scores</h2>
            <p className="muted" style={{ margin: '4px 0 0' }}>Each yes adds points. 5 or more is medium risk, 9 or more is high. Run it from a contractor's page.</p>
          </div>
          <div>
            {questions.map((q) => (
              <div key={q.key} className={s.question} style={{ cursor: 'default' }}>
                <span>{q.text}</span>
                <span className={s.weight}>{q.weight} {Number(q.weight) === 1 ? 'point' : 'points'}</span>
              </div>
            ))}
          </div>
        </section>
      )}
    </div>
  );
}
