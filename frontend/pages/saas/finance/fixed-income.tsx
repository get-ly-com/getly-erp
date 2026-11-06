import { useState } from 'react';
import AppShell from '@/components/AppShell';
import { Card, FinancePage, Signed, Stat, Tabs } from '@/components/FinanceKit';
import { BONDS, CURVE, SPREADS, priceChange } from '@/lib/finance';
import s from '@/styles/finance.module.css';

export default function FixedIncome() {
  return <AppShell><FixedIncomeApp /></AppShell>;
}

type View = 'bonds' | 'curve' | 'spreads';

function FixedIncomeApp() {
  const [view, setView] = useState<View>('bonds');
  const [chosen, setChosen] = useState(0);
  const bond = BONDS[chosen];
  const accrued = (bond.coupon / 2) * 0.45; // 45% of the way through the coupon period
  const avgDuration = BONDS.reduce((sum, b) => sum + b.duration, 0) / BONDS.length;
  const avgYield = BONDS.reduce((sum, b) => sum + b.yld, 0) / BONDS.length;

  return (
    <FinancePage title="Fixed income" line="Bond pricing, duration and convexity, the yield curve and credit spreads.">
      <div className="stats">
        <Stat label="Bonds held" value={BONDS.length} note="Government, corporate and high yield" />
        <Stat label="Average yield" value={`${avgYield.toFixed(2)}%`} note="Yield to maturity" />
        <Stat label="Average duration" value={`${avgDuration.toFixed(1)} years`} note={`${(avgDuration).toFixed(1)}% price move per 100bp`} />
        <Stat label="10Y Treasury" value={`${CURVE[4].yld.toFixed(2)}%`} note={<Signed value={CURVE[4].change}>{CURVE[4].change > 0 ? '+' : ''}{Math.round(CURVE[4].change * 100)}bp today</Signed>} />
      </div>

      <Tabs<View> value={view} onChange={setView} options={[{ id: 'bonds', label: 'Bonds' }, { id: 'curve', label: 'Yield curve' }, { id: 'spreads', label: 'Credit spreads' }]} />

      {view === 'bonds' && (
        <>
          <div className="card table-wrap">
            <table>
              <thead><tr><th>Bond</th><th>Rating</th><th className="num">Coupon</th><th>Matures</th><th className="num">Price</th><th className="num">Yield</th><th className="num">Duration</th><th className="num">OAS</th></tr></thead>
              <tbody>
                {BONDS.map((b, i) => (
                  <tr key={b.name} className={`${s.clickRow} ${i === chosen ? s.selectedRow : ''}`} onClick={() => setChosen(i)} tabIndex={0} onKeyDown={(e) => e.key === 'Enter' && setChosen(i)}>
                    <td><strong>{b.name}</strong></td>
                    <td><span className="chip">{b.rating}</span></td>
                    <td className="num">{b.coupon.toFixed(2)}%</td>
                    <td>{b.maturity}</td>
                    <td className="num">{b.price.toFixed(2)}</td>
                    <td className="num">{b.yld.toFixed(2)}%</td>
                    <td className="num">{b.duration.toFixed(1)}</td>
                    <td className="num">{b.oas}bp</td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
          <div className={s.grid2}>
            <Card title={bond.name} aside="Click a row to switch">
              <dl className={s.kv}>
                <div><dt>Clean price</dt><dd>{bond.price.toFixed(3)}</dd></div>
                <div><dt>Accrued interest</dt><dd>{accrued.toFixed(3)}</dd></div>
                <div><dt>Dirty price</dt><dd>{(bond.price + accrued).toFixed(3)}</dd></div>
                <div><dt>Modified duration</dt><dd>{bond.duration.toFixed(2)}</dd></div>
                <div><dt>Convexity</dt><dd>{bond.convexity.toFixed(2)}</dd></div>
                <div><dt>DV01 per $1M</dt><dd>${(bond.duration * 100).toFixed(0)}</dd></div>
              </dl>
            </Card>
            <Card title="Price move if rates shift" aside="Duration plus convexity">
              <dl className={s.kv}>
                {[-100, -50, -25, 25, 50, 100].map((bp) => {
                  const move = priceChange(bond.duration, bond.convexity, bp);
                  return <div key={bp}><dt>Rates {bp > 0 ? '+' : ''}{bp}bp</dt><dd><Signed value={move}>{move > 0 ? '+' : ''}{move.toFixed(2)}%</Signed></dd></div>;
                })}
              </dl>
            </Card>
          </div>
        </>
      )}

      {view === 'curve' && <CurveChart />}

      {view === 'spreads' && (
        <div className="card table-wrap">
          <table>
            <thead><tr><th>Sector</th><th className="num">Spread over Treasuries</th><th className="num">Change today</th></tr></thead>
            <tbody>
              {SPREADS.map((sp) => (
                <tr key={sp.sector}><td>{sp.sector}</td><td className="num">{sp.oas}bp</td><td className="num"><Signed value={-sp.change}>{sp.change > 0 ? '+' : ''}{sp.change}bp</Signed></td></tr>
              ))}
            </tbody>
          </table>
        </div>
      )}
    </FinancePage>
  );
}

function CurveChart() {
  const W = 640, H = 260, pad = { l: 44, r: 16, t: 16, b: 32 };
  const min = 3.6, max = 4.7;
  const x = (i: number) => pad.l + (i / (CURVE.length - 1)) * (W - pad.l - pad.r);
  const y = (v: number) => pad.t + (1 - (v - min) / (max - min)) * (H - pad.t - pad.b);
  const line = CURVE.map((c, i) => `${i ? 'L' : 'M'}${x(i)},${y(c.yld)}`).join(' ');
  const area = `${line} L${x(CURVE.length - 1)},${H - pad.b} L${x(0)},${H - pad.b} Z`;
  const ticks = [3.8, 4.0, 4.2, 4.4, 4.6];

  return (
    <Card title="US Treasury yield curve" aside="Normal shape, bull flattening today">
      <svg className={s.curve} viewBox={`0 0 ${W} ${H}`} role="img" aria-label="Yield curve from 1 to 30 years">
        {ticks.map((t) => (
          <g key={t}>
            <line className={s.grid} x1={pad.l} x2={W - pad.r} y1={y(t)} y2={y(t)} />
            <text x={pad.l - 8} y={y(t) + 4} textAnchor="end">{t.toFixed(1)}%</text>
          </g>
        ))}
        <path className={s.area} d={area} />
        <path className={s.line} d={line} />
        {CURVE.map((c, i) => (
          <g key={c.tenor}>
            <circle className={s.dot} cx={x(i)} cy={y(c.yld)} r={4.5}><title>{`${c.tenor}: ${c.yld}%`}</title></circle>
            <text x={x(i)} y={H - 10} textAnchor="middle">{c.tenor}</text>
          </g>
        ))}
      </svg>
      <div className="table-wrap" style={{ marginTop: 12 }}>
        <table>
          <thead><tr><th>Tenor</th>{CURVE.map((c) => <th key={c.tenor} className="num">{c.tenor}</th>)}</tr></thead>
          <tbody>
            <tr><td>Yield</td>{CURVE.map((c) => <td key={c.tenor} className="num">{c.yld.toFixed(2)}%</td>)}</tr>
            <tr><td>Change</td>{CURVE.map((c) => <td key={c.tenor} className="num"><Signed value={c.change}>{Math.round(c.change * 100)}bp</Signed></td>)}</tr>
          </tbody>
        </table>
      </div>
    </Card>
  );
}
