import { FormEvent, useCallback, useEffect, useState } from 'react';
import { StatusPill } from '@/components/AccountingKit';
import { confirmDialog } from '@/components/ConfirmDialog';
import ErrorNotice from '@/components/ErrorNotice';
import Modal from '@/components/Modal';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { SelectField, TextField, focusFirst } from '@/components/admin/FormFields';
import { Banner, Section } from '@/components/admin/AdminKit';
import { formatDate } from '@/lib/api';
import { ApiKey, KeyForm, NEW_KEY, SCOPE_LABEL, Scope, companyApiAdmin, keyProblems, keyState } from '@/lib/companyApi';
import useSubmit from '@/lib/useSubmit';
import a from '@/styles/access.module.css';

const ACTION: Record<string, string> = { list: 'Listed companies', get: 'Read a company', create: 'Created a company', update: 'Changed a company' };

export default function CompanyKeys() {
  const [keys, setKeys] = useState<ApiKey[] | null>(null);
  const [error, setError] = useState('');
  const [making, setMaking] = useState(false);
  const [secret, setSecret] = useState('');
  const { busy, run } = useSubmit();
  const load = useCallback(() => companyApiAdmin.list().then((k) => { setKeys(k); setError(''); }).catch((err) => setError(err.message)), []);
  useEffect(() => { load(); }, [load]);

  const stop = async (k: ApiKey) => {
    if (!(await confirmDialog(`Stop “${k.name}”? It stops working at once and cannot be started again. The companies it made stay.`, { confirmLabel: 'Stop the key' }))) return;
    run(async () => { try { await companyApiAdmin.revoke(k.id); toast.success('Key stopped'); await load(); } catch (err: any) { toast.error(err.message); } });
  };

  if (error && !keys) return <ErrorNotice message={error} onRetry={load} />;
  if (!keys) return <SkeletonTable rows={3} />;
  return (
    <div className="card stack">
      <Section title="Keys" line="Each key can only see and change the companies it created. Give every partner their own.">
        <div><button type="button" className="small primary" onClick={() => setMaking(true)}>New key</button></div>
        {keys.length === 0 && <p className="muted small" style={{ margin: 0 }}>No keys yet.</p>}
        {keys.map((k) => (
          <details key={k.id} className={a.rule}>
            <summary><strong>{k.name}</strong> <StatusPill status={keyState(k).pill} label={keyState(k).label} /> <span className="muted small">{k.key_start}… · {k.environment} · {k.companies} of {k.max_companies} companies</span></summary>
            <div className="stack small">
              <span>May: {k.scopes.map((s) => SCOPE_LABEL[s].toLowerCase()).join(', ')}.</span>
              <span className="muted">Made {formatDate(k.created_at)} · {k.last_used_at ? `last used ${new Date(k.last_used_at).toLocaleString()}` : 'never used'}</span>
              {k.calls.length > 0 && (
                <div className="table-wrap"><table className="table">
                  <thead><tr><th scope="col">When</th><th scope="col">What</th><th scope="col">Company</th><th scope="col">Answer</th></tr></thead>
                  <tbody>{k.calls.map((c, n) => <tr key={`${c.at}-${n}`}><td>{new Date(c.at).toLocaleString()}</td><td>{ACTION[c.action] || c.action}</td><td>{c.company || ''}</td><td>{c.status < 400 ? 'Done' : `Refused (${c.status})`}</td></tr>)}</tbody>
                </table></div>
              )}
              {!k.revoked_at && <div><button type="button" className="small ghost danger" disabled={busy} onClick={() => stop(k)}>Stop this key</button></div>}
            </div>
          </details>
        ))}
      </Section>
      <Guide />
      {making && <NewKey onClose={() => setMaking(false)} onMade={(key) => { setMaking(false); setSecret(key); load(); }} />}
      {secret && <ShowKey secret={secret} onClose={() => setSecret('')} />}
    </div>
  );
}

function NewKey({ onClose, onMade }: { onClose: () => void; onMade: (key: string) => void }) {
  const [form, setForm] = useState<KeyForm>(NEW_KEY);
  const [errors, setErrors] = useState<Record<string, string>>({});
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const put = (patch: Partial<KeyForm>) => setForm((f) => ({ ...f, ...patch }));
  const tick = (s: Scope, on: boolean) => put({ scopes: on ? [...form.scopes, s] : form.scopes.filter((x) => x !== s) });
  const submit = (event: FormEvent) => {
    event.preventDefault();
    const found = keyProblems(form);
    setErrors(found || {});
    if (found) { focusFirst('key', found); return; }
    run(async () => { try { onMade((await companyApiAdmin.create(form)).key); } catch (err: any) { setError(err.message); } });
  };
  return (
    <Modal title="New key" onClose={onClose}>
      <form className="stack" onSubmit={submit} noValidate>
        {error && <p role="alert" className="error">{error}</p>}
        <TextField id="key-name" label="Name" value={form.name} error={errors.name} autoFocus placeholder="Gulf reseller" onChange={(v) => put({ name: v })} />
        <SelectField id="key-environment" label="Companies it makes are" value={form.environment} onChange={(v) => put({ environment: v === 'live' ? 'live' : 'test' })}
          options={[{ value: 'test', label: 'Test companies' }, { value: 'live', label: 'Live companies' }]} help="Test companies are left out of your customer and money figures." />
        <TextField id="key-max" label="Most companies it may make" value={form.max} error={errors.max} onChange={(v) => put({ max: v })} />
        <fieldset id="key-scopes" tabIndex={-1} style={{ border: 0, padding: 0, margin: 0 }}>
          <legend>What it may do</legend>
          {(Object.keys(SCOPE_LABEL) as Scope[]).map((s) => (
            <label key={s} style={{ display: 'flex', gap: 8, alignItems: 'center' }}>
              <input type="checkbox" checked={form.scopes.includes(s)} onChange={(e) => tick(s, e.target.checked)} />{SCOPE_LABEL[s]}
            </label>
          ))}
          {errors.scopes && <span className="small" role="alert" style={{ color: 'var(--danger)' }}>{errors.scopes}</span>}
        </fieldset>
        <div className="form-actions"><button type="button" className="ghost" onClick={onClose}>Cancel</button><button type="submit" className="primary" disabled={busy}>Make the key</button></div>
      </form>
    </Modal>
  );
}

function ShowKey({ secret, onClose }: { secret: string; onClose: () => void }) {
  const copy = () => navigator.clipboard.writeText(secret).then(() => toast.success('Copied'), () => toast.error('Couldn’t copy. Select the key and copy it.'));
  return (
    <Modal title="Copy the key now" onClose={onClose}>
      <div className="stack">
        <Banner tone="warn">It is shown only this once. Anyone who has it can use it, so send it safely.</Banner>
        <code style={{ overflowWrap: 'anywhere', userSelect: 'all' }}>{secret}</code>
        <div className="form-actions"><button type="button" className="primary" onClick={copy}>Copy</button><button type="button" className="ghost" onClick={onClose}>I have saved it</button></div>
      </div>
    </Modal>
  );
}

const CALLS = [
  ['GET', '/api/platform/v1/companies', 'Up to 50 companies, newest first. Add ?after=<id> for the next 50.'],
  ['POST', '/api/platform/v1/companies', 'Create one: name, owner_email, and external_id if you want. Sending the same external_id again returns the same company.'],
  ['GET', '/api/platform/v1/companies/<id>', 'One company: plan, status, file space, and whether the owner has joined.'],
  ['PATCH', '/api/platform/v1/companies/<id>', 'Change plan (free or paid), status (active or suspended), space_gb, or owner_email before the owner joins.']
];

function Guide() {
  return (
    <Section title="How to use a key" line="Send it as “Authorization: Bearer <key>”. Up to 60 calls a minute. Send and receive JSON.">
      <div className="table-wrap"><table className="table">
        <thead><tr><th scope="col">Call</th><th scope="col">What it does</th></tr></thead>
        <tbody>{CALLS.map(([method, path, line]) => <tr key={method + path}><td><code>{method} {path}</code></td><td className="small">{line}</td></tr>)}</tbody>
      </table></div>
      <p className="muted small" style={{ margin: 0 }}>ErpJoy does not email the owner. Tell them to sign up with the same email address within 30 days; their company is waiting for them there.</p>
    </Section>
  );
}
