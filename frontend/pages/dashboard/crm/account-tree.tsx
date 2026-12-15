import Link from 'next/link';
import { useRouter } from 'next/router';
import { useCallback, useEffect, useMemo, useState } from 'react';
import AppShell from '@/components/AppShell';
import CrmNav from '@/components/CrmNav';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import NewTag from '@/components/NewTag';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { money, queryId } from '@/lib/api';
import { rows, rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';

// Company families (migration 8230): head office, regional offices and branches, with figures added up the tree.

type Company = { id: string; name: string; parent_company_id: string | null };
type Account = { id: string; name: string; parent: string | null; level: number; open_value: number; open_deals: number;
  won_12m: number; people: number; open_tasks: number; family_open_value: number; family_won_12m: number;
  family_people: number; family_open_deals: number };
type Tree = { top: string; focus: string; accounts: Account[] };

export default function AccountTree() {
  return <AppShell><AccountTreeApp /></AppShell>;
}

function AccountTreeApp() {
  const router = useRouter();
  const [companies, setCompanies] = useState<Company[] | null>(null);
  const [focus, setFocus] = useState('');
  const [tree, setTree] = useState<Tree | null>(null);
  const [error, setError] = useState('');
  const [parent, setParent] = useState('');
  const { busy, run } = useSubmit();

  const loadCompanies = useCallback(async () => {
    try {
      const list = await rows<Company>('crm', 'companies', (q) => q.order('name').limit(2000));
      setCompanies(list);
      setError('');
    } catch (err: any) { setError(err.message); }
  }, []);
  useEffect(() => { loadCompanies(); }, [loadCompanies]);

  useEffect(() => {
    const fromUrl = queryId(router.query.company);
    if (fromUrl) setFocus(fromUrl);
  }, [router.query.company]);

  const loadTree = useCallback(async () => {
    if (!focus) { setTree(null); return; }
    try { setTree(await rpc<Tree>('crm', 'g8230_account_tree', { p_company: focus })); setError(''); }
    catch (err: any) { setError(err.message); }
  }, [focus]);
  useEffect(() => { loadTree(); }, [loadTree]);

  const current = useMemo(() => companies?.find((c) => c.id === focus) || null, [companies, focus]);
  useEffect(() => { setParent(current?.parent_company_id || ''); }, [current]);

  const saveParent = () => run(async () => {
    try {
      await rpc('crm', 'g8230_set_parent', { p_company: focus, p_parent: parent || null });
      toast.success(parent ? 'Parent company saved' : 'Company is now at the top of its family');
      await loadCompanies();
      await loadTree();
    } catch (err: any) { toast.error(err.message); }
  });

  const head = (
    <div className="page-head"><div>
      <h1><NewTag />Company families</h1>
      <p className="muted">Link branches and offices to their parent company, then see the whole group at once, with deals,
        sales and people added up from the branches to the top.</p>
    </div></div>
  );
  if (error) return <div className="stack"><CrmNav />{head}<ErrorNotice title="Company families didn’t load" message={error} onRetry={() => { loadCompanies(); loadTree(); }} /></div>;
  if (!companies) return <div className="stack"><CrmNav />{head}<SkeletonTable rows={6} columns={5} /></div>;
  if (companies.length === 0) {
    return <div className="stack"><CrmNav />{head}<EmptyState title="No companies yet" line="Add companies in CRM first, then link them into families here." /></div>;
  }

  return (
    <div className="stack">
      <CrmNav />
      {head}
      <div className="row" style={{ gap: 16, flexWrap: 'wrap', alignItems: 'end' }}>
        <label>Company{' '}
          <select value={focus} onChange={(e) => setFocus(e.target.value)}>
            <option value="">Choose a company</option>
            {companies.map((c) => <option key={c.id} value={c.id}>{c.name}</option>)}
          </select>
        </label>
        {focus && (
          <>
            <label>Belongs to{' '}
              <select value={parent} onChange={(e) => setParent(e.target.value)}>
                <option value="">Nobody (top of the family)</option>
                {companies.filter((c) => c.id !== focus).map((c) => <option key={c.id} value={c.id}>{c.name}</option>)}
              </select>
            </label>
            <button onClick={saveParent} disabled={busy || parent === (current?.parent_company_id || '')}>
              {busy ? 'Saving…' : 'Save'}
            </button>
          </>
        )}
      </div>
      {!focus && <EmptyState title="Pick a company" line="Choose a company to see the family it belongs to." />}
      {focus && !tree && <SkeletonTable rows={4} columns={5} />}
      {tree && <TreeTable tree={tree} />}
    </div>
  );
}

function TreeTable({ tree }: { tree: Tree }) {
  if (tree.accounts.length <= 1) {
    return <EmptyState title="No branches or parent yet" line="This company stands alone. Use “Belongs to” above to link it under a parent company." />;
  }
  return (
    <div className="table-wrap"><table>
      <thead><tr>
        <th>Company</th><th className="num">Open deals</th><th className="num">Open value</th><th className="num">Won, last 12 months</th>
        <th className="num">People</th><th className="num">Group open value</th><th className="num">Group won, 12 months</th>
      </tr></thead>
      <tbody>{tree.accounts.map((a) => (
        <tr key={a.id} style={a.id === tree.focus ? { fontWeight: 600 } : undefined}>
          <td style={{ paddingLeft: 8 + a.level * 20 }}>
            {a.level > 0 && <span className="muted" aria-hidden>└ </span>}
            <Link href={`/dashboard/crm/company/${a.id}`}>{a.name}</Link>
          </td>
          <td className="num">{a.open_deals}</td>
          <td className="num">{money(a.open_value)}</td>
          <td className="num">{money(a.won_12m)}</td>
          <td className="num">{a.people}</td>
          <td className="num">{money(a.family_open_value)}</td>
          <td className="num">{money(a.family_won_12m)}</td>
        </tr>
      ))}</tbody>
    </table></div>
  );
}
