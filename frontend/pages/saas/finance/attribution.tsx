import { useState } from 'react';
import AppShell from '@/components/AppShell';
import { Card, FinancePage, Meter, Signed, Stat, Tabs } from '@/components/FinanceKit';
import { ASSET_ATTRIBUTION, ATTRIBUTION, CONTRIBUTORS, CUMULATIVE, pct } from '@/lib/finance';
import s from '@/styles/finance.module.css';

export default function Attribution() {
  return <AppShell><AttributionApp /></AppShell>;
}

type View = 'sectors' | 'assets' | 'cumulative';

const bp = (value: number) => `${value > 0 ? '+' : ''}${Math.round(value * 100)}bp`;

function AttributionApp() {
  const [view, setView] = useState<View>('sectors');
  const a = ATTRIBUTION;
  const top = Math.max(...CUMULATIVE.map((c) => c.portfolio));

  return (
    <FinancePage title="Attribution" line="Where this month's return came from, split into allocation and stock selection (Brinson-Fachler).">
      <div className="stats">
        <Stat label="Portfolio return" value={pct(a.total, 2, true)} valueTone={a.total} note="This month" />
        <Stat label="Benchmark" value={pct(a.benchmark, 2, true)} note="S&P 500" />
        <Stat label="Active return" value={bp(a.alpha)} valueTone={a.alpha} note="Ahead of the benchmark" />
        <Stat label="Allocation / selection" value={`${bp(a.allocation)} / ${bp(a.selection)}`} note={`${Math.round((a.selection / a.alpha) * 100)}% from stock picking`} />
      </div>

      <Tabs<View> value={view} onChange={setView} options={[{ id: 'sectors', label: 'By sector' }, { id: 'assets', label: 'By asset class' }, { id: 'cumulative', label: 'Year to date' }]} />

      {view === 'sectors' && (
        <div className="card table-wrap">
          <table>
            <thead>
              <tr><th>Sector</th><th className="num">Weight</th><th className="num">Benchmark weight</th><th className="num">Return</th><th className="num">Benchmark return</th><th className="num">Allocation</th><th className="num">Selection</th><th className="num">Total</th></tr>
            </thead>
            <tbody>
              {a.sectors.map((r) => (
                <tr key={r.name}>
                  <td><strong>{r.name}</strong></td>
                  <td className="num">{r.wt}%</td>
                  <td className="num">{r.benchWt}%</td>
                  <td className="num">{pct(r.rtn, 1)}</td>
                  <td className="num">{pct(r.benchRtn, 1)}</td>
                  <td className="num"><Signed value={r.allocation}>{bp(r.allocation)}</Signed></td>
                  <td className="num"><Signed value={r.selection}>{bp(r.selection)}</Signed></td>
                  <td className="num"><strong><Signed value={r.total}>{bp(r.total)}</Signed></strong></td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      )}

      {view === 'sectors' && (
        <div className={s.grid2}>
          <Card title="Sources of active return">
            <div className={s.rows}>
              <Meter label="Sector allocation" value={bp(a.allocation)} pct={(a.allocation / a.alpha) * 100} />
              <Meter label="Security selection" value={bp(a.selection)} pct={(a.selection / a.alpha) * 100} level="good" />
            </div>
          </Card>
          <Card title="Top contributors">
            <dl className={s.kv}>
              {CONTRIBUTORS.map((c) => (
                <div key={c.holding}><dt>{c.holding} <span className="muted small">{c.weight}% weight, {pct(c.rtn, 1, true)}</span></dt><dd><Signed value={c.contribution}>{bp(c.contribution)}</Signed></dd></div>
              ))}
            </dl>
          </Card>
        </div>
      )}

      {view === 'assets' && (
        <div className="card table-wrap">
          <table>
            <thead><tr><th>Asset class</th><th className="num">Weight</th><th className="num">Return</th><th className="num">Benchmark</th><th className="num">Contribution</th><th className="num">Active effect</th></tr></thead>
            <tbody>
              {ASSET_ATTRIBUTION.map((r) => (
                <tr key={r.asset}>
                  <td><strong>{r.asset}</strong></td>
                  <td className="num">{r.weight}%</td>
                  <td className="num">{pct(r.rtn, 1)}</td>
                  <td className="num">{pct(r.benchmark, 1)}</td>
                  <td className="num">{pct((r.weight * r.rtn) / 100, 2)}</td>
                  <td className="num"><Signed value={r.effect}>{bp(r.effect)}</Signed></td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      )}

      {view === 'cumulative' && (
        <Card title="Cumulative return" aside="Portfolio against benchmark">
          <div className={s.bars} style={{ height: 260 }}>
            {CUMULATIVE.map((c) => (
              <div key={c.period} className={s.barCol}>
                <span className={`${s.barValue} ${s.up}`}>{bp(c.portfolio - c.benchmark)}</span>
                <div className={s.barPair}>
                  <div className={s.bar} style={{ height: `${(c.portfolio / top) * 85}%` }} title={`Portfolio ${c.portfolio}%`} />
                  <div className={`${s.bar} ${s.s2}`} style={{ height: `${(c.benchmark / top) * 85}%` }} title={`Benchmark ${c.benchmark}%`} />
                </div>
                <span className={s.barLabel}>{c.period}</span>
              </div>
            ))}
          </div>
          <div className={s.legend}><span><i /> Portfolio</span><span><i className={s.s2} /> Benchmark</span><span>Figure above each pair is the cumulative lead</span></div>
        </Card>
      )}
    </FinancePage>
  );
}
