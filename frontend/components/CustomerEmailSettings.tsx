import Link from 'next/link';
import { FormEvent, ReactNode, useCallback, useEffect, useState } from 'react';
import { useAccount } from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import Modal from '@/components/Modal';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';

// Shared screen for the automatic customer emails (912): shop order emails and subscription emails.
// Each email type is switched on or off per company; the emails go out through the normal email queue.

export type EmailKind = {
  key: string;
  title: string;
  line: string;
  days?: { key: string; label: string; min: number; max: number };
  extra?: { key: string; label: string };
};

type Props = {
  schema: 'commerce' | 'billing';
  fns: { get: string; save: string; preview: string };
  nav: ReactNode;
  title: string;
  intro: string;
  kinds: EmailKind[];
  recordHref: (row: any) => string;
  refLabel: (row: any) => string;
};

const STATUS: Record<string, [string, string]> = {
  queued: ['pending', 'Waiting to send'],
  held: ['pending', 'Held'],
  sending: ['pending', 'Sending'],
  sent: ['paid', 'Sent'],
  failed: ['failed', 'Failed'],
  bounced: ['failed', 'Bounced'],
  skipped: ['cancelled', 'Not sent'],
  cancelled: ['cancelled', 'Cancelled']
};

const when = (value?: string | null) => (value ? new Date(value).toLocaleString(undefined, { day: 'numeric', month: 'short', hour: '2-digit', minute: '2-digit' }) : '');

export default function CustomerEmailSettings({ schema, fns, nav, title, intro, kinds, recordHref, refLabel }: Props) {
  const account = useAccount();
  const isManager = !!account?.isManager;
  const [data, setData] = useState<any>(null);
  const [form, setForm] = useState<Record<string, any> | null>(null);
  const [error, setError] = useState('');
  const [problem, setProblem] = useState('');
  const [preview, setPreview] = useState<{ title: string; subject: string; html: string; sample: boolean } | null>(null);
  const { busy, run } = useSubmit();

  const apply = (result: any) => {
    setData(result);
    const v = result.settings || {};
    const next: Record<string, any> = { note: v.note || '' };
    kinds.forEach((k) => {
      next[k.key] = v[k.key] !== false;
      if (k.days) next[k.days.key] = String(v[k.days.key] ?? k.days.min);
      if (k.extra) next[k.extra.key] = !!v[k.extra.key];
    });
    setForm(next);
  };

  const load = useCallback(async () => {
    try {
      apply(await rpc(schema, fns.get));
      setError('');
    } catch (err: any) {
      setError(err.message);
    }
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [schema, fns.get]);
  useEffect(() => { load(); }, [load]);

  const set = (key: string, value: any) => setForm((current) => ({ ...(current || {}), [key]: value }));

  const submit = (event: FormEvent) => {
    event.preventDefault();
    if (!form) return;
    return run(async () => {
      setProblem('');
      try {
        const payload: Record<string, any> = { note: form.note };
        kinds.forEach((k) => {
          payload[k.key] = !!form[k.key];
          if (k.days) payload[k.days.key] = Number(form[k.days.key]);
          if (k.extra) payload[k.extra.key] = !!form[k.extra.key];
        });
        apply(await rpc(schema, fns.save, { p_data: payload }));
        const on = kinds.filter((k) => payload[k.key]).length;
        toast.success('Email settings saved', { detail: on === 0 ? 'All of these emails are switched off' : `${on} of ${kinds.length} emails are switched on` });
      } catch (err: any) {
        setProblem(err.message);
      }
    });
  };

  const showPreview = (kind: EmailKind) => run(async () => {
    try {
      const result: any = await rpc(schema, fns.preview, { p_kind: kind.key });
      setPreview({ title: kind.title, subject: result.subject, html: result.html, sample: !!result.sample });
    } catch (err: any) {
      toast.error('Preview did not load', { detail: err.message });
    }
  });

  const head = (
    <div className="page-head">
      <div>
        <h1>{title}</h1>
        <p className="muted">{intro}</p>
      </div>
    </div>
  );
  if (error) return <div className="stack">{nav}{head}<ErrorNotice title="Email settings did not load" message={error} onRetry={load} /></div>;
  if (!data || !form) return <div className="stack">{nav}{head}<SkeletonTable rows={5} columns={2} /></div>;

  const recent: any[] = data.recent || [];
  const kindTitle = (key: string) => kinds.find((k) => k.key === key)?.title || key;

  return (
    <div className="stack">
      {nav}
      {head}

      {data.demo && (
        <div className="card" role="status"><strong>This is a demo company.</strong> <span className="muted">Customer emails are never sent from demo companies. You can still change the settings and preview each email.</span></div>
      )}
      {!data.demo && !data.email_connected && (
        <div className="card" role="status"><strong>Email sending is not connected yet.</strong> <span className="muted">Emails wait in the queue and go out once sending is connected.</span></div>
      )}

      <form className="card" onSubmit={submit} style={{ display: 'grid', gap: 16, maxWidth: 760 }}>
        <h2 style={{ margin: 0, fontSize: 'var(--text-md)' }}>Which emails to send</h2>
        <div style={{ display: 'grid', gap: 14 }}>
          {kinds.map((k) => (
            <div key={k.key} style={{ display: 'grid', gap: 8, paddingTop: 12, borderTop: '1px solid var(--border)' }}>
              <div style={{ display: 'flex', flexWrap: 'wrap', alignItems: 'center', justifyContent: 'space-between', gap: 10 }}>
                <label style={{ display: 'flex', alignItems: 'center', gap: 8, fontWeight: 600 }}>
                  <input type="checkbox" style={{ width: 16, height: 16 }} disabled={!isManager} checked={!!form[k.key]} onChange={(e) => set(k.key, e.target.checked)} />
                  {k.title}
                </label>
                <span style={{ display: 'flex', alignItems: 'center', gap: 8 }}>
                  <span className="muted small">{Number(data.counts?.[k.key] || 0)} in the last 30 days</span>
                  <button type="button" className="small" disabled={busy} onClick={() => showPreview(k)}>Preview</button>
                </span>
              </div>
              <p className="muted small" style={{ margin: 0 }}>{k.line}</p>
              {(k.days || k.extra) && form[k.key] && (
                <div className="form-grid">
                  {k.days && (
                    <label>{k.days.label}
                      <input type="number" required min={k.days.min} max={k.days.max} step={1} disabled={!isManager} value={form[k.days.key]} onChange={(e) => set(k.days!.key, e.target.value)} />
                    </label>
                  )}
                  {k.extra && (
                    <label style={{ display: 'flex', alignItems: 'center', gap: 8, alignSelf: 'end' }}>
                      <input type="checkbox" style={{ width: 16, height: 16 }} disabled={!isManager} checked={!!form[k.extra.key]} onChange={(e) => set(k.extra!.key, e.target.checked)} />
                      {k.extra.label}
                    </label>
                  )}
                </div>
              )}
            </div>
          ))}
        </div>
        <label>Extra line at the end of every email (optional)
          <textarea rows={2} maxLength={300} disabled={!isManager} value={form.note} placeholder="For example: Questions? Just reply to this email." onChange={(e) => set('note', e.target.value)} />
        </label>
        <ErrorNotice message={problem} />
        {isManager ? (
          <div className="form-actions" style={{ marginTop: 0 }}>
            <button disabled={busy} className="primary">Save settings</button>
          </div>
        ) : <p className="muted small" style={{ margin: 0 }}>Only an owner or admin can change these.</p>}
      </form>

      <section className="card" style={{ display: 'grid', gap: 10 }} aria-labelledby="recent-emails">
        <h2 id="recent-emails" style={{ margin: 0, fontSize: 'var(--text-md)' }}>Recent emails</h2>
        {recent.length === 0 ? (
          <EmptyState compact icon="inbox" title="No emails yet" line="When one of these emails goes to a customer it shows here." />
        ) : (
          <div className="table-wrap">
            <table>
              <thead><tr><th>Email</th><th>Customer</th><th>Status</th><th>When</th></tr></thead>
              <tbody>
                {recent.map((r) => {
                  const [tone, label] = STATUS[r.status] || ['pending', r.status];
                  return (
                    <tr key={r.id}>
                      <td>{kindTitle(r.kind)}<div className="muted small"><Link href={recordHref(r)}>{refLabel(r)}</Link></div></td>
                      <td>{r.name || 'Customer'}<div className="muted small">{r.address || 'No email address'}</div></td>
                      <td><span className={`badge ${tone}`}>{label}</span>{r.opened_at && <span className="muted small"> Opened</span>}
                        {r.reason && <div className="muted small">{r.reason}</div>}</td>
                      <td className="small">{when(r.sent_at || r.created_at)}</td>
                    </tr>
                  );
                })}
              </tbody>
            </table>
          </div>
        )}
      </section>

      {preview && (
        <Modal title={`Preview: ${preview.title}`} onClose={() => setPreview(null)}>
          <div style={{ display: 'grid', gap: 10 }}>
            <p style={{ margin: 0 }}><span className="muted">Subject:</span> {preview.subject}</p>
            {preview.sample && <p className="muted small" style={{ margin: 0 }}>Shown with sample details. Real emails use the customer, order or subscription.</p>}
            <iframe title="Email preview" sandbox="" srcDoc={preview.html} style={{ width: '100%', height: 460, border: '1px solid var(--border)', borderRadius: 8, background: '#f4f4f7' }} />
          </div>
        </Modal>
      )}
    </div>
  );
}
