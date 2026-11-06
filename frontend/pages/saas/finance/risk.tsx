import { useState } from 'react';
import AppShell from '@/components/AppShell';
import { Card, FinancePage, Meter, Signed, Stat, Tabs, levelFor } from '@/components/FinanceKit';
import { ALERTS, DAILY_RETURNS, LIMITS, RISK_BY_TYPE, SCENARIOS, SCENARIO_BOOK, big, blackScholes, conditionalVaR, historicalVaR, maxDrawdown, pct, signedBig } from '@/lib/finance';
import s from '@/styles/finance.module.css';

export default function Risk() {
  return <AppShell><RiskApp /></AppShell>;
}

type View = 'overview' | 'limits' | 'scenarios' | 'greeks' | 'alerts';

const showLimit = (value: number, kind: 'money' | 'times' | 'pct') =>
  kind === 'money' ? big(value, 1) : kind === 'times' ? `${value.toFixed(2)}x` : `${value.toFixed(1)}%`;

function RiskApp() {
  const [view, setView] = useState<View>('overview');
  const [shock, setShock] = useState(0);
  const [handled, setHandled] = useState<Set<number>>(new Set());

  const varHist = historicalVaR(DAILY_RETURNS) * 100;
  const cvar = conditionalVaR(DAILY_RETURNS) * 100;
  const drawdown = maxDrawdown(DAILY_RETURNS) * 100;
  // Parametric VaR on a $100M book: z(95%) x daily vol
  const varParam = 1.645 * (0.15 / Math.sqrt(252)) * SCENARIO_BOOK;
  const sharpe = (0.1 - 0.02) / 0.15;

  // Book Greeks: a sample of 1,000 at-the-money call contracts (100 shares each) on a $150 underlying
  const g = blackScholes({ S: 150, K: 150, T: 0.5, r: 0.05, sigma: 0.25, type: 'call' });
  const contracts = 100000;
  const greeks = [
    { name: 'Delta', value: (g.delta * contracts).toLocaleString(undefined, { maximumFractionDigits: 0 }), line: 'Share-equivalent exposure to the underlying' },
    { name: 'Gamma', value: (g.gamma * contracts).toFixed(0), line: 'Delta change for a $1 move' },
    { name: 'Vega', value: big(g.vega * contracts, 1), line: 'Gain for one point more volatility' },
    { name: 'Theta', value: big(g.theta * contracts, 1), line: 'Time decay per day' },
    { name: 'Rho', value: big(g.rho * contracts, 1), line: 'Gain for rates 1% higher' }
  ];

  const open = ALERTS.filter((a) => !handled.has(a.id));

  return (
    <FinancePage title="Risk" line="Value at risk, limits, stress tests and the Greeks on the options book.">
      <div className="stats">
        <Stat label="1-day VaR (95%)" value={big(LIMITS[0].current)} note={`Limit ${big(LIMITS[0].limit)}`} />
        <Stat label="Largest single name" value={pct(LIMITS[3].current, 1)} note={`Limit ${LIMITS[3].limit}%`} />
        <Stat label="Leverage" value={`${LIMITS[2].current.toFixed(2)}x`} note={`Limit ${LIMITS[2].limit.toFixed(1)}x`} />
        <Stat label="Open alerts" value={open.length} valueTone={open.length ? -1 : 1} note={open.length ? 'Needs a look' : 'All clear'} />
      </div>

      <Tabs<View> value={view} onChange={setView} options={[
        { id: 'overview', label: 'Overview' }, { id: 'limits', label: 'Limits' }, { id: 'scenarios', label: 'Stress tests' },
        { id: 'greeks', label: 'Greeks' }, { id: 'alerts', label: `Alerts${open.length ? ` (${open.length})` : ''}` }
      ]} />

      {view === 'overview' && (
        <div className={s.grid2}>
          <Card title="Where the risk sits" aside={big(RISK_BY_TYPE.reduce((sum, r) => sum + r.value, 0))}>
            <div className={s.rows}>
              {RISK_BY_TYPE.map((r) => <Meter key={r.type} label={r.type} value={`${big(r.value)} · ${r.pct}%`} pct={r.pct * 2} />)}
            </div>
          </Card>
          <Card title="VaR and return measures" aside="Last 20 trading days">
            <dl className={s.kv}>
              <div><dt>Historical VaR (95%)</dt><dd>{pct(varHist)}</dd></div>
              <div><dt>Expected shortfall (CVaR)</dt><dd>{pct(cvar)}</dd></div>
              <div><dt>Parametric VaR on $100M</dt><dd>{big(varParam)}</dd></div>
              <div><dt>Worst drawdown</dt><dd><Signed value={drawdown}>{pct(drawdown)}</Signed></dd></div>
              <div><dt>Sharpe ratio</dt><dd>{sharpe.toFixed(2)}</dd></div>
              <div><dt>Sortino / Calmar</dt><dd>2.80 / 2.65</dd></div>
            </dl>
          </Card>
        </div>
      )}

      {view === 'limits' && (
        <Card title="Limits" aside="Green under 75%, amber to 90%, red above">
          <div className={s.rows}>
            {LIMITS.map((l) => {
              const used = (l.current / l.limit) * 100;
              return <Meter key={l.name} label={`${l.name} · ${showLimit(l.current, l.kind)} of ${showLimit(l.limit, l.kind)}`} value={`${used.toFixed(0)}% used`} pct={used} level={levelFor(used)} />;
            })}
          </div>
        </Card>
      )}

      {view === 'scenarios' && (
        <>
          <Card title="Try your own shock" aside="Equity move applied to the $100M book, beta 1.12">
            <div className={s.inputs}>
              <label>Market move <span className={s.inputValue}>{pct(shock, 0, true)}</span>
                <input type="range" min={-40} max={20} step={1} value={shock} onChange={(e) => setShock(Number(e.target.value))} />
              </label>
              <div><span className="stat-label">Book P&L</span><div className={`stat-value ${s[shock * 1.12 >= 0 ? 'up' : 'down']}`}>{signedBig(SCENARIO_BOOK * shock * 0.0112, 1)}</div></div>
              <div><span className="stat-label">Book after the move</span><div className="stat-value">{big(SCENARIO_BOOK * (1 + shock * 0.0112), 1)}</div></div>
            </div>
          </Card>
          <div className="card table-wrap">
            <table>
              <thead><tr><th>Scenario</th><th className="num">P&L impact</th><th className="num">Book after</th><th>Severity</th></tr></thead>
              <tbody>
                {SCENARIOS.map((sc) => {
                  const level = Math.abs(sc.change) > 15 ? ['overdue', 'Severe'] : Math.abs(sc.change) > 8 ? ['due', 'High'] : ['active', 'Normal'];
                  return (
                    <tr key={sc.name}>
                      <td>{sc.name}</td>
                      <td className="num"><Signed value={sc.change}>{pct(sc.change, 1, true)} · {signedBig(SCENARIO_BOOK * sc.change / 100, 1)}</Signed></td>
                      <td className="num">{big(SCENARIO_BOOK * (1 + sc.change / 100), 1)}</td>
                      <td><span className={`badge ${level[0]}`}>{level[1]}</span></td>
                    </tr>
                  );
                })}
              </tbody>
            </table>
          </div>
        </>
      )}

      {view === 'greeks' && (
        <div className={s.grid3}>
          {greeks.map((gr) => (
            <div key={gr.name} className={`card ${s.greek}`}>
              <span className={s.greekName}>{gr.name}</span>
              <span className={s.greekValue}>{gr.value}</span>
              <span className="muted small">{gr.line}</span>
            </div>
          ))}
        </div>
      )}

      {view === 'alerts' && (
        <div className="stack">
          {open.length === 0 && <div className="card"><p className="muted" style={{ margin: 0 }}>No open alerts. Every limit is inside its range.</p></div>}
          {open.map((a) => (
            <div key={a.id} className={`card ${s.alert} ${a.severity === 'Critical' ? s.critical : a.severity === 'Medium' ? s.medium : ''}`}>
              <div>
                <span className={`badge ${a.severity === 'Critical' ? 'overdue' : a.severity === 'High' ? 'due' : 'new'}`}>{a.severity}</span>
                <p><strong>{a.message}</strong></p>
                <p className="muted">Suggested: {a.action} · {a.time}</p>
              </div>
              <button onClick={() => setHandled((now) => new Set(now).add(a.id))}>Mark handled</button>
            </div>
          ))}
        </div>
      )}
    </FinancePage>
  );
}
