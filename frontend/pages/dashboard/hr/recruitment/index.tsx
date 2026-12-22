import Link from 'next/link';
import Segmented from '@/components/ui/Segmented';
import ErrorNotice from '@/components/ErrorNotice';
import { useRouter } from 'next/router';
import { useEffect, useState } from 'react';
import AppShell from '@/components/AppShell';
import { CandidateEmailsCard } from '@/components/CandidateEmails';
import EmptyState from '@/components/EmptyState';
import HrNav from '@/components/HrNav';
import Icon from '@/components/Icon';
import { CareersForm, JobForm, TemplateForm } from '@/components/RecruitForms';
import { SkeletonStats, SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { formatDate } from '@/lib/api';
import { rpc } from '@/lib/db';
import { STAGES, WORK_MODES, WORK_TYPES, whenText } from '@/lib/people';
import s from '@/styles/people.module.css';

export default function Recruitment() {
  return <AppShell><RecruitmentApp /></AppShell>;
}

const STATUS_WORDS: Record<string, { label: string; badge: string }> = {
  draft: { label: 'Draft', badge: 'draft' },
  open: { label: 'Open', badge: 'open' },
  closed: { label: 'Closed', badge: 'closed' }
};

function RecruitmentApp() {
  const router = useRouter();
  const [data, setData] = useState<any>(null);
  const [error, setError] = useState('');
  const [adding, setAdding] = useState(false);
  const [careers, setCareers] = useState(false);
  const [template, setTemplate] = useState<any>(null);
  const [show, setShow] = useState<'open' | 'all'>('open');

  const load = async () => {
    try {
      setData(await rpc('hr', 'recruiting'));
      setError('');
    } catch (err: any) {
      setError(err.message);
    }
  };
  useEffect(() => { load(); }, []);

  const copyLink = async () => {
    const url = `${window.location.origin}/careers/${data.careers.slug}`;
    try {
      await navigator.clipboard.writeText(url);
      toast.success('Link copied', { detail: url });
    } catch {
      toast.info('Your careers page', { detail: url });
    }
  };

  if (error && !data) return <div className="stack"><HrNav /><ErrorNotice message={error} onRetry={() => load()} /></div>;

  const jobs: any[] = data?.jobs || [];
  const shown = show === 'open' ? jobs.filter((job) => job.status !== 'closed') : jobs;
  const count = (job: any, stage: string) => Number(job.stages?.[stage] || 0);
  const active = (job: any) => ['applied', 'screening', 'interview', 'offer'].reduce((sum, stage) => sum + count(job, stage), 0);
  const manager = data?.is_manager;

  return (
    <div className="stack">
      <HrNav />
      <div className="page-head">
        <div>
          <h1>Recruitment</h1>
          <p className="muted">Post jobs, take applications on your careers page, and move people from applied to hired.</p>
        </div>
        <div className="row-actions">
          <Link className="button" href="/dashboard/hr/recruitment/referrals">Referrals</Link>
          <Link className="button" href="/dashboard/hr/recruitment/manager-review">Manager review</Link>
          <Link className="button" href="/dashboard/hr/recruitment/checks">Checks</Link>
          {manager && <Link className="button" href="/dashboard/hr/recruitment/diversity">Diversity</Link>}
          {manager && <Link className="button" href="/dashboard/hr/recruitment/reports">Reports</Link>}
          {manager && <button onClick={() => setCareers(true)}>Careers page</button>}
          {manager && <button className="primary" onClick={() => setAdding(true)}>New job</button>}
        </div>
      </div>

      {!data ? <><SkeletonStats count={3} /><SkeletonTable rows={4} columns={5} /></> : (
        <>
          <div className="stats">
            <div className="card"><div className="stat-label">Open jobs</div><div className="stat-value">{jobs.filter((job) => job.status === 'open').length}</div></div>
            <div className="card"><div className="stat-label">People in progress</div><div className="stat-value">{jobs.reduce((sum, job) => sum + active(job), 0)}</div></div>
            <div className="card"><div className="stat-label">New this week</div><div className="stat-value">{jobs.reduce((sum, job) => sum + Number(job.new_this_week || 0), 0)}</div></div>
            <div className="card"><div className="stat-label">Interviews in the next 2 weeks</div><div className="stat-value">{data.upcoming.length}</div></div>
          </div>

          {manager && (
            <div className="card" style={{ display: 'flex', justifyContent: 'space-between', alignItems: 'center', gap: 12, flexWrap: 'wrap' }}>
              {data.careers?.is_on ? (
                <>
                  <div>
                    <strong>Your careers page is live</strong>
                    <div className="muted small">Open jobs show at /careers/{data.careers.slug}. Share it on your website and social pages.</div>
                  </div>
                  <div className="row-actions">
                    <button className="small always" onClick={copyLink}><Icon name="copy" size={14} /> Copy link</button>
                    <a className="button small always" href={`/careers/${data.careers.slug}`} target="_blank" rel="noreferrer"><Icon name="external" size={14} /> Open</a>
                  </div>
                </>
              ) : (
                <>
                  <div>
                    <strong>Take applications online</strong>
                    <div className="muted small">Turn on a careers page with your open jobs and a simple application form.</div>
                  </div>
                  <button className="small" onClick={() => setCareers(true)}>Set up careers page</button>
                </>
              )}
            </div>
          )}

          {jobs.length === 0 ? (
            <div className="card">
              <EmptyState icon="team" title="No jobs yet"
                line={manager ? 'Add your first job. It stays a draft until you open it on your careers page.' : 'Jobs you are the hiring manager or an interviewer for show here.'}
                action={manager ? { label: 'New job', onClick: () => setAdding(true) } : undefined} />
            </div>
          ) : (
            <>
              <div className="report-filters">
                <div>
                  <Segmented label="Show jobs" size="sm" value={show} onChange={setShow} options={[
                    { value: 'open', label: `Open and draft ${jobs.filter((job) => job.status !== 'closed').length}` },
                    { value: 'all', label: `All jobs ${jobs.length}` }
                  ]} />
                </div>
              </div>
              <p className="sr-only" role="status" aria-live="polite">{`${shown.length} ${shown.length === 1 ? 'job' : 'jobs'} shown`}</p>
              <div className="card table-wrap">
                <table>
                  <thead><tr><th>Job</th><th>Status</th><th>Pipeline</th><th className="num">Hired</th><th>Hiring manager</th></tr></thead>
                  <tbody>
                    {shown.map((job) => (
                      <tr key={job.id} style={{ cursor: 'pointer' }} onClick={() => router.push(`/dashboard/hr/recruitment/${job.id}`)}>
                        <td className="wrap">
                          <Link href={`/dashboard/hr/recruitment/${job.id}`} onClick={(e) => e.stopPropagation()}><strong>{job.title}</strong></Link>
                          <div className="muted small">{[job.department, job.location, WORK_TYPES[job.employment_type], WORK_MODES[job.work_mode]].filter(Boolean).join(' · ')}</div>
                        </td>
                        <td><span className={`badge ${STATUS_WORDS[job.status].badge}`}>{STATUS_WORDS[job.status].label}</span>
                          {job.opened_at && job.status === 'open' && <div className="muted small">Since {formatDate(job.opened_at)}</div>}</td>
                        <td>
                          <div className={s.miniStages}>
                            {STAGES.slice(0, 4).map((stage) => <span key={stage.key}>{stage.label} {count(job, stage.key)}</span>)}
                          </div>
                        </td>
                        <td className="num">{count(job, 'hired')} of {job.openings}</td>
                        <td>{job.hiring_manager || <span className="muted">None</span>}</td>
                      </tr>
                    ))}
                    {shown.length === 0 && <tr><td colSpan={5} className="empty">No open jobs. See all jobs for closed ones.</td></tr>}
                  </tbody>
                </table>
              </div>
            </>
          )}

          {data.upcoming.length > 0 && (
            <div className="card stack">
              <h2 style={{ margin: 0 }}>Coming up</h2>
              <div className="table-wrap">
                <table>
                  <thead><tr><th>When</th><th>Who</th><th>Job</th><th><span className="sr-only">Actions</span></th></tr></thead>
                  <tbody>
                    {data.upcoming.map((row: any) => (
                      <tr key={row.id}>
                        <td>{whenText(row.starts_at)}</td>
                        <td><Link href={`/dashboard/hr/recruitment/${row.job_id}?applicant=${row.applicant_id}`}>{row.applicant}</Link></td>
                        <td>{row.job}</td>
                        <td className="row-actions">{row.room_url && <a className="button small ghost always" href={row.room_url} target="_blank" rel="noreferrer">Join video</a>}</td>
                      </tr>
                    ))}
                  </tbody>
                </table>
              </div>
            </div>
          )}

          {manager && <CandidateEmailsCard />}

          {manager && (
            <div className="card stack">
              <div className="page-head" style={{ margin: 0 }}>
                <div>
                  <h2 style={{ margin: 0 }}>Offer letters</h2>
                  <p className="muted" style={{ margin: 0 }}>Templates fill in the person&apos;s name, job, pay and start date for you.</p>
                </div>
                <button className="small" onClick={() => setTemplate({})}>New template</button>
              </div>
              <div className={s.chips}>
                <span className="chip">Standard offer letter (built in)</span>
                {data.templates.map((row: any) => <button key={row.id} className="small ghost" onClick={() => setTemplate(row)}>{row.name}</button>)}
              </div>
            </div>
          )}
        </>
      )}

      {adding && <JobForm onClose={() => setAdding(false)} onSaved={(job) => router.push(`/dashboard/hr/recruitment/${job.id}`)} />}
      {careers && <CareersForm careers={data?.careers} company={data?.company} onClose={() => setCareers(false)} onSaved={async () => { setCareers(false); await load(); }} />}
      {template && <TemplateForm template={template.id ? template : undefined} starter={data.default_template}
        onClose={() => setTemplate(null)} onSaved={async () => { setTemplate(null); await load(); }} />}
    </div>
  );
}
