import { useState } from 'react';
import AppShell from '@/components/AppShell';
import { Card, FinancePage, Meter, Signed, Stat, Tabs } from '@/components/FinanceKit';
import { CASH, DEBT, FORECAST, FX, OPENING_CASH, big, pct, signedBig } from '@/lib/finance';
import s from '@/styles/finance.module.css';

export default function Treasury() {
  return <AppShell><TreasuryApp /></AppShell>;
}

type View = 'overview' | 'liquidity' | 'debt' | 'fx';

const native = (value: number, currency: string) =>
  new Intl.NumberFormat('en-US', { style: 'currency', currency, notation: 'compact', maximumFractionDigits: 1 }).format(value);

function TreasuryApp() {
  const [view, setView] = useState<View>('overview');

  const cash = CASH.map((c) => ({ ...c, usd: c.balance * c.usdRate }));
  const totalCash = cash.reduce((sum, c) => sum + c.usd, 0);
  const totalDebt = DEBT.reduce((sum, d) => sum + d.amount, 0);
  const avgRate = DEBT.reduce((sum, d) => sum + d.rate * d.amount, 0) / totalDebt;
  const blendedYield = cash.reduce((sum, c) => sum + c.yield * c.usd, 0) / totalCash;

  let running = OPENING_CASH;
  const forecast = FORECAST.map((f) => {
    const net = f.inflows - f.outflows;
    running += net;
    return { ...f, net, close: running };
  });
  const peakFlow = Math.max(...forecast.flatMap((f) => [f.inflows, f.outflows]));
  const fxExposure = FX.reduce((sum, f) => sum + Math.abs(f.position * f.rate), 0);
  const fxPnl = FX.reduce((sum, f) => sum + f.pnl, 0);

  return (
    <FinancePage title="Treasury" line="Cash across currencies, the week's liquidity, debt and FX hedges.">
      <div className="stats">
        <Stat label="Total cash" value={big(totalCash, 1)} note={`${CASH.length} currencies · ${pct(blendedYield)} blended yield`} />
        <Stat label="Total debt" value={big(totalDebt)} note={`${pct(avgRate)} average rate`} />
        <Stat label="Friday closing cash" value={big(forecast[forecast.length - 1].close, 1)} note="Five-day forecast" />
        <Stat label="FX exposure" value={big(fxExposure, 1)} note={<Signed value={fxPnl}>{signedBig(fxPnl, 0)} P&L</Signed>} />
      </div>

      <Tabs<View> value={view} onChange={setView} options={[{ id: 'overview', label: 'Overview' }, { id: 'liquidity', label: 'Liquidity' }, { id: 'debt', label: 'Debt' }, { id: 'fx', label: 'FX' }]} />

      {(view === 'overview') && (
        <div className={s.grid2}>
          <Card title="Cash by currency" aside="In USD">
            <div className={s.rows}>
              {cash.map((c) => <Meter key={c.currency} label={`${c.currency} · ${native(c.balance, c.currency)} at ${pct(c.yield)}`} value={big(c.usd, 1)} pct={(c.usd / totalCash) * 100} />)}
            </div>
          </Card>
          <Card title="Debt maturity" aside={big(totalDebt)}>
            <div className={s.rows}>
              {DEBT.map((d) => <Meter key={d.instrument} label={`${d.instrument} · due ${d.maturity}`} value={`${big(d.amount)} at ${pct(d.rate)}`} pct={(d.amount / totalDebt) * 100} />)}
            </div>
          </Card>
        </div>
      )}

      {(view === 'overview' || view === 'liquidity') && (
        <Card title="Five-day liquidity" aside="Money in and out each day">
          <div className={s.bars}>
            {forecast.map((f) => (
              <div key={f.day} className={s.barCol}>
                <span className={`${s.barValue} ${s[f.net >= 0 ? 'up' : 'down']}`}>{signedBig(f.net, 0)}</span>
                <div className={s.barPair}>
                  <div className={`${s.bar} ${s.good}`} style={{ height: `${(f.inflows / peakFlow) * 85}%` }} title={`In ${big(f.inflows)}`} />
                  <div className={`${s.bar} ${s.danger}`} style={{ height: `${(f.outflows / peakFlow) * 85}%` }} title={`Out ${big(f.outflows)}`} />
                </div>
                <span className={s.barLabel}>{f.day}</span>
              </div>
            ))}
          </div>
          {view === 'liquidity' && (
            <div className="table-wrap" style={{ marginTop: 16 }}>
              <table>
                <thead><tr><th>Day</th><th className="num">In</th><th className="num">Out</th><th className="num">Net</th><th className="num">Closing cash</th></tr></thead>
                <tbody>
                  {forecast.map((f) => (
                    <tr key={f.day}><td>{f.day}</td><td className="num">{big(f.inflows)}</td><td className="num">{big(f.outflows)}</td><td className="num"><Signed value={f.net}>{signedBig(f.net)}</Signed></td><td className="num">{big(f.close, 1)}</td></tr>
                  ))}
                </tbody>
              </table>
            </div>
          )}
        </Card>
      )}

      {view === 'debt' && (
        <div className="card table-wrap">
          <table>
            <thead><tr><th>Instrument</th><th className="num">Outstanding</th><th>Matures</th><th className="num">Rate</th><th className="num">Annual interest</th><th>Status</th></tr></thead>
            <tbody>
              {DEBT.map((d) => (
                <tr key={d.instrument}><td>{d.instrument}</td><td className="num">{big(d.amount)}</td><td>{d.maturity}</td><td className="num">{pct(d.rate)}</td><td className="num">{big(d.amount * d.rate / 100, 1)}</td><td><span className="badge active">Active</span></td></tr>
              ))}
            </tbody>
          </table>
        </div>
      )}

      {view === 'fx' && (
        <div className="card table-wrap">
          <table>
            <thead><tr><th>Pair</th><th className="num">Position</th><th className="num">Rate</th><th className="num">USD exposure</th><th className="num">Hedged</th><th className="num">P&L</th></tr></thead>
            <tbody>
              {FX.map((f) => (
                <tr key={f.pair}>
                  <td><strong>{f.pair}</strong></td>
                  <td className="num">{native(f.position, f.pair.slice(0, 3))}</td>
                  <td className="num">{f.rate}</td>
                  <td className="num">{big(f.position * f.rate, 1)}</td>
                  <td className="num">{f.hedged}%</td>
                  <td className="num"><Signed value={f.pnl}>{signedBig(f.pnl, 0)}</Signed></td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      )}
    </FinancePage>
  );
}
