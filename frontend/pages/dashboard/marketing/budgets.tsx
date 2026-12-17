import Link from 'next/link';
import { FormEvent, useCallback, useEffect, useState } from 'react';
import { PageHead } from '@/components/AccountingKit';
import AppShell from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import MarketingNav from '@/components/MarketingNav';
import Modal from '@/components/Modal';
import { SkeletonStats, SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import Stat from '@/components/ui/Stat';
import { rpc } from '@/lib/db';
import { dayText, moneyText } from '@/lib/marketing';
import useSubmit from '@/lib/useSubmit';
import m from '@/styles/marketing.module.css';
import { confirmDialog } from '@/components/ConfirmDialog';

// Campaign budgets (6960). Planned spend per campaign tag and period against what was really spent: the spend log
// on Attribution plus each campaign's own cost. Warns when a budget is nearly used or over.

export default function BudgetsPage() {
  return <AppShell><BudgetsApp /></AppShell>;
}

type Budget = {
  id: string; utm_campaign: string; starts_on: string; ends_on: string; amount: number; alert_percent: number; note: string | null;
  spent: number; leads: number; converted: number; used_percent: number; cost_per_lead: number | null; state: 'ok' | 'near' | 'over'; time_percent: number;
};
type Overview = {
  currency: string; budgets: Budget[];
  totals: { planned: number; spent: number; leads: number; over: number; near: number };
  unbudgeted: { utm_campaign: string; spent: number }[]; tags: string[]; can_manage: boolean;
};
type Draft = { id?: string; utm_campaign: string; amount: string; starts_on: string; ends_on: string; alert_percent: string; note: string };

const year = new Date().getFullYear();
const FROM = `${year}-01-01`;
const TO = `${year}-12-31`;
const monthStart = () => { const d = new Date(); return new Date(d.getFullYear(), d.getMonth(), 1).toISOString().slice(0, 10); };
const monthEnd = () => { const d = new Date(); return new Date(d.getFullYear(), d.getMonth() + 1, 0).toISOString().slice(0, 10); };
const blank = (tag = ''): Draft => ({ utm_campaign: tag, amount: '', starts_on: monthStart(), ends_on: monthEnd(), alert_percent: '90', note: '' });
const STATE: Record<Budget['state'], { label: string; badge: string }> = {
  ok: { label: 'On budget', badge: 'paid' }, near: { label: 'Nearly used', badge: 'pending' }, over: { label: 'Over budget', badge: 'cancelled' }
};

function BudgetsApp() {
  const [data, setData] = useState<Overview | null>(null);
  const [error, setError] = useState('');
  const [draft, setDraft] = useState<Draft | null>(null);
  const { busy, run } = useSubmit();

  const load = useCallback(async () => {
    try { setData(await rpc<Overview>('marketing', 'budget_overview', { p_from: FROM, p_to: TO })); setError(''); } catch (err: any) { setError(err.message); }
  }, []);
  useEffect(() => { load(); }, [load]);

  const save = (e: FormEvent) => {
    e.preventDefault();
    if (!draft) return;
    run(async () => {
      try {
        await rpc('marketing', 'budget_save', { p_data: draft });
        toast.success(draft.id ? 'Budget updated' : 'Budget added');
        setDraft(null);
        await load();
      } catch (err: any) { toast.error('Couldn’t save the budget', { detail: err.message }); }
    });
  };

  const remove = async (b: Budget) => {
    if (!(await confirmDialog(`Remove the ${b.utm_campaign} budget? The spend stays; only the plan is removed.`, { confirmLabel: 'Remove budget' }))) return;
    run(async () => {
      try { await rpc('marketing', 'budget_delete', { p_id: b.id }); toast.success('Budget removed'); await load(); }
      catch (err: any) { toast.error('Couldn’t remove it', { detail: err.message }); }
    });
  };

  const head = (
    <PageHead title="Campaign budgets" line={`Plan what each campaign may spend and see what it has really spent in ${year}, with cost per lead.`}>
      {data?.can_manage && <button onClick={() => setDraft(blank())}>Add budget</button>}
    </PageHead>
  );

  if (error) return <div className="stack"><MarketingNav />{head}<ErrorNotice title="Budgets didn’t load" message={error} onRetry={load} /></div>;
  if (!data) return <div className="stack" aria-busy="true"><MarketingNav />{head}<SkeletonStats count={4} /><SkeletonTable rows={4} columns={6} /></div>;

  const cur = data.currency;
  const fmt = (n: number | null | undefined) => moneyText(n ?? 0, cur);
  const left = data.totals.planned - data.totals.spent;

  return (
    <div className="stack">
      <MarketingNav />
      {head}

      <div className="stats">
        <Stat label="Planned" value={fmt(data.totals.planned)} note={`${data.budgets.length} budget${data.budgets.length === 1 ? '' : 's'}`} />
        <Stat label="Spent" value={fmt(data.totals.spent)} note={data.totals.planned ? `${Math.round((100 * data.totals.spent) / data.totals.planned)}% of plan` : 'Add a budget to compare'} />
        <Stat label={left >= 0 ? 'Left to spend' : 'Over plan'} value={fmt(Math.abs(left))} tone={left >= 0 ? 'good' : 'bad'} />
        <Stat label="Need attention" value={(data.totals.over + data.totals.near).toString()} tone={data.totals.over ? 'bad' : data.totals.near ? 'warn' : undefined}
          note={`${data.totals.over} over, ${data.totals.near} nearly used`} />
      </div>

      <section className="card">
        <h3 className={m.title}>Budgets</h3>
        {data.budgets.length === 0 ? (
          <EmptyState compact icon="analytics" title="No budgets yet" line="Add a budget for a campaign tag. Spend from Attribution and campaign costs count against it automatically." />
        ) : (
          <div className="table-wrap"><table>
            <caption className="sr-only">Planned and actual spend by campaign</caption>
            <thead><tr><th scope="col">Campaign</th><th scope="col" className="num">Budget</th><th scope="col" className="num">Spent</th><th scope="col">Used</th>
              <th scope="col" className={`num ${m.hideSm}`}>Leads</th><th scope="col" className={`num ${m.hideSm}`}>Cost per lead</th>{data.can_manage && <th scope="col"><span className="sr-only">Actions</span></th>}</tr></thead>
            <tbody>{data.budgets.map((b) => (
              <tr key={b.id}>
                <td className="wrap"><strong>{b.utm_campaign}</strong><div className="muted small">{dayText(b.starts_on)} to {dayText(b.ends_on)}{b.note ? ` · ${b.note}` : ''}</div></td>
                <td className="num">{fmt(b.amount)}</td>
                <td className="num">{fmt(b.spent)}</td>
                <td className="wrap">
                  <span className={`badge ${STATE[b.state].badge}`}>{STATE[b.state].label}</span> {b.used_percent}%
                  <div className="muted small">{b.used_percent > b.time_percent + 10 && b.state === 'ok' ? `Spending fast: ${b.time_percent}% of the time gone` : `${b.time_percent}% of the time gone`}</div>
                </td>
                <td className={`num ${m.hideSm}`}>{b.leads}</td>
                <td className={`num ${m.hideSm}`}>{b.cost_per_lead === null ? <span className="muted">-</span> : fmt(b.cost_per_lead)}</td>
                {data.can_manage && (
                  <td className="actions">
                    <button className="ghost small" onClick={() => setDraft({ id: b.id, utm_campaign: b.utm_campaign, amount: String(b.amount), starts_on: b.starts_on, ends_on: b.ends_on, alert_percent: String(b.alert_percent), note: b.note || '' })}>Edit</button>
                    <button className="ghost small" disabled={busy} onClick={() => remove(b)}>Remove</button>
                  </td>
                )}
              </tr>
            ))}</tbody>
          </table></div>
        )}
      </section>

      {data.unbudgeted.length > 0 && (
        <section className="card" aria-labelledby="bu-none">
          <h3 id="bu-none" className={m.title}>Spend with no budget</h3>
          <ul className={m.attention}>
            {data.unbudgeted.map((u) => (
              <li key={u.utm_campaign}><span><strong>{u.utm_campaign}</strong>: {fmt(u.spent)} spent in {year} with no plan.</span>
                {data.can_manage && <button className="ghost" onClick={() => setDraft(blank(u.utm_campaign))}>Add budget</button>}</li>
            ))}
          </ul>
          <p className="muted small">Spend is logged on <Link href="/dashboard/marketing/attribution">Attribution</Link>.</p>
        </section>
      )}

      {draft && (
        <Modal title={draft.id ? 'Edit budget' : 'Add budget'} onClose={() => setDraft(null)}>
          <form onSubmit={save} className={m.fields}>
            <div className="form-grid">
              <label>Campaign tag<input required maxLength={100} value={draft.utm_campaign} list="budget-tags" placeholder="spring-offer" onChange={(e) => setDraft({ ...draft, utm_campaign: e.target.value })} /></label>
              <label>Budget ({cur})<input required type="number" inputMode="decimal" min="0.01" step="0.01" value={draft.amount} onChange={(e) => setDraft({ ...draft, amount: e.target.value })} /></label>
              <label>From<input required type="date" value={draft.starts_on} onChange={(e) => setDraft({ ...draft, starts_on: e.target.value })} /></label>
              <label>To<input required type="date" value={draft.ends_on} min={draft.starts_on} onChange={(e) => setDraft({ ...draft, ends_on: e.target.value })} /></label>
              <label>Warn me at (%)<input required type="number" min={50} max={100} value={draft.alert_percent} onChange={(e) => setDraft({ ...draft, alert_percent: e.target.value })} /></label>
              <label>Note<input maxLength={200} value={draft.note} placeholder="Meta ads, Q1" onChange={(e) => setDraft({ ...draft, note: e.target.value })} /></label>
            </div>
            <datalist id="budget-tags">{data.tags.map((t) => <option key={t} value={t} />)}</datalist>
            <div className="form-actions">
              <button type="button" className="ghost" onClick={() => setDraft(null)}>Cancel</button>
              <button disabled={busy} aria-busy={busy || undefined}>{busy ? 'Saving…' : 'Save budget'}</button>
            </div>
          </form>
        </Modal>
      )}
    </div>
  );
}
