import { useCallback, useEffect, useState } from 'react';
import AccountingNav from '@/components/AccountingNav';
import AppShell from '@/components/AppShell';
import BoardPackView from '@/components/BoardPackView';
import ErrorNotice from '@/components/ErrorNotice';
import { toast } from '@/components/Toast';
import { currentTenantId, rows, rpc } from '@/lib/db';
import { getSupabase } from '@/lib/supabase';

export default function BoardPackPage() {
  return <AppShell><BoardPacks /></AppShell>;
}

type Pack = { id: string; month: string; created_at: string; commentary_source: string; share_token: string | null; share_expires: string | null; data: any; commentary: any };
type Budget = { id: string; name: string; fiscal_year: number };
type Account = { id: string; code: string; name: string; type: string };
type Centre = { id: string; code: string; name: string };

const lastMonth = () => { const d = new Date(); d.setDate(1); d.setMonth(d.getMonth() - 1); return d.toISOString().slice(0, 7); };
const MONTHS = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];

function BoardPacks() {
  const [month, setMonth] = useState(lastMonth());
  const [packs, setPacks] = useState<Pack[]>([]);
  const [open, setOpen] = useState<Pack | null>(null);
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState('');
  const [tab, setTab] = useState<'packs' | 'budgets'>('packs');

  const load = useCallback(async () => {
    try {
      const list = await rows<Pack>('accounting', 'board_packs', (q) => q.order('created_at', { ascending: false }).limit(24));
      setPacks(list); setError('');
      setOpen((o) => (o ? list.find((p) => p.id === o.id) || o : list[0] || null));
    } catch (e: any) { setError(e.message); }
  }, []);
  useEffect(() => { load(); }, [load]);

  const generate = async () => {
    setBusy(true);
    try {
      const [{ data }, tenant] = await Promise.all([getSupabase().auth.getSession(), currentTenantId()]);
      const r = await fetch('/api/accounting/board-pack', {
        method: 'POST',
        headers: { 'Content-Type': 'application/json', Authorization: `Bearer ${data.session?.access_token || ''}` },
        body: JSON.stringify({ tenant, month })
      });
      const json = await r.json().catch(() => null);
      if (!r.ok) throw new Error(json?.error || 'Could not build the board pack');
      toast.success(json.source === 'claude' ? 'Board pack ready, commentary written by Claude' : 'Board pack ready');
      const list = await rows<Pack>('accounting', 'board_packs', (q) => q.order('created_at', { ascending: false }).limit(24));
      setPacks(list); setOpen(list.find((p) => p.id === json.id) || null);
    } catch (e: any) { toast.error(e.message); }
    setBusy(false);
  };

  const share = async (days: number) => {
    if (!open) return;
    try {
      const r = await rpc<{ token: string | null }>('accounting', 'share_board_pack', { p_pack: open.id, p_days: days });
      if (r.token) {
        const url = `${window.location.origin}/board/${r.token}`;
        await navigator.clipboard?.writeText(url).catch(() => undefined);
        toast.success('Link copied. It works for 30 days.');
      } else toast.success('Link turned off');
      load();
    } catch (e: any) { toast.error(e.message); }
  };

  return (
    <div>
      <div className="no-print"><AccountingNav /></div>
      <div className="no-print" style={{ display: 'flex', gap: 12, alignItems: 'center', flexWrap: 'wrap', margin: '16px 0' }}>
        <h1 style={{ margin: 0, fontSize: 22, flex: '1 1 auto' }}>Board pack</h1>
        <button className={tab === 'packs' ? 'btn' : 'btn secondary'} onClick={() => setTab('packs')}>Packs</button>
        <button className={tab === 'budgets' ? 'btn' : 'btn secondary'} onClick={() => setTab('budgets')}>Department budgets</button>
      </div>
      {error && <ErrorNotice message={error} onRetry={load} />}
      {tab === 'budgets' ? <DepartmentBudgets /> : <>
        <div className="no-print" style={{ display: 'flex', gap: 8, alignItems: 'center', flexWrap: 'wrap', marginBottom: 16 }}>
          <input type="month" value={month} onChange={(e) => setMonth(e.target.value)} aria-label="Month" />
          <button className="btn" disabled={busy} onClick={generate}>{busy ? 'Building…' : 'Build board pack'}</button>
          {packs.length > 0 && (
            <select value={open?.id || ''} onChange={(e) => setOpen(packs.find((p) => p.id === e.target.value) || null)} aria-label="Saved packs">
              {packs.map((p) => <option key={p.id} value={p.id}>{p.month.slice(0, 7)} · {new Date(p.created_at).toLocaleString()}</option>)}
            </select>
          )}
          {open && <>
            <button className="btn secondary" onClick={() => window.print()}>Download PDF</button>
            <button className="btn secondary" onClick={() => share(30)}>{open.share_token ? 'New share link' : 'Share link'}</button>
            {open.share_token && <button className="btn secondary" onClick={() => share(0)}>Turn off link</button>}
          </>}
        </div>
        {open?.share_token && open.share_expires && new Date(open.share_expires) > new Date() && (
          <p className="no-print" style={{ fontSize: 13, wordBreak: 'break-all' }}>
            Shared: {typeof window !== 'undefined' ? window.location.origin : ''}/board/{open.share_token} (until {new Date(open.share_expires).toLocaleDateString()})
          </p>
        )}
        {open ? <BoardPackView data={open.data} commentary={open.commentary} />
          : <p>Pick a month and build the first pack: P&amp;L, balance sheet, cash flow, KPIs, the 13-week cash forecast, budget vs actual and written commentary, in one click.</p>}
      </>}
    </div>
  );
}

// Department budgets: monthly amounts per account for each cost center, on top of the account-level budget
function DepartmentBudgets() {
  const [budgets, setBudgets] = useState<Budget[]>([]);
  const [accounts, setAccounts] = useState<Account[]>([]);
  const [centres, setCentres] = useState<Centre[]>([]);
  const [budget, setBudget] = useState('');
  const [centre, setCentre] = useState('');
  const [grid, setGrid] = useState<Record<string, number[]>>({});
  const [all, setAll] = useState<any[]>([]);

  useEffect(() => {
    Promise.all([
      rows<Budget>('accounting', 'budgets', (q) => q.order('fiscal_year', { ascending: false })),
      rows<Account>('accounting', 'accounts', (q) => q.in('type', ['revenue', 'expense']).order('code')),
      rows<Centre>('accounting', 'cost_centers', (q) => q.order('code'))
    ]).then(([b, a, c]) => {
      setBudgets(b); setAccounts(a); setCentres(c);
      if (b[0]) setBudget(b[0].id); if (c[0]) setCentre(c[0].id);
    }).catch((e) => toast.error(e.message));
  }, []);

  useEffect(() => {
    if (!budget) return;
    rows<any>('accounting', 'budget_department_lines', (q) => q.eq('budget_id', budget)).then(setAll).catch(() => setAll([]));
  }, [budget]);

  useEffect(() => {
    const g: Record<string, number[]> = {};
    for (const l of all.filter((x) => x.cost_center_id === centre)) {
      g[l.account_id] = g[l.account_id] || Array(12).fill(0);
      g[l.account_id][l.month - 1] = Number(l.amount);
    }
    setGrid(g);
  }, [all, centre]);

  const save = async () => {
    const others = all.filter((x) => x.cost_center_id !== centre)
      .map((x) => ({ account_id: x.account_id, cost_center_id: x.cost_center_id, month: x.month, amount: Number(x.amount) }));
    const mine = Object.entries(grid).flatMap(([account_id, vals]) => vals.map((amount, i) => ({ account_id, cost_center_id: centre, month: i + 1, amount })))
      .filter((x) => x.amount > 0);
    try {
      await rpc('accounting', 'save_department_budget', { p_budget: budget, p_lines: [...others, ...mine] });
      toast.success('Department budget saved');
      setAll(await rows<any>('accounting', 'budget_department_lines', (q) => q.eq('budget_id', budget)));
    } catch (e: any) { toast.error(e.message); }
  };

  if (!budgets.length) return <p>Create a budget on the Budgets page first; department amounts are added on top of it.</p>;
  if (!centres.length) return <p>Add departments on the Cost centers page first.</p>;
  const set = (acc: string, m: number, v: string) => setGrid((g) => {
    const row = [...(g[acc] || Array(12).fill(0))]; row[m] = Math.max(0, Number(v) || 0); return { ...g, [acc]: row };
  });

  return (
    <div>
      <div style={{ display: 'flex', gap: 8, flexWrap: 'wrap', marginBottom: 12 }}>
        <select value={budget} onChange={(e) => setBudget(e.target.value)} aria-label="Budget">
          {budgets.map((b) => <option key={b.id} value={b.id}>{b.name} ({b.fiscal_year})</option>)}
        </select>
        <select value={centre} onChange={(e) => setCentre(e.target.value)} aria-label="Department">
          {centres.map((c) => <option key={c.id} value={c.id}>{c.code} {c.name}</option>)}
        </select>
        <button className="btn" onClick={save}>Save</button>
      </div>
      <div style={{ overflowX: 'auto' }}>
        <table style={{ borderCollapse: 'collapse', fontSize: 13 }}>
          <thead><tr><th style={{ textAlign: 'left' }}>Account</th>{MONTHS.map((m) => <th key={m}>{m}</th>)}<th>Year</th></tr></thead>
          <tbody>{accounts.map((a) => {
            const vals = grid[a.id] || Array(12).fill(0);
            return <tr key={a.id}>
              <td style={{ whiteSpace: 'nowrap', paddingRight: 8 }}>{a.code} {a.name}</td>
              {vals.map((v, i) => <td key={i}><input type="number" min={0} value={v || ''} onChange={(e) => set(a.id, i, e.target.value)}
                style={{ width: 76 }} aria-label={`${a.name} ${MONTHS[i]}`} /></td>)}
              <td style={{ textAlign: 'right', paddingLeft: 8 }}>{vals.reduce((s, v) => s + v, 0).toLocaleString()}</td>
            </tr>;
          })}</tbody>
        </table>
      </div>
    </div>
  );
}
