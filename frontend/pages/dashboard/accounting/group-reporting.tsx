import { FormEvent, useEffect, useState } from 'react';
import AccountingNav from '@/components/AccountingNav';
import { PageHead } from '@/components/AccountingKit';
import AppShell from '@/components/AppShell';
import ErrorNotice from '@/components/ErrorNotice';
import FieldError from '@/components/FieldError';
import EmptyState from '@/components/EmptyState';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { formatDate, money, today } from '@/lib/api';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import { confirmDialog } from '@/components/ConfirmDialog';

export default function GroupReporting() {
  return <AppShell><GroupReportingApp /></AppShell>;
}

type Company = { id: string; name: string; is_parent: boolean; ownership_pct: number };
type Movement = { id: string; date: string; kind: string; shares: number; note: string | null };
type Instrument = { id: string; name: string; kind: string; shares: number; exercise_price: number | null; market_price: number | null;
  profit_addback: number; issued_on: string; ends_on: string | null };
type Overview = { group: null | { id?: string; name: string; currency?: string; access: boolean; companies?: Company[] };
  currency: string; movements: Movement[]; instruments: Instrument[] };
type NciRow = { id: string; name: string; is_parent: boolean; ownership_pct: number; nci_pct: number; profit: number; nci_profit: number;
  net_assets: number; nci_equity: number };
type Nci = { companies: NciRow[]; net_income: number; nci_profit: number; parent_profit: number; total_equity: number;
  nci_equity: number; parent_equity: number; balanced: boolean };
type Step = { id: string; name: string; kind: string; shares: number; addback: number; included: boolean; eps_after?: number; reason?: string };
type Eps = { days: number; profit: number; profit_source: string; weighted_shares: number; closing_shares: number; basic_eps: number | null;
  diluted_profit: number; diluted_shares: number; diluted_eps: number | null; potential: Step[] };

const KIND: Record<string, string> = { issue: 'Issue', buyback: 'Buy-back', bonus: 'Bonus issue / split' };
const SOURCE: Record<string, string> = { group: 'Group profit attributable to owners of the parent', company: 'This company\'s profit',
  company_only: 'This company\'s own profit (you need owner or admin rights in every group company to use group profit)' };
const eps = (v: number | null) => (v === null ? '—' : Number(v).toFixed(4));
const shares = (v: number) => Number(v).toLocaleString(undefined, { maximumFractionDigits: 2 });

function GroupReportingApp() {
  const year = today().slice(0, 4);
  const [data, setData] = useState<Overview | null>(null);
  const [period, setPeriod] = useState({ from: `${year}-01-01`, to: today() });
  const [nci, setNci] = useState<Nci | null>(null);
  const [result, setResult] = useState<Eps | null>(null);
  const [pct, setPct] = useState<Record<string, string>>({});
  const [move, setMove] = useState<null | { date: string; kind: string; shares: string; note: string }>(null);
  const [inst, setInst] = useState<null | { name: string; kind: string; shares: string; exercise: string; market: string; addback: string; issued: string; ends: string }>(null);
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();

  const load = async () => {
    try {
      const o = await rpc<Overview>('accounting', 'group_reporting_overview');
      setData(o);
      setPct(Object.fromEntries((o.group?.companies || []).map((c) => [c.id, String(Number(c.ownership_pct))])));
      const span = { p_from: period.from, p_to: period.to };
      setResult(await rpc<Eps>('accounting', 'eps', span));
      setNci(o.group?.access ? await rpc<Nci>('accounting', 'consolidated_nci', span) : null);
      setError('');
    } catch (err: any) {
      setError(err.message);
    }
  };

  useEffect(() => { load(); }, []);

  const act = (fn: () => Promise<unknown>, message: string) => run(async () => {
    try {
      await fn();
      toast.success(message);
      await load();
    } catch (err: any) {
      setError(err.message);
    }
  });

  const saveOwnership = (c: Company) =>
    act(() => rpc('accounting', 'set_group_ownership', { p_company: c.id, p_pct: Number(pct[c.id]), p_parent: false }), `${c.name}: ${pct[c.id]}% owned`);
  const makeParent = (c: Company) =>
    act(() => rpc('accounting', 'set_group_ownership', { p_company: c.id, p_pct: 100, p_parent: true }), `${c.name} is now the parent`);

  const addMove = (event: FormEvent) => {
    event.preventDefault();
    if (!move) return;
    return act(async () => {
      await rpc('accounting', 'add_share_movement', { p_date: move.date, p_kind: move.kind, p_shares: Number(move.shares), p_note: move.note });
      setMove(null);
    }, `${KIND[move.kind]}: ${shares(Number(move.shares))} shares`);
  };

  const addInst = (event: FormEvent) => {
    event.preventDefault();
    if (!inst) return;
    return act(async () => {
      await rpc('accounting', 'add_dilutive_instrument', {
        p_name: inst.name, p_kind: inst.kind, p_shares: Number(inst.shares),
        p_exercise_price: inst.kind === 'option' ? Number(inst.exercise) : null,
        p_market_price: inst.kind === 'option' ? Number(inst.market) : null,
        p_profit_addback: inst.kind === 'convertible' ? Number(inst.addback || 0) : null,
        p_issued_on: inst.issued, p_ends_on: inst.ends || null
      });
      setInst(null);
    }, 'Potential shares added');
  };

  if (!data) {
    return <div className="stack"><AccountingNav />{error ? <ErrorNotice title="Group reporting didn’t load" message={error} onRetry={load} /> : <SkeletonTable rows={4} columns={5} />}</div>;
  }

  const group = data.group;

  return (
    <div className="stack">
      <AccountingNav />
      <PageHead title="Group reporting and EPS" line="IFRS 10: split group profit and equity between the owners of the parent and non-controlling interests. IAS 33: basic and diluted earnings per share." />

      {error && <ErrorNotice message={error} onRetry={load} />}

      <form className="card report-filters" onSubmit={(e) => { e.preventDefault(); run(load); }}>
        <label>From<input type="date" required value={period.from} onChange={(e) => setPeriod({ ...period, from: e.target.value })} /></label>
        <label>To<input type="date" required value={period.to} onChange={(e) => setPeriod({ ...period, to: e.target.value })} /></label>
        <button className="primary" disabled={busy}>Run</button>
      </form>

      <div className="card table-wrap" aria-live="polite">
        <h2>Ownership</h2>
        {!group ? (
          <p className="muted">This company is not in a group. Set up a group under Group companies to report non-controlling interests.</p>
        ) : !group.access ? (
          <p className="muted">{group.name}: you need to be an owner or admin of every company in the group to see this.</p>
        ) : (
          <table>
            <thead><tr><th>Company</th><th className="num">Group owns %</th><th className="num">NCI %</th><th /></tr></thead>
            <tbody>
              {group.companies!.map((c) => (
                <tr key={c.id}>
                  <td><strong>{c.name}</strong> {c.is_parent && <span className="muted">Parent</span>}</td>
                  <td className="num">
                    {c.is_parent ? '100' : (
                      <input type="number" aria-label={`Group ownership % of ${c.name}`} min="50.0001" max="100" step="0.0001" style={{ width: '7rem' }} value={pct[c.id] ?? ''}
                        onChange={(e) => setPct({ ...pct, [c.id]: e.target.value })} />
                    )}
                  </td>
                  <td className="num">{c.is_parent ? '0' : (100 - Number(pct[c.id] || 0)).toFixed(4).replace(/\.?0+$/, '')}</td>
                  <td className="num">
                    {!c.is_parent && (
                      <>
                        <button type="button" className="ghost small" disabled={busy} onClick={() => saveOwnership(c)}>Save</button>
                        <button type="button" className="ghost small" disabled={busy} onClick={() => makeParent(c)}>Make parent</button>
                      </>
                    )}
                  </td>
                </tr>
              ))}
            </tbody>
          </table>
        )}
      </div>

      {nci && (
        <div className="card table-wrap">
          <h2>Non-controlling interests</h2>
          <p>
            Profit for the period <strong>{money(nci.net_income)}</strong>: owners of the parent <strong>{money(nci.parent_profit)}</strong>,
            non-controlling interests <strong>{money(nci.nci_profit)}</strong>.
            {' '}Equity at {formatDate(period.to)} <strong>{money(nci.total_equity)}</strong>: owners of the parent <strong>{money(nci.parent_equity)}</strong>,
            non-controlling interests <strong>{money(nci.nci_equity)}</strong>.
          </p>
          <table>
            <thead><tr><th>Company</th><th className="num">NCI %</th><th className="num">Profit</th><th className="num">NCI share of profit</th>
              <th className="num">Net assets</th><th className="num">NCI share of equity</th></tr></thead>
            <tbody>
              {nci.companies.map((c) => (
                <tr key={c.id}>
                  <td>{c.name} {c.is_parent && <span className="muted">Parent</span>}</td>
                  <td className="num">{Number(c.nci_pct)}</td>
                  <td className="num">{money(c.profit)}</td>
                  <td className="num">{money(c.nci_profit)}</td>
                  <td className="num">{money(c.net_assets)}</td>
                  <td className="num">{money(c.nci_equity)}</td>
                </tr>
              ))}
            </tbody>
          </table>
          {!nci.balanced && <FieldError block>The consolidated balance sheet does not balance at this date. Check the group report.</FieldError>}
        </div>
      )}

      {result && (
        <div className="card">
          <h2>Earnings per share</h2>
          <p className="muted">{SOURCE[result.profit_source]}</p>
          <div className="table-wrap">
            <table>
              <tbody>
                <tr><td>Profit attributable to ordinary owners</td><td className="num">{money(result.profit)}</td></tr>
                <tr><td>Weighted average ordinary shares ({result.days} days)</td><td className="num">{shares(result.weighted_shares)}</td></tr>
                <tr><td><strong>Basic EPS</strong></td><td className="num"><strong>{eps(result.basic_eps)}</strong></td></tr>
                <tr><td>Diluted profit</td><td className="num">{money(result.diluted_profit)}</td></tr>
                <tr><td>Diluted weighted shares</td><td className="num">{shares(result.diluted_shares)}</td></tr>
                <tr><td><strong>Diluted EPS</strong></td><td className="num"><strong>{eps(result.diluted_eps)}</strong></td></tr>
                <tr><td className="muted">Shares in issue at period end</td><td className="num muted">{shares(result.closing_shares)}</td></tr>
              </tbody>
            </table>
          </div>
          {result.potential.length > 0 && (
            <div className="table-wrap">
              <h3>Potential shares, most dilutive first</h3>
              <table>
                <thead><tr><th>Instrument</th><th className="num">Weighted shares</th><th className="num">Profit add-back</th><th>Result</th></tr></thead>
                <tbody>
                  {result.potential.map((s) => (
                    <tr key={s.id} className={s.included ? '' : 'muted'}>
                      <td>{s.name} <span className="muted">{s.kind === 'option' ? 'Options' : 'Convertible'}</span></td>
                      <td className="num">{shares(s.shares)}</td>
                      <td className="num">{money(s.addback)}</td>
                      <td>{s.included ? `Included, EPS ${eps(s.eps_after ?? null)}` : `Left out: ${s.reason}`}</td>
                    </tr>
                  ))}
                </tbody>
              </table>
            </div>
          )}
        </div>
      )}

      <div className="card table-wrap">
        <h2>Share register</h2>
        <div className="form-actions">
          <button onClick={() => setMove({ date: today(), kind: 'issue', shares: '', note: '' })}>Add movement</button>
        </div>
        {move && (
          <form onSubmit={addMove}>
            <div className="form-grid">
              <label>Date<input required type="date" value={move.date} onChange={(e) => setMove({ ...move, date: e.target.value })} /></label>
              <label>Type
                <select value={move.kind} onChange={(e) => setMove({ ...move, kind: e.target.value })}>
                  {Object.entries(KIND).map(([k, v]) => <option key={k} value={k}>{v}</option>)}
                </select>
              </label>
              <label>Ordinary shares<input required type="number" min="0.01" step="0.01" value={move.shares} onChange={(e) => setMove({ ...move, shares: e.target.value })} /></label>
              <label>Note<input maxLength={500} value={move.note} onChange={(e) => setMove({ ...move, note: e.target.value })} /></label>
            </div>
            <p className="muted">Issues and buy-backs count from their date. A bonus issue or share split brings in no new money, so it counts from the start of the period.</p>
            <div className="form-actions">
              <button type="button" onClick={() => setMove(null)}>Cancel</button>
              <button className="primary" disabled={busy}>Save</button>
            </div>
          </form>
        )}
        {data.movements.length === 0 ? (
          <EmptyState compact icon="money" title="No shares recorded" line="Add your opening shares in issue, then each issue, buy-back or bonus issue." />
        ) : (
          <table>
            <thead><tr><th>Date</th><th>Type</th><th className="num">Shares</th><th>Note</th><th /></tr></thead>
            <tbody>
              {data.movements.map((m) => (
                <tr key={m.id}>
                  <td>{formatDate(m.date)}</td>
                  <td>{KIND[m.kind]}</td>
                  <td className="num">{m.kind === 'buyback' ? '-' : ''}{shares(m.shares)}</td>
                  <td className="muted">{m.note}</td>
                  <td className="num"><button type="button" className="ghost small" disabled={busy}
                    onClick={async () => (await confirmDialog(`Remove this ${(KIND[m.kind] || "movement").toLowerCase()} of ${shares(m.shares)} shares? EPS is recalculated without it.`)) && act(() => rpc('accounting', 'delete_share_movement', { p_movement: m.id }), 'Movement removed')}>Remove</button></td>
                </tr>
              ))}
            </tbody>
          </table>
        )}
      </div>

      <div className="card table-wrap">
        <h2>Dilutive potential shares</h2>
        <div className="form-actions">
          <button onClick={() => setInst({ name: '', kind: 'option', shares: '', exercise: '', market: '', addback: '', issued: today(), ends: '' })}>Add</button>
        </div>
        {inst && (
          <form onSubmit={addInst}>
            <div className="form-grid">
              <label>Name<input required maxLength={120} value={inst.name} onChange={(e) => setInst({ ...inst, name: e.target.value })} /></label>
              <label>Type
                <select value={inst.kind} onChange={(e) => setInst({ ...inst, kind: e.target.value })}>
                  <option value="option">Share options or warrants</option>
                  <option value="convertible">Convertible bonds or preference shares</option>
                </select>
              </label>
              <label>Shares on exercise or conversion<input required type="number" min="0.01" step="0.01" value={inst.shares} onChange={(e) => setInst({ ...inst, shares: e.target.value })} /></label>
              {inst.kind === 'option' ? (
                <>
                  <label>Exercise price<input required type="number" min="0" step="0.0001" value={inst.exercise} onChange={(e) => setInst({ ...inst, exercise: e.target.value })} /></label>
                  <label>Average market price in the period<input required type="number" min="0.0001" step="0.0001" value={inst.market} onChange={(e) => setInst({ ...inst, market: e.target.value })} /></label>
                </>
              ) : (
                <label>After-tax interest or dividend saved<input type="number" min="0" step="0.01" value={inst.addback} onChange={(e) => setInst({ ...inst, addback: e.target.value })} /></label>
              )}
              <label>Outstanding from<input required type="date" value={inst.issued} onChange={(e) => setInst({ ...inst, issued: e.target.value })} /></label>
              <label>Until (exercised, converted or lapsed)<input type="date" value={inst.ends} onChange={(e) => setInst({ ...inst, ends: e.target.value })} /></label>
            </div>
            <p className="muted">
              {inst.kind === 'option'
                ? 'Options add only the shares given for nothing: shares × (1 − exercise price ÷ market price).'
                : 'Convertibles add all their shares and add back the cost saved. Anything that would raise EPS is left out.'}
            </p>
            <div className="form-actions">
              <button type="button" onClick={() => setInst(null)}>Cancel</button>
              <button className="primary" disabled={busy}>Save</button>
            </div>
          </form>
        )}
        {data.instruments.length === 0 ? (
          <p className="muted">None. Without potential shares, diluted EPS equals basic EPS.</p>
        ) : (
          <table>
            <thead><tr><th>Instrument</th><th className="num">Shares</th><th>Terms</th><th>Outstanding</th><th /></tr></thead>
            <tbody>
              {data.instruments.map((i) => (
                <tr key={i.id}>
                  <td><strong>{i.name}</strong> <span className="muted">{i.kind === 'option' ? 'Options' : 'Convertible'}</span></td>
                  <td className="num">{shares(i.shares)}</td>
                  <td className="muted">{i.kind === 'option' ? `Exercise ${i.exercise_price}, market ${i.market_price}` : `Add-back ${money(i.profit_addback)}`}</td>
                  <td>{formatDate(i.issued_on)}{i.ends_on ? ` to ${formatDate(i.ends_on)}` : ' onwards'}</td>
                  <td className="num"><button type="button" className="ghost small" disabled={busy}
                    onClick={async () => (await confirmDialog(`Remove ${i.name}? Diluted EPS is recalculated without it.`)) && act(() => rpc('accounting', 'delete_dilutive_instrument', { p_instrument: i.id }), 'Removed')}>Remove</button></td>
                </tr>
              ))}
            </tbody>
          </table>
        )}
      </div>
    </div>
  );
}
