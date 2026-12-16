import { FormEvent, useCallback, useEffect, useState } from 'react';
import AppShell, { useAccount } from '@/components/AppShell';
import AccountingNav from '@/components/AccountingNav';
import { FilterPills, PageHead } from '@/components/AccountingKit';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { confirmDialog } from '@/components/ConfirmDialog';
import { formatDate, money, today } from '@/lib/api';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';

type Policy = { id: string; party: string; party_country: string | null; deal_type: string; method: string;
  range_low: number; range_high: number; note: string | null; is_active: boolean };
type Deal = { id: string; policy_id: string; party: string; deal_type: string; method: string; deal_date: string; description: string | null;
  price: number; cost: number; comparable: number | null; measure: number | null; range_low: number; range_high: number;
  result: 'inside' | 'below' | 'above' | 'unknown'; adjustment: number | null; why: string };
type Overview = { policies: Policy[]; deals: Deal[]; totals: { deals: number; inside: number; outside: number; unknown: number; adjustment: number } };

const METHODS: Record<string, string> = {
  cost_plus: 'Cost plus (mark-up on cost)', resale: 'Resale price (margin on price)', tnmm: 'Net margin (all costs in)', cup: 'Comparable price'
};
const DEALS: Record<string, string> = { goods: 'Goods', services: 'Services', royalty: 'Royalties', loan: 'Loan interest', management_fee: 'Management fees', other: 'Other' };
const RESULT: Record<string, string> = { inside: 'Fair', below: 'Too low', above: 'Too high', unknown: 'Cannot check' };
type Filter = 'all' | 'outside' | 'inside';

export default function TransferPricing() {
  return <AppShell><Pricing /></AppShell>;
}

function Pricing() {
  const [data, setData] = useState<Overview | null>(null);
  const [error, setError] = useState('');
  const [filter, setFilter] = useState<Filter>('all');
  const [policyForm, setPolicyForm] = useState(false);
  const [dealForm, setDealForm] = useState(false);
  const canEdit = useAccount()?.canEdit;

  const load = useCallback(async () => {
    try {
      setData(await rpc<Overview>('accounting', 'transfer_pricing_overview'));
      setError('');
    } catch (err: any) {
      setError(err.message);
    }
  }, []);
  useEffect(() => { load(); }, [load]);

  const remove = async (deal: Deal) => {
    if (!(await confirmDialog('Delete this deal from the transfer pricing file?'))) return;
    try {
      await rpc('accounting', 'transfer_pricing_delete_deal', { p_deal: deal.id });
      load();
    } catch (err: any) {
      toast.error(err.message);
    }
  };

  const deals = (data?.deals ?? []).filter((d) => filter === 'all' || (filter === 'inside' ? d.result === 'inside' : d.result === 'below' || d.result === 'above'));

  return (
    <div className="stack">
      <AccountingNav />
      <PageHead title="Transfer pricing" line="Prices between your group companies must be fair, as if you were dealing with a stranger. Set a fair profit range for each related company and every deal is checked against it.">
        {canEdit && <>
          <button onClick={() => setPolicyForm(true)}>Add fair range</button>
          {data && data.policies.length > 0 && <button className="primary" onClick={() => setDealForm(true)}>Add deal</button>}
        </>}
      </PageHead>
      <ErrorNotice message={error} onRetry={load} />
      {!data && !error && <SkeletonTable />}
      {policyForm && <PolicyForm onClose={() => setPolicyForm(false)} onSaved={() => { setPolicyForm(false); load(); }} />}
      {dealForm && data && <DealForm policies={data.policies.filter((p) => p.is_active)} onClose={() => setDealForm(false)} onSaved={() => { setDealForm(false); load(); }} />}

      {data && data.policies.length === 0 && (
        <EmptyState icon="group" title="No fair ranges yet" line="Start with one related company and the kind of deal you do with it, for example goods sold at cost plus 5% to 10%."
          action={canEdit ? { label: 'Add fair range', onClick: () => setPolicyForm(true) } : undefined} />
      )}

      {data && data.policies.length > 0 && (
        <div className="card table-wrap">
          <h2>Fair ranges</h2>
          <table>
            <thead><tr><th>Related company</th><th>Deal</th><th>Method</th><th className="num">Fair range</th><th>Note</th></tr></thead>
            <tbody>
              {data.policies.map((p) => (
                <tr key={p.id}>
                  <td>{p.party} {p.party_country && <span className="muted">{p.party_country}</span>}</td>
                  <td>{DEALS[p.deal_type] ?? p.deal_type}</td>
                  <td>{METHODS[p.method] ?? p.method}</td>
                  <td className="num">{Number(p.range_low)}% to {Number(p.range_high)}%</td>
                  <td className="wrap">{p.note ?? ''}</td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      )}

      {data && data.totals.deals > 0 && (
        <div className="card">
          <p><strong>{data.totals.inside}</strong> of {data.totals.deals} deals are fair. <strong>{data.totals.outside}</strong> are outside the range
            {data.totals.outside > 0 && <> (prices would need to move by {money(data.totals.adjustment)} in total)</>}.
            {data.totals.unknown > 0 && <> {data.totals.unknown} cannot be checked.</>}</p>
          <FilterPills label="Show" value={filter} onChange={(v) => setFilter(v as Filter)} options={[
            { id: 'all', label: 'All', count: data.totals.deals }, { id: 'outside', label: 'Outside the range', count: data.totals.outside },
            { id: 'inside', label: 'Fair', count: data.totals.inside }]} />
          <div className="table-wrap">
            <table>
              <thead><tr><th>Date</th><th>Related company</th><th>What</th><th className="num">Price</th><th className="num">Cost</th>
                <th className="num">Result</th><th className="num">Move price by</th><th>Why?</th><th /></tr></thead>
              <tbody>
                {deals.map((d) => (
                  <tr key={d.id}>
                    <td>{formatDate(d.deal_date)}</td>
                    <td>{d.party}</td>
                    <td className="wrap">{d.description ?? DEALS[d.deal_type]}</td>
                    <td className="num">{money(d.price)}</td>
                    <td className="num">{money(d.cost)}</td>
                    <td className="num">{RESULT[d.result]}{d.measure !== null && <div className="muted">{Number(d.measure)}%</div>}</td>
                    <td className="num">{d.adjustment ? money(d.adjustment) : '-'}</td>
                    <td className="wrap muted">{d.why}</td>
                    <td>{canEdit && <button type="button" className="small ghost" onClick={() => remove(d)}>Delete</button>}</td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
        </div>
      )}
    </div>
  );
}

function PolicyForm({ onClose, onSaved }: { onClose: () => void; onSaved: () => void }) {
  const [f, setF] = useState({ party: '', party_country: '', deal_type: 'goods', method: 'cost_plus', range_low: '5', range_high: '10', note: '' });
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();

  const save = (event: FormEvent) => {
    event.preventDefault();
    if (Number(f.range_high) < Number(f.range_low)) { setError('The top of the range must be at least the bottom'); return; }
    run(async () => {
      try {
        await rpc('accounting', 'transfer_pricing_save_policy', { p_policy: f });
        toast.success('Fair range saved');
        onSaved();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };

  return (
    <form className="card" onSubmit={save}>
      <h2>Add fair range</h2>
      <div className="form-grid">
        <label>Related company<input required maxLength={160} value={f.party} onChange={(e) => setF({ ...f, party: e.target.value })} /></label>
        <label>Its country code<input maxLength={2} placeholder="DE" value={f.party_country} onChange={(e) => setF({ ...f, party_country: e.target.value.toUpperCase() })} /></label>
        <label>Kind of deal
          <select value={f.deal_type} onChange={(e) => setF({ ...f, deal_type: e.target.value })}>
            {Object.entries(DEALS).map(([k, v]) => <option key={k} value={k}>{v}</option>)}
          </select>
        </label>
        <label>How it is measured
          <select value={f.method} onChange={(e) => setF({ ...f, method: e.target.value })}>
            {Object.entries(METHODS).map(([k, v]) => <option key={k} value={k}>{v}</option>)}
          </select>
        </label>
        <label>Lowest fair %<input type="number" step="any" required min={-100} max={1000} value={f.range_low} onChange={(e) => setF({ ...f, range_low: e.target.value })} /></label>
        <label>Highest fair %<input type="number" step="any" required min={-100} max={1000} value={f.range_high} onChange={(e) => setF({ ...f, range_high: e.target.value })} /></label>
        <label>Where the range comes from<input maxLength={500} placeholder="e.g. 2026 benchmark study" value={f.note} onChange={(e) => setF({ ...f, note: e.target.value })} /></label>
      </div>
      {f.method === 'cup' && <p className="muted">For comparable price, the range is how far your price may differ from the outside price, for example -3% to 3%.</p>}
      <ErrorNotice message={error} />
      <div className="form-actions">
        <button type="button" onClick={onClose}>Cancel</button>
        <button className="primary" disabled={busy}>Save</button>
      </div>
    </form>
  );
}

function DealForm({ policies, onClose, onSaved }: { policies: Policy[]; onClose: () => void; onSaved: () => void }) {
  const [f, setF] = useState({ policy: policies[0]?.id ?? '', date: today(), description: '', price: '', cost: '', comparable: '' });
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const policy = policies.find((p) => p.id === f.policy);

  const save = (event: FormEvent) => {
    event.preventDefault();
    run(async () => {
      try {
        await rpc('accounting', 'transfer_pricing_add_deal', { p_policy: f.policy, p_date: f.date, p_description: f.description,
          p_price: Number(f.price), p_cost: Number(f.cost), p_comparable: f.comparable ? Number(f.comparable) : null });
        toast.success('Deal added and checked');
        onSaved();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };

  return (
    <form className="card" onSubmit={save}>
      <h2>Add deal</h2>
      <div className="form-grid">
        <label>Fair range
          <select required value={f.policy} onChange={(e) => setF({ ...f, policy: e.target.value })}>
            {policies.map((p) => <option key={p.id} value={p.id}>{p.party}: {DEALS[p.deal_type]}</option>)}
          </select>
        </label>
        <label>Date<input type="date" required value={f.date} onChange={(e) => setF({ ...f, date: e.target.value })} /></label>
        <label>What<input maxLength={300} value={f.description} onChange={(e) => setF({ ...f, description: e.target.value })} /></label>
        <label>Price charged<input type="number" step="any" min={0} required value={f.price} onChange={(e) => setF({ ...f, price: e.target.value })} /></label>
        <label>Your cost<input type="number" step="any" min={0} required value={f.cost} onChange={(e) => setF({ ...f, cost: e.target.value })} /></label>
        {policy?.method === 'cup' && <label>Outside comparable price<input type="number" step="any" min={0} required value={f.comparable} onChange={(e) => setF({ ...f, comparable: e.target.value })} /></label>}
      </div>
      <ErrorNotice message={error} />
      <div className="form-actions">
        <button type="button" onClick={onClose}>Cancel</button>
        <button className="primary" disabled={busy}>Add and check</button>
      </div>
    </form>
  );
}
