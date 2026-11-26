import { useEffect, useState } from 'react';
import Link from 'next/link';
import { useRouter } from 'next/router';
import AppShell from '@/components/AppShell';
import SchedulerNav from '@/components/SchedulerNav';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { FLAG_TEXT, SAMPLE_BADGE, SAMPLE_STATUS, ageText, clinic, dateText, dateTimeText } from '@/components/ClinicKit';
import useSubmit from '@/lib/useSubmit';
import ErrorNotice from '@/components/ErrorNotice';
import EmptyState from '@/components/EmptyState';
import Icon from '@/components/Icon';
import s from '@/styles/scheduler.module.css';
import { confirmDialog } from '@/components/ConfirmDialog';

// Result entry and the printable lab report. "Print or save as PDF" uses the browser's own PDF printer.
export default function LabReport() {
  return <AppShell><Report /></AppShell>;
}

function Report() {
  const router = useRouter();
  const id = typeof router.query.id === 'string' ? router.query.id : '';
  const [data, setData] = useState<any>(null);
  const [values, setValues] = useState<Record<string, { value: string; comment: string }>>({});
  const [error, setError] = useState('');

  const load = () => clinic('lab_report', { p_order: id }).then((d: any) => {
    setData(d);
    setValues(Object.fromEntries(d.results.map((r: any) => [r.id, { value: r.value || '', comment: r.comment || '' }])));
    setError('');
  }).catch((err) => setError(err.message));
  useEffect(() => { if (id) load(); }, [id]);

  const { busy, run } = useSubmit();
  const save = async (release: boolean) => {
    if (release && !(await confirmDialog('Release this report? Results are locked once it is released.'))) return;
    return run(async () => {
      try {
        const results = Object.entries(values).map(([rid, v]) => ({ id: rid, value: v.value, comment: v.comment }));
        await clinic('lab_results_save', { p_order: id, p_results: results, p_release: release });
        toast.success(release ? 'Report released' : 'Results saved');
        await load();
      } catch (err: any) {
        toast.error(err.message);
      }
    });
  };

  if (error) return <div className="stack"><SchedulerNav /><ErrorNotice title="Could not load the lab report" message={error} onRetry={() => { setError(''); load(); }} /></div>;
  if (router.isReady && !id) return <div className="stack"><SchedulerNav /><EmptyState icon="scheduler" title="No lab order chosen" line="Open a lab order from the Lab page." action={{ label: 'Go to the Lab', href: '/dashboard/scheduler/lab' }} /></div>;
  if (!data) return <div className="stack"><SchedulerNav /><div className="card" role="status" aria-label="Loading lab report"><SkeletonTable rows={5} columns={4} /></div></div>;

  const o = data.order;
  const p = data.patient;
  const locked = ['reported', 'cancelled'].includes(o.status) || !data.can_write;
  const outside = data.results.filter((r: any) => r.flag && r.flag !== 'normal');
  const missing = data.results.filter((r: any) => !(values[r.id]?.value || r.value)).length;
  const range = (r: any) => (r.ref_low != null || r.ref_high != null ? `${r.ref_low ?? ''} – ${r.ref_high ?? ''}` : r.ref_text || '');

  return (
    <div className="stack">
      <SchedulerNav />
      <div className="page-head no-print">
        <div>
          <p className="muted"><Link href="/dashboard/scheduler/lab">Lab</Link> · <Link href={`/dashboard/scheduler/patient?id=${p.id}&tab=lab`}>{p.name}</Link></p>
          <h1>{o.order_number}</h1>
        </div>
        <div className="row-actions">
          {!locked && <button disabled={busy} aria-busy={busy} onClick={() => save(false)}>{busy ? 'Saving…' : 'Save results'}</button>}
          {!locked && <button disabled={busy || missing > 0} className="primary" title={missing ? 'Enter every result before releasing' : undefined} onClick={() => save(true)}>Release report</button>}
          <button onClick={() => window.print()}>Print or save as PDF</button>
        </div>
      </div>

      {(outside.length > 0 || (!locked && missing > 0)) && (
        <section className={`${s.attention} ${outside.length ? s.danger : ''} no-print`} aria-labelledby="rep-attention">
          <h2 id="rep-attention"><Icon name="warn" size={16} />Needs attention</h2>
          <ul>
            {outside.length > 0 && <li>{outside.length === 1 ? '1 result is' : `${outside.length} results are`} outside the reference range: {outside.map((r: any) => `${r.test_name} (${FLAG_TEXT[r.flag]})`).join(', ')}.</li>}
            {!locked && missing > 0 && <li>{missing === 1 ? '1 result is' : `${missing} results are`} still empty. Enter every result before releasing the report.</li>}
          </ul>
        </section>
      )}
      <div className="card stack">
        <div className="row-actions" style={{ justifyContent: 'space-between', alignItems: 'flex-start' }}>
          <div>
            <h2 style={{ margin: 0 }}>{data.company}</h2>
            <div className="muted">Laboratory report</div>
          </div>
          <span className={`badge ${SAMPLE_BADGE[o.status]}`}>{o.status === 'reported' ? 'Final' : SAMPLE_STATUS[o.status]}</span>
        </div>
        <div className="form-grid">
          <div><div className="stat-label">Patient</div>{p.name}{p.kind === 'animal' && <div className="muted">{[p.species, p.breed].filter(Boolean).join(', ')}{p.contact_name ? ` · Owner: ${p.contact_name}` : ''}</div>}</div>
          <div><div className="stat-label">Born</div>{p.date_of_birth ? `${dateText(p.date_of_birth)} (${ageText(p.date_of_birth)})` : '—'}{p.sex ? ` · ${p.sex}` : ''}</div>
          <div><div className="stat-label">Order and sample</div>{o.order_number} · {o.sample_code}{o.sample_type ? ` · ${o.sample_type}` : ''}</div>
          <div><div className="stat-label">Collected</div>{dateTimeText(o.collected_at)}</div>
          <div><div className="stat-label">Received</div>{dateTimeText(o.received_at)}</div>
          <div><div className="stat-label">Reported</div>{dateTimeText(o.reported_at)}{o.reported_by_email ? ` by ${o.reported_by_email}` : ''}</div>
        </div>
        <div className="table-wrap">
          <table>
            <thead><tr><th>Test</th><th>Result</th><th className={s.hidePhone}>Unit</th><th className={s.hidePhone}>Reference range</th><th>Flag</th><th className={s.hidePhone}>Comment</th></tr></thead>
            <tbody>
              {data.results.map((r: any) => (
                <tr key={r.id}>
                  <td>{r.test_name}</td>
                  <td className={s.num}>{locked ? <strong>{r.value || '—'}</strong> : (
                    <input aria-label={`${r.test_name} result`} value={values[r.id]?.value || ''} onChange={(e) => setValues({ ...values, [r.id]: { ...values[r.id], value: e.target.value } })} style={{ maxWidth: 140 }} />
                  )}</td>
                  <td className={s.hidePhone}>{r.unit || ''}</td>
                  <td className={`${s.num} ${s.hidePhone}`}>{range(r)}</td>
                  <td>{r.flag && r.flag !== 'normal' ? <span className="badge overdue">{FLAG_TEXT[r.flag]}</span> : r.flag ? FLAG_TEXT[r.flag] : ''}</td>
                  <td className={`wrap ${s.hidePhone}`}>{locked ? r.comment || '' : (
                    <input aria-label={`${r.test_name} comment`} value={values[r.id]?.comment || ''} onChange={(e) => setValues({ ...values, [r.id]: { ...values[r.id], comment: e.target.value } })} />
                  )}</td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
        {o.notes && <p><strong>Notes:</strong> {o.notes}</p>}
        <p className="muted">Flags are set from the reference range when results are saved. {o.status !== 'reported' && 'This report is not final until it is released.'}</p>
      </div>
    </div>
  );
}
