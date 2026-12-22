import { useCallback, useEffect, useState } from 'react';
import ErrorNotice from '@/components/ErrorNotice';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { confirmDialog } from '@/components/ConfirmDialog';
import { formatDate } from '@/lib/api';
import { Assessment, Catalog, CatalogItem, marketCompany } from '@/lib/marketplace';
import useSubmit from '@/lib/useSubmit';

// Setup → Marketplace (migrations 3140, 3141). Packages and agents from the platform team or from approved outside
// publishers, all reviewed by the platform team. Before installing or updating, the company sees a check for its own
// company (plan, record-type codes already taken, field changes that would hit its records, the agent checks), what the
// item may do, its licence, and exactly what will be added or changed. Outside items need the company to accept what they
// may do and their licence. Licences are recorded only: platform charging is off.
const OP_LABEL = { add: 'Adds', update: 'Changes', keep: 'Keeps' } as const;
const ACTION_LABEL = { install: 'Installed', update: 'Updated', uninstall: 'Uninstalled' } as const;

export default function MarketCatalog({ onChanged }: { onChanged?: () => void }) {
  const [data, setData] = useState<Catalog | null>(null);
  const [error, setError] = useState('');
  const [open, setOpen] = useState<string | null>(null);
  const load = useCallback(() => marketCompany.catalog().then((d) => { setData(d); setError(''); }).catch((e) => setError(e.message || 'Couldn’t load the catalogue')), []);
  useEffect(() => { load(); }, [load]);
  const changed = () => { load(); onChanged?.(); };

  return (
    <div className="card">
      <h2>Catalogue</h2>
      <p className="muted small">Packages and agents reviewed by the platform team, made by the team or by outside publishers. Each version lists what it changes and what it may do; install, update or uninstall them here.</p>
      {error ? <ErrorNotice message={error} onRetry={load} />
        : !data ? <SkeletonTable rows={3} />
        : data.items.length === 0 ? <p className="muted small" style={{ marginBottom: 0 }}>Nothing has been published yet.</p>
        : (
          <div className="stack">
            {data.items.map((it) => (
              <Entry key={it.code} item={it} canManage={data.can_manage} expanded={open === it.code}
                onToggle={() => setOpen(open === it.code ? null : it.code)} onChanged={changed} />
            ))}
          </div>
        )}
    </div>
  );
}

function Entry({ item, canManage, expanded, onToggle, onChanged }: { item: CatalogItem; canManage: boolean; expanded: boolean; onToggle: () => void; onChanged: () => void }) {
  const newer = item.installed_version != null && item.version != null && item.version > item.installed_version;
  const { busy, run } = useSubmit();
  const uninstall = () => run(async () => {
    const what = item.kind === 'package'
      ? 'Its record types that hold no records are deleted; ones with records are archived and the records stay.'
      : 'The agent is retired; what it found stays.';
    const lic = item.licence_now ? ' Its licence ends; installing it again later gives no new free days.' : '';
    if (!(await confirmDialog(`Uninstall ${item.name}? ${what}${lic}`, { confirmLabel: 'Uninstall' }))) return;
    try {
      const r = await marketCompany.uninstall(item.code);
      toast.success(item.kind === 'package' ? `Uninstalled: ${r.deleted} deleted, ${r.archived} archived` : 'Uninstalled: the agent is retired');
      onChanged();
    } catch (err: any) { toast.error(err.message); }
  });

  return (
    <div style={{ borderTop: '1px solid var(--border, #e5e7eb)', paddingTop: 12 }}>
      <div className="row" style={{ justifyContent: 'space-between', gap: 12, flexWrap: 'wrap', alignItems: 'baseline' }}>
        <div>
          <strong>{item.name}</strong> <span className="muted small">{item.kind === 'package' ? 'Package' : 'Agent'} · {item.publisher ? `by ${item.publisher}` : 'by the platform team'}</span>
          {item.summary && <div className="muted small">{item.summary}</div>}
          <div className="small">
            {item.version != null ? `Version ${item.version}${item.published_at ? `, published ${formatDate(item.published_at)}` : ''}` : 'No longer offered'}
            {item.installed_version != null && <> · <span className="badge active">Installed v{item.installed_version}</span></>}
            {newer && <> · <span className="badge pending">Update available</span></>}
          </div>
          {item.contents && <div className="muted small">{item.contents.map((c) => c.fields != null ? `${c.name} (${c.fields} fields)` : c.job || c.name).join(' · ')}</div>}
          {item.licence_text && <div className="small">Licence: {item.licence_text}{item.licence && item.licence.kind !== 'free' ? ' (not charged while platform charging is off)' : ''}</div>}
          {canManage && item.licence_now && (
            <div className="muted small">Your licence: {item.licence_now.text}{item.licence_now.in_trial ? `, free until ${formatDate(item.licence_now.trial_ends_at)}` : ''}</div>
          )}
        </div>
        {canManage && (
          <div className="actions">
            {item.version != null && (item.installed_version == null || newer) && (
              <button type="button" className="ghost" onClick={onToggle} aria-expanded={expanded}>{expanded ? 'Hide check' : item.installed_version == null ? 'Check and install' : 'Check and update'}</button>
            )}
            {item.installed_version != null && <button type="button" className="ghost" disabled={busy} onClick={uninstall}>Uninstall</button>}
          </div>
        )}
      </div>
      {expanded && canManage && <CheckPanel code={item.code} onDone={() => { onToggle(); onChanged(); }} />}
      {canManage && item.history && item.history.length > 0 && (
        <details style={{ marginTop: 6 }}>
          <summary className="muted small">History</summary>
          <ul className="small" style={{ margin: '4px 0' }}>
            {item.history.map((h, i) => (
              <li key={i}>{ACTION_LABEL[h.action]} {h.action === 'uninstall' ? `version ${h.from}` : h.from ? `from version ${h.from} to ${h.to}` : `version ${h.to}`} on {formatDate(h.at)} · {h.changes} {h.changes === 1 ? 'change' : 'changes'}</li>
            ))}
          </ul>
        </details>
      )}
    </div>
  );
}

function CheckPanel({ code, onDone }: { code: string; onDone: () => void }) {
  const [a, setA] = useState<Assessment | null>(null);
  const [error, setError] = useState('');
  const [accepted, setAccepted] = useState(false);
  const { busy, run } = useSubmit();
  const load = useCallback(() => marketCompany.check(code).then((d) => { setA(d); setError(''); setAccepted(false); }).catch((e) => setError(e.message)), [code]);
  useEffect(() => { load(); }, [load]);
  if (error) return <ErrorNotice message={error} onRetry={load} />;
  if (!a) return <SkeletonTable rows={2} />;
  const go = () => run(async () => {
    try {
      const r = await marketCompany.install(code, a.needs_consent ? a.consent_key : null);
      toast.success(r.action === 'update' ? `Updated to version ${r.version}` : `Installed version ${r.version}`);
      onDone();
    } catch (err: any) { toast.error(err.message); load(); }
  });
  return (
    <div className="stack" style={{ marginTop: 8 }}>
      <div className="small"><strong>What version {a.version} changes:</strong> {a.changelog}</div>
      <ul className="small" style={{ margin: 0 }}>
        {a.checks.map((c) => (
          <li key={c.key}>
            <span className={`badge ${c.result === 'pass' ? 'active' : c.result === 'warn' ? 'pending' : 'rejected'}`}>{c.result === 'pass' ? 'OK' : c.result === 'warn' ? 'Note' : 'Blocks'}</span> {c.message}
          </li>
        ))}
      </ul>
      {a.permissions && a.permissions.length > 0 && (
        <div className="small">
          <strong>What it may do in your company</strong>
          <ul style={{ margin: '4px 0' }}>{a.permissions.map((p) => <li key={p}>{p}</li>)}</ul>
        </div>
      )}
      {a.plan.length > 0 && (
        <div className="small">
          <strong>What happens</strong>
          <ul style={{ margin: '4px 0' }}>{a.plan.map((p) => <li key={p.code}>{OP_LABEL[p.op]} {p.name}: {p.detail}</li>)}</ul>
        </div>
      )}
      {a.needs_consent && (
        <label className="small row" style={{ gap: 8, alignItems: 'flex-start' }}>
          <input type="checkbox" checked={accepted} onChange={(e) => setAccepted(e.target.checked)} />
          <span>I accept what it may do, as listed above, and its licence: {a.licence_text}.{a.licence.kind !== 'free' ? ' Nothing is charged while platform charging is off; the amount is recorded for the publisher.' : ''}</span>
        </label>
      )}
      <div className="actions">
        <button type="button" className="primary" disabled={busy || !a.ok || (a.needs_consent && !accepted)} onClick={go}>{a.action === 'update' ? `Update to version ${a.version}` : `Install version ${a.version}`}</button>
      </div>
    </div>
  );
}
