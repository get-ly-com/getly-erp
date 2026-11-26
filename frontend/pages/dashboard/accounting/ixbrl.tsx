import { useCallback, useEffect, useMemo, useState } from 'react';
import ErrorNotice from '@/components/ErrorNotice';
import EmptyState from '@/components/EmptyState';
import Segmented from '@/components/ui/Segmented';
import k from '@/styles/accounting.module.css';
import FieldError from '@/components/FieldError';
import AccountingNav from '@/components/AccountingNav';
import AppShell from '@/components/AppShell';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { formatDate, money, today } from '@/lib/api';
import { rpc } from '@/lib/db';
import { buildIxbrl, esefPackage, type Context, type ContextKey, type Entity, type Fact } from '@/lib/ixbrl';
import useSubmit from '@/lib/useSubmit';

export default function Ixbrl() {
  return <AppShell><Report /></AppShell>;
}

type Account = { account_id: string; code: string; name: string; type: string; concept: string | null; suggested: string | null;
  is_override: boolean; balance: number; movement: number };
type Issue = { severity: 'error' | 'warning'; code: string; message: string; account_id?: string };
type Data = {
  entity: Entity & { period_start: string | null; period_end: string | null };
  contexts: Record<ContextKey, Context>; facts: Fact[]; accounts: Account[]; issues: Issue[];
  concepts: { concept: string; label: string; statement: string; balance: string }[];
};

const yearStart = () => `${today().slice(0, 4)}-01-01`;
const yearEnd = () => `${today().slice(0, 4)}-12-31`;

function download(name: string, data: BlobPart, type: string) {
  const url = URL.createObjectURL(new Blob([data], { type }));
  const a = document.createElement('a');
  a.href = url; a.download = name; a.click();
  setTimeout(() => URL.revokeObjectURL(url), 1000);
}

function Report() {
  const [from, setFrom] = useState(yearStart());
  const [to, setTo] = useState(yearEnd());
  const [data, setData] = useState<Data | null>(null);
  const [form, setForm] = useState({ lei: '', legal_name: '', country: '', currency: '', decimals: 0, framework: 'esef' });
  const [filter, setFilter] = useState('');
  const [tagView, setTagView] = useState<'all' | 'untagged' | 'override'>('all');
  const [error, setError] = useState('');
  const [preview, setPreview] = useState(false);
  const { busy, run } = useSubmit();

  const load = useCallback(async () => {
    try {
      const d = await rpc<Data>('accounting', 'ixbrl_facts', { p_from: from, p_to: to });
      setData(d);
      setForm({ lei: d.entity.lei || '', legal_name: d.entity.legal_name || '', country: d.entity.country || '',
        currency: d.entity.currency || '', decimals: d.entity.decimals ?? 0, framework: d.entity.framework || 'esef' });
      setError('');
    } catch (err: any) {
      setError(err.message);
    }
  }, [from, to]);

  useEffect(() => { load(); }, [load]);

  const saveEntity = () => run(async () => {
    try {
      await rpc('accounting', 'save_ixbrl_entity', {
        p_lei: form.lei, p_legal_name: form.legal_name, p_country: form.country, p_currency: form.currency,
        p_decimals: Number(form.decimals), p_framework: form.framework, p_period_start: from, p_period_end: to });
      toast.success('Entity details saved');
      await load();
    } catch (err: any) { setError(err.message); }
  });

  const saveTag = (a: Account, concept: string) => run(async () => {
    try {
      await rpc('accounting', 'save_ixbrl_tag', { p_account: a.account_id, p_concept: concept });
      toast.success(`Tag updated for ${a.code}`);
      await load();
    } catch (err: any) { setError(err.message); }
  });

  const xhtml = useMemo(() => {
    if (!data) return '';
    return buildIxbrl({ entity: { ...data.entity, ...form, decimals: Number(form.decimals), framework: form.framework as Entity['framework'] },
      contexts: data.contexts, facts: data.facts });
  }, [data, form]);

  if (!data) {
    return <div className="stack"><AccountingNav />{error ? <ErrorNotice title="iXBRL report didn’t load" message={error} onRetry={() => { load(); }} /> : <SkeletonTable rows={8} columns={4} />}</div>;
  }

  const errors = data.issues.filter((i) => i.severity === 'error');
  const warnings = data.issues.filter((i) => i.severity === 'warning');
  const fileBase = `${form.lei || 'entity'}-${to}-en`;
  const isUntagged = (a: Account) => !a.concept && (a.balance !== 0 || a.movement !== 0);
  const inTagView = (a: Account, v: string) => v === 'all' ? true : v === 'untagged' ? isUntagged(a) : a.is_override;
  const tc = (v: string) => data.accounts.filter((a) => inTagView(a, v)).length;
  const accounts = data.accounts.filter((a) => inTagView(a, tagView) && (!filter || `${a.code} ${a.name} ${a.concept || ''}`.toLowerCase().includes(filter.toLowerCase())));

  const downloadXhtml = () => { download(`${fileBase}.xhtml`, xhtml, 'application/xhtml+xml'); toast.success('iXBRL file downloaded'); };
  const downloadZip = () => {
    const pkg = esefPackage(form.lei || 'entity', to, xhtml);
    download(pkg.filename, pkg.bytes as BlobPart, 'application/zip');
    toast.success('Report package downloaded');
  };

  return (
    <div className="stack">
      <AccountingNav />
      <div className="page-head">
        <div>
          <h1>iXBRL statutory report</h1>
          <p className="muted">Digital financial statements tagged with the IFRS Accounting Taxonomy, for ESEF (EU) or HMRC and Companies House (UK) filing. Current period {formatDate(from)} to {formatDate(to)}, with the prior year as comparative.</p>
        </div>
        <div className="actions">
          <label>From <input type="date" value={from} onChange={(e) => setFrom(e.target.value)} /></label>
          <label>To <input type="date" value={to} onChange={(e) => setTo(e.target.value)} /></label>
        </div>
      </div>

      <ErrorNotice message={error} onRetry={() => { load(); }} />

      <div className="card">
        <h2>Entity information</h2>
        <div className="grid">
          <label>LEI (20 characters)<input value={form.lei} maxLength={20} onChange={(e) => setForm({ ...form, lei: e.target.value.toUpperCase() })} /></label>
          <label>Legal name<input value={form.legal_name} onChange={(e) => setForm({ ...form, legal_name: e.target.value })} /></label>
          <label>Country (ISO code, e.g. GB)<input value={form.country} maxLength={2} onChange={(e) => setForm({ ...form, country: e.target.value.toUpperCase() })} /></label>
          <label>Presentation currency<input value={form.currency} maxLength={3} onChange={(e) => setForm({ ...form, currency: e.target.value.toUpperCase() })} /></label>
          <label>Decimals
            <select value={form.decimals} onChange={(e) => setForm({ ...form, decimals: Number(e.target.value) })}>
              <option value={2}>2 (exact to cents)</option><option value={0}>0 (whole units)</option>
              <option value={-3}>-3 (rounded to thousands)</option><option value={-6}>-6 (rounded to millions)</option>
            </select></label>
          <label>Filing regime
            <select value={form.framework} onChange={(e) => setForm({ ...form, framework: e.target.value })}>
              <option value="esef">ESEF (EU, report package zip)</option><option value="uk">UK (HMRC / Companies House, single .xhtml)</option>
            </select></label>
        </div>
        <button type="button" disabled={busy} onClick={saveEntity}>Save entity details</button>
      </div>

      <div className={`card ${data.issues.length > 0 ? k.attention : ''}`} role={data.issues.length > 0 ? 'note' : undefined} aria-label={data.issues.length > 0 ? 'Needs attention' : undefined}>
        <h2>Validation</h2>
        {tc('untagged') > 0 && <p><b>{tc('untagged')}</b> {tc('untagged') === 1 ? 'account with a balance has' : 'accounts with a balance have'} no tag. <button type="button" className="link" onClick={() => setTagView('untagged')}>Show them</button></p>}
        {data.issues.length === 0 && <p>No problems found. The report is ready to download.</p>}
        {errors.length > 0 && <><h3>Must fix ({errors.length})</h3><ul>{errors.map((i, n) => <li key={n}><FieldError alert>{i.message}</FieldError></li>)}</ul></>}
        {warnings.length > 0 && <><h3>Check ({warnings.length})</h3><ul>{warnings.map((i, n) => <li key={n}>{i.message}</li>)}</ul></>}
      </div>

      <div className="card table-wrap">
        <h2>Tagging map</h2>
        <p className="muted">Each ledger account is tagged with an IFRS taxonomy concept. Suggestions come from the account code and name; change any tag to override it, or pick Default to go back to the suggestion.</p>
        <div className={k.listBar}>
          <label className={k.search}><span className="sr-only">Search accounts</span>
            <input type="search" placeholder="Search code, name or concept" value={filter} onChange={(e) => setFilter(e.target.value)} /></label>
          <Segmented label="Show accounts" size="sm" value={tagView} onChange={setTagView} options={[
            { value: 'all', label: `All ${tc('all')}` }, { value: 'untagged', label: `Untagged ${tc('untagged')}` }, { value: 'override', label: `Overridden ${tc('override')}` }]} />
        </div>
        <p className="sr-only" role="status" aria-live="polite">{`${accounts.length} ${accounts.length === 1 ? 'account' : 'accounts'}`}</p>
        {accounts.length === 0 ? <EmptyState compact icon="search" title="No accounts match" line="Try another search or filter." action={{ label: 'Clear filters', onClick: () => { setFilter(''); setTagView('all'); } }} /> : (
        <table className={k.collapse}>
          <thead><tr><th>Account</th><th className={k.lo}>Type</th><th className="num">Balance at {formatDate(to)}</th><th>Concept</th><th className={k.lo}>Suggested</th></tr></thead>
          <tbody>
            {accounts.map((a) => (
              <tr key={a.account_id}>
                <td>{a.code} {a.name}</td>
                <td className={`muted ${k.lo}`}>{a.type}</td>
                <td className="num">{money(a.balance)}</td>
                <td>
                  <select aria-label={`Tag for ${a.code} ${a.name}`} disabled={busy} value={a.is_override ? (a.concept || 'ifrs-full:None') : ''} onChange={(e) => saveTag(a, e.target.value)}>
                    <option value="">Default{a.suggested ? ` (${a.suggested.replace('ifrs-full:', '')})` : ''}</option>
                    {data.concepts.map((c) => <option key={c.concept} value={c.concept}>{c.label} ({c.balance})</option>)}
                    <option value="ifrs-full:None">Do not tag</option>
                  </select>
                  {!a.concept && (a.balance !== 0 || a.movement !== 0) && <FieldError> Untagged</FieldError>}
                </td>
                <td className={`muted ${k.lo}`}>{a.suggested?.replace('ifrs-full:', '') || 'None'}</td>
              </tr>
            ))}
          </tbody>
        </table>
        )}
      </div>

      <div className="card">
        <h2>Download</h2>
        <p>The file is an Inline XBRL 1.1 XHTML document: a human-readable report with machine-readable tags, using the IFRS 2024 taxonomy entry point.</p>
        {form.framework === 'esef'
          ? <p className="muted">For ESEF, the filing is a zipped report package: a folder named after the LEI and period containing META-INF/reportPackage.json and reports/&lt;file&gt;.xhtml. National regulators also expect your own extension taxonomy and anchoring for any extension concepts, and the package must be signed if your regulator requires it. This report uses base IFRS concepts only.</p>
          : <p className="muted">For HMRC and Companies House, submit the single .xhtml file. UK filings normally also tag entity details with the FRC taxonomy (bus: concepts); add those in your filing software if required.</p>}
        {errors.length > 0 && <FieldError block>Fix the problems in the validation panel before filing. You can still download a draft.</FieldError>}
        <div className="actions">
          <button type="button" className={errors.length === 0 ? 'primary' : undefined} onClick={downloadXhtml}>Download .xhtml</button>
          {form.framework === 'esef' && <button type="button" className="ghost" onClick={downloadZip}>Download ESEF package (.zip)</button>}
          <button type="button" className="ghost" onClick={() => setPreview(!preview)}>{preview ? 'Hide preview' : 'Show preview'}</button>
        </div>
        {preview && <iframe title="iXBRL preview" srcDoc={xhtml} sandbox="" style={{ width: '100%', height: 600, border: '1px solid var(--border)', background: 'var(--surface)' }} />}
      </div>
    </div>
  );
}
