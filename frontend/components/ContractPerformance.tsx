// Did the deal keep its promises? (migration 8540). Compares the contract's terms (rate, cap, on-time delivery)
// with the real bills, invoices, purchase orders and receipts in its dates, and gives renew / renegotiate / drop
// advice with the reason in numbers. Rules only, no AI.
import { FormEvent, useEffect, useState } from 'react';
import { toast } from '@/components/Toast';
import { confirmDialog } from '@/components/ConfirmDialog';
import { rpc } from '@/lib/db';
import { cur, errorText } from '@/lib/revenue';
import d from '@/styles/docs.module.css';
import r from '@/styles/revenue.module.css';

type Term = { id: string; kind: 'rate' | 'cap' | 'delivery'; label: string; match_words: string | null; amount: number | null; tolerance_pct: number; unit_word?: string | null };
type Suggestion = { kind: Term['kind']; label: string; amount: number | null; unit_word?: string; source: string };
type Party = { id: string; name: string };
type Perf = {
  side: 'supplier' | 'customer' | null; terms: Term[]; documents?: number; billed?: number; contract_value?: number | null; currency?: string | null;
  rates?: { term: string; rate: number; checked: number; off: number; avg: number | null; extra: number | null }[];
  deliveries?: { on_time: number; total: number } | null;
  alerts?: { kind: string; text: string }[]; advice: 'renew' | 'renegotiate' | 'drop' | null; reason: string;
};

export const ADVICE: Record<'renew' | 'renegotiate' | 'drop', { label: string; flag: string }> = {
  renew: { label: 'Renew', flag: d.flagGood },
  renegotiate: { label: 'Renegotiate', flag: d.flagWarn },
  drop: { label: 'Drop', flag: d.flagBad },
};
const KIND = { rate: 'Agreed rate', cap: 'Spend cap', delivery: 'On-time delivery' };

export default function ContractPerformance({ contractId, canEdit }: { contractId: string; canEdit: boolean }) {
  const [data, setData] = useState<Perf | null>(null);
  const [adding, setAdding] = useState(false);
  const [form, setForm] = useState({ kind: 'rate' as Term['kind'], label: '', match_words: '', amount: '', tolerance_pct: '', unit_word: '' });
  const [busy, setBusy] = useState(false);
  const [suggest, setSuggest] = useState<Suggestion[]>([]);
  const [parties, setParties] = useState<{ customers: Party[]; vendors: Party[] } | null>(null);
  const [pick, setPick] = useState('');

  const load = () => Promise.all([
    rpc<Perf>('revenue', 'contract_performance', { p_contract: contractId }).then(setData).catch(() => setData(null)),
    rpc<Suggestion[]>('revenue', 'contract_suggest_terms', { p_contract: contractId }).then((x) => setSuggest(x || [])).catch(() => setSuggest([])),
  ]);
  useEffect(() => { load(); }, [contractId]); // eslint-disable-line react-hooks/exhaustive-deps

  if (!data) return null;
  const money = (n: number | null | undefined) => (n == null ? '-' : cur(n, data.currency || 'USD'));

  const save = async (e: FormEvent) => {
    e.preventDefault();
    setBusy(true);
    try {
      await rpc('revenue', 'save_contract_term', { p_contract: contractId, p_data: form });
      toast.success('Term added');
      setAdding(false);
      setForm({ kind: 'rate', label: '', match_words: '', amount: '', tolerance_pct: '', unit_word: '' });
      await load();
    } catch (err) { toast.error('Couldn’t add that term', { detail: errorText(err) }); }
    setBusy(false);
  };
  const addSuggested = async (x: Suggestion) => {
    try {
      await rpc('revenue', 'save_contract_term', { p_contract: contractId, p_data: { kind: x.kind, label: x.label, amount: x.amount == null ? '' : String(x.amount), unit_word: x.unit_word || '' } });
      toast.success('Term added');
      await load();
    } catch (err) { toast.error('Couldn’t add that term', { detail: errorText(err) }); }
  };
  const openLink = async () => {
    try {
      const o = await rpc<{ customers: Party[]; vendors: Party[] }>('revenue', 'clm_overview');
      setParties({ customers: o.customers || [], vendors: o.vendors || [] });
    } catch (err) { toast.error('Couldn’t load suppliers and customers', { detail: errorText(err) }); }
  };
  const link = async () => {
    const [side, id] = pick.split(':');
    if (!id) return;
    try {
      await rpc('revenue', 'link_contract_party', { p_contract: contractId, p_vendor: side === 'v' ? id : null, p_customer: side === 'c' ? id : null });
      toast.success('Linked');
      setParties(null);
      await load();
    } catch (err) { toast.error('Couldn’t link it', { detail: errorText(err) }); }
  };
  const remove = async (t: Term) => {
    if (!(await confirmDialog(`Remove the term “${t.label}”?`))) return;
    try { await rpc('revenue', 'delete_contract_term', { p_id: t.id }); await load(); } catch (err) { toast.error('Couldn’t remove it', { detail: errorText(err) }); }
  };

  return (
    <section className={`card no-print ${data.advice && data.advice !== 'renew' ? d.attention : ''}`} aria-labelledby="contract-performance">
      <h3 id="contract-performance" className={r.title}>Did it keep its promises?</h3>
      {data.advice && <p style={{ margin: 0 }}><span className={`${d.flag} ${ADVICE[data.advice].flag}`}>{ADVICE[data.advice].label}</span> <span className="small">{data.reason}</span></p>}
      {!data.advice && <p className="muted small" style={{ margin: 0 }}>{data.reason}</p>}
      {!data.side && canEdit && !parties && <button className="small" style={{ marginTop: 6 }} onClick={openLink}>Link to a supplier or customer</button>}
      {!data.side && parties && (
        <div className={r.row} style={{ marginTop: 6, alignItems: 'end', flexWrap: 'wrap' }}>
          <label className="small">Supplier or customer<select value={pick} onChange={(e) => setPick(e.target.value)}>
            <option value="">Choose…</option>
            <optgroup label="Suppliers">{parties.vendors.map((v) => <option key={v.id} value={`v:${v.id}`}>{v.name}</option>)}</optgroup>
            <optgroup label="Customers">{parties.customers.map((c) => <option key={c.id} value={`c:${c.id}`}>{c.name}</option>)}</optgroup>
          </select></label>
          <button className="primary small" disabled={!pick} onClick={link}>Link</button>
          <button className="small" onClick={() => setParties(null)}>Cancel</button>
        </div>
      )}

      {data.side && (
        <dl className={r.facts} style={{ marginTop: 'var(--s-2)' }}>
          <div><dt>{data.side === 'supplier' ? 'Billed to us' : 'Billed by us'}</dt><dd>{money(data.billed)} <span className="muted small">{data.documents} {data.side === 'supplier' ? 'bills' : 'invoices'}</span></dd></div>
          {data.contract_value != null && <div><dt>Contract value</dt><dd>{money(data.contract_value)}</dd></div>}
          {data.rates?.map((x) => (
            <div key={x.term}><dt>{x.term}: billed vs contract rate</dt><dd>avg {x.avg ?? '-'} vs {x.rate}{x.off > 0 && <span className={`${d.flag} ${d.flagWarn}`}> {x.off} of {x.checked} off</span>}</dd></div>
          ))}
          {data.deliveries && <div><dt>Delivered on time</dt><dd>{data.deliveries.on_time} of {data.deliveries.total}</dd></div>}
        </dl>
      )}

      {data.alerts && data.alerts.length > 0 && (
        <ul className={d.attentionList} style={{ marginTop: 'var(--s-2)' }}>
          {data.alerts.slice(0, 20).map((a, i) => <li key={i} className="small">{a.text}</li>)}
          {data.alerts.length > 20 && <li className="muted small">and {data.alerts.length - 20} more</li>}
        </ul>
      )}

      <div style={{ marginTop: 'var(--s-2)' }}>
        <div className="muted small">Terms checked</div>
        {data.terms.length === 0 && <p className="small" style={{ margin: 0 }}>None yet. Add the agreed rate, a spend cap or on-time delivery to check this contract against real {data.side === 'customer' ? 'invoices' : 'bills and deliveries'}.</p>}
        <ul style={{ margin: 0, paddingLeft: 18 }}>
          {data.terms.map((t) => (
            <li key={t.id} className="small">{KIND[t.kind]}: <strong>{t.label}</strong>
              {t.amount != null && ` ${t.amount}`}{t.unit_word && ` per ${t.unit_word}`}{t.match_words && <span className="muted"> (lines with “{t.match_words}”)</span>}{t.tolerance_pct > 0 && <span className="muted"> ±{t.tolerance_pct}%</span>}
              {canEdit && <button className={`ghost small ${d.linkButton}`} onClick={() => remove(t)} style={{ marginLeft: 6 }}>Remove</button>}</li>
          ))}
        </ul>
        {canEdit && suggest.length > 0 && (
          <div style={{ marginTop: 6 }}>
            <div className="muted small">Found in the contract text</div>
            <ul style={{ margin: 0, paddingLeft: 18 }}>
              {suggest.map((x, i) => (
                <li key={i} className="small">{KIND[x.kind]}: “{x.source}”
                  <button className={`ghost small ${d.linkButton}`} style={{ marginLeft: 6 }} onClick={() => addSuggested(x)}>Add</button></li>
              ))}
            </ul>
          </div>
        )}
        {canEdit && !adding && <button className="small" style={{ marginTop: 6 }} onClick={() => setAdding(true)}>Add a term</button>}
        {adding && (
          <form onSubmit={save} className={r.row} style={{ flexWrap: 'wrap', alignItems: 'end', marginTop: 6 }}>
            <label className="small">Kind<select value={form.kind} onChange={(e) => setForm({ ...form, kind: e.target.value as Term['kind'] })}>
              <option value="rate">Agreed rate</option><option value="cap">Spend cap</option>{data.side !== 'customer' && <option value="delivery">On-time delivery</option>}
            </select></label>
            <label className="small">Name<input required maxLength={120} value={form.label} onChange={(e) => setForm({ ...form, label: e.target.value })} placeholder={form.kind === 'rate' ? 'Hourly rate' : form.kind === 'cap' ? 'Yearly cap' : 'On time'} /></label>
            {form.kind !== 'delivery' && <label className="small">{form.kind === 'rate' ? 'Rate' : 'Cap'}<input required type="number" min={0} step="any" value={form.amount} onChange={(e) => setForm({ ...form, amount: e.target.value })} style={{ width: 110 }} /></label>}
            {form.kind === 'rate' && <label className="small">Lines with<input maxLength={300} value={form.match_words} onChange={(e) => setForm({ ...form, match_words: e.target.value })} placeholder="consulting, hours" /></label>}
            {form.kind === 'rate' && <label className="small">Per<input maxLength={40} value={form.unit_word} onChange={(e) => setForm({ ...form, unit_word: e.target.value })} placeholder="hour" style={{ width: 80 }} /></label>}
            {form.kind === 'rate' && <label className="small">Tolerance %<input type="number" min={0} max={100} step="any" value={form.tolerance_pct} onChange={(e) => setForm({ ...form, tolerance_pct: e.target.value })} style={{ width: 80 }} /></label>}
            <button className="primary small" disabled={busy}>Add</button>
            <button type="button" className="small" onClick={() => setAdding(false)}>Cancel</button>
          </form>
        )}
        {adding && form.kind === 'rate' && <p className="muted small">Checked per unit when the line has a quantity, or when you fill in Per (e.g. hour: “40 hours consulting” counts as 40). Otherwise per line, which suits fees like a monthly charge.</p>}
      </div>
    </section>
  );
}
