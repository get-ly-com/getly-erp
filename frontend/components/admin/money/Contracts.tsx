import { FormEvent, ReactElement, useCallback, useEffect, useState } from 'react';
import { StatusPill } from '@/components/AccountingKit';
import { confirmDialog } from '@/components/ConfirmDialog';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import Modal from '@/components/Modal';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import PlatformAskModal from '@/components/admin/PlatformAskModal';
import { formatDate } from '@/lib/api';
import { usd } from '@/lib/platformAdmin';
import { Contract, ContractForm, ContractStatus, STATUS_LABEL, allowedStatuses, contractProblems, revenueApi } from '@/lib/platformRevenue';
import { platformApi } from '@/lib/platform';
import { OwnerOnly } from '@/components/admin/RoleArea';
import useSubmit from '@/lib/useSubmit';
import a from '@/styles/access.module.css';

// Money → Contracts. What each company pays ErpJoy, entered from the signed quote. This is the only source of the
// revenue numbers. Nothing here charges anyone; a trial or active contract marks the
// company live.
export default function Contracts() {
  const [rows, setRows] = useState<Contract[] | null>(null);
  const [error, setError] = useState('');
  const [editing, setEditing] = useState<Contract | 'new' | null>(null);
  const [envFor, setEnvFor] = useState<Contract | null>(null);
  const load = useCallback(() => revenueApi.contracts().then((r) => { setRows(r || []); setError(''); }).catch((err) => setError(err.message)), []);
  useEffect(() => { load(); }, [load]);

  const flipEnv = async (c: Contract, reason: string) => {
    const to = c.environment === 'live' ? 'test' : 'live';
    await revenueApi.setEnv(c.tenant_id, to, reason);
    setEnvFor(null);
    toast.success(`${c.company} is now ${to}`);
    await load();
  };

  return (
    <div className="card stack">
      <div className={a.row} style={{ justifyContent: 'space-between', alignItems: 'center' }}>
        <p className="muted small" style={{ margin: 0 }}>
          Enter a contract when a quote goes out, and update it when it is signed, paused or ends. One open contract per company.
        </p>
        <button type="button" className="primary" onClick={() => setEditing('new')}>New contract</button>
      </div>
      {error && <ErrorNotice message={error} onRetry={load} />}
      {!rows && !error && <SkeletonTable rows={4} />}
      {rows && rows.length === 0 && (
        <EmptyState compact icon="file" title="No contracts yet" line="Your first quote or signed contract goes here. Revenue is counted from these contracts only."
          action={{ label: 'New contract', onClick: () => setEditing('new') }} />
      )}
      {rows && rows.length > 0 && (
        <div className="table-wrap">
          <table className="table">
            <thead><tr><th scope="col">Company</th><th scope="col">Plan</th><th scope="col">Status</th><th scope="col" className="num">Agreed a month</th><th scope="col" className="num">In USD</th><th scope="col">Starts</th><th scope="col">Counts as</th><th scope="col"><span className="sr-only">Actions</span></th></tr></thead>
            <tbody>
              {rows.map((c) => (
                <tr key={c.id}>
                  <td>{c.company}</td>
                  <td>{c.plan_name}</td>
                  <td><StatusPill status={c.status === 'active' ? 'paid' : c.status === 'paused' ? 'overdue' : c.status === 'cancelled' || c.status === 'lost' ? 'void' : 'draft'} label={STATUS_LABEL[c.status]} /></td>
                  <td className="num">{Number(c.monthly).toLocaleString(undefined, { style: 'currency', currency: c.currency })}</td>
                  <td className="num">{usd(c.monthly * c.usd_rate)}</td>
                  <td>{c.starts_on ? formatDate(c.starts_on) : '—'}</td>
                  <td>{c.environment === 'live' ? 'Live' : 'Test'} <OwnerOnly><button type="button" className="link" onClick={() => setEnvFor(c)}>Change</button></OwnerOnly></td>
                  <td><button type="button" className="small ghost" onClick={() => setEditing(c)}>Edit</button></td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      )}
      {editing && <ContractModal contract={editing === 'new' ? null : editing} onClose={() => setEditing(null)} onSaved={() => { setEditing(null); load(); }} />}
      {envFor && (
        <PlatformAskModal
          title={`Make ${envFor.company} ${envFor.environment === 'live' ? 'test' : 'live'}`}
          line={envFor.environment === 'live' ? 'Its numbers leave the live revenue, back to the start.' : 'Its numbers join the live revenue, back to the start.'}
          confirm="Change" fields={[{ key: 'reason', label: 'Why?', required: true, placeholder: 'Like: our own demo company' }]}
          validate={(v) => (v.reason.trim().length < 3 ? { reason: 'A few words, please.' } : null)}
          onSubmit={(v) => flipEnv(envFor, v.reason)} onClose={() => setEnvFor(null)} />
      )}
    </div>
  );
}

const todayIso = () => new Date().toISOString().slice(0, 10);

function ContractModal({ contract, onClose, onSaved }: { contract: Contract | null; onClose: () => void; onSaved: () => void }) {
  const [v, setV] = useState<ContractForm & { quoted_on: string; note: string }>(() => ({
    tenant_id: contract?.tenant_id || '', plan_name: contract?.plan_name || '', currency: contract?.currency || 'USD',
    list_monthly: contract ? String(contract.list_monthly) : '', monthly: contract ? String(contract.monthly) : '',
    usd_rate: contract ? String(contract.usd_rate) : '1', status: contract?.status || 'quote',
    quoted_on: contract?.quoted_on || '', signed_on: contract?.signed_on || '', starts_on: contract?.starts_on || '',
    ends_on: contract?.ends_on || '', end_reason: contract?.end_reason || '', note: contract?.note || ''
  }));
  const [errors, setErrors] = useState<Record<string, string>>({});
  const [query, setQuery] = useState('');
  const [companies, setCompanies] = useState<{ id: string; name: string }[]>([]);
  const [searchError, setSearchError] = useState('');
  const { busy, run } = useSubmit();
  const set = (k: keyof typeof v) => (e: { target: { value: string } }) => setV((old) => ({ ...old, [k]: e.target.value }));

  useEffect(() => {
    if (contract) return;
    const t = setTimeout(() => {
      platformApi.companies(query).then((r) => {
        const list = (r || []).slice(0, 50);
        setCompanies(list);
        setSearchError('');
        // a company that dropped out of the search is no longer chosen
        setV((old) => (old.tenant_id && !list.some((c: { id: string }) => c.id === old.tenant_id) ? { ...old, tenant_id: '' } : old));
      }).catch((err) => { setCompanies([]); setSearchError(err.message); });
    }, 250);
    return () => clearTimeout(t);
  }, [query, contract]);

  const submit = (e: FormEvent) => {
    e.preventDefault();
    const found = contractProblems(v);
    setErrors(found);
    if (Object.keys(found).length) { document.getElementById(`ct-${Object.keys(found)[0]}`)?.focus(); return; }
    run(async () => {
      const money = ['active', 'cancelled', 'paused'].includes(v.status) && v.status !== contract?.status;
      if (money && !(await confirmDialog(`${STATUS_LABEL[v.status as ContractStatus]}: this changes the revenue numbers. Save?`, { confirmLabel: 'Save contract' }))) return;
      try {
        // a new quote with no date was sent today; a contract entered after signing keeps no quote date
        const quoted_on = v.quoted_on || (!contract && v.status === 'quote' ? todayIso() : '');
        await revenueApi.saveContract({ ...(contract ? { id: contract.id } : {}), ...v, quoted_on, currency: v.currency.trim().toUpperCase() });
        toast.success('Contract saved');
        onSaved();
      } catch (err: any) { toast.error(err.message); }
    });
  };

  const field = (k: keyof typeof v, label: string, input: ReactElement, help?: string) => (
    <label>{label}
      {input}
      {help && <span className="muted small">{help}</span>}
      {errors[k] && <span className="small" role="alert" style={{ color: 'var(--danger)' }}>{errors[k]}</span>}
    </label>
  );
  const signed = ['active', 'paused', 'cancelled'].includes(v.status);
  const ended = ['cancelled', 'lost'].includes(v.status);

  return (
    <Modal title={contract ? `Contract: ${contract.company}` : 'New contract'} onClose={onClose}>
      <form onSubmit={submit} noValidate className="stack">
        {!contract && (
          <>
            <label>Find the company<input type="search" value={query} onChange={(e) => setQuery(e.target.value)} placeholder="Name" /></label>
            <ErrorNotice title="The company search didn’t work" message={searchError} />
            {field('tenant_id', 'Company', (
              <select id="ct-tenant_id" value={v.tenant_id} onChange={set('tenant_id')} aria-invalid={Boolean(errors.tenant_id)}>
                <option value="">Choose…</option>
                {companies.map((c) => <option key={c.id} value={c.id}>{c.name}</option>)}
              </select>
            ))}
          </>
        )}
        {field('plan_name', 'Plan', <input id="ct-plan_name" value={v.plan_name} onChange={set('plan_name')} placeholder="Like Cleaning Pro, 10 users" />)}
        {field('status', 'Status', (
          <select id="ct-status" value={v.status} onChange={set('status')}>
            {allowedStatuses(contract?.status || null).map((s) => <option key={s} value={s}>{STATUS_LABEL[s]}</option>)}
          </select>
        ))}
        <div className={a.row}>
          {field('currency', 'Currency', <input id="ct-currency" value={v.currency} onChange={set('currency')} maxLength={3} placeholder="AED" />)}
          {field('list_monthly', 'Price asked a month', <input id="ct-list_monthly" type="number" min={0} step="0.01" value={v.list_monthly} onChange={set('list_monthly')} />)}
          {field('monthly', 'Price agreed a month', <input id="ct-monthly" type="number" min={0} step="0.01" value={v.monthly} onChange={set('monthly')} />)}
        </div>
        {field('usd_rate', 'US dollars for 1 unit', <input id="ct-usd_rate" type="number" min={0} step="0.00000001" value={v.usd_rate} onChange={set('usd_rate')} />, 'The rate on the signing day, like 0.2723 for AED. Use 1 for USD.')}
        <div className={a.row}>
          {field('quoted_on' as keyof typeof v, 'Quote sent', <input id="ct-quoted_on" type="date" value={v.quoted_on} onChange={set('quoted_on')} />, v.status === 'quote' && !contract ? 'Empty means today.' : undefined)}
          {(signed || v.signed_on) && field('signed_on', 'Signed', <input id="ct-signed_on" type="date" value={v.signed_on} onChange={set('signed_on')} />)}
          {(signed || v.status === 'trial' || v.starts_on) && field('starts_on', 'Starts', <input id="ct-starts_on" type="date" value={v.starts_on} onChange={set('starts_on')} />)}
          {(ended || v.ends_on) && field('ends_on', 'Last paid day', <input id="ct-ends_on" type="date" value={v.ends_on} onChange={set('ends_on')} />)}
        </div>
        {ended && field('end_reason', 'Why it ended', <input id="ct-end_reason" value={v.end_reason} onChange={set('end_reason')} placeholder="Like: chose another tool, price" />)}
        {field('note', 'Note', <textarea id="ct-note" rows={2} value={v.note} onChange={set('note')} maxLength={2000} />)}
        <div className={a.row} style={{ justifyContent: 'flex-end' }}>
          <button type="button" className="ghost" onClick={onClose}>Cancel</button>
          <button type="submit" className="primary" disabled={busy}>{busy ? 'Saving…' : 'Save contract'}</button>
        </div>
      </form>
    </Modal>
  );
}
