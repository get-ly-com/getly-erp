import { FormEvent, useCallback, useEffect, useState } from 'react';
import { StatusPill } from '@/components/AccountingKit';
import { confirmDialog } from '@/components/ConfirmDialog';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import Modal from '@/components/Modal';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import {
  CompanyHit, Flag, FlagDetail, FlagForm, FlagList, ROLLOUT_HELP, ROLLOUT_LABEL, Rollout, flagProblems, flagToForm, featuresApi,
  historyLine, reachLine, rolloutLine
} from '@/lib/platformFeatures';
import { Banner, Section, errorText } from '@/components/admin/AdminKit';
import { AreaField, SelectField, TextField, focusFirst } from '@/components/admin/FormFields';
import CompanyPicker from './CompanyPicker';
import FlagStopRule from './FlagStopRule';

const ROLLOUT_PILL: Record<Rollout, string> = { off: 'draft', cohort: 'partial', percent: 'partial', all: 'paid' };

// Which companies get which new feature: the list with who has each one now, the editor, companies switched on or off
// one by one, and the history of changes.
export default function FlagsPanel() {
  const [data, setData] = useState<FlagList | null>(null);
  const [error, setError] = useState('');
  const [editing, setEditing] = useState<Flag | 'new' | null>(null);
  const [open, setOpen] = useState<string | null>(null);

  const load = useCallback(() => {
    setError('');
    return featuresApi.list().then(setData).catch((err) => setError(errorText(err)));
  }, []);
  useEffect(() => { load(); }, [load]);

  const killSwitch = async (f: Flag) => {
    if (!(await confirmDialog(`Switch ${f.title} off for every company now? Companies switched on one by one lose it too until you change who gets it.`))) return;
    try {
      await featuresApi.save({ ...flagToForm(f), rollout: 'off', reason: 'Switched off from the feature list' });
      toast.success('Switched off for everyone', { detail: f.key });
      await load();
    } catch (err) {
      setError(errorText(err));
    }
  };

  if (error && !data) return <ErrorNotice message={error} onRetry={load} />;
  if (!data) return <SkeletonTable rows={5} />;

  return (
    <div className="card stack">
      <ErrorNotice message={error} onRetry={load} />
      <Section title="Feature releases"
        line={`Switch a new feature on for one company first, then early access (${data.early_access_members} ${data.early_access_members === 1 ? 'company' : 'companies'}), then a share, then everyone. Every change is recorded.`}>
        <Banner>A switch only does something for features built to check it. A new screen does that by being wrapped in Feature with the same key.</Banner>
        <div><button type="button" className="small primary" onClick={() => setEditing('new')}>New feature</button></div>
        {data.flags.length === 0 ? (
          <EmptyState compact icon="settings" title="No features listed yet"
            line="Add one when a new feature should reach a few companies first." />
        ) : (
          <div className="table-wrap">
            <table className="table">
              <thead><tr><th scope="col">Feature</th><th scope="col">Who gets it</th><th scope="col">Has it now</th><th scope="col">One by one</th><th scope="col"><span className="sr-only">Actions</span></th></tr></thead>
              <tbody>
                {data.flags.map((f) => (
                  <FlagRow key={f.key} flag={f} open={open === f.key} onToggle={() => setOpen(open === f.key ? null : f.key)}
                    onEdit={() => setEditing(f)} onOff={() => killSwitch(f)} onChanged={load} />
                ))}
              </tbody>
            </table>
          </div>
        )}
      </Section>
      {editing && (
        <FlagEditor flag={editing === 'new' ? null : editing} onClose={() => setEditing(null)}
          onSaved={async (key) => { setEditing(null); await load(); setOpen(key); }} />
      )}
    </div>
  );
}

function FlagRow({ flag: f, open, onToggle, onEdit, onOff, onChanged }: {
  flag: Flag; open: boolean; onToggle: () => void; onEdit: () => void; onOff: () => void; onChanged: () => void;
}) {
  return (
    <>
      <tr>
        <td>
          <button type="button" className="link" aria-expanded={open} onClick={onToggle}><strong>{f.title}</strong></button>
          <div className="muted small"><code>{f.key}</code>{f.description ? ` · ${f.description}` : ''}</div>
        </td>
        <td><StatusPill status={ROLLOUT_PILL[f.rollout]} label={rolloutLine(f)} /></td>
        <td className="small">{reachLine(f.reach)}</td>
        <td className="small">{f.overrides_on} on, {f.overrides_off} off</td>
        <td>
          <div className="row-actions">
            <button type="button" className="small ghost" onClick={onEdit}>Change</button>
            {f.rollout !== 'off' && <button type="button" className="small ghost danger" onClick={onOff}>Switch off</button>}
          </div>
        </td>
      </tr>
      {open && <tr><td colSpan={5} style={{ whiteSpace: 'normal' }}><FlagDetailPanel flag={f} onChanged={onChanged} /></td></tr>}
    </>
  );
}

function FlagDetailPanel({ flag, onChanged }: { flag: Flag; onChanged: () => void }) {
  const [detail, setDetail] = useState<FlagDetail | null>(null);
  const [error, setError] = useState('');
  const [company, setCompany] = useState<CompanyHit | null>(null);
  const [reason, setReason] = useState('');
  const [busy, setBusy] = useState(false);

  const load = useCallback(() => featuresApi.detail(flag.key).then((d) => { setDetail(d); setError(''); }).catch((err) => setError(errorText(err))), [flag.key]);
  useEffect(() => { load(); }, [load]);

  const set = async (tenant: string, enabled: boolean | null, why: string | null) => {
    setBusy(true);
    setError('');
    try {
      const r = await featuresApi.setCompany(flag.key, tenant, enabled, why);
      toast.success(enabled === null ? 'Back to the general rule' : enabled ? 'Switched on for that company' : 'Switched off for that company',
        { detail: r.on_now ? 'They have it now.' : 'They do not have it now.' });
      setCompany(null);
      setReason('');
      await load();
      onChanged();
    } catch (err) {
      setError(errorText(err));
    } finally {
      setBusy(false);
    }
  };

  if (error && !detail) return <ErrorNotice message={error} onRetry={load} />;
  if (!detail) return <SkeletonTable rows={2} />;
  return (
    <div className="stack small">
      <ErrorNotice message={error} />
      <p className="muted" style={{ margin: 0 }}>{ROLLOUT_HELP[flag.rollout]} If the check cannot run, the feature is {flag.fallback ? 'on' : 'off'}.</p>
      {flag.rollout === 'off' && detail.overrides.some((o) => o.enabled) && <Banner tone="warn">This feature is off for everyone, so companies switched on below do not have it until you change who gets it.</Banner>}
      <FlagStopRule flagKey={flag.key} off={flag.rollout === 'off'} />
      <strong>Companies switched one by one</strong>
      {detail.overrides.length === 0 ? <span className="muted">None. The general rule decides for every company.</span> : (
        <ul style={{ margin: 0, paddingLeft: 18 }}>
          {detail.overrides.map((o) => (
            <li key={o.tenant_id}>
              {o.company}: <strong>{o.enabled ? 'on' : 'off'}</strong>{o.reason ? ` (${o.reason})` : ''} · {new Date(o.set_at).toLocaleDateString()}
              {' '}<button type="button" className="link" disabled={busy} onClick={() => set(o.tenant_id, null, null)}>Back to the rule</button>
            </li>
          ))}
        </ul>
      )}
      <div className="stack" style={{ gap: 6, maxWidth: 520 }}>
        <CompanyPicker id={`flag-company-${flag.key}`} label="Switch one company" value={company} onPick={setCompany} />
        {company && (
          <>
            <label htmlFor={`flag-reason-${flag.key}`}>Reason <span className="muted">(optional)</span>
              <input id={`flag-reason-${flag.key}`} maxLength={300} value={reason} placeholder="Like: asked for it on the onboarding call" onChange={(e) => setReason(e.target.value)} />
            </label>
            <div className="row-actions">
              <button type="button" className="small primary" disabled={busy} onClick={() => set(company.tenant_id, true, reason.trim() || null)}>Switch on for {company.company}</button>
              <button type="button" className="small ghost" disabled={busy} onClick={() => set(company.tenant_id, false, reason.trim() || null)}>Switch off</button>
            </div>
          </>
        )}
      </div>
      <strong>History</strong>
      {detail.history.length === 0 ? <span className="muted">No changes recorded.</span> : (
        <ul style={{ margin: 0, paddingLeft: 18 }}>
          {detail.history.map((h, n) => <li key={`${h.at}-${n}`}>{new Date(h.at).toLocaleString()} · {historyLine(h)}{h.by ? ` · ${h.by}` : ''}</li>)}
        </ul>
      )}
    </div>
  );
}

function FlagEditor({ flag, onClose, onSaved }: { flag: Flag | null; onClose: () => void; onSaved: (key: string) => void }) {
  const [form, setForm] = useState<FlagForm>(() => flagToForm(flag));
  const [errors, setErrors] = useState<Record<string, string>>({});
  const [error, setError] = useState('');
  const [busy, setBusy] = useState(false);
  const put = (patch: Partial<FlagForm>) => setForm((f) => ({ ...f, ...patch }));

  const submit = async (event: FormEvent) => {
    event.preventDefault();
    const p = flagProblems(form);
    setErrors(p || {});
    if (p) { focusFirst('flag', p); return; }
    if (form.rollout === 'all' && flag?.rollout !== 'all' && !(await confirmDialog(`Switch ${form.title.trim()} on for every company?`))) return;
    setBusy(true);
    setError('');
    try {
      const r = await featuresApi.save(form);
      toast.success(r.created ? 'Feature added' : 'Feature saved', { detail: `${reachLine(r.reach)} have it now.` });
      onSaved(r.key);
    } catch (err) {
      setError(errorText(err));
    } finally {
      setBusy(false);
    }
  };

  return (
    <Modal title={flag ? `Change ${flag.title}` : 'New feature'} onClose={onClose}>
      <form className="stack" onSubmit={submit} noValidate>
        <ErrorNotice message={error} />
        {flag ? <p className="small" style={{ margin: 0 }}>Key <code>{flag.key}</code> (cannot be changed, because the code uses it).</p> : (
          <TextField id="flag-key" label="Key" value={form.key} error={errors.key} autoFocus placeholder="sales.quote_builder"
            help="What the code checks. Lower-case, dots between parts." onChange={(v) => put({ key: v })} />
        )}
        <TextField id="flag-title" label="Title" value={form.title} error={errors.title} placeholder="Quote builder" onChange={(v) => put({ title: v })} />
        <AreaField id="flag-description" label="What it does" optional rows={3} value={form.description} error={errors.description} onChange={(v) => put({ description: v })} />
        <SelectField id="flag-rollout" label="Who gets it" value={form.rollout} help={ROLLOUT_HELP[form.rollout]}
          options={(Object.keys(ROLLOUT_LABEL) as Rollout[]).map((r) => ({ value: r, label: ROLLOUT_LABEL[r] }))} onChange={(v) => put({ rollout: v as Rollout })} />
        {form.rollout === 'percent' && (
          <TextField id="flag-percent" label="Share of companies (%)" value={form.percent} error={errors.percent} onChange={(v) => put({ percent: v })} />
        )}
        <label style={{ display: 'flex', gap: 8, alignItems: 'center' }}>
          <input type="checkbox" checked={form.fallback} onChange={(e) => put({ fallback: e.target.checked })} />
          Treat as on if the check cannot run (only for features already safe for everyone)
        </label>
        <TextField id="flag-reason" label="Reason for this change" optional value={form.reason} error={errors.reason}
          help="Kept in the history." onChange={(v) => put({ reason: v })} />
        <div className="form-actions">
          <button type="button" className="ghost" onClick={onClose}>Cancel</button>
          <button type="submit" className="primary" disabled={busy}>{flag ? 'Save' : 'Add feature'}</button>
        </div>
      </form>
    </Modal>
  );
}
