import NewTag from '@/components/NewTag';
import Link from 'next/link';
import { useCallback, useEffect, useState } from 'react';
import { Card } from '@/components/PlanningKit';
import { toast } from '@/components/Toast';
import { formatDate } from '@/lib/api';
import { rpc } from '@/lib/db';
import { money } from '@/lib/planning';

// Contract renewal radar (5840): customer and supplier contracts that are about to renew, lapse or put their price up,
// with the money each one involves. Owners, admins and accountants (same as the CEO view).
// Hides itself until 5840 is applied, or when nothing needs a decision.

type State = 'notice_missed' | 'notice_soon' | 'ending' | 'rise_soon' | 'later';
type Row = {
  contract_id: string; number: number; title: string; counterparty: string; direction: 'income' | 'cost' | 'other'; currency: string;
  annual_value: number; end_date: string; notice_on: string | null; auto_renew: boolean; renewal_months: number; state: State;
  key_on: string; days_left: number; committed: number | null; escalation_pct: number | null; next_rise_on: string | null;
  rise_amount: number | null; action: string; href: string;
};
type Money = { currency: string; income_in_play: number; cost_in_play: number; locked_in_cost: number; rise_cost: number; rise_income: number };
type View = { total: number; tracked: number; by_state: Record<Exclude<State, 'later'>, number>; money: Money[]; contracts: Row[] };

const STATE: Record<Exclude<State, 'later'>, { label: string; color: string }> = {
  notice_missed: { label: 'Locked in', color: 'var(--bad)' },
  notice_soon: { label: 'Decide soon', color: 'var(--warn)' },
  ending: { label: 'Ending', color: 'var(--warn)' },
  rise_soon: { label: 'Price rise', color: 'var(--warn)' }
};
const WHEN: Record<State, string> = {
  notice_missed: 'Renews', notice_soon: 'Notice by', ending: 'Ends', rise_soon: 'Price rise', later: ''
};
const SHOWN = 8;

export default function ContractRadar() {
  const [v, setV] = useState<View | null>(null);
  const [all, setAll] = useState(false);
  const [edit, setEdit] = useState<string | null>(null);
  const [pct, setPct] = useState('');
  const [on, setOn] = useState('');
  const [busy, setBusy] = useState(false);

  const load = useCallback(() => {
    rpc<View>('analytics', 'contract_radar', { p_limit: 100 }).then(setV).catch(() => setV(null));
  }, []);
  useEffect(load, [load]);
  if (!v || v.total === 0) return null;

  const rows = v.contracts.filter((c) => c.state !== 'later');
  const shown = all ? rows : rows.slice(0, SHOWN);

  const save = async (c: Row, clear: boolean) => {
    setBusy(true);
    try {
      setV(await rpc<View>('analytics', 'contract_price_save',
        { p_contract: c.contract_id, p_pct: clear ? 0 : Number(pct), p_on: clear || !on ? null : on }));
      toast.success(clear ? 'Price rise removed' : 'Price rise saved');
      setEdit(null);
    } catch (err: any) { toast.error('That didn’t work', { detail: err.message }); }
    finally { setBusy(false); }
  };
  const open = (c: Row) => { setEdit(c.contract_id); setPct(c.escalation_pct ? String(c.escalation_pct) : ''); setOn(c.next_rise_on || ''); };

  return (
    <div id="contracts">
      <Card title={<><NewTag />Contract renewals</>} aside={<span className="muted small">
        {v.total} {v.total === 1 ? 'contract needs' : 'contracts need'} a decision
      </span>}>
        <p className="muted" style={{ marginTop: 0 }}>
          Contracts about to renew, end or put their price up. “A year” is the contract value spread over a year.
          {' '}{v.by_state.notice_missed} locked in (notice date missed), {v.by_state.notice_soon} to decide soon, {v.by_state.ending} ending, {v.by_state.rise_soon} price rises.
        </p>
        {v.money.map((m) => (
          <p key={m.currency} className="small" style={{ margin: '0 0 6px' }}>
            <b>{m.currency}:</b>
            {m.income_in_play > 0 && <> {money(m.income_in_play, m.currency)} a year of customer income in play.</>}
            {m.cost_in_play > 0 && <> {money(m.cost_in_play, m.currency)} a year of supplier cost in play.</>}
            {m.locked_in_cost > 0 && <> {money(m.locked_in_cost, m.currency)} already locked in.</>}
            {m.rise_cost > 0 && <> Price rises add {money(m.rise_cost, m.currency)} a year to costs within 90 days.</>}
            {m.rise_income > 0 && <> Price rises add {money(m.rise_income, m.currency)} a year to income within 90 days.</>}
          </p>
        ))}
        <div className="table-wrap"><table>
          <thead><tr><th>Contract</th><th>Status</th><th>When</th><th>A year</th><th>What to do</th><th /></tr></thead>
          <tbody>{shown.map((c) => (
            <tr key={c.contract_id}>
              <td><Link href={c.href}><b>{c.title}</b></Link>
                <div className="small muted">{c.counterparty} · {c.direction === 'income' ? 'customer' : c.direction === 'cost' ? 'supplier' : 'other'}</div></td>
              <td className="small"><b style={{ color: c.state === 'later' ? undefined : STATE[c.state].color }}>{c.state === 'later' ? '' : STATE[c.state].label}</b>
                {c.auto_renew && <div className="muted">renews for {c.renewal_months} months</div>}</td>
              <td className="small">{WHEN[c.state]} {formatDate(c.key_on)}
                <div className="muted">{c.days_left <= 0 ? 'today' : `in ${c.days_left} days`}</div></td>
              <td><b>{money(c.annual_value, c.currency)}</b>
                {c.escalation_pct ? <div className="small muted">+{c.escalation_pct}%{c.next_rise_on ? ` on ${formatDate(c.next_rise_on)}` : ''}</div> : null}</td>
              <td className="small">{c.action}</td>
              <td>
                {edit === c.contract_id ? (
                  <span style={{ display: 'flex', gap: 6, flexWrap: 'wrap', alignItems: 'center' }}>
                    <input aria-label="Yearly price rise in percent" type="number" min="0.1" max="100" step="0.1" style={{ width: 70 }}
                      placeholder="% a year" value={pct} onChange={(e) => setPct(e.target.value)} />
                    <input aria-label="Date of the next price rise (optional)" type="date" value={on} onChange={(e) => setOn(e.target.value)} />
                    <button type="button" className="button small" disabled={busy || !Number(pct)} onClick={() => save(c, false)}>Save</button>
                    {c.escalation_pct ? <button type="button" className="button small ghost" disabled={busy} onClick={() => save(c, true)}>Remove</button> : null}
                    <button type="button" className="button small ghost" disabled={busy} onClick={() => setEdit(null)}>Cancel</button>
                  </span>
                ) : (
                  <button type="button" className="button small ghost" onClick={() => open(c)}>{c.escalation_pct ? 'Edit price rise' : 'Add price rise'}</button>
                )}
              </td>
            </tr>
          ))}</tbody>
        </table></div>
        {rows.length > SHOWN && (
          <button type="button" className="ghost small" onClick={() => setAll(!all)}>
            {all ? 'Show fewer' : `Show all ${rows.length}`}
          </button>
        )}
      </Card>
    </div>
  );
}
