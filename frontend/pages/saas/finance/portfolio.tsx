import { useState } from 'react';
import AppShell from '@/components/AppShell';
import { Card, FinancePage, Meter, Signed, Stat, Tabs } from '@/components/FinanceKit';
import { ALLOCATIONS, HOLDINGS, PERFORMANCE, PORTFOLIO, SECTORS, big, pct, signedBig, usd } from '@/lib/finance';
import s from '@/styles/finance.module.css';

export default function Portfolio() {
  return <AppShell><PortfolioApp /></AppShell>;
}

type View = 'overview' | 'holdings' | 'performance';

function PortfolioApp() {
  const [view, setView] = useState<View>('overview');
  const p = PORTFOLIO;
  const top = Math.max(...PERFORMANCE.flatMap((r) => [r.portfolio, r.benchmark]));

  return (
    <FinancePage title="Portfolio" line="Allocation against target, top holdings and performance against the benchmark.">
      <div className="stats">
        <Stat label="Portfolio value" value={big(p.value)} note={<Signed value={p.dayChange}>{signedBig(p.dayChange, 0)} today</Signed>} />
        <Stat label="Return this year" value={pct(p.portfolioReturn, 1, true)} valueTone={p.portfolioReturn} note={`${p.benchmark} ${pct(p.benchmarkReturn, 1, true)}`} />
        <Stat label="Sharpe ratio" value={p.sharpe.toFixed(2)} note={`Alpha ${pct(p.alpha, 1, true)}, beta ${p.beta.toFixed(2)}`} />
        <Stat label="Volatility" value={pct(p.volatility, 1)} note={`Worst drawdown ${pct(p.maxDrawdown, 1)}`} />
      </div>

      <Tabs<View> value={view} onChange={setView} options={[{ id: 'overview', label: 'Overview' }, { id: 'holdings', label: 'Holdings' }, { id: 'performance', label: 'Performance' }]} />

      {view === 'overview' && (
        <div className={s.grid2}>
          <Card title="Asset allocation" aside="Tick shows target">
            <div className={s.rows}>
              {ALLOCATIONS.map((a) => (
                <Meter key={a.name} label={`${a.name} · ${big(a.value, 1)}`} value={`${a.pct.toFixed(1)}% / ${a.target}%`} pct={a.pct} target={a.target} />
              ))}
            </div>
          </Card>
          <Card title="Sectors against target">
            <div className={s.rows}>
              {SECTORS.map((sec) => {
                const drift = sec.pct - sec.target;
                return (
                  <Meter key={sec.sector} label={sec.sector} value={<>{sec.pct.toFixed(1)}% <span className="muted">{drift === 0 ? 'on target' : `${drift > 0 ? '+' : ''}${drift.toFixed(1)} vs ${sec.target}%`}</span></>} pct={sec.pct * 2} target={sec.target * 2} level={Math.abs(drift) > 3 ? 'warn' : undefined} />
                );
              })}
            </div>
          </Card>
        </div>
      )}

      {(view === 'overview' || view === 'holdings') && (
        <div className="card table-wrap">
          <table>
            <thead>
              <tr><th>Holding</th><th>Sector</th><th className="num">Weight</th><th className="num">Price</th><th className="num">Value</th><th className="num">Today</th></tr>
            </thead>
            <tbody>
              {HOLDINGS.map((h) => (
                <tr key={h.symbol}>
                  <td><strong>{h.symbol}</strong> <span className="muted small">{h.name}</span></td>
                  <td>{h.sector}</td>
                  <td className="num">{h.weight.toFixed(1)}%</td>
                  <td className="num">{usd(h.price, 2)}</td>
                  <td className="num">{big((h.weight / 100) * p.value)}</td>
                  <td className="num"><Signed value={h.change}>{pct(h.change, 1, true)}</Signed></td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      )}

      {view === 'performance' && (
        <Card title="Return by period" aside={`Portfolio against ${p.benchmark}`}>
          <div className={s.bars} style={{ height: 260 }}>
            {PERFORMANCE.map((r) => (
              <div key={r.period} className={s.barCol}>
                <span className={s.barValue}>{pct(r.portfolio - r.benchmark, 1, true)}</span>
                <div className={s.barPair}>
                  <div className={s.bar} style={{ height: `${(r.portfolio / top) * 85}%` }} title={`Portfolio ${r.portfolio}%`} />
                  <div className={`${s.bar} ${s.s2}`} style={{ height: `${(r.benchmark / top) * 85}%` }} title={`${p.benchmark} ${r.benchmark}%`} />
                </div>
                <span className={s.barLabel}>{r.period}</span>
              </div>
            ))}
          </div>
          <div className={s.legend}><span><i /> Portfolio</span><span><i className={s.s2} /> {p.benchmark}</span><span>Figure above each pair is the lead over the benchmark</span></div>
        </Card>
      )}
    </FinancePage>
  );
}
