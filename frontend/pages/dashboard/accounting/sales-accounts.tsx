import Link from 'next/link';
import { useEffect, useState } from 'react';
import AccountingNav from '@/components/AccountingNav';
import { PageHead } from '@/components/AccountingKit';
import AppShell, { useAccount } from '@/components/AppShell';
import ErrorNotice from '@/components/ErrorNotice';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { flattenAccounts } from '@/lib/accountTree';
import { api } from '@/lib/api';
import { rows, rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';

type Row = { kind: 'category' | 'no_product' | 'discount'; category_id: string | null; account_id: string };
type Category = { id: string; name: string; parent_id?: string | null };

const keyOf = (row: Pick<Row, 'kind' | 'category_id'>) => row.category_id || row.kind;

export default function SalesAccounts() {
  return (
    <AppShell>
      <SalesAccountsApp />
    </AppShell>
  );
}

function SalesAccountsApp() {
  const isManager = useAccount()?.isManager;
  const [accounts, setAccounts] = useState<any[]>([]);
  const [categories, setCategories] = useState<Category[]>([]);
  const [chosen, setChosen] = useState<Record<string, string> | null>(null);
  const [error, setError] = useState('');
  const [saveError, setSaveError] = useState('');
  const { busy, run } = useSubmit();

  const load = async () => {
    try {
      const [chart, cats, saved] = await Promise.all([
        api.get('/api/accounting/accounts'),
        rows<Category>('inventory', 'categories', (q) => q.order('name')),
        rows<Row>('accounting', 'sales_accounts'),
      ]);
      setAccounts(chart);
      setCategories(cats);
      setChosen(Object.fromEntries(saved.map((row) => [keyOf(row), row.account_id])));
      setError('');
    } catch (err: any) {
      setError(err.message);
    }
  };
  useEffect(() => {
    load();
  }, []);

  const save = () =>
    run(async () => {
      const kinds: Record<string, Row['kind']> = { no_product: 'no_product', discount: 'discount' };
      const list: Row[] = Object.entries(chosen || {})
        .filter(([, account]) => account)
        .map(([key, account_id]) => ({
          kind: kinds[key] || 'category',
          category_id: kinds[key] ? null : key,
          account_id,
        }));
      try {
        await rpc('accounting', 'save_sales_accounts', { p_rows: list });
        setSaveError('');
        await load();
        toast.success('Sales accounts saved', { detail: 'Invoices you send from now on use them.' });
      } catch (err: any) {
        setSaveError(err.message);
      }
    });

  const income = flattenAccounts(
    accounts.filter((a) => a.type === 'revenue' && (a.is_active || Object.values(chosen || {}).includes(a.id))),
  );
  const usual = accounts.find((a) => a.code === '4000');
  const picker = (key: string, label: string, unset: string) => (
    <select
      aria-label={`Income account for ${label}`}
      disabled={!isManager || busy}
      value={chosen?.[key] || ''}
      onChange={(e) => setChosen({ ...chosen, [key]: e.target.value })}
    >
      <option value="">{unset}</option>
      {income.map(({ account, depth }) => (
        <option
          key={account.id}
          value={account.id}
        >{`${'\u00a0\u00a0'.repeat(depth)}${account.code} ${account.name}${account.is_active ? '' : ' (switched off, not used)'}`}</option>
      ))}
    </select>
  );
  const usualName = usual ? `${usual.code} ${usual.name}` : 'the usual sales account';
  // Category tree, reusing the account sorter: categories have no code, so they sort by name
  const tree = flattenAccounts(categories.map((c) => ({ ...c, code: c.name })));

  return (
    <div className="stack">
      <AccountingNav />
      <PageHead
        title="Sales accounts"
        line="Choose which income account each kind of sale goes to, so your profit and loss shows what sells."
      >
        {isManager && (
          <button className="primary" disabled={busy || !chosen} onClick={save}>
            Save
          </button>
        )}
      </PageHead>
      <ErrorNotice title="This page didn’t load" message={error} onRetry={load} />
      <ErrorNotice title="Not saved" message={saveError} />
      {!chosen ? (
        !error && <SkeletonTable rows={6} columns={2} />
      ) : (
        <div className="card table-wrap">
          <table>
            <thead>
              <tr>
                <th>Kind of sale</th>
                <th>Income account</th>
              </tr>
            </thead>
            <tbody>
              <tr>
                <td>
                  Lines with no product<div className="muted small">Services and anything typed in by hand</div>
                </td>
                <td>{picker('no_product', 'lines with no product', usualName)}</td>
              </tr>
              <tr>
                <td>
                  Discount lines<div className="muted small">Lines below zero</div>
                </td>
                <td>{picker('discount', 'discount lines', 'Taken off the sale itself')}</td>
              </tr>
              {tree.map(({ account: category, depth }) => (
                <tr key={category.id}>
                  <td style={depth ? { paddingLeft: 12 + depth * 20 } : undefined}>{category.name}</td>
                  <td>{picker(category.id, category.name, depth ? 'Same as the category above' : usualName)}</td>
                </tr>
              ))}
            </tbody>
          </table>
          {categories.length === 0 && (
            <p className="muted">
              You have no product categories yet. Add them in Inventory to send each one to its own account.
            </p>
          )}
          <p className="muted">
            Invoices already sent keep the accounts they were posted to. Credit notes follow their invoice. Need another
            income account? Add it in the <Link href="/dashboard/accounting/accounts">chart of accounts</Link>.
          </p>
          {!isManager && <p className="muted">Only owners and admins can change these.</p>}
        </div>
      )}
    </div>
  );
}
