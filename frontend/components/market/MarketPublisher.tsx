import { FormEvent, useCallback, useEffect, useState } from 'react';
import ErrorNotice from '@/components/ErrorNotice';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { formatDate } from '@/lib/api';
import { Kind, Licence, PUBLISHER_STATUS, PubItem, PubStatus, STATUS_LABEL, marketPublisher } from '@/lib/marketplace';
import { StatementView } from './PlatformPublishers';
import WithdrawButton from './WithdrawButton';
import useSubmit from '@/lib/useSubmit';

// Setup → Packages → Publish to the catalogue (migration 3141). A company applies to publish by accepting the current
// publisher terms; once the platform team approves it, it offers its own packages and agents to other companies. Each
// version is copied from something that already runs in this company, carries a licence (free, monthly or one-off) and
// goes through the platform review. Statements show what licences accrued; platform charging is off, so nothing is
// charged or paid out yet.
export default function MarketPublisher() {
  const [data, setData] = useState<PubStatus | null>(null);
  const [error, setError] = useState('');
  const load = useCallback(() => marketPublisher.status().then((d) => { setData(d); setError(''); }).catch((e) => setError(e.message)), []);
  useEffect(() => { load(); }, [load]);
  if (error) return null;   // only owners and admins can publish; others don't see this card
  return (
    <details className="card">
      <summary><strong>Publish to the catalogue</strong>{data?.publisher ? <span className="muted small"> · {PUBLISHER_STATUS[data.publisher.status]}</span> : null}</summary>
      {!data ? <SkeletonTable rows={2} /> : <Body data={data} onDone={load} />}
    </details>
  );
}

function Body({ data, onDone }: { data: PubStatus; onDone: () => void }) {
  const p = data.publisher;
  if (!data.terms) return <p className="muted small">Publishing to the catalogue is not open yet.</p>;
  const needsTerms = !p || p.status === 'rejected' || !data.terms_current;
  return (
    <div className="stack" style={{ marginTop: 8 }}>
      <p className="muted small" style={{ margin: 0 }}>
        Offer your own packages and agents to other companies. Every version is reviewed by the platform team before it is listed.
        Platform charging is off: licences are recorded and shown on your statements, but nothing is charged or paid out yet.
      </p>
      {p && <div className="small">Status: <strong>{PUBLISHER_STATUS[p.status]}</strong>{p.share_pct != null ? ` · platform share ${p.share_pct}%` : ''}{p.note ? ` · ${p.note}` : ''}</div>}
      {p?.status === 'applied' && !needsTerms && <p className="small" style={{ margin: 0 }}>Your application is with the platform team.</p>}
      {p?.status === 'suspended' && <p className="small" style={{ margin: 0 }}>Your items are not offered to new companies while you are suspended. Companies that installed them keep them.</p>}
      {needsTerms && <Apply data={data} onDone={onDone} />}
      {p?.status === 'approved' && data.terms_current && (
        <>
          <NewItem onDone={onDone} />
          {data.items.map((it) => (
            <Item key={`${it.code}:${it.versions.map((v) => `${v.id}-${v.status}`).join(',')}`} item={it} sources={data.sources} onDone={onDone} />
          ))}
        </>
      )}
      {data.statements.length > 0 && (
        <div className="stack">
          <strong className="small">Statements</strong>
          {data.statements.map((s) => <StatementView key={s.id} s={s} />)}
        </div>
      )}
    </div>
  );
}

function Apply({ data, onDone }: { data: PubStatus; onDone: () => void }) {
  const terms = data.terms!;
  const [name, setName] = useState(data.publisher?.name || '');
  const [ok, setOk] = useState(false);
  const { busy, run } = useSubmit();
  const submit = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      try { await marketPublisher.apply(name, terms.version); toast.success(data.publisher ? 'Terms accepted' : 'Applied. The platform team will review it.'); onDone(); }
      catch (err: any) { toast.error(err.message); }
    });
  };
  return (
    <form className="stack" onSubmit={submit}>
      <strong className="small">{data.publisher && data.publisher.status !== 'rejected' ? `The terms changed (version ${terms.version})` : `Publisher terms, version ${terms.version}`}</strong>
      <div className="small" style={{ whiteSpace: 'pre-wrap', maxHeight: 220, overflow: 'auto', border: '1px solid var(--border, #e5e7eb)', padding: 8, borderRadius: 6 }}>{terms.body}</div>
      <label className="small">Publisher name shown to other companies<input value={name} required minLength={2} maxLength={80} onChange={(e) => setName(e.target.value)} /></label>
      <label className="small row" style={{ gap: 8 }}><input type="checkbox" checked={ok} onChange={(e) => setOk(e.target.checked)} />I have read these terms and accept them for my company.</label>
      <div><button className="primary" disabled={busy || !ok || name.trim().length < 2}>{data.publisher && data.publisher.status !== 'rejected' ? 'Accept the new terms' : 'Apply to publish'}</button></div>
    </form>
  );
}

function NewItem({ onDone }: { onDone: () => void }) {
  const [f, setF] = useState({ code: '', kind: 'package' as Kind, name: '', summary: '' });
  const { busy, run } = useSubmit();
  const submit = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      try { await marketPublisher.saveItem(f.code, f.kind, f.name, f.summary); toast.success('Item made. Save its first version next.'); setF({ code: '', kind: 'package', name: '', summary: '' }); onDone(); }
      catch (err: any) { toast.error(err.message); }
    });
  };
  return (
    <form className="stack" onSubmit={submit}>
      <strong className="small">New item</strong>
      <div className="form-grid">
        <label>Kind<select value={f.kind} onChange={(e) => setF({ ...f, kind: e.target.value as Kind })}><option value="package">Package (record types)</option><option value="agent">Agent</option></select></label>
        <label>Code<input value={f.code} required pattern="[a-z][a-z0-9_]{2,40}" placeholder="window_rounds" onChange={(e) => setF({ ...f, code: e.target.value.toLowerCase() })} /></label>
        <label>Name<input value={f.name} required minLength={2} maxLength={80} onChange={(e) => setF({ ...f, name: e.target.value })} /></label>
        <label>Summary<input value={f.summary} maxLength={500} onChange={(e) => setF({ ...f, summary: e.target.value })} /></label>
      </div>
      <div><button disabled={busy}>Make item</button></div>
    </form>
  );
}

function Item({ item, sources, onDone }: { item: PubItem; sources: PubStatus['sources']; onDone: () => void }) {
  const open = item.versions.find((v) => v.status === 'draft' || v.status === 'in_review');
  const choices = item.kind === 'package' ? sources.packages : sources.agents;
  const start = open?.licence || item.versions[0]?.licence;
  const [ref, setRef] = useState('');
  const [changelog, setChangelog] = useState(open?.status === 'draft' ? open.changelog : '');
  const [lic, setLic] = useState({ kind: (start?.kind || 'free') as Licence['kind'], price: start?.price != null ? String(start.price) : '', currency: start?.currency || '', trial: String(start?.trial_days ?? 0) });
  const { busy, run } = useSubmit();

  const save = (send: boolean) => run(async () => {
    try {
      const v = await marketPublisher.saveDraft(item.code, ref, changelog,
        lic.kind === 'free' ? { kind: 'free' } : { kind: lic.kind, price: Number(lic.price), currency: lic.currency, trial_days: Number(lic.trial || 0) });
      if (send) { await marketPublisher.submit(v.id); toast.success('Sent to the platform team for review'); }
      else {
        const failing = v.auto_checks.filter((c) => c.result !== 'pass');
        toast.success(failing.length ? `Draft saved. ${failing.length} check${failing.length === 1 ? '' : 's'} would fail: ${failing.map((c) => c.message).join(' ')}` : `Draft version ${v.version} saved`);
      }
      onDone();
    } catch (err: any) { toast.error(err.message); }
  });

  return (
    <div style={{ borderTop: '1px solid var(--border, #e5e7eb)', paddingTop: 10 }} className="stack">
      <div><strong>{item.name}</strong> <span className="muted small">{item.kind === 'package' ? 'Package' : 'Agent'} · {item.code} · installed by {item.installed}</span></div>
      {open?.status === 'in_review' ? <p className="small" style={{ margin: 0 }}>Version {open.version} is with the platform team for review.</p> : (
        <div className="stack">
          <div className="form-grid">
            <label>{item.kind === 'package' ? 'Package from your company' : 'Active agent from your company'}
              <select value={ref} onChange={(e) => setRef(e.target.value)}>
                <option value="">Choose</option>
                {choices.map((c) => <option key={c.ref} value={c.ref}>{c.name}</option>)}
              </select>
            </label>
            <label>Licence
              <select value={lic.kind} onChange={(e) => setLic({ ...lic, kind: e.target.value as Licence['kind'] })}>
                <option value="free">Free</option><option value="per_month">Monthly price</option><option value="one_off">One-off price</option>
              </select>
            </label>
            {lic.kind !== 'free' && <>
              <label>Price<input type="number" min={0.01} step="0.01" value={lic.price} onChange={(e) => setLic({ ...lic, price: e.target.value })} /></label>
              <label>Currency<input value={lic.currency} maxLength={3} placeholder="USD" onChange={(e) => setLic({ ...lic, currency: e.target.value.toUpperCase() })} /></label>
              <label>Free days (0 to 90)<input type="number" min={0} max={90} value={lic.trial} onChange={(e) => setLic({ ...lic, trial: e.target.value })} /></label>
            </>}
          </div>
          <label>What this version changes and why<textarea rows={2} maxLength={1000} value={changelog} onChange={(e) => setChangelog(e.target.value)} /></label>
          <div className="actions">
            <button type="button" disabled={busy || !ref} onClick={() => save(false)}>Save draft</button>
            <button type="button" className="primary" disabled={busy || !ref} onClick={() => save(true)}>Save and send for review</button>
          </div>
        </div>
      )}
      {item.versions.length > 0 && (
        <div className="table-wrap"><table>
          <thead><tr><th>Version</th><th>Status</th><th>Licence</th><th>Review</th><th scope="col"><span className="sr-only">Actions</span></th></tr></thead>
          <tbody>{item.versions.map((v) => (
            <tr key={v.id}>
              <td>{v.version}</td>
              <td className="small">{STATUS_LABEL[v.status]}{v.withdrawn_reason ? ` · ${v.withdrawn_reason}` : ''}</td>
              <td className="small">{v.licence_text}</td>
              <td className="small">{v.review ? `${v.review.decision === 'approved' ? 'Approved' : 'Not approved'} ${formatDate(v.review.reviewed_at)}${v.review.failed.length ? ` · failed: ${v.review.failed.join(', ')}` : ''}${v.review.note ? ` · ${v.review.note}` : ''}` : 'Not reviewed'}</td>
              <td>{v.status === 'published' && <WithdrawButton version={v.version} onWithdraw={(reason) => marketPublisher.withdraw(v.id, reason)} onDone={onDone} />}</td>
            </tr>
          ))}</tbody>
        </table></div>
      )}
    </div>
  );
}
