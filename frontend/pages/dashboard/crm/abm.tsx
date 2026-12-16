import Link from 'next/link';
import { useCallback, useEffect, useState } from 'react';
import AppShell from '@/components/AppShell';
import { confirmDialog } from '@/components/ConfirmDialog';
import CrmNav from '@/components/CrmNav';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import NewTag from '@/components/NewTag';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { formatDate, money } from '@/lib/api';
import { rows, rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';

// Target account lists (migration 8232): named sets of companies to win or grow, with how warm each one is.

type Tier = 'tier_1' | 'tier_2' | 'tier_3';
type Warmth = 'engaged' | 'warming' | 'cold';
type List = { id: string; name: string; goal: string | null; accounts: number; engaged: number; cold: number; open_value: number };
type Acc = { company_id: string; name: string; tier: Tier; warmth: Warmth; last_touch: string | null; people: number;
  open_value: number; open_deals: number; won_value: number };
type View = { lists: List[]; accounts: Acc[] };

const TIER: Record<Tier, string> = { tier_1: 'Top priority', tier_2: 'Priority', tier_3: 'Watch' };
const WARMTH: Record<Warmth, { label: string; badge: string }> = {
  engaged: { label: 'Engaged', badge: 'success' }, warming: { label: 'Warming', badge: 'pending' }, cold: { label: 'Cold', badge: 'failed' }
};

export default function Abm() {
  return <AppShell><AbmApp /></AppShell>;
}

function AbmApp() {
  const [view, setView] = useState<View | null>(null);
  const [listId, setListId] = useState('');
  const [error, setError] = useState('');
  const [companies, setCompanies] = useState<{ id: string; name: string }[]>([]);
  const [name, setName] = useState('');
  const [goal, setGoal] = useState('');
  const [pick, setPick] = useState('');
  const [tier, setTier] = useState<Tier>('tier_2');
  const { busy, run } = useSubmit();

  const load = useCallback(async () => {
    try { setView(await rpc<View>('crm', 'g8232_lists', { p_list: listId || null })); setError(''); }
    catch (err: any) { setError(err.message); }
  }, [listId]);
  useEffect(() => { load(); }, [load]);
  useEffect(() => {
    rows<{ id: string; name: string }>('crm', 'companies', (q) => q.order('name').limit(2000))
      .then(setCompanies).catch(() => setCompanies([]));
  }, []);

  const act = (task: () => Promise<unknown>, done: string) => run(async () => {
    try { await task(); toast.success(done); await load(); }
    catch (err: any) { toast.error(err.message); }
  });

  const createList = () => act(async () => {
    const id = await rpc<string>('crm', 'g8232_save_list', { p_id: null, p_name: name, p_goal: goal || null });
    setName(''); setGoal('');
    if (typeof id === 'string') setListId(id);
  }, 'List created');

  const removeList = async (l: List) => {
    if (!(await confirmDialog(`Delete the list “${l.name}”? The companies stay in CRM.`))) return;
    act(async () => { await rpc('crm', 'g8232_delete_list', { p_id: l.id }); setListId(''); }, 'List deleted');
  };

  const head = (
    <div className="page-head"><div>
      <h1><NewTag />Target accounts</h1>
      <p className="muted">Make lists of the companies you most want to win or grow, rank them, and see at a glance which ones
        you are in touch with and which have gone cold.</p>
    </div></div>
  );
  if (error) return <div className="stack"><CrmNav />{head}<ErrorNotice title="Target accounts didn’t load" message={error} onRetry={load} /></div>;
  if (!view) return <div className="stack"><CrmNav />{head}<SkeletonTable rows={5} columns={5} /></div>;

  const selected = view.lists.find((l) => l.id === listId) || null;
  const onList = new Set(view.accounts.map((a) => a.company_id));
  return (
    <div className="stack">
      <CrmNav />
      {head}
      <section className="card stack">
        <h2>New list</h2>
        <div className="row" style={{ gap: 12, flexWrap: 'wrap', alignItems: 'end' }}>
          <label>Name <input value={name} maxLength={120} onChange={(e) => setName(e.target.value)} placeholder="e.g. Top 20 hotels" /></label>
          <label>Goal (optional) <input value={goal} maxLength={1000} onChange={(e) => setGoal(e.target.value)} placeholder="What you want from these accounts" /></label>
          <button onClick={createList} disabled={busy || !name.trim()}>Create list</button>
        </div>
      </section>
      {view.lists.length === 0 ? (
        <EmptyState title="No target lists yet" line="Create your first list above, then add the companies you want to focus on." />
      ) : (
        <div className="table-wrap"><table>
          <thead><tr><th>List</th><th className="num">Companies</th><th className="num">Engaged</th><th className="num">Cold</th><th className="num">Open deals value</th><th /></tr></thead>
          <tbody>{view.lists.map((l) => (
            <tr key={l.id} style={l.id === listId ? { fontWeight: 600 } : undefined}>
              <td><button className="link" onClick={() => setListId(l.id)}>{l.name}</button>{l.goal && <div className="muted small">{l.goal}</div>}</td>
              <td className="num">{l.accounts}</td><td className="num">{l.engaged}</td>
              <td className="num">{l.cold > 0 ? <span className="text-danger">{l.cold}</span> : 0}</td>
              <td className="num">{money(l.open_value)}</td>
              <td><button className="secondary small" disabled={busy} onClick={() => removeList(l)}>Delete</button></td>
            </tr>
          ))}</tbody>
        </table></div>
      )}
      {selected && (
        <section className="stack">
          <h2>{selected.name}</h2>
          <div className="row" style={{ gap: 12, flexWrap: 'wrap', alignItems: 'end' }}>
            <label>Add a company{' '}
              <select value={pick} onChange={(e) => setPick(e.target.value)}>
                <option value="">Choose…</option>
                {companies.filter((c) => !onList.has(c.id)).map((c) => <option key={c.id} value={c.id}>{c.name}</option>)}
              </select>
            </label>
            <label>Priority{' '}
              <select value={tier} onChange={(e) => setTier(e.target.value as Tier)}>
                {(Object.keys(TIER) as Tier[]).map((t) => <option key={t} value={t}>{TIER[t]}</option>)}
              </select>
            </label>
            <button disabled={busy || !pick} onClick={() => act(async () => {
              await rpc('crm', 'g8232_set_account', { p_list: selected.id, p_company: pick, p_tier: tier, p_remove: false });
              setPick('');
            }, 'Company added')}>Add</button>
          </div>
          {view.accounts.length === 0 ? (
            <EmptyState title="No companies on this list" line="Add the companies you want to target." />
          ) : (
            <div className="table-wrap"><table>
              <thead><tr><th>Company</th><th>Priority</th><th>Contact</th><th>Last touch</th><th className="num">People</th>
                <th className="num">Open deals</th><th className="num">Won so far</th><th /></tr></thead>
              <tbody>{view.accounts.map((a) => (
                <tr key={a.company_id}>
                  <td><Link href={`/dashboard/crm/company/${a.company_id}`}>{a.name}</Link></td>
                  <td>
                    <select value={a.tier} disabled={busy} aria-label={`Priority for ${a.name}`} onChange={(e) => act(() => rpc('crm', 'g8232_set_account',
                      { p_list: selected.id, p_company: a.company_id, p_tier: e.target.value, p_remove: false }), 'Priority saved')}>
                      {(Object.keys(TIER) as Tier[]).map((t) => <option key={t} value={t}>{TIER[t]}</option>)}
                    </select>
                  </td>
                  <td><span className={`badge ${WARMTH[a.warmth].badge}`}>{WARMTH[a.warmth].label}</span></td>
                  <td>{a.last_touch ? formatDate(a.last_touch) : <span className="muted">Never</span>}</td>
                  <td className="num">{a.people}</td>
                  <td className="num">{a.open_deals > 0 ? `${a.open_deals} · ${money(a.open_value)}` : '—'}</td>
                  <td className="num">{money(a.won_value)}</td>
                  <td><button className="secondary small" disabled={busy} onClick={() => act(() => rpc('crm', 'g8232_set_account',
                    { p_list: selected.id, p_company: a.company_id, p_tier: a.tier, p_remove: true }), 'Removed from list')}>Remove</button></td>
                </tr>
              ))}</tbody>
            </table></div>
          )}
          <p className="muted small">Engaged: an open deal or any activity in the last 30 days. Warming: activity in the last 90 days. Cold: nothing for 90 days.</p>
        </section>
      )}
    </div>
  );
}
