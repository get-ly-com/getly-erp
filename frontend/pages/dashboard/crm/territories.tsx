import { FormEvent, useEffect, useMemo, useState } from 'react';
import AppShell from '@/components/AppShell';
import CrmNav from '@/components/CrmNav';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import Modal from '@/components/Modal';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import Stat from '@/components/ui/Stat';
import { CRM_SAVED, money } from '@/lib/api';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import styles from '@/styles/crm-territories.module.css';
import { confirmDialog } from '@/components/ConfirmDialog';

export default function TerritoriesPage() {
  return <AppShell><Territories /></AppShell>;
}

type Rule = { id?: string; kind: string; value?: string | null; size_min?: number | string | null; size_max?: number | string | null; company_id?: string | null; company?: string | null };
type Territory = {
  id: string; name: string; parent_id: string | null; description: string | null; assign_mode: string; owner_id: string | null;
  manager_id: string | null; is_default: boolean; active: boolean; rules: Rule[]; reps: string[];
  open_leads: number; unowned_leads: number; accounts: number; open_deals: number; pipeline: number;
};
type Person = { id: string; name: string; email: string; role: string; is_me: boolean };
type Data = {
  can_manage: boolean; territories: Territory[]; companies: { id: string; name: string }[]; people: Person[];
  unassigned: { leads_no_owner: number; leads_no_territory: number; accounts_no_owner: number; accounts_no_territory: number };
};

const MODES: Record<string, string> = {
  round_robin: 'Round robin (reps take turns)',
  least_loaded: 'Least loaded (fewest open leads and deals)',
  owner: 'Territory owner gets everything',
  queue: 'Queue (leave unowned for someone to pick up)'
};
const MODE_SHORT: Record<string, string> = { round_robin: 'Round robin', least_loaded: 'Least loaded', owner: 'Owner', queue: 'Queue' };
const KINDS: Record<string, string> = {
  country: 'Country', region: 'Region or state', postcode: 'Postcode starts with', industry: 'Industry', size: 'Company size (staff)', account: 'Named account'
};

const ruleText = (rule: Rule) => {
  if (rule.kind === 'account') return `Account: ${rule.company || 'removed company'}`;
  if (rule.kind === 'size') return `${rule.size_min ?? 0}${rule.size_max == null || rule.size_max === '' ? '+' : ` to ${rule.size_max}`} staff`;
  if (rule.kind === 'postcode') return `Postcode ${rule.value}…`;
  return `${KINDS[rule.kind]}: ${rule.value}`;
};

const monthStart = (offset = 0) => {
  const d = new Date();
  const m = new Date(d.getFullYear(), d.getMonth() + offset, 1);
  return `${m.getFullYear()}-${String(m.getMonth() + 1).padStart(2, '0')}-01`;
};
const monthLabel = (v: string) => new Date(`${v.slice(0, 7)}-01T00:00:00`).toLocaleDateString('en-US', { month: 'short', year: 'numeric' });

// Territories in tree order, with their depth
function ordered(list: Territory[]) {
  const ids = new Set(list.map((t) => t.id));
  const kids = (parent: string | null) => list.filter((t) => (parent === null ? !t.parent_id || !ids.has(t.parent_id) : t.parent_id === parent))
    .sort((a, b) => a.name.localeCompare(b.name));
  const out: { t: Territory; depth: number }[] = [];
  const walk = (parent: string | null, depth: number) => {
    for (const t of kids(parent)) {
      if (out.some((o) => o.t.id === t.id)) continue;
      out.push({ t, depth });
      walk(t.id, depth + 1);
    }
  };
  walk(null, 0);
  return out;
}

// A territory and everything under it
function family(list: Territory[], id: string) {
  const found = new Set([id]);
  let grew = true;
  while (grew) {
    grew = false;
    for (const t of list) if (t.parent_id && found.has(t.parent_id) && !found.has(t.id)) { found.add(t.id); grew = true; }
  }
  return found;
}

function Territories() {
  const [data, setData] = useState<Data | null>(null);
  const [error, setError] = useState('');
  const [tab, setTab] = useState<'territories' | 'coverage' | 'targets' | 'tester'>('territories');
  const [selected, setSelected] = useState('');
  const [editing, setEditing] = useState<any>(null);
  const { busy, run } = useSubmit();

  const load = async () => {
    try {
      const next = await rpc<Data>('crm', 'territories_overview');
      setData(next);
      setError('');
      if (!selected && next.territories.length) setSelected(ordered(next.territories)[0].t.id);
    } catch (err: any) {
      setError(err.message);
    }
  };
  useEffect(() => { load(); }, []);

  const people = data?.people || [];
  const name = (id: string | null) => (id ? people.find((p) => p.id === id)?.name || 'Someone who has left' : '—');
  const tree = useMemo(() => ordered(data?.territories || []), [data]);
  const current = data?.territories.find((t) => t.id === selected) || null;

  const rerun = (mode: 'unassigned' | 'territories') => run(async () => {
    const ask = mode === 'unassigned'
      ? 'Route every open lead and account that has no owner or no territory? People who already own records keep them.'
      : 'Match every open lead and account to a territory again with the current rules? Owners are not changed.';
    if (!(await confirmDialog(ask))) return;
    try {
      const r = await rpc<any>('crm', 'rerun_territory_routing', { p_mode: mode });
      toast.success('Routing done', { detail: `${r.leads_placed} leads and ${r.accounts_placed} accounts placed in a territory, ${r.leads_owned + r.accounts_owned} given an owner` });
      window.dispatchEvent(new Event(CRM_SAVED));
      await load();
    } catch (err: any) {
      toast.error('Could not re-run routing', { detail: err.message });
    }
  });

  const remove = (t: Territory) => run(async () => {
    const kids = data?.territories.filter((x) => x.parent_id === t.id).length || 0;
    if (!(await confirmDialog(`Delete ${t.name}?${kids ? ' Its sub-territories move up a level.' : ''} Its leads and accounts keep their owners but lose the territory. This can't be undone.`))) return;
    try {
      await rpc('crm', 'delete_territory', { p_id: t.id });
      toast.success('Territory deleted');
      setSelected('');
      await load();
    } catch (err: any) {
      toast.error('Could not delete the territory', { detail: err.message });
    }
  });

  const u = data?.unassigned;
  return (
    <div className="stack">
      <CrmNav />
      <div className="page-head">
        <div>
          <h1>Territories</h1>
          <p className="muted">Split your market into areas and account lists, give each one reps, and new leads and companies go to the right person.</p>
        </div>
        {data?.can_manage && (
          <div className="row-actions">
            {data.territories.length > 0 && <button type="button" disabled={busy} onClick={() => rerun('unassigned')}>Re-run routing</button>}
            <button className="primary" onClick={() => setEditing({})}>New territory</button>
          </div>
        )}
      </div>

      <ErrorNotice message={error} onRetry={load} />

      {data && (
        <div className="stats">
          <Stat label="Territories" value={data.territories.filter((t) => t.active).length}
            note={data.territories.some((t) => t.is_default) ? `Default: ${data.territories.find((t) => t.is_default)?.name}` : 'No default territory'} />
          <Stat label="Open leads with no owner" value={u?.leads_no_owner ?? 0} tone={u?.leads_no_owner ? 'warn' : undefined} href="/dashboard/crm/leads" />
          <Stat label="Open leads with no territory" value={u?.leads_no_territory ?? 0} tone={u?.leads_no_territory ? 'warn' : undefined} />
          <Stat label="Accounts with no territory" value={u?.accounts_no_territory ?? 0} note={`${u?.accounts_no_owner ?? 0} with no owner`} tone={u?.accounts_no_territory ? 'warn' : undefined} />
        </div>
      )}

      <div className="tabs" role="tablist">
        {([['territories', 'Territories'], ['coverage', 'Coverage'], ['targets', 'Targets'], ['tester', 'Rule tester']] as const).map(([id, label]) => (
          <button key={id} role="tab" aria-selected={tab === id} className={tab === id ? 'active' : ''} onClick={() => setTab(id)}>{label}</button>
        ))}
      </div>

      {!data && !error && <SkeletonTable rows={6} columns={4} />}

      {data && data.territories.length === 0 && tab !== 'tester' && (
        <div className="card"><EmptyState icon="company" title="No territories yet"
          line="Add a territory with the countries, regions, postcodes, industries, company sizes or named accounts it covers, then the reps who work it. Until then, leads are assigned the way CRM settings say."
          action={data.can_manage ? { label: 'New territory', onClick: () => setEditing({}) } : undefined} /></div>
      )}

      {data && data.territories.length > 0 && tab === 'territories' && (
        <div className={styles.layout}>
          <div className="card">
            <ul className={styles.tree} aria-label="Territory tree">
              {tree.map(({ t, depth }) => (
                <li key={t.id} style={{ paddingLeft: depth * 16 }}>
                  <button type="button" className={`${styles.node} ${t.id === selected ? styles.selected : ''} ${t.active ? '' : styles.inactive}`}
                    aria-current={t.id === selected || undefined} onClick={() => setSelected(t.id)}>
                    <span>{t.name}{t.is_default && <span className="badge"> default</span>}{!t.active && <span className="badge"> paused</span>}</span>
                    <span className={styles.count}>{t.open_leads}</span>
                  </button>
                </li>
              ))}
            </ul>
          </div>
          {current ? (
            <div className="card stack">
              <div className="page-head">
                <div>
                  <h2>{current.name}</h2>
                  <p className="muted">
                    {current.parent_id ? `Part of ${data.territories.find((t) => t.id === current.parent_id)?.name}. ` : ''}
                    {MODE_SHORT[current.assign_mode]}{current.manager_id ? `, managed by ${name(current.manager_id)}` : ''}
                  </p>
                </div>
                {data.can_manage && (
                  <div className="row-actions">
                    <button type="button" onClick={() => setEditing({ parent_id: current.id })}>Add sub-territory</button>
                    <button type="button" onClick={() => setEditing(current)}>Edit</button>
                    <button type="button" className="danger" disabled={busy} onClick={() => remove(current)}>Delete</button>
                  </div>
                )}
              </div>
              {current.description && <p>{current.description}</p>}
              <div>
                <h3>Rules</h3>
                {current.rules.length === 0
                  ? <p className="muted">{current.is_default ? 'No rules. As the default territory it takes every record that matches nothing else.' : 'No rules of its own, so it never wins a record by itself. Its sub-territories can.'}</p>
                  : <div className={styles.chips}>{current.rules.map((r) => <span className={styles.chip} key={r.id}>{ruleText(r)}</span>)}</div>}
                {current.rules.some((r) => r.kind !== 'account') && <p className="muted small">A record must match one value of every rule type here{current.parent_id ? ', and the parent territory too' : ''}.</p>}
              </div>
              <div>
                <h3>People</h3>
                {current.assign_mode === 'owner' && <p>Owner: {name(current.owner_id)}</p>}
                {current.reps.length ? <div className={styles.chips}>{current.reps.map((id, i) => <span key={id} className={styles.chip}>{current.assign_mode === 'round_robin' ? `${i + 1}. ` : ''}{name(id)}</span>)}</div>
                  : current.assign_mode !== 'owner' && <p className="muted">No reps.{current.assign_mode === 'queue' ? ' Records wait unowned.' : ''}</p>}
              </div>
              <div className="stats">
                <Stat label="Open leads" value={current.open_leads} note={current.unowned_leads ? `${current.unowned_leads} with no owner` : 'All have an owner'} />
                <Stat label="Accounts" value={current.accounts} />
                <Stat label="Open pipeline" value={money(current.pipeline)} note={`${current.open_deals} open deals`} />
              </div>
            </div>
          ) : <div className="card"><p className="muted">Choose a territory.</p></div>}
        </div>
      )}

      {data && data.territories.length > 0 && tab === 'coverage' && <Coverage data={data} tree={tree} name={name} onRerun={rerun} busy={busy} />}
      {data && data.territories.length > 0 && tab === 'targets' && <Targets data={data} tree={tree} />}
      {data && tab === 'tester' && <Tester data={data} />}

      {editing && data && <TerritoryForm initial={editing} data={data} onClose={() => setEditing(null)}
        onSaved={async (id) => { setSelected(id); await load(); }} />}
    </div>
  );
}

function Coverage({ data, tree, name, onRerun, busy }: { data: Data; tree: { t: Territory; depth: number }[]; name: (id: string | null) => string; onRerun: (m: 'unassigned' | 'territories') => void; busy: boolean }) {
  const totalPipeline = data.territories.reduce((s, t) => s + Number(t.pipeline || 0), 0) || 1;
  return (
    <div className="stack">
      <div className="card table-wrap">
        <table>
          <thead><tr><th>Territory</th><th className={styles.hideSm}>Assigned by</th><th className="num">Accounts</th><th className="num">Open leads</th><th className="num">No owner</th><th className="num">Open deals</th><th className="num">Pipeline</th></tr></thead>
          <tbody>
            {tree.map(({ t, depth }) => (
              <tr key={t.id} className={t.active ? '' : styles.inactive}>
                <td><span className={styles.indent} style={{ width: depth * 14 }} />{t.name}{t.is_default && <span className="badge"> default</span>}</td>
                <td className={styles.hideSm}>{MODE_SHORT[t.assign_mode]}{t.assign_mode === 'owner' ? `: ${name(t.owner_id)}` : t.reps.length ? ` (${t.reps.length})` : ''}</td>
                <td className="num">{t.accounts}</td>
                <td className="num">{t.open_leads}</td>
                <td className="num">{t.unowned_leads || '—'}</td>
                <td className="num">{t.open_deals}</td>
                <td className="num">{money(t.pipeline)}<div className={styles.bar}><span style={{ width: `${Math.round((Number(t.pipeline) / totalPipeline) * 100)}%` }} /></div></td>
              </tr>
            ))}
            <tr>
              <td><strong>No territory</strong></td><td className={styles.hideSm} />
              <td className="num">{data.unassigned.accounts_no_territory}</td><td className="num">{data.unassigned.leads_no_territory}</td>
              <td className="num">{data.unassigned.leads_no_owner}</td><td className="num" /><td className="num" />
            </tr>
          </tbody>
        </table>
      </div>
      <p className="muted">Each territory shows its own records. A deal counts in the territory of its company, or of the lead it came from. Open leads are new or working.</p>
      {data.can_manage && (
        <div className="row-actions">
          <button type="button" disabled={busy} onClick={() => onRerun('unassigned')}>Route unassigned records</button>
          <button type="button" disabled={busy} onClick={() => onRerun('territories')}>Re-match all records to territories</button>
        </div>
      )}
    </div>
  );
}

function Targets({ data, tree }: { data: Data; tree: { t: Territory; depth: number }[] }) {
  const [from, setFrom] = useState(monthStart(-2));
  const [to, setTo] = useState(monthStart(0));
  const [perf, setPerf] = useState<any>(null);
  const [error, setError] = useState('');
  const [setting, setSetting] = useState(false);

  const load = async () => {
    try {
      setPerf(await rpc('crm', 'territory_performance', { p_from: from, p_to: to }));
      setError('');
    } catch (err: any) {
      setError(err.message);
    }
  };
  useEffect(() => { load(); }, [from, to]);

  // Own numbers plus every sub-territory's
  const totals = (id: string) => {
    const ids = family(data.territories, id);
    let target = 0, won = 0, hasTarget = false;
    for (const r of perf?.rows || []) {
      if (!ids.has(r.territory_id)) continue;
      won += Number(r.won || 0);
      if (r.target !== null) { target += Number(r.target); hasTarget = true; }
    }
    return { target: hasTarget ? target : null, won };
  };

  return (
    <div className="stack">
      <div className="card">
        <div className="form-grid">
          <label>From<input type="month" value={from.slice(0, 7)} onChange={(e) => e.target.value && setFrom(`${e.target.value}-01`)} /></label>
          <label>To<input type="month" value={to.slice(0, 7)} onChange={(e) => e.target.value && setTo(`${e.target.value}-01`)} /></label>
        </div>
        {data.can_manage && <button type="button" onClick={() => setSetting(true)}>Set territory targets</button>}
      </div>
      <ErrorNotice message={error} onRetry={load} />
      {!perf && !error && <SkeletonTable rows={4} columns={4} />}
      {perf && (
        <div className="card table-wrap">
          <table>
            <thead><tr><th>Territory</th><th className="num">Target</th><th className="num">Won</th><th className="num">Of target</th></tr></thead>
            <tbody>
              {tree.map(({ t, depth }) => {
                const { target, won } = totals(t.id);
                const pct = target ? Math.round((won / target) * 100) : null;
                return (
                  <tr key={t.id}>
                    <td><span className={styles.indent} style={{ width: depth * 14 }} />{t.name}</td>
                    <td className="num">{target === null ? '—' : money(target)}</td>
                    <td className="num">{money(won)}</td>
                    <td className="num">{pct === null ? '—' : <span className={`badge ${pct >= 100 ? 'paid' : pct >= 70 ? 'sent' : 'waiting'}`}>{pct}%</span>}</td>
                  </tr>
                );
              })}
            </tbody>
          </table>
          {Number(perf.unplaced_won) > 0 && <p className="muted">{money(perf.unplaced_won)} won in this period is not in any territory.</p>}
        </div>
      )}
      <p className="muted">{monthLabel(from)} to {monthLabel(to)}. Parent territories include their sub-territories. Won is from deals closed as won in these months. People targets stay on Forecast.</p>
      {setting && <TargetsModal data={data} tree={tree} month={to} onClose={() => setSetting(false)} onSaved={load} />}
    </div>
  );
}

function TargetsModal({ data, tree, month, onClose, onSaved }: { data: Data; tree: { t: Territory; depth: number }[]; month: string; onClose: () => void; onSaved: () => Promise<void> }) {
  const [the, setThe] = useState(month.slice(0, 7));
  const [amounts, setAmounts] = useState<Record<string, string>>({});
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();

  useEffect(() => {
    rpc<any>('crm', 'territory_performance', { p_from: `${the}-01`, p_to: `${the}-01` }).then((p) => {
      const next: Record<string, string> = {};
      for (const r of p.rows || []) if (r.target !== null) next[r.territory_id] = String(r.target);
      setAmounts(next);
    }).catch((err) => setError(err.message));
  }, [the]);

  const save = (event: FormEvent) => {
    event.preventDefault();
    return run(async () => {
      try {
        await rpc('crm', 'save_territory_targets', { p_month: `${the}-01`, p_targets: data.territories.map((t) => ({ territory_id: t.id, amount: amounts[t.id] ?? '' })) });
        toast.success('Targets saved');
        onClose();
        await onSaved();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };

  return (
    <Modal title="Territory targets" onClose={onClose}>
      <form className="stack" onSubmit={save}>
        <ErrorNotice message={error} />
        <label>Month<input type="month" required value={the} onChange={(e) => e.target.value && setThe(e.target.value)} /></label>
        <p className="muted small">Set a target on the level you manage. A parent's target adds up its own and its sub-territories' targets, so leave one of them blank to avoid counting twice.</p>
        {tree.map(({ t, depth }) => (
          <label key={t.id}><span style={{ paddingLeft: depth * 12 }}>{t.name}</span>
            <input type="number" min="0" step="0.01" inputMode="decimal" placeholder="No target" value={amounts[t.id] ?? ''}
              onChange={(e) => setAmounts({ ...amounts, [t.id]: e.target.value })} />
          </label>
        ))}
        <div className="row-actions">
          <button type="button" onClick={onClose}>Cancel</button>
          <button className="primary" disabled={busy}>{busy ? 'Saving…' : 'Save targets'}</button>
        </div>
      </form>
    </Modal>
  );
}

function Tester({ data }: { data: Data }) {
  const [facts, setFacts] = useState({ country: '', region: '', postcode: '', industry: '', employees: '', company_name: '' });
  const [result, setResult] = useState<any>(null);
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const set = (field: string, value: string) => setFacts((f) => ({ ...f, [field]: value }));

  const test = (event: FormEvent) => {
    event.preventDefault();
    return run(async () => {
      try {
        setResult(await rpc('crm', 'test_territory_routing', { p_facts: facts }));
        setError('');
      } catch (err: any) {
        setError(err.message);
      }
    });
  };

  return (
    <div className="stack">
      <form className="card stack" onSubmit={test}>
        <p className="muted">Which territory would this lead go to? Nothing is saved and no one loses their turn.</p>
        <div className="form-grid">
          <label>Country<input value={facts.country} placeholder="GB" onChange={(e) => set('country', e.target.value)} /></label>
          <label>Region or state<input value={facts.region} placeholder="California" onChange={(e) => set('region', e.target.value)} /></label>
          <label>Postcode<input value={facts.postcode} placeholder="SW1A 1AA" onChange={(e) => set('postcode', e.target.value)} /></label>
          <label>Industry<input value={facts.industry} placeholder="Retail" onChange={(e) => set('industry', e.target.value)} /></label>
          <label>Staff<input type="number" min="0" inputMode="numeric" value={facts.employees} onChange={(e) => set('employees', e.target.value)} /></label>
          <label>Company name<input list="territory-companies" value={facts.company_name} onChange={(e) => set('company_name', e.target.value)} /></label>
          <datalist id="territory-companies">{data.companies.map((c) => <option key={c.id} value={c.name} />)}</datalist>
        </div>
        <div className="row-actions"><button className="primary" disabled={busy}>{busy ? 'Checking…' : 'Test routing'}</button></div>
      </form>
      <ErrorNotice message={error} />
      {result && (
        <div className="card">
          {result.territory_id ? (
            <>
              <h3>{result.path}{result.default && <span className="badge"> default</span>}</h3>
              <p>{result.owner ? `Next owner: ${result.owner}` : result.assign_mode === 'queue' ? 'Waits in the queue with no owner.' : 'No rep is free, so CRM settings decide the owner.'}
                {result.assign_mode === 'round_robin' && result.owner ? ' (whose turn it is now)' : ''}</p>
              <ul className={styles.reasons}>{(result.reasons || []).map((r: string) => <li key={r}>{r}</li>)}</ul>
              {result.others?.length > 0 && <p className="muted small">Also matched: {result.others.map((o: any) => o.name).join(', ')}</p>}
            </>
          ) : <p>{result.reasons?.[0] || 'No territory matched.'} CRM settings decide the owner.</p>}
        </div>
      )}
      <p className="muted small">Leads are matched on their country, region, postcode, industry and staff fields (or custom fields with those names) and their company name. Named accounts win first, then the territory with the most specific rules, then the deepest level.</p>
    </div>
  );
}

function TerritoryForm({ initial, data, onClose, onSaved }: { initial: any; data: Data; onClose: () => void; onSaved: (id: string) => Promise<void> }) {
  const editing = !!initial.id;
  const [form, setForm] = useState({
    name: initial.name || '', parent_id: initial.parent_id || '', description: initial.description || '',
    assign_mode: initial.assign_mode || 'round_robin', owner_id: initial.owner_id || '', manager_id: initial.manager_id || '',
    is_default: !!initial.is_default, active: initial.active ?? true
  });
  const [rules, setRules] = useState<Rule[]>((initial.rules || []).map((r: Rule) => ({ ...r })));
  const [reps, setReps] = useState<string[]>(initial.reps || []);
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const set = (field: string, value: unknown) => setForm((f) => ({ ...f, [field]: value }));
  const team = data.people.filter((p) => p.role !== 'viewer');
  const blocked = editing ? family(data.territories, initial.id) : new Set<string>();
  const setRule = (i: number, patch: Partial<Rule>) => setRules(rules.map((r, n) => (n === i ? { ...r, ...patch } : r)));
  const move = (i: number, by: number) => { const next = [...reps]; const [x] = next.splice(i, 1); next.splice(i + by, 0, x); setReps(next); };

  const save = (event: FormEvent) => {
    event.preventDefault();
    return run(async () => {
      try {
        const id = await rpc<string>('crm', 'save_territory', { p_territory: { ...form, id: initial.id || '', rules, reps } });
        toast.success(editing ? 'Territory saved' : 'Territory added', { detail: editing ? undefined : 'New leads and companies are routed with it from now on. Use Re-run routing for existing ones.' });
        onClose();
        await onSaved(id);
      } catch (err: any) {
        setError(err.message);
      }
    });
  };

  return (
    <Modal title={editing ? `Edit ${initial.name}` : 'New territory'} onClose={onClose}>
      <form className="stack" onSubmit={save}>
        <ErrorNotice message={error} />
        <div className="form-grid">
          <label>Name<input required maxLength={100} value={form.name} onChange={(e) => set('name', e.target.value)} /></label>
          <label>Part of
            <select value={form.parent_id} onChange={(e) => set('parent_id', e.target.value)}>
              <option value="">Top level</option>
              {ordered(data.territories).filter(({ t }) => !blocked.has(t.id)).map(({ t, depth }) => <option key={t.id} value={t.id}>{'  '.repeat(depth)}{t.name}</option>)}
            </select>
          </label>
          <label>How records are assigned
            <select value={form.assign_mode} onChange={(e) => set('assign_mode', e.target.value)}>
              {Object.entries(MODES).map(([v, l]) => <option key={v} value={v}>{l}</option>)}
            </select>
          </label>
          {form.assign_mode === 'owner' && (
            <label>Territory owner
              <select required value={form.owner_id} onChange={(e) => set('owner_id', e.target.value)}>
                <option value="">Choose someone</option>
                {team.map((p) => <option key={p.id} value={p.id}>{p.name}</option>)}
              </select>
            </label>
          )}
          <label>Manager
            <select value={form.manager_id} onChange={(e) => set('manager_id', e.target.value)}>
              <option value="">None</option>
              {data.people.map((p) => <option key={p.id} value={p.id}>{p.name}</option>)}
            </select>
          </label>
        </div>
        <label>Description<textarea rows={2} maxLength={2000} value={form.description} onChange={(e) => set('description', e.target.value)} /></label>
        <label className="check"><input type="checkbox" checked={form.is_default} onChange={(e) => set('is_default', e.target.checked)} /> Default territory: takes every lead and company that matches no rule</label>
        <label className="check"><input type="checkbox" checked={form.active} onChange={(e) => set('active', e.target.checked)} /> Active (paused territories and their sub-territories get no new records)</label>

        <fieldset className="stack">
          <legend>Rules</legend>
          <p className="muted small">Within a type, any value matches. Across types, all must match. Named accounts always win.</p>
          {rules.map((rule, i) => (
            <div className={styles.ruleLine} key={i}>
              <select aria-label={`Rule ${i + 1} type`} value={rule.kind} onChange={(e) => setRule(i, { kind: e.target.value, value: '', size_min: '', size_max: '', company_id: '' })}>
                {Object.entries(KINDS).map(([v, l]) => <option key={v} value={v}>{l}</option>)}
              </select>
              {rule.kind === 'account' ? (
                <select aria-label={`Rule ${i + 1} company`} required value={rule.company_id || ''} onChange={(e) => setRule(i, { company_id: e.target.value })}>
                  <option value="">Choose a company</option>
                  {data.companies.map((c) => <option key={c.id} value={c.id}>{c.name}</option>)}
                </select>
              ) : rule.kind === 'size' ? (
                <div className={styles.sizePair}>
                  <input aria-label={`Rule ${i + 1} fewest staff`} type="number" min="0" placeholder="From" value={rule.size_min ?? ''} onChange={(e) => setRule(i, { size_min: e.target.value })} />
                  <input aria-label={`Rule ${i + 1} most staff`} type="number" min="0" placeholder="To (blank for no limit)" value={rule.size_max ?? ''} onChange={(e) => setRule(i, { size_max: e.target.value })} />
                </div>
              ) : (
                <input aria-label={`Rule ${i + 1} value`} required maxLength={100} value={rule.value || ''}
                  placeholder={rule.kind === 'country' ? 'GB or United Kingdom' : rule.kind === 'postcode' ? 'SW1' : rule.kind === 'region' ? 'Texas' : 'Manufacturing'}
                  onChange={(e) => setRule(i, { value: e.target.value })} />
              )}
              <button type="button" aria-label={`Remove rule ${i + 1}`} onClick={() => setRules(rules.filter((_, n) => n !== i))}>×</button>
            </div>
          ))}
          <div><button type="button" onClick={() => setRules([...rules, { kind: 'country', value: '' }])}>Add rule</button></div>
        </fieldset>

        {form.assign_mode !== 'owner' && (
          <fieldset className="stack">
            <legend>Reps</legend>
            {form.assign_mode === 'round_robin' && <p className="muted small">Reps take turns in this order.</p>}
            {reps.map((id, i) => (
              <div className="row-actions" key={id}>
                <span>{i + 1}. {data.people.find((p) => p.id === id)?.name || 'Someone who has left'}</span>
                <button type="button" aria-label="Move up" disabled={i === 0} onClick={() => move(i, -1)}>↑</button>
                <button type="button" aria-label="Move down" disabled={i === reps.length - 1} onClick={() => move(i, 1)}>↓</button>
                <button type="button" aria-label="Remove rep" onClick={() => setReps(reps.filter((r) => r !== id))}>×</button>
              </div>
            ))}
            <label>Add a rep
              <select value="" onChange={(e) => e.target.value && setReps([...reps, e.target.value])}>
                <option value="">Choose someone</option>
                {team.filter((p) => !reps.includes(p.id)).map((p) => <option key={p.id} value={p.id}>{p.name}</option>)}
              </select>
            </label>
          </fieldset>
        )}

        <div className="row-actions">
          <button type="button" onClick={onClose}>Cancel</button>
          <button className="primary" disabled={busy}>{busy ? 'Saving…' : editing ? 'Save territory' : 'Add territory'}</button>
        </div>
      </form>
    </Modal>
  );
}
