import Link from 'next/link';
import { useRouter } from 'next/router';
import { FormEvent, useEffect, useState } from 'react';
import AppShell from '@/components/AppShell';
import { confirmDialog } from '@/components/ConfirmDialog';
import EmptyState from '@/components/EmptyState';
import { Card, GovPage, Loading, Pill, Stat, when, useRpc } from '@/components/GovKit';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';

// Audit report (migration 8362): built from the fieldwork, rated by plain rules with the reasons, frozen when issued.

export default function AuditReport() {
  return <AppShell><ReportApp /></AppShell>;
}

type Body = {
  totals: { steps: number; done: number; exceptions: number; items_tested: number; items_failed: number };
  rating: string; why: string[];
  areas: { area: string; steps: number; passed: number; exceptions: number; tested: number; failed: number }[];
  issues: { area: string; step: string; risk: string; tested: number; failed: number; note: string }[];
  plan: { area: string; year: number; owner_name: string } | null; built_at: string;
};
type Report = {
  can_edit: boolean; title: string; summary: string; rating_override: string | null; override_reason: string;
  status: 'draft' | 'issued'; issued_at: string | null; body: Body;
};
type Audits = { audits: { id: string; title: string }[] };

const TITLE = 'Audit report';
const LINE = 'The write-up for one audit, built from the checklist. Issue it when it is ready and it is frozen as it was.';
const RATING: Record<string, { label: string; tone: 'good' | 'warn' | 'bad' | 'muted' }> = {
  satisfactory: { label: 'Satisfactory', tone: 'good' }, some_improvement: { label: 'Some improvement needed', tone: 'warn' },
  major_improvement: { label: 'Major improvement needed', tone: 'bad' }, not_enough_work: { label: 'Not enough work done yet', tone: 'muted' }
};

function ReportApp() {
  const router = useRouter();
  const audit = typeof router.query.audit === 'string' ? router.query.audit : '';
  const audits = useRpc<Audits>('audits');
  if (!audit) {
    if (!audits.data) return <Loading title={TITLE} line={LINE} error={audits.error} onRetry={audits.reload} />;
    return (
      <GovPage title={TITLE} line={LINE}>
        {audits.data.audits.length === 0
          ? <EmptyState title="No audits yet" line="Create an audit and record its fieldwork first." action={<Link className="button primary" href="/dashboard/governance/audits">Go to audits</Link>} />
          : <Card title="Pick an audit"><ul>{audits.data.audits.map((a) => (
              <li key={a.id}><Link href={`/dashboard/governance/audit-report?audit=${a.id}`}>{a.title}</Link></li>))}</ul></Card>}
      </GovPage>
    );
  }
  return <ReportView audit={audit} auditTitle={audits.data?.audits.find((a) => a.id === audit)?.title || 'Audit'} />;
}

function ReportView({ audit, auditTitle }: { audit: string; auditTitle: string }) {
  const { data, error, reload } = useRpc<Report>('am_report', { p_audit: audit }, [audit]);
  const { busy, run } = useSubmit();
  const [f, setF] = useState({ title: '', summary: '', override: '', reason: '' });
  useEffect(() => {
    if (data) setF({ title: data.title, summary: data.summary, override: data.rating_override || '', reason: data.override_reason });
  }, [data]);
  if (!data) return <Loading title={TITLE} line={LINE} error={error} onRetry={reload} />;

  const b = data.body;
  const issued = data.status === 'issued';
  const rating = RATING[data.rating_override || b.rating] || RATING.not_enough_work;
  const canWrite = data.can_edit && !issued;

  const save = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      try {
        await rpc('grc', 'am_report_save', { p_audit: audit, p_title: f.title, p_summary: f.summary, p_rating_override: f.override || null, p_override_reason: f.reason });
        toast.success('Report saved');
        await reload();
      } catch (err: any) { toast.error('Could not save the report', { detail: err.message }); }
    });
  };
  const issue = () => run(async () => {
    if (!(await confirmDialog('Issue this report? It will be frozen as it is now and can no longer be changed.'))) return;
    try { await rpc('grc', 'am_report_issue', { p_audit: audit }); toast.success('Report issued'); await reload(); }
    catch (err: any) { toast.error('Could not issue the report', { detail: err.message }); }
  });

  return (
    <GovPage title={data.title || `${TITLE}: ${auditTitle}`} line={issued ? `Issued ${when(data.issued_at)}. This is the copy as it was then.` : LINE} actions={<>
      <Link className="button ghost" href={`/dashboard/governance/audit-fieldwork?audit=${audit}`}>Fieldwork</Link>
      <button type="button" className="ghost" onClick={() => window.print()}>Print</button>
      {canWrite && <button type="button" className="primary" disabled={busy} onClick={issue}>Issue report</button>}
    </>}>
      <div className="stats">
        <Stat label="Overall rating" value={<Pill tone={rating.tone}>{rating.label}</Pill>} note={data.rating_override ? 'Set by hand' : 'Worked out from the checklist'} />
        <Stat label="Steps finished" value={`${b.totals.done} of ${b.totals.steps}`} />
        <Stat label="Items failed" value={`${b.totals.items_failed} of ${b.totals.items_tested}`} tone={b.totals.items_failed ? 'bad' : 'good'} />
      </div>
      <Card title="Why this rating">
        <ul>{b.why.map((w) => <li key={w}>{w}</li>)}</ul>
        {data.rating_override && <p><strong>Changed by hand:</strong> {data.override_reason}</p>}
        <p className="muted small">Rules: under 80% of steps finished means not enough work; a high-risk failure or 10% or more of items failing means major improvement; any other failure means some improvement.</p>
      </Card>
      {b.plan && <Card title="From the audit plan"><p>{b.plan.area} ({b.plan.year}){b.plan.owner_name && `, looked after by ${b.plan.owner_name}`}</p></Card>}
      <Card title="By area">
        {b.areas.length === 0 ? <p className="muted">No test steps yet.</p> : (
          <div className="table-wrap"><table>
            <thead><tr><th>Area</th><th>Steps</th><th>Passed</th><th>With failures</th><th>Items failed</th></tr></thead>
            <tbody>{b.areas.map((a) => <tr key={a.area}><td>{a.area}</td><td>{a.steps}</td><td>{a.passed}</td><td>{a.exceptions}</td><td>{a.failed} of {a.tested}</td></tr>)}</tbody>
          </table></div>
        )}
      </Card>
      <Card title="What we found">
        {b.issues.length === 0 ? <p className="muted">No failures found.</p> : (
          <ul>{b.issues.map((i, n) => (
            <li key={n}><strong>{i.area || 'General'}:</strong> {i.step}. {i.failed} of {i.tested} items failed{i.risk === 'high' ? ' (high risk)' : ''}.{i.note && ` ${i.note}`}</li>))}</ul>
        )}
        <p className="muted small">Log each one as a finding on the <Link href={`/dashboard/governance/audits?id=${audit}`}>audit</Link> to track the fix.</p>
      </Card>
      {canWrite ? (
        <Card title="Write-up">
          <form className="stack" onSubmit={save}>
            <label>Report title<input value={f.title} onChange={(e) => setF({ ...f, title: e.target.value })} placeholder={`${TITLE}: ${auditTitle}`} /></label>
            <label>Summary<textarea rows={5} value={f.summary} onChange={(e) => setF({ ...f, summary: e.target.value })} placeholder="What was looked at, what was found, what should happen next." /></label>
            <div className="row" style={{ gap: 12 }}>
              <label>Rating<select value={f.override} onChange={(e) => setF({ ...f, override: e.target.value })}>
                <option value="">Use the worked-out rating</option>
                {['satisfactory', 'some_improvement', 'major_improvement'].map((k) => <option key={k} value={k}>{RATING[k].label}</option>)}
              </select></label>
              {f.override && <label>Reason for changing it<input required value={f.reason} onChange={(e) => setF({ ...f, reason: e.target.value })} /></label>}
            </div>
            <div className="row"><button className="primary" type="submit" disabled={busy}>{busy ? 'Saving…' : 'Save write-up'}</button></div>
          </form>
        </Card>
      ) : data.summary ? <Card title="Summary"><p style={{ whiteSpace: 'pre-wrap' }}>{data.summary}</p></Card> : null}
    </GovPage>
  );
}
