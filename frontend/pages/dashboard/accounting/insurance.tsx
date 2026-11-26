import { FormEvent, useEffect, useState } from 'react';
import AccountingNav from '@/components/AccountingNav';
import { PageHead } from '@/components/AccountingKit';
import AppShell from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import Segmented from '@/components/ui/Segmented';
import k from '@/styles/accounting.module.css';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { formatDate, money, today } from '@/lib/api';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import { confirmDialog } from '@/components/ConfirmDialog';

// Insurance products and policies. A policy has a cover period, a premium split into instalments
// and the share ceded to reinsurers. Premium instalments become ordinary invoices. The unearned
// premium report works out the part of each invoiced instalment still to run and can post the reserve.

export default function Insurance() {
  return <AppShell><InsuranceApp /></AppShell>;
}

type Option = { id: string; name: string };
type Product = { id: string; name: string; line: string; term_months: number; reinsurance_share: number; active: boolean };
type Policy = { id: string; number: number; insured: string; product: string; start_date: string; end_date: string; sum_insured: number; premium: number;
  instalments: number; reinsurance_share: number; status: 'active' | 'cancelled'; cancelled_on: string | null; invoiced: number; next_due: string | null };
type Data = { is_manager: boolean; products: Product[]; policies: Policy[]; due_now: { count: number; total: number }; contacts: Option[];
  ledger: { claims_reserve: number; due_to_reinsurers: number; reinsurance_recoverable: number } };
type Upr = { as_of: string; invoiced: number; upr: number; reinsurer_share: number; ledger: number;
  policies: { id: string; number: number; insured: string; product: string; invoiced: number; unearned: number; reinsurer_share: number }[] };

function InsuranceApp() {
  const [data, setData] = useState<Data | null>(null);
  const [upr, setUpr] = useState<Upr | null>(null);
  const [asOf, setAsOf] = useState(today());
  const [error, setError] = useState('');
  const [product, setProduct] = useState<null | { name: string; line: string; term_months: string; reinsurance_share: string }>(null);
  const [policy, setPolicy] = useState<null | { product_id: string; contact_id: string; start_date: string; end_date: string; premium: string; sum_insured: string; instalments: string; reinsurance_share: string; notes: string }>(null);
  const { busy, run } = useSubmit();
  const [filter, setFilter] = useState<'all' | 'active' | 'cancelled'>('active');
  const [q, setQ] = useState('');

  const load = async (d = asOf) => {
    try {
      const [o, u] = await Promise.all([rpc<Data>('accounting', 'insurance_overview'), rpc<Upr>('accounting', 'unearned_premium_report', { p_as_of: d })]);
      setData(o); setUpr(u); setError('');
    } catch (err: any) { setError(err.message); }
  };
  useEffect(() => { load(); }, []);
  const act = (fn: () => Promise<void>) => run(async () => { try { setError(''); await fn(); await load(); } catch (err: any) { setError(err.message); } });

  const saveProduct = (e: FormEvent) => { e.preventDefault(); act(async () => {
    await rpc('accounting', 'save_ins_product', { p_id: null, p_data: product }); toast.success('Product added'); setProduct(null);
  }); };
  const savePolicy = async (e: FormEvent) => { e.preventDefault(); if (!policy) return;
    if (!(await confirmDialog(`Issue this policy for ${money(Number(policy.premium))} premium? Any reinsurance share is posted to your books now.`))) return;
    act(async () => { await rpc('accounting', 'issue_policy', { p_data: { ...policy, end_date: policy.end_date || null } }); toast.success('Policy issued', { detail: 'Invoice premiums when they fall due' }); setPolicy(null); });
  };
  const invoice = async () => {
    if (!data || !(await confirmDialog(`Raise invoices for ${data.due_now.count} premium instalments due by today (${money(data.due_now.total)})?`))) return;
    act(async () => { const r = await rpc<{ invoices: number; total: number }>('accounting', 'run_premium_invoices', { p_through: today() }); toast.success(`${r.invoices} invoices raised`, { detail: money(r.total) }); });
  };
  const postUpr = async () => {
    if (!upr || !(await confirmDialog(`Bring the Unearned Premium Reserve to ${money(upr.upr)} as of ${formatDate(asOf)}?`))) return;
    act(async () => { const r = await rpc<{ change: number }>('accounting', 'post_unearned_premium', { p_as_of: asOf }); toast.success('Unearned premium posted', { detail: `Change ${money(r.change)}` }); });
  };
  const cancel = (p: Policy) => {
    const d = window.prompt(`Cancel policy ${p.number} from which date? (YYYY-MM-DD) Future instalments stop; refunds of premium already invoiced are done as credit notes.`, today());
    if (!d) return;
    act(async () => { await rpc('accounting', 'cancel_policy', { p_policy: p.id, p_date: d }); toast.success('Policy cancelled'); });
  };

  if (!data || !upr) return <div className="stack"><AccountingNav />{error ? <ErrorNotice title="Insurance didn’t load" message={error} onRetry={() => load()} /> : <SkeletonTable rows={5} columns={6} />}</div>;
  const products = data.products.filter((p) => p.active);
  const uprChange = Number(upr.upr) - Number(upr.ledger);
  const pc = (st: string) => st === 'all' ? data.policies.length : data.policies.filter((p) => p.status === st).length;
  const needle = q.trim().toLowerCase();
  const shown = data.policies.filter((p) => (filter === 'all' || p.status === filter)
    && (!needle || [String(p.number), p.insured, p.product].some((v) => String(v || '').toLowerCase().includes(needle))));

  return (
    <div className="stack">
      <AccountingNav />
      <PageHead title="Insurance" line="Products, policies, premium instalments and the unearned premium reserve.">
        {data.is_manager && <button onClick={() => setProduct({ name: '', line: 'general', term_months: '12', reinsurance_share: '0' })}>Add product</button>}
        {data.is_manager && Number(data.due_now.count) > 0 && <button disabled={busy} onClick={invoice}>Invoice {data.due_now.count} due</button>}
        {data.is_manager && products.length > 0 && <button className="primary" onClick={() => setPolicy({ product_id: products[0].id, contact_id: '', start_date: today(), end_date: '', premium: '', sum_insured: '', instalments: '1', reinsurance_share: String(products[0].reinsurance_share), notes: '' })}>Issue policy</button>}
      </PageHead>
      {error && <ErrorNotice title="Something went wrong" message={error} onRetry={() => load()} />}

      <div className="stats">
        <div className="card"><span className="muted small">Active policies</span><strong>{data.policies.filter((p) => p.status === 'active').length}</strong></div>
        <div className="card"><span className="muted small">Premium due, not invoiced</span><strong>{money(data.due_now.total)}</strong></div>
        <div className="card"><span className="muted small">Unearned premium</span><strong>{money(upr.upr)}</strong><span className="muted small">Reinsurers&apos; part {money(upr.reinsurer_share)}</span></div>
        <div className="card"><span className="muted small">Due to reinsurers</span><strong>{money(data.ledger.due_to_reinsurers)}</strong></div>
      </div>

      {(Number(data.due_now.count) > 0 || Math.abs(uprChange) >= 0.005) && (
        <div className={`card ${k.attention}`} role="note" aria-label="Needs attention">
          <strong>Needs attention</strong>
          <ul>
            {Number(data.due_now.count) > 0 && <li><b>{data.due_now.count}</b> premium {Number(data.due_now.count) === 1 ? 'instalment is' : 'instalments are'} due and not invoiced ({money(data.due_now.total)}).{data.is_manager && <> <button type="button" className="link" disabled={busy} onClick={invoice}>Invoice them</button></>}</li>}
            {Math.abs(uprChange) >= 0.005 && <li>The Unearned Premium Reserve in the books is <b>{money(Math.abs(uprChange))}</b> {uprChange > 0 ? 'below' : 'above'} the amount as of {formatDate(asOf)}.{data.is_manager && <> <button type="button" className="link" disabled={busy} onClick={postUpr}>Post the reserve</button></>}</li>}
          </ul>
        </div>
      )}

      {product && (
        <form className="card" onSubmit={saveProduct}>
          <h2>Add an insurance product</h2>
          <div className="form-grid">
            <label>Name<input required maxLength={120} placeholder="Private motor" value={product.name} onChange={(e) => setProduct({ ...product, name: e.target.value })} /></label>
            <label>Line of business<input maxLength={60} value={product.line} onChange={(e) => setProduct({ ...product, line: e.target.value })} /></label>
            <label>Usual cover (months)<input required type="number" min="1" max="120" value={product.term_months} onChange={(e) => setProduct({ ...product, term_months: e.target.value })} /></label>
            <label>Share ceded to reinsurers (%)<input type="number" min="0" max="100" step="0.01" value={product.reinsurance_share} onChange={(e) => setProduct({ ...product, reinsurance_share: e.target.value })} /></label>
          </div>
          <div className="form-actions"><button type="button" onClick={() => setProduct(null)}>Cancel</button><button className="primary" disabled={busy}>Save</button></div>
        </form>
      )}

      {policy && (
        <form className="card" onSubmit={savePolicy}>
          <h2>Issue a policy</h2>
          <div className="form-grid">
            <label>Product<select value={policy.product_id} onChange={(e) => { const p = products.find((x) => x.id === e.target.value); setPolicy({ ...policy, product_id: e.target.value, reinsurance_share: String(p?.reinsurance_share ?? 0) }); }}>
              {products.map((p) => <option key={p.id} value={p.id}>{p.name}</option>)}</select></label>
            <label>Policyholder<select required value={policy.contact_id} onChange={(e) => setPolicy({ ...policy, contact_id: e.target.value })}>
              <option value="">Choose a contact</option>{data.contacts.map((c) => <option key={c.id} value={c.id}>{c.name}</option>)}</select></label>
            <label>Cover starts<input required type="date" value={policy.start_date} onChange={(e) => setPolicy({ ...policy, start_date: e.target.value })} /></label>
            <label>Cover ends (blank for the product term)<input type="date" value={policy.end_date} onChange={(e) => setPolicy({ ...policy, end_date: e.target.value })} /></label>
            <label>Sum insured<input required type="number" min="0.01" step="0.01" value={policy.sum_insured} onChange={(e) => setPolicy({ ...policy, sum_insured: e.target.value })} /></label>
            <label>Total premium<input required type="number" min="0.01" step="0.01" value={policy.premium} onChange={(e) => setPolicy({ ...policy, premium: e.target.value })} /></label>
            <label>Instalments<input required type="number" min="1" max="24" value={policy.instalments} onChange={(e) => setPolicy({ ...policy, instalments: e.target.value })} /></label>
            <label>Reinsurance share (%)<input type="number" min="0" max="100" step="0.01" value={policy.reinsurance_share} onChange={(e) => setPolicy({ ...policy, reinsurance_share: e.target.value })} /></label>
            <label>Notes<input maxLength={1000} value={policy.notes} onChange={(e) => setPolicy({ ...policy, notes: e.target.value })} /></label>
          </div>
          <div className="form-actions"><button type="button" onClick={() => setPolicy(null)}>Cancel</button><button className="primary" disabled={busy}>Issue policy</button></div>
        </form>
      )}

      {data.products.length > 0 && (
        <div className="card">
          <strong>Products</strong>
          {data.products.map((p) => <div key={p.id} className="small">{p.name} · {p.line} · {p.term_months} months · {Number(p.reinsurance_share)}% reinsured{p.active ? '' : ' · retired'}</div>)}
        </div>
      )}

      {data.policies.length === 0 ? (
        <EmptyState title={products.length ? 'No policies yet' : 'Add an insurance product first'} line="A product sets the usual cover period and reinsurance share. Then issue a policy for a policyholder from your contacts." />
      ) : (
        <div className="card table-wrap">
          <div className={k.listBar}>
            <label className={k.search}><span className="sr-only">Search policies</span>
              <input type="search" placeholder="Search policy, policyholder or product" value={q} onChange={(e) => setQ(e.target.value)} /></label>
            <Segmented label="Show policies" size="sm" value={filter} onChange={setFilter} options={[
              { value: 'active', label: `Active ${pc('active')}` }, { value: 'cancelled', label: `Cancelled ${pc('cancelled')}` }, { value: 'all', label: `All ${pc('all')}` }]} />
          </div>
          {shown.length === 0 ? <EmptyState compact icon="search" title="No policies match" line="Try another search or status." action={{ label: 'Clear filters', onClick: () => { setQ(''); setFilter('all'); } }} /> : (
          <table className={k.collapse}>
            <thead><tr><th>Policy</th><th>Policyholder</th><th className={k.lo}>Cover</th><th className={`num ${k.lo}`}>Sum insured</th><th className="num">Premium</th><th className={`num ${k.lo}`}>Invoiced</th><th>Next due</th><th></th></tr></thead>
            <tbody>{shown.map((p) => (
              <tr key={p.id} className={p.status === 'cancelled' ? 'muted' : ''}>
                <td><strong>{p.number}</strong> <span className="muted small">{p.product}</span><div className="muted small">{p.instalments} instalment{p.instalments > 1 ? 's' : ''} · {Number(p.reinsurance_share)}% reinsured</div></td>
                <td>{p.insured}</td>
                <td className={k.lo}>{formatDate(p.start_date)} to {formatDate(p.end_date)}{p.status === 'cancelled' && <span className="badge"> Cancelled {p.cancelled_on ? formatDate(p.cancelled_on) : ''}</span>}</td>
                <td className={`num ${k.lo}`}>{money(p.sum_insured)}</td><td className="num">{money(p.premium)}</td><td className={`num ${k.lo}`}>{money(p.invoiced)}</td>
                <td>{p.next_due ? formatDate(p.next_due) : '—'}</td>
                <td className="num">{data.is_manager && p.status === 'active' && <button type="button" className="ghost small" onClick={() => cancel(p)} aria-label={`Cancel policy ${p.number}`}>Cancel</button>}</td>
              </tr>))}
            </tbody>
          </table>
          )}
        </div>
      )}

      <div className="card table-wrap">
        <div className="page-head">
          <strong>Unearned premium</strong>
          <label className="small">As of <input type="date" max={today()} value={asOf} onChange={(e) => { setAsOf(e.target.value); load(e.target.value); }} /></label>
          {data.is_manager && Math.abs(uprChange) >= 0.005 && <button disabled={busy} onClick={postUpr}>Post reserve ({uprChange > 0 ? '+' : ''}{money(uprChange)})</button>}
        </div>
        <p className="muted small">For each invoiced instalment, the part of its cover still to run. Posting moves that part of premium income into the Unearned Premium Reserve. In the books now: {money(upr.ledger)}.</p>
        {upr.policies.length === 0 ? <p className="muted">No invoiced premium yet.</p> : (
          <table>
            <thead><tr><th>Policy</th><th>Policyholder</th><th className="num">Invoiced</th><th className="num">Unearned</th><th className="num">Reinsurers&apos; part</th></tr></thead>
            <tbody>{upr.policies.map((p) => (
              <tr key={p.id}><td>{p.number} <span className="muted small">{p.product}</span></td><td>{p.insured}</td><td className="num">{money(p.invoiced)}</td><td className="num">{money(p.unearned)}</td><td className="num">{money(p.reinsurer_share)}</td></tr>))}
            </tbody>
          </table>
        )}
      </div>
    </div>
  );
}
