import { FormEvent, useCallback, useEffect, useState } from 'react';
import AppShell, { useAccount } from '@/components/AppShell';
import ErrorNotice from '@/components/ErrorNotice';
import EmptyState from '@/components/EmptyState';
import ShopNav, { Attention } from '@/components/ShopNav';
import Stat from '@/components/ui/Stat';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';

// Shop > Search (1550): what shoppers type into the web shop's search box, the searches that find nothing,
// words that mean the same ("tee" = "t-shirt") and searches that go straight to a page ("sale" -> the sale collection).

export default function ShopSearch() {
  return <AppShell><SearchApp /></AppShell>;
}

type Rule = { id: string; term: string; kind: 'synonym' | 'redirect'; words: string[]; url: string | null };
type Term = { term: string; searches: number; no_results: number; last_results: number | null; last_at: string };
type Data = { rules: Rule[]; top: Term[]; missing: Term[]; total: number };

function SearchApp() {
  const account = useAccount();
  const canEdit = !!account?.canEdit;
  const [data, setData] = useState<Data | null>(null);
  const [error, setError] = useState('');
  const [form, setForm] = useState({ term: '', kind: 'synonym' as Rule['kind'], words: '', url: '' });
  const { busy, run } = useSubmit();
  const load = useCallback(async () => {
    try { setData(await rpc<Data>('commerce', 'search_overview', {})); setError(''); } catch (err: any) { setError(err.message); }
  }, []);
  useEffect(() => { load(); }, [load]);

  const save = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      try {
        await rpc('commerce', 'search_rule_save', { p_data: { term: form.term, kind: form.kind, words: form.words.split(',').map((x) => x.trim()).filter(Boolean), url: form.url } });
        toast.success('Saved', { detail: form.kind === 'synonym' ? `Searching “${form.term}” also finds ${form.words}.` : `Searching “${form.term}” goes to ${form.url}.` });
        setForm({ term: '', kind: 'synonym', words: '', url: '' });
        load();
      } catch (err: any) { toast.error('Not saved', { detail: err.message }); }
    });
  };
  const remove = (r: Rule) => run(async () => {
    try { await rpc('commerce', 'search_rule_delete', { p_id: r.id }); load(); } catch (err: any) { toast.error('Not removed', { detail: err.message }); }
  });
  const fix = (term: string) => { setForm({ term, kind: 'synonym', words: '', url: '' }); document.getElementById('search-rule-form')?.scrollIntoView({ behavior: 'smooth', block: 'center' }); };

  const head = (
    <div className="page-head">
      <div>
        <h1>Search</h1>
        <p className="muted">What shoppers look for in your web shop, and how to make sure they find it.</p>
      </div>
    </div>
  );
  if (error) return <div className="stack"><ShopNav />{head}<ErrorNotice title="Search didn’t load" message={error} onRetry={load} /></div>;
  if (!data) return <div className="stack"><ShopNav />{head}<SkeletonTable rows={5} columns={3} /></div>;

  return (
    <div className="stack">
      <ShopNav />
      {head}
      <Attention clear="Every search finds something." items={[
        data.missing.length > 0 && { label: `${data.missing.length} ${data.missing.length === 1 ? 'search finds' : 'searches find'} nothing`, onClick: () => document.getElementById('no-results')?.scrollIntoView({ behavior: 'smooth' }), cta: 'Fix', tone: 'warn' }
      ]} />
      <div className="stats">
        <Stat label="Searches" value={data.total} />
        <Stat label="Different words" value={data.top.length} />
        <Stat label="Finding nothing" value={data.missing.length} tone={data.missing.length ? 'warn' : 'good'} />
        <Stat label="Rules" value={data.rules.length} />
      </div>

      <section className="card stack" id="search-rule-form">
        <h2 style={{ margin: 0, fontSize: 18 }}>Add a rule</h2>
        <form onSubmit={save} className="form-grid">
          <label>When a shopper searches<input required maxLength={60} value={form.term} onChange={(e) => setForm({ ...form, term: e.target.value })} placeholder="tee" disabled={!canEdit} /></label>
          <label>Then<select value={form.kind} onChange={(e) => setForm({ ...form, kind: e.target.value as Rule['kind'] })} disabled={!canEdit}>
            <option value="synonym">Also look for these words</option><option value="redirect">Go straight to a page</option>
          </select></label>
          {form.kind === 'synonym'
            ? <label style={{ gridColumn: '1 / -1' }}>Words that mean the same, with commas<input required value={form.words} onChange={(e) => setForm({ ...form, words: e.target.value })} placeholder="t-shirt, tshirt, top" disabled={!canEdit} /></label>
            : <label style={{ gridColumn: '1 / -1' }}>Page address<input required value={form.url} onChange={(e) => setForm({ ...form, url: e.target.value })} placeholder="/shop/myshop/c/sale or https://..." disabled={!canEdit} /></label>}
          {canEdit && <div><button type="submit" className="primary" disabled={busy}>Save rule</button></div>}
        </form>
        {data.rules.length > 0 && (
          <div className="table-wrap">
            <table>
              <thead><tr><th>Search</th><th>Rule</th><th /></tr></thead>
              <tbody>{data.rules.map((r) => (
                <tr key={r.id}>
                  <td><strong>{r.term}</strong></td>
                  <td>{r.kind === 'synonym' ? <>Also finds {r.words.join(', ')}</> : <>Goes to {r.url}</>}</td>
                  <td>{canEdit && <button type="button" onClick={() => remove(r)} disabled={busy}>Remove</button>}</td>
                </tr>
              ))}</tbody>
            </table>
          </div>
        )}
      </section>

      <section className="card stack" id="no-results">
        <h2 style={{ margin: 0, fontSize: 18 }}>Searches that find nothing</h2>
        {data.missing.length === 0 ? <p className="muted" style={{ margin: 0 }}>None right now.</p> : (
          <div className="table-wrap">
            <table>
              <thead><tr><th>Search</th><th>Times with no results</th><th>Last</th><th /></tr></thead>
              <tbody>{data.missing.map((t) => (
                <tr key={t.term}><td><strong>{t.term}</strong></td><td>{t.no_results}</td><td>{new Date(t.last_at).toLocaleDateString()}</td>
                  <td>{canEdit && <button type="button" onClick={() => fix(t.term)}>Add a rule</button>}</td></tr>
              ))}</tbody>
            </table>
          </div>
        )}
        <p className="muted small" style={{ margin: 0 }}>If you sell it under another name, add a rule. If you don’t sell it, it may be worth stocking.</p>
      </section>

      <section className="card stack">
        <h2 style={{ margin: 0, fontSize: 18 }}>Top searches</h2>
        {data.top.length === 0 ? <EmptyState compact icon="search" title="No searches yet" line="Searches show here as shoppers use the search box on your shop." /> : (
          <div className="table-wrap">
            <table>
              <thead><tr><th>Search</th><th>Times</th><th>Results last time</th></tr></thead>
              <tbody>{data.top.map((t) => <tr key={t.term}><td>{t.term}</td><td>{t.searches}</td><td>{t.last_results ?? '-'}</td></tr>)}</tbody>
            </table>
          </div>
        )}
      </section>
    </div>
  );
}
