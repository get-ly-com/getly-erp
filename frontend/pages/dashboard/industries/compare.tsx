import Head from 'next/head';
import Link from 'next/link';
import { useRouter } from 'next/router';
import { ReactNode, useCallback, useEffect, useMemo, useState } from 'react';
import { FilterPills } from '@/components/AccountingKit';
import AppShell from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import { SkeletonStats } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';

// Two or three industries side by side: what ErpJoy sets up for each (screens, products,
// accounts, numbers to watch). For a business that does more than one thing, or is choosing.

type Node = { c: string; p: string | null; l: number; n: string };
type Tpl = {
  code: string; name: string; sector: string | null; industry: string | null; pack_name: string | null;
  kpis: string[]; modules: string[]; roles: string[]; screens?: any[]; workflows: string[];
  tpl: { items?: [string, string][]; accounts?: { name: string; type: string }[]; practices?: string[]; steps?: string[] };
};

const MAX = 3;
type Group = 'all' | 'setup' | 'work' | 'data';
const GROUPS: { id: Group; label: string }[] = [
  { id: 'all', label: 'Everything' }, { id: 'setup', label: 'Setup' }, { id: 'work', label: 'Day to day' }, { id: 'data', label: 'Starting data' }
];
const codesFrom = (q: unknown) => (typeof q === 'string' ? q.split(',').filter(Boolean).slice(0, MAX) : []);

export default function CompareIndustries() {
  const router = useRouter();
  const codes = codesFrom(router.query.c);
  const [nodes, setNodes] = useState<Node[]>([]);
  const [data, setData] = useState<Record<string, Tpl | null>>({});
  const [error, setError] = useState('');
  const [pick, setPick] = useState('');
  const [group, setGroup] = useState<Group>('all');

  const loadNodes = useCallback(() => {
    setError('');
    rpc<{ nodes: Node[] }>('core', 'industry_taxonomy_for').then((d) => setNodes(d.nodes || [])).catch((e) => setError(e.message));
  }, []);
  useEffect(() => { loadNodes(); }, [loadNodes]);
  useEffect(() => {
    codes.filter((c) => !(c in data)).forEach((c) => {
      rpc<Tpl | null>('core', 'industry_template', { p_code: c }, false)
        .then((t) => setData((cur) => ({ ...cur, [c]: t && t.name ? t : null })))
        .catch(() => setData((cur) => ({ ...cur, [c]: null })));
    });
  }, [router.query.c]);

  const byName = useMemo(() => new Map(nodes.filter((n) => n.l >= 2).map((n) => [n.n.toLowerCase(), n.c])), [nodes]);
  const setCodes = (next: string[]) => router.replace({ pathname: router.pathname, query: next.length ? { c: next.join(',') } : {} }, undefined, { shallow: true });
  const add = () => {
    const code = byName.get(pick.trim().toLowerCase());
    if (code && !codes.includes(code)) {
      setCodes([...codes, code]);
      toast.success(`${pick.trim()} added to the comparison`);
    }
    setPick('');
  };

  const cols = codes.map((c) => ({ code: c, t: data[c] }));
  const ready = cols.every((c) => c.t !== undefined);
  const list = (t: Tpl | null | undefined, f: (t: Tpl) => string[] | undefined) => {
    const items = t ? f(t) || [] : [];
    return items.length ? <ul className="small" style={{ margin: 0, paddingLeft: 18 }}>{items.slice(0, 12).map((x, i) => <li key={i}>{x}</li>)}{items.length > 12 && <li className="muted">and {(items.length - 12).toLocaleString()} more</li>}</ul> : <span className="muted small">None</span>;
  };
  const ROWS: [string, Exclude<Group, 'all'>, (t: Tpl | null | undefined) => ReactNode][] = [
    ['Runs on', 'setup', (t) => t?.pack_name || <span className="muted small">General setup</span>],
    ['Work screens', 'work', (t) => <strong>{(t?.screens?.length || 0).toLocaleString()}</strong>],
    ['Numbers that matter', 'work', (t) => list(t, (x) => x.kpis)],
    ['Modules switched on', 'setup', (t) => list(t, (x) => x.modules)],
    ['Products you start with', 'data', (t) => list(t, (x) => x.tpl?.items?.map(([n]) => n))],
    ['Accounts added', 'data', (t) => list(t, (x) => x.tpl?.accounts?.map((a) => a.name))],
    ['Roles', 'work', (t) => list(t, (x) => x.roles)],
    ['Go-live steps', 'setup', (t) => <strong>{(t?.tpl?.steps?.length || 0).toLocaleString()}</strong>]
  ];
  const rows = ROWS.filter(([, g]) => group === 'all' || g === group);

  return (
    <AppShell>
      <Head><title>Compare industries • ErpJoy</title></Head>
      <div className="stack">
        <div className="page-head">
          <div>
            <nav aria-label="Breadcrumb" className="muted small"><Link href="/dashboard/industries">Industries</Link> › Compare</nav>
            <h1>Compare industries</h1>
            <p className="muted">Put up to {MAX} industries side by side to see what ErpJoy sets up for each one.</p>
          </div>
        </div>
        <ErrorNotice title="Industries didn’t load" message={error} onRetry={loadNodes} />
        {codes.length < MAX && (
          <form className="card row" style={{ gap: 8 }} onSubmit={(e) => { e.preventDefault(); add(); }}>
            <input list="industry-names" aria-label="Industry to add" placeholder={nodes.length ? 'Type an industry, for example Bakery' : 'Loading industries…'}
              value={pick} onChange={(e) => setPick(e.target.value)} style={{ flex: 1 }} />
            <datalist id="industry-names">{nodes.filter((n) => n.l >= 2).map((n) => <option key={n.c} value={n.n} />)}</datalist>
            <button type="submit" className="primary" disabled={!byName.has(pick.trim().toLowerCase())}>Add</button>
          </form>
        )}
        {codes.length === 0 && (
          <EmptyState icon="company" title="Nothing to compare yet" line="Type an industry above and press Add, then add a second one to see them side by side." action={{ label: 'Browse industries', href: '/dashboard/industries' }} />
        )}
        {codes.length > 0 && !ready && <div role="status" aria-label="Loading industries"><SkeletonStats count={codes.length} /></div>}
        {codes.length > 0 && ready && (
          <div className="card stack">
            <FilterPills<Group> label="Rows to show" value={group} options={GROUPS} onChange={setGroup} />
            <div className="table-wrap"><table className="table">
              <caption className="sr-only">Industries compared side by side</caption>
              <thead>
                <tr>
                  <th scope="col"><span className="sr-only">What</span></th>
                  {cols.map(({ code, t }) => (
                    <th key={code} scope="col" style={{ minWidth: 200 }}>
                      {t ? <Link href={`/dashboard/industries/${code}`}>{t.name}</Link> : <span className="muted">Not found ({code})</span>}
                      {t?.sector && <div className="muted small">{t.sector}</div>}
                      <button type="button" className="ghost small" onClick={() => setCodes(codes.filter((c) => c !== code))} aria-label={`Remove ${t?.name || code}`}>Remove</button>
                    </th>
                  ))}
                </tr>
              </thead>
              <tbody>
                {rows.map(([label, , cell]) => (
                  <tr key={label}><th scope="row" className="small">{label}</th>{cols.map(({ code, t }) => <td key={code} style={{ verticalAlign: 'top' }}>{cell(t)}</td>)}</tr>
                ))}
              </tbody>
            </table></div>
          </div>
        )}
      </div>
    </AppShell>
  );
}
