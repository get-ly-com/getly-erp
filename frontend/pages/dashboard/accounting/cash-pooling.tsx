import { FormEvent, useEffect, useState } from 'react';
import Link from 'next/link';
import ErrorNotice from '@/components/ErrorNotice';
import AccountingNav from '@/components/AccountingNav';
import { PageHead } from '@/components/AccountingKit';
import AppShell from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { formatDate, money, today } from '@/lib/api';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';

export default function CashPooling() {
  return <AppShell><CashPoolingApp /></AppShell>;
}

type Rule = { id: string; account_id: string; min_balance: number | null; max_balance: number | null; is_header: boolean };
type Company = { tenant_id: string; name: string; currency: string; role: string; rule: Rule | null; accounts: { id: string; name: string }[] };
type Sweep = { id: string; from_tenant: string; from_name: string; to_tenant: string; to_name: string; amount: number; swept_on: string; note: string | null; created_by: string | null };
type Overview = { group: { id: string; name: string; currency: string }; companies: Company[]; hidden_companies: number; sweeps: Sweep[] };
type Member = { tenant_id: string; name: string; currency: string; account: string | null; balance: number; min_balance: number | null; max_balance: number | null;
  is_header: boolean; same_currency: boolean; action: 'none' | 'sweep_up' | 'fund'; amount: number };
type Proposal = { header: { tenant_id: string; name: string; currency: string; balance: number; account: string | null } | null; members: Member[] };
type RuleDraft = { account_id: string; min_balance: string; max_balance: string };
type SweepDraft = { from_tenant: string; to_tenant: string; label: string; currency: string; amount: string; swept_on: string; note: string };

const NOT_IN_GROUP = 'not in a group';
const limit = (v: number | null, currency: string) => (v === null || v === undefined ? '—' : money(v, currency));
const toNum = (v: string) => (v.trim() === '' ? null : Number(v));

function CashPoolingApp() {
  const [overview, setOverview] = useState<Overview | null>(null);
  const [proposal, setProposal] = useState<Proposal | null>(null);
  const [drafts, setDrafts] = useState<{ [tenant: string]: RuleDraft }>({});
  const [header, setHeader] = useState('');
  const [record, setRecord] = useState<SweepDraft | null>(null);
  const [noGroup, setNoGroup] = useState('');
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();

  const load = async () => {
    try {
      const [o, p] = await Promise.all([
        rpc<Overview>('treasury', 'pool_overview', {}),
        rpc<Proposal>('treasury', 'pool_proposal', {}),
      ]);
      setOverview(o);
      setProposal(p);
      setDrafts(Object.fromEntries(o.companies.map((c) => [c.tenant_id, {
        account_id: c.rule?.account_id || '',
        min_balance: c.rule?.min_balance == null ? '' : String(c.rule.min_balance),
        max_balance: c.rule?.max_balance == null ? '' : String(c.rule.max_balance),
      }])));
      setHeader(o.companies.find((c) => c.rule?.is_header)?.tenant_id || '');
      setNoGroup('');
      setError('');
    } catch (err: any) {
      if (String(err.message || '').includes(NOT_IN_GROUP)) setNoGroup(err.message);
      else setError(err.message);
    }
  };

  useEffect(() => { load(); }, []);

  const saveRule = (c: Company) => run(async () => {
    const d = drafts[c.tenant_id];
    if (!d?.account_id) { setError(`Pick a cash account for ${c.name} first.`); return; }
    try {
      await rpc('treasury', 'pool_rule_save', { p_data: {
        company: c.tenant_id, account_id: d.account_id,
        min_balance: toNum(d.min_balance), max_balance: toNum(d.max_balance), is_header: header === c.tenant_id,
      } });
      toast.success(`Rule saved for ${c.name}`);
      await load();
    } catch (err: any) {
      setError(err.message);
    }
  });

  const openRecord = (m: Member) => {
    const h = proposal?.header;
    if (!h) return;
    const up = m.action === 'sweep_up';
    setRecord({
      from_tenant: up ? m.tenant_id : h.tenant_id, to_tenant: up ? h.tenant_id : m.tenant_id,
      label: up ? `${m.name} to ${h.name}` : `${h.name} to ${m.name}`, currency: m.currency,
      amount: String(m.amount), swept_on: today(), note: '',
    });
  };

  const saveRecord = (event: FormEvent) => {
    event.preventDefault();
    if (!record) return;
    return run(async () => {
      try {
        await rpc('treasury', 'pool_sweep_record', { p_data: {
          from_tenant: record.from_tenant, to_tenant: record.to_tenant, amount: Number(record.amount),
          swept_on: record.swept_on, note: record.note || null,
        } });
        toast.success('Sweep recorded');
        setRecord(null);
        await load();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };

  if (noGroup) {
    return (
      <div className="stack">
        <AccountingNav />
        <PageHead title="Cash pooling" line="Keep each company's cash in range by moving the extra up to one main account." />
        <div className="card">
          <EmptyState icon="item" title="No company group yet" line={noGroup} />
          <p><Link href="/dashboard/accounting/group">Set up a company group</Link></p>
        </div>
      </div>
    );
  }

  if (!overview || !proposal) {
    return <div className="stack"><AccountingNav />{error ? <ErrorNotice title="Cash pooling didn’t load" message={error} onRetry={() => { load(); }} /> : <SkeletonTable rows={4} columns={6} />}</div>;
  }

  const h = proposal.header;
  const move = (m: Member) => {
    if (!m.same_currency) return <span className="muted">Different currency — not pooled</span>;
    if (!h || m.action === 'none') return '—';
    if (m.action === 'sweep_up') return <>Send {money(m.amount, m.currency)} up to {h.name}</>;
    return <>Fund {money(m.amount, m.currency)} from {h.name}</>;
  };
  const setDraft = (id: string, patch: Partial<RuleDraft>) => setDrafts({ ...drafts, [id]: { ...drafts[id], ...patch } });

  return (
    <div className="stack">
      <AccountingNav />
      <PageHead title="Cash pooling" line={`Group: ${overview.group.name}. Keep each company's cash between its min and max by sweeping to one main account. ErpJoy does not move money: you make the transfer at the bank, then record it here.`} />

      <ErrorNotice message={error} onRetry={() => { load(); }} />

      {overview.hidden_companies > 0 && (
        <p className="muted" role="note">{overview.hidden_companies} {overview.hidden_companies === 1 ? 'company is' : 'companies are'} hidden because you have no access to {overview.hidden_companies === 1 ? 'it' : 'them'}.</p>
      )}

      <div className="card table-wrap" aria-live="polite">
        <h2>Today's proposal</h2>
        {!h && <p className="muted">No main account yet. Pick one under Pool rules below.</p>}
        {proposal.members.length === 0 ? <p className="muted">No pool rules yet.</p> : (
          <table>
            <thead><tr><th>Company</th><th>Cash account</th><th className="num">Balance</th><th className="num">Min</th><th className="num">Max</th><th>Suggested move</th><th /></tr></thead>
            <tbody>
              {proposal.members.map((m) => (
                <tr key={m.tenant_id}>
                  <td><strong>{m.name}</strong>{m.is_header && <div className="muted">Main account</div>}</td>
                  <td>{m.account || '—'}</td>
                  <td className="num">{money(m.balance, m.currency)}</td>
                  <td className="num">{limit(m.min_balance, m.currency)}</td>
                  <td className="num">{limit(m.max_balance, m.currency)}</td>
                  <td>{move(m)}</td>
                  <td className="num">
                    {h && m.same_currency && m.action !== 'none' && Number(m.amount) > 0 && (
                      <button type="button" className="ghost small" onClick={() => openRecord(m)}>Record as done</button>
                    )}
                  </td>
                </tr>
              ))}
            </tbody>
          </table>
        )}
      </div>

      {record && (
        <form className="card" onSubmit={saveRecord}>
          <h2>Record a sweep: {record.label}</h2>
          <p className="muted">Only record a transfer you have already made at the bank. This does not move money.</p>
          <div className="form-grid">
            <label>Amount ({record.currency})<input type="number" required min="0.01" step="0.01" value={record.amount} onChange={(e) => setRecord({ ...record, amount: e.target.value })} /></label>
            <label>Date<input type="date" required value={record.swept_on} onChange={(e) => setRecord({ ...record, swept_on: e.target.value })} /></label>
            <label>Note<input maxLength={200} placeholder="Bank reference" value={record.note} onChange={(e) => setRecord({ ...record, note: e.target.value })} /></label>
          </div>
          <div className="form-actions">
            <button type="button" className="ghost" onClick={() => setRecord(null)}>Cancel</button>
            <button className="primary" disabled={busy}>Record</button>
          </div>
        </form>
      )}

      <div className="card table-wrap">
        <h2>Pool rules</h2>
        <p className="muted">Pick each company's cash account and its range. One company holds the main account (header). You need to be a manager of a company to change its rule.</p>
        {overview.companies.length === 0 ? <p className="muted">No companies to show.</p> : (
          <table>
            <thead><tr><th>Company</th><th>Cash account</th><th>Min</th><th>Max</th><th>Main account (header)</th><th /></tr></thead>
            <tbody>
              {overview.companies.map((c) => {
                const d = drafts[c.tenant_id] || { account_id: '', min_balance: '', max_balance: '' };
                return (
                  <tr key={c.tenant_id}>
                    <td><strong>{c.name}</strong><div className="muted">{c.currency}</div></td>
                    <td>
                      <select aria-label={`Cash account for ${c.name}`} value={d.account_id} onChange={(e) => setDraft(c.tenant_id, { account_id: e.target.value })}>
                        <option value="">Pick an account</option>
                        {c.accounts.map((a) => <option key={a.id} value={a.id}>{a.name}</option>)}
                      </select>
                    </td>
                    <td><input type="number" step="0.01" aria-label={`Min for ${c.name}`} value={d.min_balance} onChange={(e) => setDraft(c.tenant_id, { min_balance: e.target.value })} /></td>
                    <td><input type="number" step="0.01" aria-label={`Max for ${c.name}`} value={d.max_balance} onChange={(e) => setDraft(c.tenant_id, { max_balance: e.target.value })} /></td>
                    <td><input type="radio" name="pool-header" aria-label={`${c.name} is the main account`} checked={header === c.tenant_id} onChange={() => setHeader(c.tenant_id)} /></td>
                    <td className="num"><button type="button" className="ghost small" disabled={busy} onClick={() => saveRule(c)}>Save</button></td>
                  </tr>
                );
              })}
            </tbody>
          </table>
        )}
      </div>

      <div className="card table-wrap">
        <h2>Sweep history</h2>
        {overview.sweeps.length === 0 ? <p className="muted">No sweeps recorded yet.</p> : (
          <table>
            <thead><tr><th>Date</th><th>From</th><th>To</th><th className="num">Amount</th><th>Note</th></tr></thead>
            <tbody>
              {overview.sweeps.map((s) => (
                <tr key={s.id}>
                  <td>{formatDate(s.swept_on)}</td>
                  <td>{s.from_name}</td>
                  <td>{s.to_name}</td>
                  <td className="num">{money(s.amount, overview.group.currency)}</td>
                  <td className="muted">{s.note || '—'}</td>
                </tr>
              ))}
            </tbody>
          </table>
        )}
      </div>
    </div>
  );
}
