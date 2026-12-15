import NewTag from '@/components/NewTag';
import { useCallback, useEffect, useState } from 'react';
import { Card } from '@/components/PlanningKit';
import { toast } from '@/components/Toast';
import { formatDate } from '@/lib/api';
import { rpc } from '@/lib/db';
import { money } from '@/lib/planning';

// Rent & lease renewal clock (migration 6330): the leases the company pays (premises, vehicles, equipment) with end dates,
// notice deadlines, rent rises against last year and the monthly total. Reads the IFRS 16 lease register.
// Owners, admins and accountants only; for anyone else, or before 6330 is applied, nothing is drawn.

type State = 'holding_over' | 'notice_missed' | 'notice_soon' | 'ending' | 'rose' | 'later';
type Row = {
  lease_id: string; name: string; lessor: string | null; kind: 'premises' | 'vehicle' | 'equipment' | 'other'; currency: string;
  payment: number; last_year_payment: number; rise_amount: number | null; rise_pct: number | null; last_rise_on: string | null;
  end_date: string; notice_days: number | null; notice_on: string | null; auto_renew: boolean; renewal_months: number;
  has_terms: boolean; state: State; key_on: string; days_left: number; committed: number | null; action: string;
};
type View = {
  currency: string; tracked: number; due: number; monthly_total: number; yearly_total: number; monthly_last_year: number;
  rise_monthly: number; rise_yearly: number; rise_count: number; rise_pct: number | null; missing_terms: number; sentence: string;
  by_state: Record<Exclude<State, 'later'>, number>; by_kind: { kind: string; count: number; monthly: number }[]; leases: Row[];
};

const STATE: Record<Exclude<State, 'later'>, { label: string; color: string }> = {
  holding_over: { label: 'Past end date', color: 'var(--bad)' },
  notice_missed: { label: 'Locked in', color: 'var(--bad)' },
  notice_soon: { label: 'Tell landlord', color: 'var(--warn)' },
  ending: { label: 'Ending', color: 'var(--warn)' },
  rose: { label: 'Rent rose', color: 'var(--warn)' }
};
const WHEN: Record<State, string> = {
  holding_over: 'Ended', notice_missed: 'Renews', notice_soon: 'Notice by', ending: 'Ends', rose: 'Rose', later: 'Next date'
};
const SHOWN = 8;

export default function LeaseClock({ tenant }: { tenant: string }) {
  const [v, setV] = useState<View | null>(null);
  const [all, setAll] = useState(false);
  const [edit, setEdit] = useState<string | null>(null);
  const [days, setDays] = useState('');
  const [auto, setAuto] = useState(false);
  const [months, setMonths] = useState('12');
  const [busy, setBusy] = useState(false);

  const load = useCallback(() => {
    let live = true;
    setV(null);
    rpc<View>('analytics', 'lease_clock', { p_limit: 100 }).then((d) => live && setV(d)).catch(() => live && setV(null));
    return () => { live = false; };
  }, []);
  useEffect(load, [load, tenant]);
  if (!v || v.tracked === 0) return null;

  const rows = v.leases;
  const attention = rows.filter((r) => r.state !== 'later');
  const list = all ? rows : (attention.length ? attention : rows).slice(0, SHOWN);

  const save = async (r: Row, clear: boolean) => {
    setBusy(true);
    try {
      setV(await rpc<View>('analytics', 'lease_terms_save', {
        p_lease: r.lease_id, p_notice_days: clear ? null : Number(days), p_auto_renew: auto, p_renewal_months: Number(months) || 12
      }));
      toast.success(clear ? 'Notice terms removed' : 'Notice terms saved');
      setEdit(null);
    } catch (err: any) { toast.error('That didn’t work', { detail: err.message }); }
    finally { setBusy(false); }
  };
  const open = (r: Row) => {
    setEdit(r.lease_id); setDays(r.notice_days != null ? String(r.notice_days) : ''); setAuto(r.auto_renew); setMonths(String(r.renewal_months || 12));
  };

  return (
    <div id="leaseclock">
      <Card title={<><NewTag />Rent and lease clock</>} aside={<span className="muted small">
        {v.due > 0 ? `${v.due} ${v.due === 1 ? 'lease needs' : 'leases need'} a decision` : 'Nothing due now'}
      </span>}>
        <p style={{ marginTop: 0 }}>{v.sentence}</p>
        <p className="muted small" style={{ margin: '0 0 6px' }}>
          {v.by_kind.map((k) => `${k.kind} ${money(k.monthly, v.currency)} a month (${k.count})`).join(' · ')}
          {v.rise_count > 0 && <> · {v.rise_count} {v.rise_count === 1 ? 'lease' : 'leases'} up {money(v.rise_monthly, v.currency)} a month on last year{v.rise_pct ? ` (${v.rise_pct}%)` : ''}</>}
        </p>
        {v.missing_terms > 0 && (
          <p className="muted small" style={{ margin: '0 0 6px' }}>
            {v.missing_terms} {v.missing_terms === 1 ? 'lease ends' : 'leases end'} within a year with no notice period recorded. Add it so the deadline shows.
          </p>
        )}
        <div className="table-wrap"><table>
          <thead><tr><th>Lease</th><th>Status</th><th>When</th><th>A month</th><th>What to do</th><th /></tr></thead>
          <tbody>{list.map((r) => (
            <tr key={r.lease_id}>
              <td><b>{r.name}</b><div className="small muted">{r.lessor || 'No lessor'} · {r.kind}</div></td>
              <td className="small"><b style={{ color: r.state === 'later' ? undefined : STATE[r.state].color }}>{r.state === 'later' ? 'On track' : STATE[r.state].label}</b>
                {r.auto_renew && <div className="muted">renews for {r.renewal_months} months</div>}</td>
              <td className="small">{WHEN[r.state]} {formatDate(r.key_on)}
                <div className="muted">ends {formatDate(r.end_date)}{r.notice_days != null ? ` · ${r.notice_days} days notice` : ''}</div></td>
              <td><b>{money(r.payment, r.currency)}</b>
                {r.rise_amount ? <div className="small muted">+{r.rise_pct}% on last year</div> : null}</td>
              <td className="small">{r.action}</td>
              <td>
                {edit === r.lease_id ? (
                  <span style={{ display: 'flex', gap: 6, flexWrap: 'wrap', alignItems: 'center' }}>
                    <input aria-label="Notice period in days" type="number" min="0" max="730" step="1" style={{ width: 80 }}
                      placeholder="Notice days" value={days} onChange={(e) => setDays(e.target.value)} />
                    <label className="small"><input type="checkbox" checked={auto} onChange={(e) => setAuto(e.target.checked)} /> Renews by itself</label>
                    {auto && <input aria-label="Months it renews for" type="number" min="1" max="120" step="1" style={{ width: 70 }}
                      value={months} onChange={(e) => setMonths(e.target.value)} />}
                    <button type="button" className="button small" disabled={busy || days === ''} onClick={() => save(r, false)}>Save</button>
                    {r.has_terms ? <button type="button" className="button small ghost" disabled={busy} onClick={() => save(r, true)}>Remove</button> : null}
                    <button type="button" className="button small ghost" disabled={busy} onClick={() => setEdit(null)}>Cancel</button>
                  </span>
                ) : (
                  <button type="button" className="button small ghost" onClick={() => open(r)}>{r.has_terms ? 'Edit notice' : 'Add notice'}</button>
                )}
              </td>
            </tr>
          ))}</tbody>
        </table></div>
        {rows.length > list.length || all ? (
          <button type="button" className="ghost small" onClick={() => setAll(!all)}>
            {all ? 'Show fewer' : `Show all ${rows.length}`}
          </button>
        ) : null}
      </Card>
    </div>
  );
}
