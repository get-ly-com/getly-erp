import Link from 'next/link';
import { FormEvent, useEffect, useState } from 'react';
import AppShell from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import HrNav from '@/components/HrNav';
import Modal from '@/components/Modal';
import { SkeletonStats, SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import Segmented from '@/components/ui/Segmented';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';

export default function DiversityAnalytics() {
  return <AppShell><DiversityApp /></AppShell>;
}

type Group = {
  group: string; visible: boolean; applied: number | null; interviewed: number | null; offered: number | null; hired: number | null;
  interview_rate: number | null; hire_rate: number | null; flag: boolean; why: string;
};
type Recent = { id: string; full_name: string; job: string; shared: boolean };
type Report = { dimension: string; min_group: number; total: number; shared: number; hidden_groups: number; groups: Group[]; recent: Recent[] };

const DIMENSIONS = [
  { value: 'gender', label: 'Gender' }, { value: 'age_band', label: 'Age' },
  { value: 'disability', label: 'Disability' }, { value: 'ethnic_group', label: 'Ethnic group' }
];
const NAMES: Record<string, string> = {
  woman: 'Woman', man: 'Man', non_binary: 'Non-binary', self_described: 'Described another way', prefer_not: 'Preferred not to say',
  not_shared: 'Not shared', under_25: 'Under 25', '25_34': '25 to 34', '35_44': '35 to 44', '45_54': '45 to 54', '55_plus': '55 and over',
  yes: 'Yes', no: 'No'
};
const BLANK = { applicant: '', gender: '', age_band: '', disability: '', ethnic_group: '' };
const pct = (n: number | null) => (n === null ? '—' : `${Math.round(Number(n) * 100)}%`);

function DiversityApp() {
  const [dimension, setDimension] = useState('gender');
  const [data, setData] = useState<Report | null>(null);
  const [error, setError] = useState('');
  const [form, setForm] = useState<typeof BLANK | null>(null);
  const { busy, run } = useSubmit();

  const load = async (dim = dimension) => {
    try {
      setData(await rpc<Report>('hr', 'diversity_report', { p_dimension: dim, p_from: null, p_to: null }));
      setError('');
    } catch (err: any) {
      setError(err.message);
    }
  };
  useEffect(() => { setData(null); load(dimension); }, [dimension]);

  const set = (key: keyof typeof BLANK, value: string) => form && setForm({ ...form, [key]: value });

  const save = (event: FormEvent) => {
    event.preventDefault();
    if (!form) return;
    return run(async () => {
      try {
        const { applicant, ...rest } = form;
        await rpc('hr', 'save_applicant_self_id', { p_applicant: applicant, p_data: rest });
        toast.success('Answers saved', { detail: 'They only count towards totals. Nobody sees them per person.' });
        setForm(null);
        await load();
      } catch (err: any) {
        toast.error('Could not save', { detail: err.message });
      }
    });
  };

  const flagged = data ? data.groups.filter((g) => g.flag) : [];

  return (
    <div className="stack">
      <HrNav />
      <div className="page-head">
        <div>
          <div className="muted small"><Link href="/dashboard/hr/recruitment">Recruitment</Link> / Diversity</div>
          <h1 style={{ margin: '4px 0' }}>Diversity in hiring</h1>
          <p className="muted">How different groups move through hiring, from answers applicants choose to share.
            Groups with fewer than 5 people are hidden so nobody can be identified.</p>
        </div>
        <div className="row-actions">
          <Segmented label="Group by" size="sm" value={dimension} onChange={setDimension} options={DIMENSIONS} />
          <button className="primary" disabled={!data || data.recent.length === 0} onClick={() => setForm({ ...BLANK, applicant: data?.recent[0]?.id || '' })}>Record answers</button>
        </div>
      </div>

      {error && <ErrorNotice message={error} onRetry={() => load()} />}
      {!data ? (!error && <><SkeletonStats count={3} /><SkeletonTable rows={4} columns={6} /></>) : data.total === 0 ? (
        <div className="card"><EmptyState icon="chart" title="No applicants yet" line="Once people apply, you can see how each group moves through hiring." /></div>
      ) : (
        <>
          <div className="stats">
            <div className="card"><div className="stat-label">Applicants</div><div className="stat-value">{data.total}</div></div>
            <div className="card"><div className="stat-label">Shared their answers</div><div className="stat-value">{pct(data.total ? data.shared / data.total : null)}</div>
              <div className="muted small">{data.shared} of {data.total}</div></div>
            <div className="card"><div className="stat-label">Groups to look at</div><div className="stat-value">{flagged.length}</div>
              <div className="muted small">{data.hidden_groups} small group{data.hidden_groups === 1 ? '' : 's'} hidden</div></div>
          </div>

          {flagged.length > 0 && (
            <div className="card">
              <strong>{flagged.length} group{flagged.length === 1 ? ' is' : 's are'} moving through hiring at a noticeably lower rate.</strong>
              <div className="muted small">This uses the four-fifths rule: a group whose rate is under 80% of the best group's rate is worth a closer look.
                It does not prove bias on its own, especially with small numbers.</div>
            </div>
          )}

          <div className="card table-wrap">
            <table>
              <thead><tr><th>Group</th><th className="num">Applied</th><th className="num">Interviewed</th><th className="num">Offered</th>
                <th className="num">Hired</th><th className="num">Interview rate</th><th className="num">Hire rate</th><th>Why?</th></tr></thead>
              <tbody>
                {data.groups.map((g) => (
                  <tr key={g.group}>
                    <td><strong>{NAMES[g.group] || g.group}</strong>{g.flag && <> <span className="badge overdue">Look closer</span></>}</td>
                    <td className="num">{g.visible ? g.applied : '—'}</td>
                    <td className="num">{g.visible ? g.interviewed : '—'}</td>
                    <td className="num">{g.visible ? g.offered : '—'}</td>
                    <td className="num">{g.visible ? g.hired : '—'}</td>
                    <td className="num">{pct(g.interview_rate)}</td>
                    <td className="num">{pct(g.hire_rate)}</td>
                    <td className="wrap muted small">{g.why}</td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
          <p className="muted small">Answers are optional and kept apart from the application. Only owners and admins see these totals.</p>
        </>
      )}

      {form && data && (
        <Modal title="Record an applicant's answers" onClose={() => setForm(null)}>
          <form className="stack" onSubmit={save}>
            <p className="muted small" style={{ margin: 0 }}>Only record what the applicant chose to tell you. Leave anything they did not answer blank.</p>
            <label>Applicant
              <select required value={form.applicant} onChange={(e) => set('applicant', e.target.value)}>
                {data.recent.map((r) => <option key={r.id} value={r.id}>{r.full_name}, {r.job}{r.shared ? ' (already recorded)' : ''}</option>)}
              </select>
            </label>
            <label>Gender
              <select value={form.gender} onChange={(e) => set('gender', e.target.value)}>
                <option value="">Not answered</option>
                {['woman', 'man', 'non_binary', 'self_described', 'prefer_not'].map((k) => <option key={k} value={k}>{NAMES[k]}</option>)}
              </select>
            </label>
            <label>Age
              <select value={form.age_band} onChange={(e) => set('age_band', e.target.value)}>
                <option value="">Not answered</option>
                {['under_25', '25_34', '35_44', '45_54', '55_plus', 'prefer_not'].map((k) => <option key={k} value={k}>{NAMES[k]}</option>)}
              </select>
            </label>
            <label>Disability
              <select value={form.disability} onChange={(e) => set('disability', e.target.value)}>
                <option value="">Not answered</option>
                {['yes', 'no', 'prefer_not'].map((k) => <option key={k} value={k}>{NAMES[k]}</option>)}
              </select>
            </label>
            <label>Ethnic group (in their words)<input maxLength={60} value={form.ethnic_group} onChange={(e) => set('ethnic_group', e.target.value)} /></label>
            <div className="row-actions">
              <button type="button" onClick={() => setForm(null)}>Cancel</button>
              <button className="primary" type="submit" disabled={busy}>{busy ? 'Saving...' : 'Save answers'}</button>
            </div>
          </form>
        </Modal>
      )}
    </div>
  );
}
