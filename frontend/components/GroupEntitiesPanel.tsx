// Group overview (migration 3060): each company in the group with its country, currency, country pack status,
// e-invoicing rule and next tax return; open intercompany balances; transfer pricing notes; group approvals.
// Rules only, no AI. Hides itself when the database functions are not there yet, so the page is unchanged.
import { FormEvent, useEffect, useState } from 'react';
import { Amount, StatusPill, styles } from '@/components/AccountingKit';
import ErrorNotice from '@/components/ErrorNotice';
import Modal from '@/components/Modal';
import { confirmDialog } from '@/components/ConfirmDialog';
import { toast } from '@/components/Toast';
import { formatDate, openCompany, today } from '@/lib/api';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';

type Entity = {
  id: string; name: string; is_parent: boolean; ownership_pct: number; your_role: string | null; currency: string; has_rate: boolean;
  country: string | null; country_name: string | null; pack_installed: boolean; pack_status: string | null; pack_checked_on: string | null;
  tax_name: string | null; tax_standard: number | null; corporate_rate: number | null;
  einvoicing: { mandate: string | null; system: string | null; from: string | null } | null;
  next_tax_return: { tax: string; every: string; period_end: string; due_on: string } | null;
  tax_dates: { title: string; due_on: string }[];
};
type Balance = {
  from: string; to: string; from_name: string; to_name: string; owed_from: number; from_currency: string; owed_to: number; to_currency: string;
  group_from: number | null; group_to: number | null;
};
type Policy = { id: string; from: string; to: string; from_name: string; to_name: string; kind: string; method: string; markup_pct: number | null; note: string; reviewed_on: string | null };
type Request = {
  id: string; kind: string; from_name: string; to_name: string; entry_date: string; amount: number; currency: string; group_amount: number; memo: string;
  status: string; mine: boolean; requested_by: string | null; decided_by: string | null; decision_note: string | null;
};
type Overview = {
  group: { id: string; name: string; currency: string; parent: string }; this_company: string; is_parent: boolean;
  entities: Entity[]; open_intercompany: Balance[]; policies: Policy[]; pairs_without_policy: { from: string; to: string; from_name: string; to_name: string }[];
  approval_limit: number | null; requests: Request[];
};

const KIND: Record<string, string> = {
  goods: 'Goods', services: 'Services', management_fee: 'Management fee', royalty: 'Royalty or licence', loan: 'Loan interest', cost_sharing: 'Cost sharing', other: 'Other'
};
const METHOD: Record<string, string> = {
  cup: 'Comparable price (CUP)', resale_price: 'Resale price', cost_plus: 'Cost plus', tnmm: 'Net margin (TNMM)', profit_split: 'Profit split', other: 'Other'
};
const REQUEST_KIND: Record<string, string> = { charge: 'Charge for goods or services', loan: 'Loan', repayment: 'Repayment', invoice: 'Intercompany invoice' };
const MANDATE: Record<string, string> = { live: 'Required now', phased: 'Being phased in', none: 'Not required', planned: 'Planned' };
const WARN = { color: 'var(--warn)' };

export default function GroupEntitiesPanel({ companies, onChanged }: { companies: any[]; onChanged?: () => void }) {
  const [data, setData] = useState<Overview | null>(null);
  const [hidden, setHidden] = useState(false);
  const [policy, setPolicy] = useState<Partial<Policy> | null>(null);
  const [requesting, setRequesting] = useState(false);
  const [limit, setLimit] = useState('');
  const { busy, run } = useSubmit();

  const load = async () => {
    try {
      const next = await rpc<Overview>('accounting', 'group_entities_overview');
      setData(next);
      setLimit(next.approval_limit ? String(next.approval_limit) : '');
    } catch {
      setHidden(true);
    }
  };
  useEffect(() => {
    load();
  }, []);

  if (hidden || !data) return null;
  const { group } = data;

  const act = (action: () => Promise<unknown>, title: string, detail?: string) => run(async () => {
    try {
      await action();
      toast.success(title, detail ? { detail } : undefined);
      await load();
      onChanged?.();
    } catch (err: any) {
      toast.error('That didn’t work', { detail: err.message });
    }
  });

  const saveLimit = (event: FormEvent) => {
    event.preventDefault();
    act(() => rpc('accounting', 'save_group_approval_limit', { p_limit: limit ? Number(limit) : null }),
      limit ? 'Approval limit saved' : 'Approval limit removed',
      limit ? `Intercompany entries above ${limit} ${group.currency} now need a second person.` : 'Intercompany entries post straight away again.');
  };

  const decide = async (request: Request, approve: boolean) => {
    if (approve && !(await confirmDialog(`Approve and post “${request.memo}” (${request.amount} ${request.currency})? It is booked in both companies.`))) return;
    const note = approve ? null : window.prompt('Why is it rejected? (optional)') ?? null;
    act(() => rpc('accounting', 'decide_group_request', { p_request: request.id, p_approve: approve, p_note: note }),
      approve ? 'Approved and posted' : 'Request rejected');
  };

  const pending = data.requests.filter((r) => r.status === 'pending');

  return (
    <div className="stack" aria-label="Group overview">
      <div className="card table-wrap">
        <h2>Companies in {group.name}</h2>
        <p className="muted small" style={{ marginTop: 0 }}>
          Each company keeps its own currency, tax rates, accounts and filing rules. The group reports in {group.currency}.
        </p>
        <table>
          <thead>
            <tr><th>Company</th><th>Country</th><th>Currency</th><th>Owned</th><th>Country pack</th><th>Tax</th><th>E-invoicing</th><th>Next tax return</th><th /></tr>
          </thead>
          <tbody>
            {data.entities.map((e) => (
              <tr key={e.id}>
                <td className="wrap">{e.name}{e.is_parent && <> <StatusPill status="paid" label="Parent" /></>}</td>
                <td>{e.country ? `${e.country_name || e.country} (${e.country})` : <span style={WARN}>Not set</span>}</td>
                <td>{e.currency}{!e.has_rate && <div className="small" style={WARN}>No group rate</div>}</td>
                <td>{Number(e.ownership_pct)}%</td>
                <td>
                  {!e.country ? <span className="muted">—</span>
                    : !e.pack_installed ? <span style={WARN}>Not installed</span>
                    : <>{e.pack_status === 'verified' ? 'Verified' : e.pack_status || 'Unknown'}{e.pack_checked_on && <div className="muted small">checked {formatDate(e.pack_checked_on)}</div>}</>}
                </td>
                <td>
                  {e.tax_name ? `${e.tax_name}${e.tax_standard != null ? ` ${Number(e.tax_standard)}%` : ''}` : <span className="muted">—</span>}
                  {e.corporate_rate != null && <div className="muted small">Corporate {Number(e.corporate_rate)}%</div>}
                </td>
                <td>
                  {e.einvoicing?.mandate ? MANDATE[e.einvoicing.mandate] || e.einvoicing.mandate : <span className="muted">—</span>}
                  {e.einvoicing?.mandate && e.einvoicing.mandate !== 'none' && e.einvoicing.system && <div className="muted small">{e.einvoicing.system}</div>}
                </td>
                <td>
                  {e.next_tax_return
                    ? <>{e.next_tax_return.tax} due {formatDate(e.next_tax_return.due_on)}<div className="muted small">period to {formatDate(e.next_tax_return.period_end)}, usual cycle</div></>
                    : <span className="muted">No national cycle in the pack</span>}
                  {e.tax_dates.length > 0 && <div className="muted small">{e.tax_dates.length} saved tax date{e.tax_dates.length === 1 ? '' : 's'}</div>}
                </td>
                <td>
                  {e.id === data.this_company ? <span className="muted small">Open now</span>
                    : <button className="small" onClick={() => openCompany(e.id)}>Open</button>}
                </td>
              </tr>
            ))}
          </tbody>
        </table>
        <p className="muted small">Tax return dates follow each country’s usual cycle. Check your own filing frequency, and add exact dates under Governance, Key dates.</p>
      </div>

      <div className="card table-wrap">
        <h2>Open intercompany balances</h2>
        {data.open_intercompany.length === 0 ? <p className="muted">Nothing is owed between group companies.</p> : (
          <table>
            <thead><tr><th>Owed to</th><th>Owed by</th><th>In seller’s books</th><th>In buyer’s books</th><th>Group {group.currency}</th></tr></thead>
            <tbody>
              {data.open_intercompany.map((b) => {
                const diff = b.group_from != null && b.group_to != null ? Number(b.group_from) - Number(b.group_to) : null;
                return (
                  <tr key={`${b.from}-${b.to}`}>
                    <td className="wrap">{b.from_name}</td>
                    <td className="wrap">{b.to_name}</td>
                    <td><Amount value={b.owed_from} currency={b.from_currency} /></td>
                    <td><Amount value={b.owed_to} currency={b.to_currency} /></td>
                    <td>
                      {b.group_from == null ? <span style={WARN}>Add a {b.from_currency} rate</span> : <Amount value={b.group_from} currency={group.currency} />}
                      {diff != null && Math.abs(diff) >= 0.01 && <div className="muted small">rate difference <Amount value={diff} currency={group.currency} /></div>}
                    </td>
                  </tr>
                );
              })}
            </tbody>
          </table>
        )}
        <p className="muted small">Translated at the latest group closing rates. The Consolidation page removes these balances from the group accounts.</p>
      </div>

      <div className="card table-wrap">
        <h2>Transfer pricing</h2>
        <p className="muted small" style={{ marginTop: 0 }}>
          Write down how prices between group companies are set, so each country’s tax office can see the basis. This is a record, not tax advice.
        </p>
        {data.pairs_without_policy.length > 0 && (
          <div className={`card ${styles.attention}`} role="note">
            <strong>No note yet</strong>
            <ul>{data.pairs_without_policy.map((p) => (
              <li key={`${p.from}-${p.to}`}>{p.from_name} → {p.to_name}{' '}
                <button className="small" onClick={() => setPolicy({ from: p.from, to: p.to, kind: 'services', method: 'cost_plus' })}>Add note</button></li>
            ))}</ul>
          </div>
        )}
        {data.policies.length > 0 && (
          <table>
            <thead><tr><th>From</th><th>To</th><th>What</th><th>Method</th><th>How the price is set</th><th>Reviewed</th><th /></tr></thead>
            <tbody>
              {data.policies.map((p) => (
                <tr key={p.id}>
                  <td className="wrap">{p.from_name}</td>
                  <td className="wrap">{p.to_name}</td>
                  <td>{KIND[p.kind] || p.kind}</td>
                  <td>{METHOD[p.method] || p.method}{p.markup_pct != null && ` ${Number(p.markup_pct)}%`}</td>
                  <td className="wrap">{p.note}</td>
                  <td>{p.reviewed_on ? formatDate(p.reviewed_on) : <span className="muted">—</span>}</td>
                  <td><div className="row-actions">
                    <button className="small" onClick={() => setPolicy(p)}>Edit</button>
                    <button className="small danger" disabled={busy} onClick={async () => (await confirmDialog(`Delete the note for ${p.from_name} → ${p.to_name}?`))
                      && act(() => rpc('accounting', 'delete_transfer_pricing', { p_id: p.id }), 'Note deleted')}>Delete</button>
                  </div></td>
                </tr>
              ))}
            </tbody>
          </table>
        )}
        <div className="form-actions"><button onClick={() => setPolicy({ kind: 'services', method: 'cost_plus' })}>Add transfer pricing note</button></div>
      </div>

      <div className="card table-wrap">
        <h2>Group approvals</h2>
        <p className="muted small" style={{ marginTop: 0 }}>
          Above the limit, an intercompany entry or invoice waits until a second person who is an owner or admin of every company approves it.
          The limit also applies to entries made on the Intercompany tab and the Intercompany invoices page.
        </p>
        <form className="report-filters" onSubmit={saveLimit}>
          <label>Approval limit ({group.currency})
            <input type="number" min="0" step="0.01" placeholder="No limit" value={limit} onChange={(e) => setLimit(e.target.value)} />
          </label>
          <button disabled={busy}>Save limit</button>
          <button type="button" className="primary" onClick={() => setRequesting(true)}>New intercompany entry</button>
        </form>
        {pending.length > 0 && <p><strong>{pending.length} waiting for approval</strong></p>}
        {data.requests.length > 0 && (
          <table>
            <thead><tr><th>Date</th><th>Type</th><th>From → to</th><th>Amount</th><th>Description</th><th>Status</th><th /></tr></thead>
            <tbody>
              {data.requests.map((r) => (
                <tr key={r.id}>
                  <td>{formatDate(r.entry_date)}</td>
                  <td>{REQUEST_KIND[r.kind] || r.kind}</td>
                  <td className="wrap">{r.from_name} → {r.to_name}</td>
                  <td><Amount value={r.amount} currency={r.currency} /><div className="muted small"><Amount value={r.group_amount} currency={group.currency} /></div></td>
                  <td className="wrap">{r.memo}<div className="muted small">asked by {r.requested_by || 'someone'}{r.decided_by ? `, decided by ${r.decided_by}` : ''}</div>
                    {r.decision_note && <div className="muted small">“{r.decision_note}”</div>}</td>
                  <td><StatusPill status={r.status === 'approved' ? 'paid' : r.status === 'rejected' ? 'void' : 'draft'} label={r.status === 'pending' ? 'Waiting' : r.status === 'approved' ? 'Approved' : 'Rejected'} /></td>
                  <td>{r.status === 'pending' && <div className="row-actions">
                    {r.mine ? <span className="muted small">Needs someone else</span>
                      : <button className="small primary" disabled={busy} onClick={() => decide(r, true)}>Approve</button>}
                    <button className="small" disabled={busy} onClick={() => decide(r, false)}>Reject</button>
                  </div>}</td>
                </tr>
              ))}
            </tbody>
          </table>
        )}
      </div>

      {policy && (
        <PolicyForm policy={policy} entities={data.entities} onClose={() => setPolicy(null)}
          onSave={(form) => act(async () => { await rpc('accounting', 'save_transfer_pricing', { p_id: policy.id || null, p_data: form }); setPolicy(null); }, 'Transfer pricing note saved')} busy={busy} />
      )}
      {requesting && (
        <RequestForm companies={companies} limit={data.approval_limit} currency={group.currency} busy={busy} onClose={() => setRequesting(false)}
          onSubmit={(form) => run(async () => {
            try {
              const result: any = await rpc('accounting', 'request_group_intercompany', { p_data: form });
              toast.success(result?.status === 'pending' ? 'Sent for approval' : 'Posted to both companies',
                { detail: result?.status === 'pending' ? `Above the ${data.approval_limit} ${group.currency} limit, so a second person must approve it.` : String(form.memo || '') });
              setRequesting(false);
              await load();
              onChanged?.();
            } catch (err: any) {
              toast.error('That didn’t work', { detail: err.message });
            }
          })} />
      )}
    </div>
  );
}

function PolicyForm({ policy, entities, busy, onClose, onSave }: {
  policy: Partial<Policy>; entities: Entity[]; busy: boolean; onClose: () => void; onSave: (form: Record<string, unknown>) => void;
}) {
  const [form, setForm] = useState({
    from_tenant: policy.from || '', to_tenant: policy.to || '', kind: policy.kind || 'services', method: policy.method || 'cost_plus',
    markup_pct: policy.markup_pct != null ? String(policy.markup_pct) : '', note: policy.note || '', reviewed_on: policy.reviewed_on || ''
  });
  const set = (field: string, value: string) => setForm({ ...form, [field]: value });
  return (
    <Modal title={policy.id ? 'Edit transfer pricing note' : 'Transfer pricing note'} onClose={onClose}>
      <form onSubmit={(event) => { event.preventDefault(); onSave(form); }}>
        <div className="form-grid">
          <label>Seller
            <select required value={form.from_tenant} onChange={(e) => set('from_tenant', e.target.value)}>
              <option value="">Choose a company</option>
              {entities.map((e) => <option key={e.id} value={e.id}>{e.name}</option>)}
            </select>
          </label>
          <label>Buyer
            <select required value={form.to_tenant} onChange={(e) => set('to_tenant', e.target.value)}>
              <option value="">Choose a company</option>
              {entities.map((e) => <option key={e.id} value={e.id}>{e.name}</option>)}
            </select>
          </label>
          <label>What is priced
            <select value={form.kind} onChange={(e) => set('kind', e.target.value)}>
              {Object.entries(KIND).map(([key, name]) => <option key={key} value={key}>{name}</option>)}
            </select>
          </label>
          <label>Method
            <select value={form.method} onChange={(e) => set('method', e.target.value)}>
              {Object.entries(METHOD).map(([key, name]) => <option key={key} value={key}>{name}</option>)}
            </select>
          </label>
          <label>Markup % (optional)<input type="number" step="0.01" value={form.markup_pct} onChange={(e) => set('markup_pct', e.target.value)} /></label>
          <label>Last reviewed (optional)<input type="date" value={form.reviewed_on} onChange={(e) => set('reviewed_on', e.target.value)} /></label>
        </div>
        <label style={{ marginTop: 12 }}>How the price is set
          <textarea required rows={3} maxLength={4000} value={form.note} onChange={(e) => set('note', e.target.value)}
            placeholder="For example: head office services charged at cost plus 5%, invoiced quarterly." />
        </label>
        <div className="form-actions">
          <button className="primary" disabled={busy}>Save note</button>
          <button type="button" onClick={onClose}>Cancel</button>
        </div>
      </form>
    </Modal>
  );
}

function RequestForm({ companies, limit, currency, busy, onClose, onSubmit }: {
  companies: any[]; limit: number | null; currency: string; busy: boolean; onClose: () => void; onSubmit: (form: Record<string, unknown>) => void;
}) {
  const [form, setForm] = useState({
    kind: 'charge', from_tenant: '', to_tenant: '', entry_date: today(), due_date: '', amount: '', rate: '', from_account: '', to_account: '', memo: ''
  });
  const [error, setError] = useState('');
  const set = (field: string, value: string) => setForm({ ...form, [field]: value });
  const from = companies.find(({ id }) => id === form.from_tenant);
  const to = companies.find(({ id }) => id === form.to_tenant);
  const invoice = form.kind === 'invoice';
  const charge = form.kind === 'charge';
  const fromAccounts = (from?.accounts || []).filter((a: any) => (charge ? a.type === 'revenue' : a.is_cash));
  const toAccounts = (to?.accounts || []).filter((a: any) => (charge || invoice ? a.type === 'expense' : a.is_cash));
  const needsRate = from && to && from.currency !== to.currency;

  const submit = (event: FormEvent) => {
    event.preventDefault();
    if (form.from_tenant === form.to_tenant) return setError('Choose two different companies');
    setError('');
    const base = { kind: form.kind, from_tenant: form.from_tenant, to_tenant: form.to_tenant, entry_date: form.entry_date, rate: needsRate ? form.rate : null, memo: form.memo };
    onSubmit(invoice
      ? { ...base, due_date: form.due_date || form.entry_date, lines: [{ description: form.memo, quantity: 1, unit_price: Number(form.amount), expense_account: form.to_account }] }
      : { ...base, amount: form.amount, from_account: form.from_account, to_account: form.to_account });
  };

  return (
    <Modal title="New intercompany entry" onClose={onClose}>
      <p className="muted small" style={{ marginTop: 0 }}>
        {limit ? `Up to ${limit} ${currency} it posts straight away; above that it waits for a second person.` : 'No approval limit is set, so it posts straight away.'}
      </p>
      <form onSubmit={submit}>
        <div className="form-grid">
          <label>Type
            <select value={form.kind} onChange={(e) => setForm({ ...form, kind: e.target.value, from_account: '', to_account: '' })}>
              {Object.entries(REQUEST_KIND).map(([key, name]) => <option key={key} value={key}>{name}</option>)}
            </select>
          </label>
          <label>Date<input required type="date" value={form.entry_date} onChange={(e) => set('entry_date', e.target.value)} /></label>
          <label>{charge || invoice ? 'Seller' : 'Lender'}
            <select required value={form.from_tenant} onChange={(e) => setForm({ ...form, from_tenant: e.target.value, from_account: '' })}>
              <option value="">Choose a company</option>
              {companies.map(({ id, name }) => <option key={id} value={id}>{name}</option>)}
            </select>
          </label>
          <label>{charge || invoice ? 'Buyer' : 'Borrower'}
            <select required value={form.to_tenant} onChange={(e) => setForm({ ...form, to_tenant: e.target.value, to_account: '' })}>
              <option value="">Choose a company</option>
              {companies.map(({ id, name }) => <option key={id} value={id}>{name}</option>)}
            </select>
          </label>
          {!invoice && (
            <label>{charge ? "Seller's income account" : "Lender's bank account"}
              <select required value={form.from_account} onChange={(e) => set('from_account', e.target.value)}>
                <option value="">Choose an account</option>
                {fromAccounts.map((a: any) => <option key={a.id} value={a.id}>{a.code} {a.name}</option>)}
              </select>
            </label>
          )}
          <label>{charge || invoice ? "Buyer's expense account" : "Borrower's bank account"}
            <select required value={form.to_account} onChange={(e) => set('to_account', e.target.value)}>
              <option value="">Choose an account</option>
              {toAccounts.map((a: any) => <option key={a.id} value={a.id}>{a.code} {a.name}</option>)}
            </select>
          </label>
          {invoice && <label>Due date<input type="date" value={form.due_date} onChange={(e) => set('due_date', e.target.value)} /></label>}
          <label>Amount{from ? ` in ${from.currency}` : ''}<input required type="number" min="0.01" step="0.01" value={form.amount} onChange={(e) => set('amount', e.target.value)} /></label>
          {needsRate && (
            <label>Rate (1 {from.currency} in {to.currency})
              <input required type="number" min="0.00000001" step="any" value={form.rate} onChange={(e) => set('rate', e.target.value)} />
            </label>
          )}
        </div>
        <label style={{ marginTop: 12 }}>Description<input required value={form.memo} onChange={(e) => set('memo', e.target.value)} /></label>
        {error && <ErrorNotice message={error} />}
        <div className="form-actions">
          <button className="primary" disabled={busy}>Save</button>
          <button type="button" onClick={onClose}>Cancel</button>
        </div>
      </form>
    </Modal>
  );
}

// On the Company group P&L and balance sheet tabs: those reports remove Due from / Due to balances and intercompany
// charges, but not intercompany invoices. Shown only when the group has intercompany invoices in the period.
export function IntercompanyInvoiceNote({ from, to }: { from?: string; to: string }) {
  const [count, setCount] = useState(0);
  useEffect(() => {
    rpc<any[]>('accounting', 'intercompany_invoice_list')
      .then((list) => setCount((list || []).filter((i) => i.invoice_status !== 'void' && i.date <= to && (!from || i.date >= from)).length))
      .catch(() => setCount(0));
  }, [from, to]);
  if (!count) return null;
  return (
    <p className={`card ${styles.attention}`} role="note" style={{ margin: 0 }}>
      {count} intercompany invoice{count === 1 ? ' is' : 's are'} in this period. This report still shows {count === 1 ? 'it' : 'them'} in revenue, costs,
      receivables and payables. For group figures with {count === 1 ? 'it' : 'them'} removed, open <a href="/dashboard/accounting/consolidation">Consolidation</a> from the parent company.
    </p>
  );
}

// True once the group overview functions exist (migration 3060), so the page can add its Overview tab.
export function useGroupOverviewReady() {
  const [ready, setReady] = useState(false);
  useEffect(() => {
    rpc('accounting', 'group_entities_overview').then(() => setReady(true)).catch(() => setReady(false));
  }, []);
  return ready;
}
