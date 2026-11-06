import { useState } from 'react';
import AppShell from '@/components/AppShell';
import { Card, FinancePage, Tabs } from '@/components/FinanceKit';
import { EXOTICS, OptionInput, VOL_SURFACE, binomial, blackScholes, usd } from '@/lib/finance';
import s from '@/styles/finance.module.css';

export default function Derivatives() {
  return <AppShell><DerivativesApp /></AppShell>;
}

type View = 'pricer' | 'surface' | 'exotics';

function DerivativesApp() {
  const [view, setView] = useState<View>('pricer');
  const [input, setInput] = useState<OptionInput>({ S: 150, K: 150, T: 1, r: 0.05, sigma: 0.25, type: 'call' });
  const set = (key: keyof OptionInput) => (e: React.ChangeEvent<HTMLInputElement>) => setInput((now) => ({ ...now, [key]: Number(e.target.value) }));

  const bs = blackScholes(input);
  const tree = binomial(input, 150, true);
  const european = binomial(input, 150, false);
  const intrinsic = input.type === 'call' ? Math.max(input.S - input.K, 0) : Math.max(input.K - input.S, 0);

  return (
    <FinancePage title="Derivatives" line="Price options with Black-Scholes and a binomial tree, and read the volatility surface.">
      <Tabs<View> value={view} onChange={setView} options={[{ id: 'pricer', label: 'Option pricer' }, { id: 'surface', label: 'Volatility surface' }, { id: 'exotics', label: 'Exotics' }]} />

      {view === 'pricer' && (
        <>
          <Card title="Inputs" aside="Drag to reprice">
            <div className="tabs" style={{ marginBottom: 16 }}>
              {(['call', 'put'] as const).map((type) => (
                <button key={type} className={input.type === type ? 'active' : ''} onClick={() => setInput((now) => ({ ...now, type }))}>{type === 'call' ? 'Call' : 'Put'}</button>
              ))}
            </div>
            <div className={s.inputs}>
              <label>Spot price <span className={s.inputValue}>{usd(input.S, 2)}</span><input type="range" min={50} max={300} step={1} value={input.S} onChange={set('S')} /></label>
              <label>Strike <span className={s.inputValue}>{usd(input.K, 2)}</span><input type="range" min={50} max={300} step={1} value={input.K} onChange={set('K')} /></label>
              <label>Time to expiry <span className={s.inputValue}>{input.T.toFixed(2)} years</span><input type="range" min={0.05} max={5} step={0.05} value={input.T} onChange={set('T')} /></label>
              <label>Risk-free rate <span className={s.inputValue}>{(input.r * 100).toFixed(2)}%</span><input type="range" min={0} max={0.12} step={0.0025} value={input.r} onChange={set('r')} /></label>
              <label>Volatility <span className={s.inputValue}>{(input.sigma * 100).toFixed(0)}%</span><input type="range" min={0.05} max={1} step={0.01} value={input.sigma} onChange={set('sigma')} /></label>
            </div>
          </Card>

          <div className={s.grid2}>
            <Card title="Black-Scholes price" aside={input.type === 'call' ? 'European call' : 'European put'}>
              <div className={s.price}>{usd(bs.price, 2)}</div>
              <dl className={s.kv} style={{ marginTop: 12 }}>
                <div><dt>Intrinsic value</dt><dd>{usd(intrinsic, 2)}</dd></div>
                <div><dt>Time value</dt><dd>{usd(bs.price - intrinsic, 2)}</dd></div>
                <div><dt>d1 / d2</dt><dd>{bs.d1.toFixed(4)} / {bs.d2.toFixed(4)}</dd></div>
              </dl>
            </Card>
            <Card title="Binomial tree" aside="150 steps, Cox-Ross-Rubinstein">
              <dl className={s.kv}>
                <div><dt>American price</dt><dd>{usd(tree.price, 2)}</dd></div>
                <div><dt>European price</dt><dd>{usd(european.price, 2)}</dd></div>
                <div><dt>Early exercise premium</dt><dd>{usd(tree.price - european.price, 4)}</dd></div>
                <div><dt>Up / down factor</dt><dd>{tree.u.toFixed(4)} / {tree.d.toFixed(4)}</dd></div>
                <div><dt>Risk-neutral probability</dt><dd>{(tree.p * 100).toFixed(2)}%</dd></div>
              </dl>
            </Card>
          </div>

          <div className={s.grid3}>
            {[
              { name: 'Delta', value: bs.delta.toFixed(4), line: 'Price change for a $1 move in spot' },
              { name: 'Gamma', value: bs.gamma.toFixed(4), line: 'Delta change for a $1 move' },
              { name: 'Vega', value: bs.vega.toFixed(4), line: 'Price change per vol point' },
              { name: 'Theta', value: bs.theta.toFixed(4), line: 'Price change per day' },
              { name: 'Rho', value: bs.rho.toFixed(4), line: 'Price change for rates 1% higher' }
            ].map((g) => (
              <div key={g.name} className={`card ${s.greek}`}>
                <span className={s.greekName}>{g.name}</span>
                <span className={s.greekValue}>{g.value}</span>
                <span className="muted small">{g.line}</span>
              </div>
            ))}
          </div>
        </>
      )}

      {view === 'surface' && (
        <Card title="Implied volatility" aside="Strike as % of spot, by expiry">
          <div className="table-wrap">
            <table>
              <thead><tr><th>Strike</th>{VOL_SURFACE.tenors.map((t) => <th key={t} className="num">{t}</th>)}</tr></thead>
              <tbody>
                {VOL_SURFACE.rows.map((row) => (
                  <tr key={row.strike}>
                    <td><strong>{row.strike}</strong></td>
                    {row.vols.map((v, i) => (
                      <td key={i} className="num">
                        <span className={s.heat} style={{ display: 'inline-block', minWidth: 56, padding: '4px 8px', background: `color-mix(in srgb, var(--accent) ${Math.round(((v - 0.2) / 0.18) * 55 + 8)}%, transparent)` }}>{(v * 100).toFixed(0)}%</span>
                      </td>
                    ))}
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
          <p className="muted small" style={{ marginBottom: 0 }}>Deeper colour means higher implied volatility. The smile is steepest at short expiries.</p>
        </Card>
      )}

      {view === 'exotics' && (
        <div className="card table-wrap">
          <table>
            <thead><tr><th>Product</th><th>Type</th><th>Terms</th><th className="num">Premium</th><th className="num">Delta</th></tr></thead>
            <tbody>
              {EXOTICS.map((x) => (
                <tr key={x.name}><td><strong>{x.name}</strong></td><td>{x.type}</td><td>{x.terms}</td><td className="num">{x.type === 'Payer' ? `${x.premium}%` : usd(x.premium, 2)}</td><td className="num">{x.delta.toFixed(2)}</td></tr>
              ))}
            </tbody>
          </table>
        </div>
      )}
    </FinancePage>
  );
}
