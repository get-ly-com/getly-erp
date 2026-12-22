import { FormEvent, useCallback, useEffect, useState } from 'react';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { confirmDialog } from '@/components/ConfirmDialog';
import { formatDate } from '@/lib/api';
import { AdminOverview, ChecklistItem, Kind, MarketItem, MarketVersion, STATUS_LABEL, marketAdmin } from '@/lib/marketplace';
import useSubmit from '@/lib/useSubmit';
import PlatformPublishers from './PlatformPublishers';
import WithdrawButton from './WithdrawButton';

// Platform admin → Marketplace (migrations 3140, 3141). The platform team's own packages and agents: make an item, save a
// draft version (contents copied from a test company or pasted), send it for review, go through the checklist (four
// checks the database makes, four the reviewer confirms), publish. Outside publishers send their own versions from their
// company; the platform team reviews and publishes them but cannot change them. Publishers, terms and statements are in
// the Publishers section. Companies install from Setup → Marketplace.
const BADGE: Record<MarketVersion['status'], string> = { draft: 'draft', in_review: 'pending', published: 'active', withdrawn: 'archived' };

export default function PlatformMarketplace() {
  const [data, setData] = useState<AdminOverview | null>(null);
  const [error, setError] = useState('');
  const [open, setOpen] = useState<string | null>(null);
  const load = useCallback(() => marketAdmin.overview().then((d) => { setData(d); setError(''); }).catch((e) => setError(e.message)), []);
  useEffect(() => { load(); }, [load]);
  if (error) return <ErrorNotice message={error} onRetry={load} />;
  if (!data) return <SkeletonTable rows={4} />;
  return (
    <div className="stack">
      <p className="muted small" style={{ margin: 0 }}>
        Packages (record types) and agents made by the platform team or by approved outside publishers. A version is frozen once it is sent for
        review and can only be published after every checklist item passes. Outside items can be reviewed and published here but only their
        publisher changes them. Companies see what each version changes, what it may do and its licence before they install.
      </p>
      <PlatformPublishers onChanged={load} />
      <NewItem onDone={load} />
      {data.items.length === 0
        ? <EmptyState compact icon="inbox" title="Nothing in the catalogue yet" line="Make a package or an agent above, then save its first version." />
        : data.items.map((item) => (
          <ItemCard key={item.code} item={item} expanded={open === item.code} onToggle={() => setOpen(open === item.code ? null : item.code)} onDone={load} />
        ))}
    </div>
  );
}

function NewItem({ onDone }: { onDone: () => void }) {
  const [f, setF] = useState({ code: '', kind: 'package' as Kind, name: '', summary: '' });
  const { busy, run } = useSubmit();
  const submit = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      try { await marketAdmin.saveItem(f.code, f.kind, f.name, f.summary); toast.success('Item made. Save its first version next.'); setF({ code: '', kind: 'package', name: '', summary: '' }); onDone(); }
      catch (err: any) { toast.error(err.message); }
    });
  };
  return (
    <form className="card stack" onSubmit={submit}>
      <h2 style={{ margin: 0 }}>New item</h2>
      <div className="form-grid">
        <label>Kind
          <select value={f.kind} onChange={(e) => setF({ ...f, kind: e.target.value as Kind })}>
            <option value="package">Package (record types)</option>
            <option value="agent">Agent</option>
          </select>
        </label>
        <label>Code<input value={f.code} required pattern="[a-z][a-z0-9_]{2,40}" placeholder="cleaning_jobs" onChange={(e) => setF({ ...f, code: e.target.value.toLowerCase() })} /></label>
        <label>Name<input value={f.name} required minLength={2} maxLength={80} onChange={(e) => setF({ ...f, name: e.target.value })} /></label>
        <label>Summary<input value={f.summary} maxLength={500} onChange={(e) => setF({ ...f, summary: e.target.value })} /></label>
      </div>
      <div><button className="primary" disabled={busy}>Make item</button></div>
    </form>
  );
}

function ItemCard({ item, expanded, onToggle, onDone }: { item: MarketItem; expanded: boolean; onToggle: () => void; onDone: () => void }) {
  const open = item.versions.find((v) => v.status === 'draft' || v.status === 'in_review');
  const live = item.versions.find((v) => v.status === 'published');
  return (
    <div className="card stack">
      <div className="row" style={{ justifyContent: 'space-between', alignItems: 'baseline', gap: 12, flexWrap: 'wrap' }}>
        <div>
          <h2 style={{ margin: 0 }}>{item.name} <span className="muted small">{item.kind === 'package' ? 'Package' : 'Agent'} · {item.code} · {item.publisher ? `by ${item.publisher.name}` : 'platform team'}</span></h2>
          {item.summary && <div className="muted small">{item.summary}</div>}
          <div className="small">
            {live ? `Version ${live.version} published ${formatDate(live.published_at)}` : 'Not published yet'} · installed by {item.installed} {item.installed === 1 ? 'company' : 'companies'}
          </div>
        </div>
        <button type="button" className="ghost" onClick={onToggle} aria-expanded={expanded}>{expanded ? 'Close' : 'Open'}</button>
      </div>
      {expanded && (
        <>
          {item.first_party && (!open || open.status === 'draft') && <DraftForm item={item} draft={open} onDone={onDone} />}
          {!item.first_party && open?.status === 'draft' && <p className="muted small" style={{ margin: 0 }}>The publisher is working on version {open.version}. It appears here for review when they send it.</p>}
          {open?.status === 'in_review' && <ReviewForm version={open} onDone={onDone} />}
          <Versions item={item} onDone={onDone} />
        </>
      )}
    </div>
  );
}

function DraftForm({ item, draft, onDone }: { item: MarketItem; draft?: MarketVersion; onDone: () => void }) {
  const last = item.versions[0];
  const [contents, setContents] = useState(() => JSON.stringify((draft || last)?.contents ?? (item.kind === 'package' ? { record_types: [] } : { agent: {} }), null, 2));
  const [changelog, setChangelog] = useState(draft?.changelog || '');
  const [src, setSrc] = useState({ tenant: '', ref: '' });
  const { busy, run } = useSubmit();

  const copy = () => run(async () => {
    try { setContents(JSON.stringify(await marketAdmin.source(src.tenant.trim(), item.kind, src.ref.trim()), null, 2)); toast.success('Copied. Check it, then save the draft.'); }
    catch (err: any) { toast.error(err.message === 'Not found' ? `No ${item.kind === 'package' ? 'package with that code' : 'active agent with that id'} in that company` : err.message); }
  });
  const save = (send: boolean) => run(async () => {
    let parsed: any;
    try { parsed = JSON.parse(contents); } catch { toast.error('The contents are not valid JSON.'); return; }
    try {
      const v = await marketAdmin.saveDraft(item.code, parsed, changelog);
      if (send) {
        const r = await marketAdmin.submit(v.id);
        const failing = (r.auto_checks || []).filter((c) => c.result !== 'pass').length;
        toast.success(failing ? `Sent for review. ${failing} database ${failing === 1 ? 'check fails' : 'checks fail'}.` : 'Sent for review.');
      } else toast.success(`Draft version ${v.version} saved`);
      onDone();
    } catch (err: any) { toast.error(err.message); }
  });

  return (
    <div className="stack">
      <h3 style={{ margin: 0 }}>{draft ? `Draft version ${draft.version}` : `New version ${(last?.version || 0) + 1}`}</h3>
      <div className="form-grid">
        <label>Copy from company id<input value={src.tenant} placeholder="Test company id" onChange={(e) => setSrc({ ...src, tenant: e.target.value })} /></label>
        <label>{item.kind === 'package' ? 'Package code' : 'Agent id'}<input value={src.ref} onChange={(e) => setSrc({ ...src, ref: e.target.value })} /></label>
        <div style={{ alignSelf: 'end' }}><button type="button" className="ghost" disabled={busy || !src.tenant || !src.ref} onClick={copy}>Copy contents</button></div>
      </div>
      <label>Contents (checked with the same rules as a company&apos;s own builder)
        <textarea rows={12} value={contents} spellCheck={false} style={{ fontFamily: 'monospace', fontSize: 12 }} onChange={(e) => setContents(e.target.value)} />
      </label>
      <label>What this version changes and why
        <textarea rows={3} maxLength={1000} value={changelog} onChange={(e) => setChangelog(e.target.value)} />
      </label>
      <div className="actions">
        <button type="button" disabled={busy} onClick={() => save(false)}>Save draft</button>
        <button type="button" className="primary" disabled={busy} onClick={() => save(true)}>Save and send for review</button>
      </div>
    </div>
  );
}

function CheckRow({ c }: { c: ChecklistItem }) {
  return (
    <li>
      <span className={`badge ${c.result === 'pass' ? 'active' : c.result === 'warn' ? 'pending' : 'rejected'}`}>{c.result === 'pass' ? 'Pass' : c.result === 'warn' ? 'Warning' : 'Fail'}</span>{' '}
      {c.label}{c.message ? <span className="muted small"> · {c.message}</span> : null}
    </li>
  );
}

function ReviewForm({ version, onDone }: { version: MarketVersion; onDone: () => void }) {
  const [full, setFull] = useState<MarketVersion | null>(null);
  const [marks, setMarks] = useState<Record<string, { result: 'pass' | 'fail' | ''; note: string }>>({});
  const [note, setNote] = useState('');
  const { busy, run } = useSubmit();
  const load = useCallback(() => marketAdmin.reviewStart(version.id).then(setFull).catch((e) => toast.error(e.message)), [version.id]);
  useEffect(() => { load(); }, [load]);
  if (!full) return <SkeletonTable rows={3} />;
  const approvedReview = full.review?.decision === 'approved' ? full.review : null;
  const autoFail = (full.auto_checks || []).some((c) => c.result !== 'pass');
  const manual = full.manual_items || [];
  const allMarked = manual.every((m) => marks[m.key]?.result);
  const allPass = manual.every((m) => marks[m.key]?.result === 'pass') && !autoFail;

  const decide = (decision: 'approved' | 'rejected') => run(async () => {
    const p: Record<string, { result: 'pass' | 'fail'; note?: string }> = {};
    manual.forEach((m) => { p[m.key] = { result: marks[m.key].result as 'pass' | 'fail', note: marks[m.key].note || undefined }; });
    try { await marketAdmin.saveReview(version.id, p, decision, note); toast.success(decision === 'approved' ? 'Approved. Publish it when ready.' : 'Rejected: back to draft'); setMarks({}); setNote(''); onDone(); load(); }
    catch (err: any) { toast.error(err.message); }
  });
  const publish = () => run(async () => {
    if (!(await confirmDialog(`Publish version ${version.version}? Companies can install it straight away.`, { confirmLabel: 'Publish' }))) return;
    try { await marketAdmin.publish(version.id); toast.success('Published'); onDone(); }
    catch (err: any) { toast.error(err.message); }
  });

  return (
    <div className="stack">
      <h3 style={{ margin: 0 }}>Review version {version.version}</h3>
      <div className="small"><strong>Changelog:</strong> {full.changelog}</div>
      <div className="small"><strong>Needs from a company&apos;s plan:</strong> {full.needs.join(', ')}</div>
      <div className="small"><strong>Licence:</strong> {full.licence_text}</div>
      <div className="small"><strong>What it may do:</strong><ul style={{ margin: '4px 0' }}>{full.permissions.map((p) => <li key={p}>{p}</li>)}</ul></div>
      <details><summary className="small">Contents</summary><pre className="small" style={{ whiteSpace: 'pre-wrap' }}>{JSON.stringify(full.contents, null, 2)}</pre></details>
      <div>
        <strong className="small">Checked by the database</strong>
        <ul className="small" style={{ margin: '4px 0' }}>{(full.auto_checks || []).map((c) => <CheckRow key={c.key} c={c} />)}</ul>
      </div>
      {approvedReview ? (
        <div className="stack">
          <p className="small" style={{ margin: 0 }}>Approved by {approvedReview.reviewer} on {formatDate(approvedReview.reviewed_at)}{approvedReview.note ? `: ${approvedReview.note}` : ''}.</p>
          <div className="actions"><button type="button" className="primary" disabled={busy || autoFail} onClick={publish}>Publish</button></div>
        </div>
      ) : (
        <>
          <div>
            <strong className="small">Confirmed by you</strong>
            {manual.map((m) => (
              <div key={m.key} className="row" style={{ gap: 8, alignItems: 'center', flexWrap: 'wrap', margin: '4px 0' }}>
                <span className="small" style={{ minWidth: 280 }}>{m.label}</span>
                <select aria-label={m.label} value={marks[m.key]?.result || ''} onChange={(e) => setMarks({ ...marks, [m.key]: { result: e.target.value as 'pass' | 'fail', note: marks[m.key]?.note || '' } })}>
                  <option value="">Choose</option><option value="pass">Pass</option><option value="fail">Fail</option>
                </select>
                <input aria-label={`Note for ${m.label}`} placeholder="Note (optional)" maxLength={500} value={marks[m.key]?.note || ''}
                  onChange={(e) => setMarks({ ...marks, [m.key]: { result: marks[m.key]?.result || '', note: e.target.value } })} />
              </div>
            ))}
          </div>
          <label className="small">Review note (needed to reject)<input value={note} maxLength={1000} onChange={(e) => setNote(e.target.value)} /></label>
          <div className="actions">
            <button type="button" disabled={busy || !allMarked || !note.trim()} onClick={() => decide('rejected')}>Reject</button>
            <button type="button" className="primary" disabled={busy || !allMarked || !allPass} onClick={() => decide('approved')}>Approve</button>
          </div>
          {autoFail && <p className="muted small" style={{ margin: 0 }}>A database check fails, so this version can only be rejected. Fix the draft and send it again.</p>}
        </>
      )}
    </div>
  );
}

function Versions({ item, onDone }: { item: MarketItem; onDone: () => void }) {
  if (item.versions.length === 0) return null;
  return (
    <div className="table-wrap">
      <table>
        <thead><tr><th>Version</th><th>Status</th><th>Changelog</th><th>Licence</th><th>Review</th><th>Installed</th><th scope="col"><span className="sr-only">Actions</span></th></tr></thead>
        <tbody>
          {item.versions.map((v) => (
            <tr key={v.id}>
              <td>{v.version}</td>
              <td><span className={`badge ${BADGE[v.status]}`}>{STATUS_LABEL[v.status]}</span>{v.withdrawn_reason ? <div className="muted small">{v.withdrawn_reason}</div> : null}</td>
              <td className="small">{v.changelog}</td>
              <td className="small">{v.licence_text}</td>
              <td className="small">{v.review ? `${v.review.decision === 'approved' ? 'Approved' : 'Rejected'} ${formatDate(v.review.reviewed_at)} · ${v.review.checklist.filter((c) => c.result === 'pass').length}/${v.review.checklist.length}` : 'None'}</td>
              <td className="small">{v.installs}</td>
              <td>{v.status === 'published' && <WithdrawButton version={v.version} onWithdraw={(reason) => marketAdmin.withdraw(v.id, reason)} onDone={onDone} />}</td>
            </tr>
          ))}
        </tbody>
      </table>
    </div>
  );
}
