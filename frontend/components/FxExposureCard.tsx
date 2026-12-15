import NewTag from '@/components/NewTag';
import { useEffect, useState } from 'react';
import { rpc } from '@/lib/db';
import { compactMoney } from '@/lib/format';

// FX exposure (migration 6590): open receivables, payables and foreign bank balances per currency, and the gain or loss
// if each rate moves. Owners, admins and accountants only; for anyone else, or before 6590 is applied, nothing is drawn.

type Row = {
  currency: string; receivables: number; payables: number; bank: number; net: number; direction: 'long' | 'short' | 'flat';
  rate: number; rate_date: string; rate_age_days: number; net_home: number; if_down: number; if_up: number; worst: number;
};
type Exposure = {
  home_currency: string; shock_pct: number; currencies: Row[]; worst_case: number; material: boolean; stale_rates: number;
  no_rate: { currency: string; receivables: number; payables: number; bank: number }[]; sentence: string;
};

const SHOCKS = [5, 10];
const STALE_DAYS = 7;

export default function FxExposureCard({ tenant }: { tenant: string }) {
  const [shock, setShock] = useState(5);
  const [x, setX] = useState<Exposure | null>(null);

  useEffect(() => {
    let live = true;
    setX(null);
    rpc<Exposure>('analytics', 'fx_exposure', { p_shock_pct: shock }).then((d) => live && setX(d)).catch(() => live && setX(null));
    return () => { live = false; };
  }, [tenant, shock]);

  if (!x || (!x.currencies.length && !x.no_rate.length)) return null;
  const m = (v: number, cur = x.home_currency) => compactMoney(Number(v) || 0, cur);
  const signed = (v: number) => `${v > 0 ? '+' : ''}${m(v)}`;

  return (
    <section className="card stack" id="fx-exposure" aria-label="FX exposure">
      <h2><NewTag />FX exposure</h2>
      <p style={{ margin: 0, color: x.material ? 'var(--danger, #b42318)' : undefined }}>{x.sentence}</p>
      <div role="group" aria-label="Size of the rate move">
        {SHOCKS.map((s) => (
          <button key={s} type="button" className={s === shock ? 'primary' : ''} aria-pressed={s === shock} onClick={() => setShock(s)}>{s}% move</button>
        ))}
      </div>
      {!!x.currencies.length && (
        <div className="table-wrap">
          <table>
            <thead>
              <tr>
                <th>Currency</th><th className="num">Owed to you</th><th className="num">You owe</th><th className="num">In bank</th>
                <th className="num">Net position</th><th className="num">Worth in {x.home_currency}</th>
                <th className="num">If it falls {x.shock_pct}%</th><th className="num">If it rises {x.shock_pct}%</th>
              </tr>
            </thead>
            <tbody>
              {x.currencies.map((r) => (
                <tr key={r.currency}>
                  <td>{r.currency}{r.rate_age_days > STALE_DAYS ? <span className="muted"> (rate {r.rate_age_days} days old)</span> : null}</td>
                  <td className="num">{m(r.receivables, r.currency)}</td>
                  <td className="num">{m(r.payables, r.currency)}</td>
                  <td className="num">{m(r.bank, r.currency)}</td>
                  <td className="num">{m(r.net, r.currency)} {r.direction}</td>
                  <td className="num">{m(r.net_home)}</td>
                  <td className="num" style={{ color: r.if_down < 0 ? 'var(--danger, #b42318)' : undefined }}>{signed(r.if_down)}</td>
                  <td className="num" style={{ color: r.if_up < 0 ? 'var(--danger, #b42318)' : undefined }}>{signed(r.if_up)}</td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      )}
      {x.stale_rates > 0 && (
        <p className="muted" style={{ margin: 0 }}>Some rates are more than {STALE_DAYS} days old. Add a fresh rate below to get a current picture.</p>
      )}
      {!!x.no_rate.length && (
        <p className="muted" style={{ margin: 0 }}>
          No exchange rate yet for {x.no_rate.map((n) => n.currency).join(', ')}, so {x.no_rate.length === 1 ? 'it is' : 'they are'} left out. Add {x.no_rate.length === 1 ? 'a rate' : 'rates'} below.
        </p>
      )}
    </section>
  );
}
