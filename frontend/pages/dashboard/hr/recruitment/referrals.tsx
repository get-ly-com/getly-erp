import Link from 'next/link';
import ErrorNotice from '@/components/ErrorNotice';
import { FormEvent, useEffect, useState } from 'react';
import AppShell from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import HrNav from '@/components/HrNav';
import Modal from '@/components/Modal';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { formatDate, money } from '@/lib/api';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';

export default function Referrals() {
  return <AppShell><ReferralsApp /></AppShell>;
}

type Job = { id: string; title: string; location: string | null; department: string | null };
type Referral = {
  id: string; applicant_id: string; candidate: string; email: string; job_id: string; job: string; referrer: string;
  is_mine: boolean; how_they_know: string | null; stage: string; stage_word: string; status: string;
  hired_on: string | null; bonus_amount: number; bonus_due_on: string | null; bonus_status: string; bonus_paid_at: string | null; created_at: string;
};
type Data = { is_manager: boolean; currency: string; default_bonus: number; bonus_after_days: number; jobs: Job[]; referrals: Referral[] };

const STATUS: Record<string, { label: string; badge: string }> = {
  submitted: { label: 'Submitted', badge: 'draft' },
  in_progress: { label: 'In progress', badge: 'open' },
  hired: { label: 'Hired', badge: 'paid' },
  not_hired: { label: 'Not hired', badge: 'closed' }
};

const BLANK = { job: '', full_name: '', email: '', phone: '', cv_url: '', how_they_know: '', cover_note: '' };

function ReferralsApp() {
  const [data, setData] = useState<Data | null>(null);
  const [error, setError] = useState('');
  const [form, setForm] = useState<typeof BLANK | null>(null);
  const [settings, setSettings] = useState<{ bonus: string; days: string } | null>(null);
  const [bonusFor, setBonusFor] = useState<{ id: string; amount: string } | null>(null);
  const { busy, run } = useSubmit();

  const load = async () => {
    try {
      setData(await rpc<Data>('hr', 'referrals'));
      setError('');
    } catch (err: any) {
      setError(err.message);
    }
  };
  useEffect(() => { load(); }, []);

  const refer = (event: FormEvent) => {
    event.preventDefault();
    if (!form) return;
    return run(async () => {
      try {
        const { job, ...rest } = form;
        await rpc('hr', 'refer_candidate', { p_job: job, p_data: rest });
        toast.success('Thanks for the referral', { detail: `${form.full_name} is in the pipeline now.` });
        setForm(null);
        await load();
      } catch (err: any) {
        toast.error('That did not go through', { detail: err.message });
      }
    });
  };

  const saveSettings = (event: FormEvent) => {
    event.preventDefault();
    if (!settings) return;
    return run(async () => {
      try {
        setData(await rpc<Data>('hr', 'save_referral_settings', { p_default_bonus: Number(settings.bonus || 0), p_after_days: Number(settings.days || 0) }));
        toast.success('Referral bonus saved', { detail: 'New referrals get this amount. Existing ones keep theirs.' });
        setSettings(null);
      } catch (err: any) {
        toast.error('Could not save', { detail: err.message });
      }
    });
  };

  const update = (id: string, bonus: number | null, paid: boolean | null, done?: string) => run(async () => {
    try {
      setData(await rpc<Data>('hr', 'update_referral', { p_referral: id, p_bonus: bonus, p_paid: paid }));
      if (done) toast.success(done);
      setBonusFor(null);
    } catch (err: any) {
      toast.error('Could not update', { detail: err.message });
    }
  });

  if (!data) return <div className="stack"><HrNav />{error ? <ErrorNotice message={error} onRetry={() => load()} /> : <SkeletonTable rows={4} columns={5} />}</div>;

  const cur = data.currency;
  const rows = data.referrals;
  const due = rows.filter((r) => r.bonus_status === 'due');
  const dueTotal = due.reduce((sum, r) => sum + Number(r.bonus_amount), 0);

  return (
    <div className="stack">
      <HrNav />
      <div className="page-head">
        <div>
          <div className="muted small"><Link href="/dashboard/hr/recruitment">Recruitment</Link> / Referrals</div>
          <h1 style={{ margin: '4px 0' }}>Referrals</h1>
          <p className="muted">Know someone great? Refer them for an open job and follow how it goes.
            {Number(data.default_bonus) > 0 && <> You get {money(data.default_bonus, cur)} if they are hired and stay {data.bonus_after_days} days.</>}</p>
        </div>
        <div className="row-actions">
          {data.is_manager && <button onClick={() => setSettings({ bonus: String(data.default_bonus || ''), days: String(data.bonus_after_days) })}>Bonus settings</button>}
          <button className="primary" disabled={data.jobs.length === 0} onClick={() => setForm({ ...BLANK, job: data.jobs[0]?.id || '' })}>Refer someone</button>
        </div>
      </div>

      <div className="stats">
        <div className="card"><div className="stat-label">{data.is_manager ? 'Referrals' : 'Your referrals'}</div><div className="stat-value">{rows.length}</div></div>
        <div className="card"><div className="stat-label">In progress</div><div className="stat-value">{rows.filter((r) => r.status === 'in_progress' || r.status === 'submitted').length}</div></div>
        <div className="card"><div className="stat-label">Hired</div><div className="stat-value">{rows.filter((r) => r.status === 'hired').length}</div></div>
        <div className="card"><div className="stat-label">Bonuses due</div><div className="stat-value">{money(dueTotal, cur)}</div></div>
      </div>

      {data.is_manager && due.length > 0 && (
        <div className="card">
          <strong>{due.length} referral bonus{due.length === 1 ? '' : 'es'} due, {money(dueTotal, cur)} in total.</strong>
          <div className="muted small">Pay these through your next pay run or as a one-off payment, then mark them paid here. Nothing is added to payroll for you.</div>
        </div>
      )}

      {rows.length === 0 ? (
        <div className="card">
          <EmptyState icon="team" title="No referrals yet"
            line={data.jobs.length ? 'Refer a friend or past colleague for one of the open jobs.' : 'There are no open jobs right now. Check back when one opens.'}
            action={data.jobs.length ? { label: 'Refer someone', onClick: () => setForm({ ...BLANK, job: data.jobs[0].id }) } : undefined} />
        </div>
      ) : (
        <div className="card table-wrap">
          <table>
            <thead><tr><th>Candidate</th><th>Job</th>{data.is_manager && <th>Referred by</th>}<th>Status</th><th className="num">Bonus</th><th><span className="sr-only">Actions</span></th></tr></thead>
            <tbody>
              {rows.map((r) => (
                <tr key={r.id}>
                  <td className="wrap">
                    {data.is_manager ? <Link href={`/dashboard/hr/recruitment/${r.job_id}?applicant=${r.applicant_id}`}><strong>{r.candidate}</strong></Link> : <strong>{r.candidate}</strong>}
                    <div className="muted small">Referred {formatDate(r.created_at)}{r.how_they_know ? ` · ${r.how_they_know}` : ''}</div>
                  </td>
                  <td>{r.job}</td>
                  {data.is_manager && <td>{r.referrer}</td>}
                  <td>
                    <span className={`badge ${STATUS[r.status].badge}`}>{STATUS[r.status].label}</span>
                    {r.status === 'in_progress' && <div className="muted small">At {r.stage_word}</div>}
                    {r.hired_on && <div className="muted small">Starts {formatDate(r.hired_on)}</div>}
                  </td>
                  <td className="num">
                    {Number(r.bonus_amount) > 0 ? money(r.bonus_amount, cur) : <span className="muted">None</span>}
                    <div className="muted small">
                      {r.bonus_status === 'paid' && `Paid ${formatDate(r.bonus_paid_at)}`}
                      {r.bonus_status === 'due' && 'Due now'}
                      {r.bonus_status === 'waiting' && `Due ${formatDate(r.bonus_due_on)}`}
                      {r.bonus_status === 'on_hire' && 'If hired'}
                    </div>
                  </td>
                  <td className="row-actions">
                    {data.is_manager && r.bonus_status !== 'paid' && (
                      <button className="small ghost" disabled={busy} onClick={() => setBonusFor({ id: r.id, amount: String(r.bonus_amount || '') })}>Set bonus</button>
                    )}
                    {data.is_manager && (r.bonus_status === 'due' || r.bonus_status === 'waiting') && (
                      <button className="small" disabled={busy} onClick={() => update(r.id, null, true, 'Marked as paid')}>Mark paid</button>
                    )}
                    {data.is_manager && r.bonus_status === 'paid' && (
                      <button className="small ghost" disabled={busy} onClick={() => update(r.id, null, false, 'Marked as not paid')}>Undo paid</button>
                    )}
                  </td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      )}

      {form && (
        <Modal title="Refer someone" onClose={() => setForm(null)}>
          <form className="stack" onSubmit={refer}>
            <div className="form-grid">
              <label>Job
                <select required value={form.job} onChange={(e) => setForm({ ...form, job: e.target.value })}>
                  {data.jobs.map((j) => <option key={j.id} value={j.id}>{[j.title, j.location].filter(Boolean).join(' · ')}</option>)}
                </select>
              </label>
              <label>Their name<input required maxLength={200} value={form.full_name} onChange={(e) => setForm({ ...form, full_name: e.target.value })} /></label>
              <label>Email<input required type="email" maxLength={254} value={form.email} onChange={(e) => setForm({ ...form, email: e.target.value })} /></label>
              <label>Phone (optional)<input maxLength={40} value={form.phone} onChange={(e) => setForm({ ...form, phone: e.target.value })} /></label>
              <label>CV or LinkedIn link (optional)<input type="url" maxLength={500} placeholder="https://" value={form.cv_url} onChange={(e) => setForm({ ...form, cv_url: e.target.value })} /></label>
              <label>How do you know them?<input maxLength={500} placeholder="We worked together at…" value={form.how_they_know} onChange={(e) => setForm({ ...form, how_they_know: e.target.value })} /></label>
            </div>
            <label>Why they would be good (optional)<textarea rows={3} maxLength={4000} value={form.cover_note} onChange={(e) => setForm({ ...form, cover_note: e.target.value })} /></label>
            <div className="form-actions">
              <button type="button" onClick={() => setForm(null)}>Cancel</button>
              <button className="primary" disabled={busy}>Send referral</button>
            </div>
          </form>
        </Modal>
      )}

      {settings && (
        <Modal title="Referral bonus" onClose={() => setSettings(null)}>
          <form className="stack" onSubmit={saveSettings}>
            <p className="muted" style={{ margin: 0 }}>The bonus shows as due once the person has been hired and stayed this many days after their start date. You pay it yourself; it is not added to payroll.</p>
            <div className="form-grid">
              <label>Bonus per hire ({cur})<input type="number" min="0" step="any" value={settings.bonus} onChange={(e) => setSettings({ ...settings, bonus: e.target.value })} /></label>
              <label>Due after (days)<input type="number" min="0" max="730" value={settings.days} onChange={(e) => setSettings({ ...settings, days: e.target.value })} /></label>
            </div>
            <div className="form-actions">
              <button type="button" onClick={() => setSettings(null)}>Cancel</button>
              <button className="primary" disabled={busy}>Save</button>
            </div>
          </form>
        </Modal>
      )}

      {bonusFor && (
        <Modal title="Bonus for this referral" onClose={() => setBonusFor(null)}>
          <form className="stack" onSubmit={(e) => { e.preventDefault(); update(bonusFor.id, Number(bonusFor.amount || 0), null, 'Bonus updated'); }}>
            <label>Amount ({cur})<input type="number" min="0" step="any" value={bonusFor.amount} onChange={(e) => setBonusFor({ ...bonusFor, amount: e.target.value })} /></label>
            <div className="form-actions">
              <button type="button" onClick={() => setBonusFor(null)}>Cancel</button>
              <button className="primary" disabled={busy}>Save</button>
            </div>
          </form>
        </Modal>
      )}
    </div>
  );
}
