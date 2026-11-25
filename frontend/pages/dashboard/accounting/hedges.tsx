import { FormEvent, useEffect, useState } from 'react';
import AccountingNav from '@/components/AccountingNav';
import { PageHead } from '@/components/AccountingKit';
import AppShell from '@/components/AppShell';
import ErrorNotice from '@/components/ErrorNotice';
import EmptyState from '@/components/EmptyState';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { formatDate, money, today } from '@/lib/api';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import k from '@/styles/accounting.module.css';

export default function Hedges() {
  return <AppShell><HedgesApp /></AppShell>;
}

type Event = { kind: string; date: string; instrument_fv: number | null; hedged_change: number | null; instrument_delta: number;
  hedged_delta: number; oci: number; ineffective: number; offset_ratio: number | null; ratio_before: number | null; ratio_after: number | null; note: string | null };
type Relationship = { id: string; name: string; hedge_type: string; hedged_item: string; instrument: string; treasury_hedge: string | null;
  hedge_ratio: number; risk_objective: string; designation_date: string; hedged_item_account: string | null; status: string;
  discontinued_on: string | null; discontinue_reason: string | null; instrument_fv: number; hedged_change: number; reserve: number;
  ineffective: number; last_date: string | null; events: Event[] };
type Option = { id: string; name: string };
type Data = { relationships: Relationship[]; treasury_hedges: Option[]; balance_accounts: Option[]; pl_accounts: Option[];
  totals: { derivative_assets: number; derivative_liabilities: number; reserve: number; net_gain: number } };

const TYPE: Record<string, string> = { cash_flow: 'Cash flow hedge', fair_value: 'Fair value hedge' };
const KIND: Record<string, string> = { remeasure: 'Remeasured', reclassify: 'Reserve reclassified', discontinue: 'Discontinued', rebalance: 'Rebalanced' };

type Designate = { name: string; type: string; item: string; instrument: string; treasury: string; ratio: string; objective: string; date: string; account: string };
type Action = { r: Relationship; kind: 'remeasure' | 'reclassify' | 'discontinue' | 'rebalance'; date: string; fv: string; hedged: string; ratio: string; amount: string; account: string; note: string; now: boolean };

function HedgesApp() {
  const [data, setData] = useState<Data | null>(null);
  const [form, setForm] = useState<Designate | null>(null);
  const [act, setAct] = useState<Action | null>(null);
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();

  const load = async () => {
    try {
      setData(await rpc<Data>('accounting', 'hedges_overview'));
      setError('');
    } catch (err: any) {
      setError(err.message);
    }
  };

  useEffect(() => { load(); }, []);

  const designate = (event: FormEvent) => {
    event.preventDefault();
    if (!form) return;
    return run(async () => {
      try {
        await rpc('accounting', 'designate_hedge', {
          p_name: form.name, p_hedge_type: form.type, p_hedged_item: form.item, p_instrument: form.instrument,
          p_treasury_hedge: form.treasury || null, p_hedge_ratio: Number(form.ratio), p_risk_objective: form.objective,
          p_designation_date: form.date, p_hedged_item_account: form.type === 'fair_value' ? form.account : null
        });
        toast.success('Hedge relationship designated', { detail: 'Documentation saved, nothing posted yet' });
        setForm(null);
        await load();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };

  const save = (event: FormEvent) => {
    event.preventDefault();
    if (!act) return;
    return run(async () => {
      try {
        if (act.kind === 'remeasure') {
          const res = await rpc<{ oci: number; ineffective: number }>('accounting', 'remeasure_hedge', {
            p_relationship: act.r.id, p_date: act.date, p_instrument_fv: Number(act.fv), p_hedged_change: Number(act.hedged), p_note: act.note
          });
          toast.success('Remeasured', { detail: act.r.hedge_type === 'cash_flow'
            ? `OCI ${money(res.oci)}, ineffective ${money(res.ineffective)}` : `Net to profit or loss ${money(res.ineffective)}` });
        } else if (act.kind === 'rebalance') {
          const res = await rpc<{ remeasurement: { oci: number; ineffective: number } | null }>('accounting', 'rebalance_hedge', {
            p_relationship: act.r.id, p_date: act.date, p_new_ratio: Number(act.ratio), p_instrument_fv: Number(act.fv),
            p_hedged_change: Number(act.hedged), p_note: act.note
          });
          toast.success(`Hedge ratio changed to ${Number(act.ratio)}`, { detail: res.remeasurement
            ? `Remeasured first: ineffective ${money(res.remeasurement.ineffective)}` : 'No change in fair values since the last measurement' });
        } else if (act.kind === 'reclassify') {
          await rpc('accounting', 'reclassify_hedge_reserve', {
            p_relationship: act.r.id, p_amount: Number(act.amount), p_date: act.date, p_pl_account: act.account, p_note: act.note
          });
          toast.success(`Reclassified ${money(Number(act.amount))} to profit or loss`);
        } else {
          await rpc('accounting', 'discontinue_hedge', {
            p_relationship: act.r.id, p_date: act.date, p_reason: act.note, p_reclassify_now: act.now, p_pl_account: act.now ? act.account : null
          });
          toast.success('Hedge discontinued');
        }
        setAct(null);
        await load();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };

  if (!data) {
    return <div className="stack"><AccountingNav />{error ? <ErrorNotice message={error} onRetry={load} /> : <SkeletonTable rows={4} columns={5} />}</div>;
  }

  const start = (r: Relationship, kind: Action['kind']) =>
    setAct({ r, kind, date: today(), fv: kind === 'remeasure' || kind === 'rebalance' ? String(r.instrument_fv) : '', hedged: kind === 'remeasure' || kind === 'rebalance' ? String(r.hedged_change) : '', ratio: String(Number(r.hedge_ratio)),
      amount: kind === 'reclassify' ? String(Math.abs(Number(r.reserve))) : '', account: data.pl_accounts[0]?.id || '', note: '', now: false });

  const card = (r: Relationship) => (
    <div key={r.id} className="card table-wrap" aria-live="polite">
      <h2>{r.name} <span className="muted">{TYPE[r.hedge_type]}{r.status === 'discontinued' ? ` · discontinued ${formatDate(r.discontinued_on!)}` : ''}</span></h2>
      <p className="muted">
        Hedged item: {r.hedged_item}{r.hedged_item_account ? ` (${r.hedged_item_account})` : ''} · Instrument: {r.instrument}
        {r.treasury_hedge ? ` · Treasury contract: ${r.treasury_hedge}` : ''} · Ratio {Number(r.hedge_ratio)} · Designated {formatDate(r.designation_date)}
      </p>
      <p className="muted">Objective: {r.risk_objective}{r.discontinue_reason ? ` · Discontinued because: ${r.discontinue_reason}` : ''}</p>
      <p>
        Derivative at fair value <strong>{money(r.instrument_fv)}</strong>
        {r.hedge_type === 'cash_flow' && <> · reserve in OCI <strong>{money(r.reserve)}</strong></>}
        {' '}· cumulative {r.hedge_type === 'cash_flow' ? 'ineffectiveness' : 'net P&L'} <strong>{money(r.ineffective)}</strong>
      </p>
      <div className="form-actions">
        {r.status === 'active' && <button type="button" className="ghost small" onClick={() => start(r, 'remeasure')}>Remeasure</button>}
        {r.status === 'active' && <button type="button" className="ghost small" onClick={() => start(r, 'rebalance')}>Rebalance</button>}
        {r.hedge_type === 'cash_flow' && Number(r.reserve) !== 0 && <button type="button" className="ghost small" onClick={() => start(r, 'reclassify')}>Reclassify reserve</button>}
        {r.status === 'active' && <button type="button" className="ghost small" onClick={() => start(r, 'discontinue')}>Discontinue</button>}
      </div>
      {r.events.length === 0 ? <p className="muted">No measurements yet.</p> : (
        <table className={k.collapse}>
          <thead><tr><th>Date</th><th>Event</th><th className={`num ${k.lo}`}>Instrument FV</th><th className={`num ${k.lo}`}>Hedged item change</th>
            <th className="num">Offset</th><th className="num">OCI</th><th className="num">P&amp;L</th><th className={k.lo}>Note</th></tr></thead>
          <tbody>{r.events.map((e, i) => (
            <tr key={i}>
              <td>{formatDate(e.date)}</td><td>{KIND[e.kind]}</td>
              <td className={`num ${k.lo}`}>{e.instrument_fv == null ? '—' : money(e.instrument_fv)}</td>
              <td className={`num ${k.lo}`}>{e.hedged_change == null ? '—' : money(e.hedged_change)}</td>
              <td className="num">{e.offset_ratio == null ? '—' : `${(Number(e.offset_ratio) * 100).toFixed(1)}%`}</td>
              <td className="num">{Number(e.oci) ? money(e.oci) : '—'}</td>
              <td className="num">{Number(e.ineffective) ? money(e.ineffective) : '—'}</td>
              <td className={`muted ${k.lo}`}>{e.kind === 'rebalance' && `Ratio ${Number(e.ratio_before)} → ${Number(e.ratio_after)}. `}{e.note}</td>
            </tr>
          ))}</tbody>
        </table>
      )}
    </div>
  );

  const t = data.totals;
  return (
    <div className="stack">
      <AccountingNav />
      <PageHead title="Hedge accounting" line="IFRS 9: document each hedge relationship, remeasure the derivative at fair value, keep the effective part of cash flow hedges in OCI and reclassify it when the hedged transaction hits profit.">
        <button className="primary" onClick={() => setForm({ name: '', type: 'cash_flow', item: '', instrument: '', treasury: '', ratio: '1', objective: '', date: today(), account: data.balance_accounts[0]?.id || '' })}>Designate</button>
      </PageHead>

      {error && <ErrorNotice message={error} onRetry={load} />}

      {(() => {
        const active = data.relationships.filter((r) => r.status === 'active');
        const cutoff = new Date(Date.now() - 92 * 86400000).toISOString().slice(0, 10);
        const stale = active.filter((r) => !r.last_date || r.last_date < cutoff);
        const outside = active.filter((r) => { const last = [...r.events].reverse().find((e) => e.offset_ratio != null); return last && (Number(last.offset_ratio) < 0.8 || Number(last.offset_ratio) > 1.25); });
        if (!stale.length && !outside.length) return null;
        return (
          <div className={`card ${k.attention}`} role="note" aria-label="Needs attention">
            <strong>Needs attention</strong>
            <ul>
              {stale.length > 0 && <li><b>{stale.length}</b> active {stale.length === 1 ? 'hedge hasn’t' : 'hedges haven’t'} been remeasured in the last quarter: {stale.map((r) => r.name).join(', ')}.</li>}
              {outside.length > 0 && <li><b>{outside.length}</b> {outside.length === 1 ? 'hedge has' : 'hedges have'} a last offset outside 80–125%. Check effectiveness or rebalance: {outside.map((r) => r.name).join(', ')}.</li>}
            </ul>
          </div>
        );
      })()}

      <div className="card">
        <p>Derivative assets <strong>{money(t.derivative_assets)}</strong> · derivative liabilities <strong>{money(t.derivative_liabilities)}</strong> · cash flow hedge reserve <strong>{money(t.reserve)}</strong> · net gain on derivatives and ineffectiveness <strong>{money(t.net_gain)}</strong></p>
      </div>

      {form && (
        <form className="card" onSubmit={designate}>
          <h2>Designate a hedge relationship</h2>
          <div className="form-grid">
            <label>Name<input required maxLength={120} placeholder="EUR sales Q1 2027" value={form.name} onChange={(e) => setForm({ ...form, name: e.target.value })} /></label>
            <label>Hedge type
              <select value={form.type} onChange={(e) => setForm({ ...form, type: e.target.value })}>
                {Object.entries(TYPE).map(([k, v]) => <option key={k} value={k}>{v}</option>)}
              </select>
            </label>
            <label>Hedged item<input required maxLength={500} placeholder="Highly probable forecast sale of EUR 1m in March 2027" value={form.item} onChange={(e) => setForm({ ...form, item: e.target.value })} /></label>
            <label>Hedging instrument<input required maxLength={500} placeholder="FX forward: sell EUR 1m at 1.10" value={form.instrument} onChange={(e) => setForm({ ...form, instrument: e.target.value })} /></label>
            <label>Treasury contract (optional)
              <select value={form.treasury} onChange={(e) => setForm({ ...form, treasury: e.target.value })}>
                <option value="">None</option>
                {data.treasury_hedges.map((h) => <option key={h.id} value={h.id}>{h.name}</option>)}
              </select>
            </label>
            <label>Hedge ratio<input required type="number" min="0.0001" step="0.0001" value={form.ratio} onChange={(e) => setForm({ ...form, ratio: e.target.value })} /></label>
            <label>Designation date<input required type="date" max={today()} value={form.date} onChange={(e) => setForm({ ...form, date: e.target.value })} /></label>
            {form.type === 'fair_value' && (
              <label>Hedged item's account
                <select required value={form.account} onChange={(e) => setForm({ ...form, account: e.target.value })}>
                  {data.balance_accounts.map((a) => <option key={a.id} value={a.id}>{a.name}</option>)}
                </select>
              </label>
            )}
            <label>Risk management objective and strategy<input required maxLength={1000} placeholder="Fix the USD value of forecast EUR sales" value={form.objective} onChange={(e) => setForm({ ...form, objective: e.target.value })} /></label>
          </div>
          <div className="form-actions">
            <button type="button" onClick={() => setForm(null)}>Cancel</button>
            <button className="primary" disabled={busy}>Save</button>
          </div>
        </form>
      )}

      {act && (
        <form className="card" onSubmit={save}>
          <h2>{act.kind === 'remeasure' ? 'Remeasure' : act.kind === 'rebalance' ? 'Rebalance' : act.kind === 'reclassify' ? 'Reclassify reserve' : 'Discontinue'}: {act.r.name}</h2>
          <div className="form-grid">
            <label>Date<input required type="date" max={today()} value={act.date} onChange={(e) => setAct({ ...act, date: e.target.value })} /></label>
            {act.kind === 'rebalance' && <label>New hedge ratio<input required type="number" min="0.0001" step="0.0001" value={act.ratio} onChange={(e) => setAct({ ...act, ratio: e.target.value })} /></label>}
            {(act.kind === 'remeasure' || act.kind === 'rebalance') && <>
              <label>Instrument fair value now<input required type="number" step="0.01" value={act.fv} onChange={(e) => setAct({ ...act, fv: e.target.value })} /></label>
              <label>Cumulative change in hedged item since designation<input required type="number" step="0.01" value={act.hedged} onChange={(e) => setAct({ ...act, hedged: e.target.value })} /></label>
            </>}
            {act.kind === 'reclassify' && <label>Amount<input required type="number" min="0.01" step="0.01" value={act.amount} onChange={(e) => setAct({ ...act, amount: e.target.value })} /></label>}
            {act.kind === 'discontinue' && act.r.hedge_type === 'cash_flow' && Number(act.r.reserve) !== 0 && (
              <label>Is the hedged transaction still expected?
                <select value={act.now ? 'no' : 'yes'} onChange={(e) => setAct({ ...act, now: e.target.value === 'no' })}>
                  <option value="yes">Yes: keep the reserve until it affects profit</option>
                  <option value="no">No: reclassify the reserve to profit now</option>
                </select>
              </label>
            )}
            {(act.kind === 'reclassify' || act.now) && (
              <label>Profit or loss account
                <select required value={act.account} onChange={(e) => setAct({ ...act, account: e.target.value })}>
                  {data.pl_accounts.map((a) => <option key={a.id} value={a.id}>{a.name}</option>)}
                </select>
              </label>
            )}
            <label>{act.kind === 'discontinue' ? 'Reason' : 'Note'}<input required={act.kind === 'discontinue'} maxLength={500} value={act.note} onChange={(e) => setAct({ ...act, note: e.target.value })} /></label>
          </div>
          <p className="muted">
            {act.kind === 'remeasure' && (act.r.hedge_type === 'cash_flow'
              ? 'The derivative moves to its new fair value. The effective part (the lower of the cumulative instrument and hedged item changes) goes to the cash flow hedge reserve; the rest goes to profit or loss. Only the change since the last measurement is posted.'
              : 'The derivative moves to its new fair value through profit or loss, and the hedged item is adjusted for its fair value change through profit or loss. Only the change since the last measurement is posted.')}
            {act.kind === 'rebalance' && `IFRS 9 rebalancing: the relationship continues with the new ratio (now ${Number(act.r.hedge_ratio)}). The fair values at this date are remeasured first, so ineffectiveness up to now is recognised before the ratio changes. From now on, enter the hedged item change for the rebalanced quantity.`}
            {act.kind === 'reclassify' && `Reserve ${money(act.r.reserve)}. Move the part that relates to the transaction now affecting profit.`}
            {act.kind === 'discontinue' && 'Hedge accounting stops from this date. The derivative stays on the books at its last fair value.'}
          </p>
          <div className="form-actions">
            <button type="button" onClick={() => setAct(null)}>Cancel</button>
            <button className="primary" disabled={busy}>Post</button>
          </div>
        </form>
      )}

      {data.relationships.length === 0
        ? <div className="card"><EmptyState compact icon="money" title="No hedge relationships" line="Designate a hedge to document it and start fair value remeasurement." /></div>
        : data.relationships.map(card)}
    </div>
  );
}
