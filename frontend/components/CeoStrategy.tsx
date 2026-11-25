import { useCallback, useEffect, useState } from 'react';
import Drawer from '@/components/Drawer';
import { Card } from '@/components/PlanningKit';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';
import { money } from '@/lib/planning';
import useSubmit from '@/lib/useSubmit';
import { confirmDialog } from '@/components/ConfirmDialog';

// Strategy (migration 950). No outside data and no AI: the owner types in competitors, their prices and market facts,
// and fixed rules hold them against the books (price position, market share, growth against the market, cheaper
// serious rivals, customer concentration, goals, stale inputs).

type Competitor = {
  id: string; name: string; website: string | null; product: string | null; their_price: number | null; our_price: number | null;
  strengths: string | null; weaknesses: string | null; threat: number; source: string | null; updated_at: string;
};
type Fact = { id: string; kind: 'market_size' | 'market_growth_pct' | 'customers_in_market' | 'note'; label: string; value: number | null; source: string | null; as_of: string };
type Finding = { area: string; tone: 'good' | 'ok' | 'info' | 'warn'; title: string; text: string; value?: number };
type Strategy = { base: string; can_edit: boolean; sales_12m: number; competitors: Competitor[]; facts: Fact[]; findings: Finding[] };

const TONE: Record<Finding['tone'], string> = { good: 'done', ok: 'info', info: '', warn: 'overdue' };
const KIND: Record<Fact['kind'], string> = { market_size: 'Market size a year', market_growth_pct: 'Market growth % a year', customers_in_market: 'Possible customers', note: 'Note' };
const blankC = { id: '', name: '', website: '', product: '', their_price: '', our_price: '', strengths: '', weaknesses: '', threat: '3', source: '' };
const blankF = { id: '', kind: 'market_size', label: '', value: '', source: '', as_of: '' };

export default function CeoStrategy() {
  const [s, setS] = useState<Strategy | null>(null);
  const [comp, setComp] = useState<typeof blankC | null>(null);
  const [fact, setFact] = useState<typeof blankF | null>(null);
  const busy = useSubmit();
  const load = useCallback(() => rpc<Strategy>('analytics', 'ceo_strategy').then(setS).catch(() => setS(null)), []);
  useEffect(() => { load(); }, [load]);
  if (!s) return null;
  const base = s.base || 'USD';

  const saveComp = () => busy.run(async () => {
    try { await rpc('analytics', 'ceo_competitor_save', { p_row: comp }); toast.success('Competitor saved'); setComp(null); load(); }
    catch (err: any) { toast.error('Not saved', { detail: err.message }); }
  });
  const delComp = (id: string) => busy.run(async () => {
    if (!(await confirmDialog('Remove this competitor and its prices?'))) return;
    try { await rpc('analytics', 'ceo_competitor_delete', { p_id: id }); toast.success('Removed'); setComp(null); load(); }
    catch (err: any) { toast.error('Not removed', { detail: err.message }); }
  });
  const saveFact = () => busy.run(async () => {
    try { await rpc('analytics', 'ceo_market_fact_save', { p_row: fact }); toast.success('Saved'); setFact(null); load(); }
    catch (err: any) { toast.error('Not saved', { detail: err.message }); }
  });
  const delFact = (id: string) => busy.run(async () => {
    if (!(await confirmDialog('Remove this fact?'))) return;
    try { await rpc('analytics', 'ceo_market_fact_delete', { p_id: id }); toast.success('Removed'); setFact(null); load(); }
    catch (err: any) { toast.error('Not removed', { detail: err.message }); }
  });
  const editC = (c: Competitor) => setComp({
    id: c.id, name: c.name, website: c.website || '', product: c.product || '', their_price: c.their_price?.toString() ?? '',
    our_price: c.our_price?.toString() ?? '', strengths: c.strengths || '', weaknesses: c.weaknesses || '', threat: String(c.threat), source: c.source || ''
  });
  const editF = (f: Fact) => setFact({ id: f.id, kind: f.kind, label: f.label, value: f.value?.toString() ?? '', source: f.source || '', as_of: f.as_of });
  const setC = (k: keyof typeof blankC, v: string) => setComp((x) => (x ? { ...x, [k]: v } : x));
  const setF = (k: keyof typeof blankF, v: string) => setFact((x) => (x ? { ...x, [k]: v } : x));

  return (
    <Card title="Strategy" aside={<span className="muted small">Your inputs held against your books, by fixed rules</span>}>
      <div className="stack">
        {s.findings.length > 0 && (
          <ul className="stack" style={{ gap: 10, paddingLeft: 0, listStyle: 'none' }}>
            {s.findings.map((f, i) => (
              <li key={i} style={{ display: 'grid', gap: 2 }}>
                <span><span className={`badge ${TONE[f.tone]}`}>{f.area}</span> <b>{f.title}</b></span>
                <span className="small">{f.text}</span>
              </li>
            ))}
          </ul>
        )}

        <div>
          <div style={{ display: 'flex', justifyContent: 'space-between', alignItems: 'center', gap: 8 }}>
            <span className="stat-label">Competitors</span>
            {s.can_edit && <button type="button" className="btn ghost small" onClick={() => setComp({ ...blankC })}>Add competitor</button>}
          </div>
          {s.competitors.length === 0 ? <p className="muted small">None yet.</p> : (
            <div className="table-wrap"><table>
              <thead><tr><th>Name</th><th>Offer</th><th className="num">Their price</th><th className="num">Your price</th><th className="num">Threat</th><th>Source</th></tr></thead>
              <tbody>{s.competitors.map((c) => (
                <tr key={c.id} onClick={s.can_edit ? () => editC(c) : undefined} style={s.can_edit ? { cursor: 'pointer' } : undefined}>
                  <td>{c.name}</td><td>{c.product || '—'}</td>
                  <td className="num">{c.their_price !== null ? money(c.their_price, base) : '—'}</td>
                  <td className="num">{c.our_price !== null ? money(c.our_price, base) : '—'}</td>
                  <td className="num">{c.threat} / 5</td><td className="muted small">{c.source || '—'}</td>
                </tr>))}
              </tbody>
            </table></div>
          )}
        </div>

        <div>
          <div style={{ display: 'flex', justifyContent: 'space-between', alignItems: 'center', gap: 8 }}>
            <span className="stat-label">Market facts</span>
            {s.can_edit && <button type="button" className="btn ghost small" onClick={() => setFact({ ...blankF })}>Add fact</button>}
          </div>
          {s.facts.length === 0 ? <p className="muted small">None yet. Your sales over the last 12 months: {money(s.sales_12m, base)}.</p> : (
            <ul className="stack" style={{ gap: 6, paddingLeft: 0, listStyle: 'none' }}>
              {s.facts.map((f) => (
                <li key={f.id} className="small">
                  <b>{f.label}</b>{f.value !== null ? `: ${f.kind === 'market_growth_pct' ? `${f.value}%` : f.kind === 'market_size' ? money(f.value, base) : f.value.toLocaleString()}` : ''}
                  <span className="muted"> · {KIND[f.kind]}{f.source ? ` · ${f.source}` : ''} · {f.as_of}</span>
                  {s.can_edit && <> <button type="button" className="btn ghost small" onClick={() => editF(f)}>Edit</button></>}
                </li>
              ))}
            </ul>
          )}
        </div>
        <p className="muted small">Get-ly does not look anything up. Everything here comes from what you enter and from your own books, so check sources and dates.</p>
      </div>

      <Drawer open={!!comp} title={comp?.id ? 'Edit competitor' : 'Add competitor'} onClose={() => setComp(null)}
        footer={comp && (
          <div className="form-actions" style={{ marginTop: 0 }}>
            <button type="button" className="btn" disabled={!comp.name.trim() || busy.busy} onClick={saveComp}>{busy.busy ? 'Saving…' : 'Save'}</button>
            {comp.id && <button type="button" className="btn ghost" disabled={busy.busy} onClick={() => delComp(comp.id)}>Remove</button>}
          </div>
        )}>
        {comp && (
          <div className="stack">
            <div className="form-grid">
              <label>Name<input value={comp.name} maxLength={200} onChange={(e) => setC('name', e.target.value)} /></label>
              <label>Website<input value={comp.website} maxLength={300} onChange={(e) => setC('website', e.target.value)} /></label>
              <label>Offer compared<input value={comp.product} maxLength={200} placeholder="Same name for every competitor" onChange={(e) => setC('product', e.target.value)} /></label>
              <label>Threat (1 low, 5 high)
                <select value={comp.threat} onChange={(e) => setC('threat', e.target.value)}>{[1, 2, 3, 4, 5].map((n) => <option key={n} value={n}>{n}</option>)}</select>
              </label>
              <label>Their price ({base})<input type="number" min={0} step="0.01" value={comp.their_price} onChange={(e) => setC('their_price', e.target.value)} /></label>
              <label>Your price ({base})<input type="number" min={0} step="0.01" value={comp.our_price} onChange={(e) => setC('our_price', e.target.value)} /></label>
            </div>
            <label>Where they are strong<textarea value={comp.strengths} maxLength={1000} onChange={(e) => setC('strengths', e.target.value)} /></label>
            <label>Where they are weak<textarea value={comp.weaknesses} maxLength={1000} onChange={(e) => setC('weaknesses', e.target.value)} /></label>
            <label>Source of the price<input value={comp.source} maxLength={300} placeholder="Their website, a quote, a customer" onChange={(e) => setC('source', e.target.value)} /></label>
          </div>
        )}
      </Drawer>

      <Drawer open={!!fact} title={fact?.id ? 'Edit market fact' : 'Add market fact'} onClose={() => setFact(null)}
        footer={fact && (
          <div className="form-actions" style={{ marginTop: 0 }}>
            <button type="button" className="btn" disabled={!fact.label.trim() || (fact.kind !== 'note' && fact.value === '') || busy.busy} onClick={saveFact}>{busy.busy ? 'Saving…' : 'Save'}</button>
            {fact.id && <button type="button" className="btn ghost" disabled={busy.busy} onClick={() => delFact(fact.id)}>Remove</button>}
          </div>
        )}>
        {fact && (
          <div className="form-grid">
            <label>Kind
              <select value={fact.kind} onChange={(e) => setF('kind', e.target.value)}>
                {(Object.keys(KIND) as Fact['kind'][]).map((k) => <option key={k} value={k}>{KIND[k]}</option>)}
              </select>
            </label>
            <label>Describe it<input value={fact.label} maxLength={200} placeholder="Dubai catering market" onChange={(e) => setF('label', e.target.value)} /></label>
            {fact.kind !== 'note' && <label>{fact.kind === 'market_size' ? `Value (${base})` : fact.kind === 'market_growth_pct' ? 'Percent a year' : 'Number'}
              <input type="number" step="any" value={fact.value} onChange={(e) => setF('value', e.target.value)} /></label>}
            <label>Source<input value={fact.source} maxLength={300} placeholder="Trade body report 2025" onChange={(e) => setF('source', e.target.value)} /></label>
            <label>As of<input type="date" value={fact.as_of} onChange={(e) => setF('as_of', e.target.value)} /></label>
          </div>
        )}
      </Drawer>
    </Card>
  );
}
