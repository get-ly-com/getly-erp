import Link from 'next/link';
import ErrorNotice from '@/components/ErrorNotice';
import { useRouter } from 'next/router';
import { FormEvent, useCallback, useEffect, useMemo, useState } from 'react';
import AppShell, { useAccount } from '@/components/AppShell';
import DocsNav from '@/components/DocsNav';
import EmptyState from '@/components/EmptyState';
import Modal from '@/components/Modal';
import { SkeletonStats, SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { today } from '@/lib/api';
import { rpc } from '@/lib/db';
import { CONTRACT_STATUS, KIND_LABEL, cur, day, daysUntil, errorText, inDays, pill } from '@/lib/revenue';
import useSubmit from '@/lib/useSubmit';
import r from '@/styles/revenue.module.css';
import d from '@/styles/docs.module.css';
import Icon from '@/components/Icon';
import Segmented from '@/components/ui/Segmented';
import Stat from '@/components/ui/Stat';

export default function Contracts() {
  return <AppShell><ContractsApp /></AppShell>;
}

export type KeyDate = { kind: 'notice' | 'renewal' | 'expiry'; on_date: string; label: string };
export type Clm = {
  me: string; role: string; base_currency: string;
  contracts: { id: string; number: number; title: string; kind: string; counterparty: string; status: string; value: number | null; currency: string | null;
    start_date: string | null; end_date: string | null; auto_renew: boolean; notice_days: number; alert_days: number; version: number; owner_id: string | null;
    owner_name: string | null; key_dates: KeyDate[] | null; open_obligations: number; next_obligation: string | null; my_turn: boolean }[];
  templates: { id: string; name: string; kind: string; intro: string; clause_ids: string[]; variables: { key: string; label: string; default?: string }[];
    term_months: number | null; notice_days: number; auto_renew: boolean; renewal_months: number; is_active: boolean }[];
  clauses: { id: string; title: string; category: string; body: string; is_active: boolean; used_in: number }[];
  members: { id: string; role: string; name: string }[];
  customers: { id: string; name: string }[]; vendors: { id: string; name: string }[]; deals: { id: string; title: string }[];
};

export const contractLabel = (n: number) => `C-${String(n).padStart(4, '0')}`;

type FilterKey = 'attention' | 'open' | 'active' | 'ended' | 'all';
const FILTER_LABEL: Record<FilterKey, string> = { attention: 'Needs attention', open: 'In progress', active: 'Active', ended: 'Ended', all: 'All' };
const IN_PROGRESS = ['draft', 'in_review', 'approved', 'out_for_signature'];

const nextDate = (dates: KeyDate[] | null) => (dates || []).find((d) => (daysUntil(d.on_date) ?? -1) >= 0) || null;
type Row = Clm['contracts'][number];
// A contract needs attention when it is your turn, it is waiting for signatures, or a key date is inside its alert window
const dateSoon = (c: Row) => { const n = nextDate(c.key_dates); return c.status === 'active' && !!n && (daysUntil(n.on_date) ?? 999) <= c.alert_days; };
const needsAttention = (c: Row) => c.my_turn || c.status === 'out_for_signature' || dateSoon(c);
const matches = (c: Row, f: FilterKey) =>
  f === 'all' ? true
    : f === 'attention' ? needsAttention(c)
      : f === 'open' ? IN_PROGRESS.includes(c.status)
        : f === 'active' ? c.status === 'active'
          : ['expired', 'terminated'].includes(c.status);

function ContractsApp() {
  const router = useRouter();
  const canEdit = useAccount()?.canEdit !== false;
  const [data, setData] = useState<Clm | null>(null);
  const [error, setError] = useState('');
  const [filter, setFilterState] = useState<FilterKey>('all');
  const [search, setSearch] = useState('');
  const [adding, setAdding] = useState(false);

  // The filter lives in the address (?show=attention) so a view can be shared or bookmarked
  useEffect(() => {
    const q = router.query.show;
    if (typeof q === 'string' && q in FILTER_LABEL) setFilterState(q as FilterKey);
  }, [router.query.show]);
  const setFilter = (f: FilterKey) => {
    setFilterState(f);
    router.replace({ pathname: router.pathname, query: f === 'all' ? {} : { show: f } }, undefined, { shallow: true });
  };

  const load = useCallback(async () => {
    try {
      setData(await rpc<Clm>('revenue', 'clm_overview'));
      setError('');
    } catch (err) { setError(errorText(err)); }
  }, []);
  useEffect(() => { load(); }, [load]);

  const searched = useMemo(() => {
    const q = search.trim().toLowerCase();
    return (data?.contracts || []).filter((c) => !q || `${c.title} ${c.counterparty} ${contractLabel(c.number)}`.toLowerCase().includes(q));
  }, [data, search]);
  const shown = useMemo(() => searched.filter((c) => matches(c, filter)), [searched, filter]);
  const clearFilters = () => { setSearch(''); setFilter('all'); };

  const head = (
    <div className="page-head">
      <div>
        <h1>Contracts</h1>
        <p className="muted">Draft from a template, get it approved, send it for e-signature, and get a reminder before every notice deadline and renewal.</p>
      </div>
      {canEdit && <button className="primary" onClick={() => setAdding(true)}>New contract</button>}
    </div>
  );

  if (error && !data) return <div className={`stack ${d.page}`}><DocsNav />{head}<ErrorNotice title="Contracts didn’t load" message={error} onRetry={load} /></div>;
  if (!data) return <div className={`stack ${d.page}`} aria-busy="true"><DocsNav />{head}<SkeletonStats count={4} /><SkeletonTable rows={6} columns={6} /></div>;

  const active = data.contracts.filter((c) => c.status === 'active');
  const soon = active.filter(dateSoon).sort((a, b) => (nextDate(a.key_dates)?.on_date || '').localeCompare(nextDate(b.key_dates)?.on_date || ''));
  const toApprove = data.contracts.filter((c) => c.my_turn);
  const unsigned = data.contracts.filter((c) => c.status === 'out_for_signature');
  const attention = data.contracts.filter(needsAttention);
  const value = active.filter((c) => c.currency === data.base_currency).reduce((s, c) => s + Number(c.value || 0), 0);
  const counts = Object.fromEntries((Object.keys(FILTER_LABEL) as FilterKey[]).map((k) => [k, searched.filter((c) => matches(c, k)).length])) as Record<FilterKey, number>;

  return (
    <div className={`stack ${d.page}`}>
      <DocsNav />
      {head}
      <div className="stats">
        <Stat label="Needs attention" value={attention.length} tone={attention.length ? 'warn' : 'good'}
          note={attention.length ? 'Your approvals, unsigned contracts and dates inside the alert window' : 'Nothing waiting on anyone'} />
        <Stat label="Active" value={active.length} note={`${cur(value, data.base_currency)} in value`} />
        <Stat label="For you to approve" value={toApprove.length} tone={toApprove.length ? 'warn' : undefined}
          note={toApprove.length ? toApprove.map((c) => contractLabel(c.number)).join(', ') : 'Nothing waiting'} />
        <Stat label="Renewals calendar" value={active.filter((c) => c.auto_renew).length} note="renew on their own" href="/dashboard/docs/contracts/renewals" />
      </div>

      {attention.length > 0 ? (
        <section className={`card ${d.attention}`} aria-labelledby="contracts-attention">
          <h2 id="contracts-attention"><Icon name="warn" size={16} /> What needs you next</h2>
          <ul className={d.attentionList}>
            {toApprove.slice(0, 3).map((c) => <li key={`a${c.id}`}><span className={`${d.flag} ${d.flagWarn}`}>Your approval</span><Link href={`/dashboard/docs/contracts/${c.id}`}>{contractLabel(c.number)}</Link><span className="muted">{c.title}</span></li>)}
            {soon.slice(0, 3).map((c) => { const n = nextDate(c.key_dates)!; return <li key={`s${c.id}`}><span className={`${d.flag} ${d.flagWarn}`}>{n.label} {inDays(n.on_date)}</span><Link href={`/dashboard/docs/contracts/${c.id}`}>{contractLabel(c.number)}</Link><span className="muted">{c.counterparty}, {day(n.on_date)}</span></li>; })}
            {unsigned.slice(0, 3).map((c) => <li key={`u${c.id}`}><span className={d.flag}>Not signed yet</span><Link href={`/dashboard/docs/contracts/${c.id}`}>{contractLabel(c.number)}</Link><span className="muted">{c.counterparty}</span></li>)}
          </ul>
          {filter !== 'attention' && <div><button type="button" className="small" onClick={() => setFilter('attention')}>Show all {attention.length}</button></div>}
        </section>
      ) : data.contracts.length > 0 && (
        <p className={`${d.flag} ${d.flagGood}`}><Icon name="check" size={16} /> All clear: no approvals, signatures or key dates waiting.</p>
      )}

      <div className={d.filterBar}>
        <Segmented<FilterKey> label="Show contracts" value={filter} onChange={setFilter}
          options={(Object.keys(FILTER_LABEL) as FilterKey[]).map((k) => ({ value: k, label: `${FILTER_LABEL[k]} ${counts[k]}` }))} />
        <input type="search" aria-label="Search contracts" placeholder="Search by title, party or number" value={search} onChange={(e) => setSearch(e.target.value)} />
        <span className={d.filterCount} role="status" aria-live="polite">{shown.length} {shown.length === 1 ? 'contract' : 'contracts'} shown</span>
      </div>

      {data.contracts.length === 0 ? (
        <div className="card"><EmptyState icon="docs" title="No contracts yet" line={data.templates.length ? 'Start one from a template in a minute.' : 'Add a few clauses and a template first, or start from a blank page.'}
          action={canEdit ? { label: 'New contract', onClick: () => setAdding(true) } : undefined} secondary={{ label: 'Clauses and templates', href: '/dashboard/docs/contracts/templates' }} /></div>
      ) : shown.length === 0 ? (
        filter === 'attention' && !search
          ? <div className="card"><EmptyState compact tone="done" icon="check" title="Nothing needs attention" line="No approvals, signatures or key dates are waiting." action={{ label: 'Show all contracts', onClick: clearFilters }} /></div>
          : <div className="card"><EmptyState compact icon="search" title="Nothing matches" line="Try another filter or search." action={{ label: 'Clear filters', onClick: clearFilters }} /></div>
      ) : (
        <div className="card table-wrap">
          <table>
            <caption className="sr-only">Contracts: {FILTER_LABEL[filter]}</caption>
            <thead><tr><th scope="col">Contract</th><th scope="col" className={d.hideSm}>With</th><th scope="col" className={d.hideSm}>Kind</th><th scope="col" className="num">Value</th><th scope="col" className={d.hideSm}>Runs</th><th scope="col" className={d.hideSm}>Next key date</th><th scope="col">Status</th></tr></thead>
            <tbody>
              {shown.map((c) => {
                const [cls, label] = pill(CONTRACT_STATUS, c.status);
                const next = nextDate(c.key_dates);
                const near = dateSoon(c);
                return (
                  <tr key={c.id} onClick={(ev) => { if (!(ev.target as HTMLElement).closest('a,button')) router.push(`/dashboard/docs/contracts/${c.id}`); }} className={d.clickRow}>
                    <td><Link href={`/dashboard/docs/contracts/${c.id}`}><strong>{contractLabel(c.number)}</strong></Link><div className="muted small">{c.title}</div>
                      <div className={`muted small ${d.showSm}`}>{c.counterparty}{near && next ? ` · ${next.label} ${inDays(next.on_date)}` : ''}</div></td>
                    <td className={`wrap ${d.hideSm}`}>{c.counterparty}</td>
                    <td className={d.hideSm}>{KIND_LABEL[c.kind]}</td>
                    <td className="num">{c.value === null ? '-' : cur(c.value, c.currency || data.base_currency)}</td>
                    <td className={d.hideSm}>{c.start_date ? day(c.start_date) : '-'} to {c.end_date ? day(c.end_date) : 'open-ended'}{c.auto_renew && <div className="muted small">Renews on its own</div>}</td>
                    <td className={d.hideSm}>{next && c.status === 'active' ? <span className={near ? `${d.flag} ${d.flagWarn}` : ''}>{near && <Icon name="warn" size={14} />}<span>{next.label}<span className="small" style={{ display: 'block' }}>{day(next.on_date)}, {inDays(next.on_date)}</span></span></span> : <span className="muted">-</span>}</td>
                    <td><span className={`badge ${cls}`}>{label}</span>{c.my_turn && <div className="small"><span className="badge pending">Your turn</span></div>}</td>
                  </tr>
                );
              })}
            </tbody>
          </table>
        </div>
      )}

      {adding && <NewContract data={data} onClose={() => setAdding(false)} onSaved={(id) => router.push(`/dashboard/docs/contracts/${id}`)} />}
    </div>
  );
}

function NewContract({ data, onClose, onSaved }: { data: Clm; onClose: () => void; onSaved: (id: string) => void }) {
  const templates = data.templates.filter((t) => t.is_active);
  const [form, setForm] = useState<any>({
    template_id: templates[0]?.id || '', title: '', kind: templates[0]?.kind || 'customer', customer_id: '', vendor_id: '', deal_id: '', counterparty: '',
    start_date: today(), end_date: '', value: '', currency: data.base_currency, owner_id: data.me, alert_days: 30
  });
  const template = templates.find((t) => t.id === form.template_id);
  const [vars, setVars] = useState<Record<string, string>>(() => Object.fromEntries((template?.variables || []).map((v) => [v.key, v.default || ''])));
  const [preview, setPreview] = useState<{ body: string; missing: string[] } | null>(null);
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const set = (k: string, v: any) => setForm((f: any) => ({ ...f, [k]: v }));

  const chooseTemplate = (id: string) => {
    const t = templates.find((x) => x.id === id);
    set('template_id', id);
    if (t) { set('kind', t.kind); setVars(Object.fromEntries(t.variables.map((v) => [v.key, v.default || '']))); }
  };

  // Live preview of the filled-in text, so missing values show before saving
  useEffect(() => {
    if (!form.template_id) { setPreview(null); return; }
    const timer = setTimeout(() => {
      const party = form.counterparty || data.customers.find((c) => c.id === form.customer_id)?.name || data.vendors.find((v) => v.id === form.vendor_id)?.name || '';
      rpc<{ body: string; missing: string[] }>('revenue', 'preview_template', { p_template: form.template_id, p_data: { ...form, counterparty: party, variables: vars } })
        .then(setPreview).catch(() => setPreview(null));
    }, 300);
    return () => clearTimeout(timer);
  }, [form, vars]);

  const submit = (e: FormEvent) => { e.preventDefault(); run(async () => {
    try {
      const id = await rpc<string>('revenue', 'save_contract', { p_id: null, p_data: { ...form, variables: vars, body: form.template_id ? undefined : '' } });
      toast.success('Contract drafted', { detail: form.title });
      onSaved(id);
    } catch (err) { setError(errorText(err)); }
  }); };

  const isVendor = form.kind === 'vendor';
  return (
    <Modal title="New contract" onClose={onClose}>
      <form onSubmit={submit}>
        <div className="form-grid">
          <label>Template
            <select value={form.template_id} onChange={(e) => chooseTemplate(e.target.value)}>
              <option value="">Blank page</option>
              {templates.map((t) => <option key={t.id} value={t.id}>{t.name}</option>)}
            </select>
          </label>
          <label>Title<input required maxLength={200} value={form.title} onChange={(e) => set('title', e.target.value)} placeholder="Supply agreement 2027" /></label>
          <label>Kind
            <select value={form.kind} onChange={(e) => set('kind', e.target.value)}>
              {Object.entries(KIND_LABEL).map(([k, v]) => <option key={k} value={k}>{v}</option>)}
            </select>
          </label>
          {isVendor ? (
            <label>Vendor
              <select value={form.vendor_id} onChange={(e) => set('vendor_id', e.target.value)}>
                <option value="">Not a vendor in Accounting</option>
                {data.vendors.map((v) => <option key={v.id} value={v.id}>{v.name}</option>)}
              </select>
            </label>
          ) : (
            <label>Customer
              <select value={form.customer_id} onChange={(e) => set('customer_id', e.target.value)}>
                <option value="">Not a customer in Accounting</option>
                {data.customers.map((c) => <option key={c.id} value={c.id}>{c.name}</option>)}
              </select>
            </label>
          )}
          <label>Other party’s name<input maxLength={200} value={form.counterparty} onChange={(e) => set('counterparty', e.target.value)} placeholder="Uses the customer or vendor name" /></label>
          {!isVendor && (
            <label>Deal
              <select value={form.deal_id} onChange={(e) => set('deal_id', e.target.value)}>
                <option value="">None</option>
                {data.deals.map((x) => <option key={x.id} value={x.id}>{x.title}</option>)}

              </select>
            </label>
          )}
          <label>Starts<input type="date" value={form.start_date} onChange={(e) => set('start_date', e.target.value)} /></label>
          <label>Ends<input type="date" value={form.end_date} onChange={(e) => set('end_date', e.target.value)} placeholder="From the template term" /></label>
          <label>Value (optional)<input type="number" min="0" step="0.01" value={form.value} onChange={(e) => set('value', e.target.value)} /></label>
          <label>Owner
            <select value={form.owner_id} onChange={(e) => set('owner_id', e.target.value)}>
              {data.members.map((m) => <option key={m.id} value={m.id}>{m.name}</option>)}
            </select>
          </label>
        </div>
        {template && !form.end_date && template.term_months && <p className="muted small">Ends {template.term_months} months after it starts, from the template.</p>}
        {template && template.variables.length > 0 && (
          <>
            <h4 className={r.title} style={{ marginTop: 'var(--s-3)' }}>Details for this contract</h4>
            <div className="form-grid">
              {template.variables.map((v) => (
                <label key={v.key}>{v.label || v.key}<input value={vars[v.key] || ''} onChange={(e) => setVars({ ...vars, [v.key]: e.target.value })} /></label>
              ))}
            </div>
          </>
        )}
        {preview && (
          <details open style={{ marginTop: 'var(--s-3)' }}>
            <summary className="small">Preview{preview.missing.length ? `: still to fill in ${preview.missing.join(', ')}` : ''}</summary>
            <pre className={r.paper} style={{ maxHeight: 260 }}>{preview.body}</pre>
          </details>
        )}
        <ErrorNotice message={error} />
        <div className="form-actions"><button className="primary" disabled={busy} aria-busy={busy}>{busy ? 'Creating…' : 'Create draft'}</button><button type="button" onClick={onClose}>Cancel</button></div>
      </form>
    </Modal>
  );
}
