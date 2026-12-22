import { useCallback, useEffect, useRef, useState } from 'react';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import PlatformAskModal from '@/components/admin/PlatformAskModal';
import { Env, num, usd } from '@/lib/platformAdmin';
import { CompanyProfit, ProfitReport, ProfitSort, UNIT_COSTS, UnitCost, companiesApi, missingCosts, sizeText, sortCompanies, unitCostProblem } from '@/lib/platformCompanies';
import { monthLabel } from '@/lib/platformMoney';
import a from '@/styles/access.module.css';
import { Banner, Kpi, Section } from '../AdminKit';

const PAGE = 50;
const orMissing = (v: number | null) => (v == null ? <span className="muted">not known</span> : usd(v));

// Money → Profit by company. What each one paid in the last 30 days, less everything it cost us.
// A cost nobody entered shows as not known; it is never counted as zero.
export default function Profit({ env, onEnterCosts }: { env: Env; onEnterCosts: () => void }) {
  const [report, setReport] = useState<ProfitReport | null>(null);
  const [error, setError] = useState('');
  const [editing, setEditing] = useState<UnitCost | null>(null);
  const seq = useRef(0);
  const load = useCallback(() => {
    const mine = ++seq.current;
    return companiesApi.profit(env)
      .then((r) => { if (mine === seq.current) { setReport(r); setError(''); } })
      .catch((err) => { if (mine === seq.current) setError(err.message); });
  }, [env]);
  useEffect(() => { setReport(null); load(); }, [load]);

  const save = async (kind: UnitCost, text: string) => {
    setEditing(null);
    try {
      await companiesApi.saveUnitCost(kind, text.trim() ? Number(text) : null);
      toast.success('Cost saved');
      await load();
    } catch (err: any) { toast.error(err.message); }
  };

  if (error) return <ErrorNotice message={error} onRetry={load} />;
  if (!report) return <SkeletonTable rows={6} />;
  const missing = missingCosts(report);
  const known = report.companies.filter((c) => c.profit != null);
  const losing = known.filter((c) => (c.profit as number) < 0);
  const edited = UNIT_COSTS.find((u) => u.key === editing);

  return (
    <div className="card stack">
      <Section title="Profit by company" line="The last 30 days. What each company pays, less AI, messages, file space and its share of common costs.">
        {env === 'test' && <Banner tone="warn">Test companies: the income here is not real, but the costs are.</Banner>}
        {missing.length > 0 && <Banner tone="warn">Some profits can’t be worked out yet. Enter {missing.join('; ')}.</Banner>}
        <div className={a.kpis}>
          <Kpi value={usd(report.companies.reduce((sum, c) => sum + c.revenue, 0))} label="Income" />
          <Kpi value={known.length === report.companies.length ? usd(known.reduce((sum, c) => sum + (c.profit as number), 0)) : 'Not known yet'} label="Profit" />
          <Kpi value={`${losing.length} of ${known.length}`} label="Companies that cost more than they pay" bad={losing.some((c) => c.revenue > 0)} />
        </div>
      </Section>

      <Section title="What things cost us" line="Your providers’ prices, in US dollars. Hosting, support and card fees come from Our costs.">
        <div className={a.row}>
          {UNIT_COSTS.map((u) => (
            <button key={u.key} type="button" className="small ghost" onClick={() => setEditing(u.key)}>
              {u.label}: {report.rates[u.key] == null ? 'not entered' : `$${report.rates[u.key]}`}
            </button>
          ))}
          <button type="button" className="small ghost" onClick={onEnterCosts}>
            Common costs: {report.shared_month ? monthLabel(report.shared_month) : 'not entered'}
          </button>
        </div>
      </Section>

      <ProfitTable rows={report.companies} />
      <p className="muted small" style={{ margin: 0 }}>
        Hosting and support are shared by how much each company used the app, and card fees by what it pays. Sign-in emails and some automatic notices are not counted per company yet.
      </p>

      {edited && (
        <PlatformAskModal title={edited.label} line={`What you pay, ${edited.each}.`} confirm="Save"
          fields={[{ key: 'usd', label: 'US dollars', initial: report.rates[edited.key] == null ? '' : String(report.rates[edited.key]), help: 'Leave blank if you don’t know it.' }]}
          validate={(v) => { const problem = unitCostProblem(v.usd); return problem ? { usd: problem } : null; }}
          onSubmit={(v) => save(edited.key, v.usd)} onClose={() => setEditing(null)} />
      )}
    </div>
  );
}

function ProfitTable({ rows }: { rows: CompanyProfit[] }) {
  const [by, setBy] = useState<ProfitSort>('revenue');
  const [find, setFind] = useState('');
  const [shown, setShown] = useState(PAGE);
  if (rows.length === 0) return <EmptyState title="No companies here yet" />;
  const match = sortCompanies(rows.filter((c) => c.name.toLowerCase().includes(find.trim().toLowerCase())), by);
  return (
    <>
      <div className={a.row}>
        <label>Find a company<input type="search" value={find} onChange={(e) => { setFind(e.target.value); setShown(PAGE); }} /></label>
        <label>Order by
          <select value={by} onChange={(e) => setBy(e.target.value as ProfitSort)}>
            <option value="revenue">Highest income</option><option value="loss">Biggest loss</option><option value="name">Name</option>
          </select>
        </label>
      </div>
      <div className="table-wrap">
        <table className="table">
          <thead><tr>
            <th scope="col">Company</th><th scope="col" className="num">Income</th><th scope="col" className="num">AI</th><th scope="col" className="num">Messages</th>
            <th scope="col" className="num">File space</th><th scope="col" className="num">Common costs</th><th scope="col" className="num">Profit</th>
          </tr></thead>
          <tbody>
            {match.length === 0 && <tr><td colSpan={7} className="muted">No company matches.</td></tr>}
            {match.slice(0, shown).map((c) => (
              <tr key={c.id}>
                <th scope="row">{c.name}<div className="muted small">{c.plan} plan · {num(c.actions)} actions</div></th>
                <td className="num">{usd(c.revenue)}</td>
                <td className="num">{usd(c.ai_cost)}</td>
                <td className="num">{orMissing(c.messages_cost)}<div className="muted small">{num(c.emails + c.texts + c.whatsapps)} sent</div></td>
                <td className="num">{orMissing(c.storage_cost)}<div className="muted small">{sizeText(c.bytes)}</div></td>
                <td className="num">{orMissing(c.shared_cost)}</td>
                <td className="num"><strong className={c.profit != null && c.profit < 0 ? a.no : ''}>{orMissing(c.profit)}</strong></td>
              </tr>
            ))}
          </tbody>
        </table>
      </div>
      {match.length > shown && <div><button type="button" className="ghost" onClick={() => setShown(shown + PAGE)}>Show {Math.min(PAGE, match.length - shown)} more</button></div>}
    </>
  );
}
