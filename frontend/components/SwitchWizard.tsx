import Link from 'next/link';
import { ChangeEvent, useEffect, useMemo, useState } from 'react';
import { celebrate } from '@/components/Celebrate';
import ErrorNotice from '@/components/ErrorNotice';
import Icon from '@/components/Icon';
import { toast } from '@/components/Toast';
import { api, ApiError, formatDate, money, today } from '@/lib/api';
import { parseCsv } from '@/lib/csv';
import { currentTenantId, rpc } from '@/lib/db';
import { getSupabase } from '@/lib/supabase';
import {
  AccountPlan, autoMap, buildPlan, ExistingAccount, fieldList, readFileRows, sampleFor,
  scoreMapping, SOURCES, SourceId, SwitchFile, Target, TARGETS
} from '@/lib/switching';
import useSubmit from '@/lib/useSubmit';
import { readXlsx } from '@/lib/xlsx';
import s from '@/styles/settings.module.css';
import { confirmDialog } from '@/components/ConfirmDialog';
import BalanceProof, { type Proof } from '@/components/BalanceProof';

// Switch from another system in one go: drop every export from QuickBooks, Xero, Sage, Tally, Odoo
// or a spreadsheet, check what each file is and which column is which (rules first, Claude for the
// ones the rules aren't sure of), look over the preview with every problem flagged, then import it
// all in one transaction. Each import can be undone as a whole.

type PastImport = { id: string; source: string; cutover_date: string; created_at: string; summary: any; undone_at: string | null; undo_summary: any };
type NewMatched = { new: number; matched: number };
type NewKept = { new: number; kept: number };
type Preview = {
  customers: NewMatched; vendors: NewMatched; items: NewMatched; invoices: NewKept; bills: NewKept;
  account_links: Record<string, string>;
  replaces_opening: { id: string; cutover_date: string; created_at: string } | null;
};

const MAX_ROWS = 20000;
const TYPES = ['asset', 'liability', 'equity', 'revenue', 'expense'];
const TYPE_LABEL: Record<string, string> = { asset: 'Asset', liability: 'Liability', equity: 'Equity', revenue: 'Income', expense: 'Expense' };

const readAny = async (file: File): Promise<string[][]> => {
  if (/\.xlsx$/i.test(file.name)) return readXlsx(file);
  if (/\.xls$/i.test(file.name)) throw new Error(`${file.name} is an old .xls file. Open it and save as .xlsx or CSV.`);
  return parseCsv(await file.text());
};

const askClaude = async (files: SwitchFile[], source: string) => {
  const [{ data }, tenant] = await Promise.all([getSupabase().auth.getSession(), currentTenantId()]);
  const response = await fetch('/api/switching/map', {
    method: 'POST',
    headers: { 'Content-Type': 'application/json', Authorization: `Bearer ${data.session?.access_token || ''}` },
    body: JSON.stringify({ tenant, source, files: files.map((f) => sampleFor(f)) })
  });
  const json = await response.json().catch(() => null);
  if (!response.ok) throw new ApiError(json?.error || 'Claude couldn’t look at the files', response.status);
  return (json?.files || []) as { index: number; target: Target | null; mapping: Record<string, number> }[];
};

export default function SwitchWizard() {
  const [source, setSource] = useState<SourceId>('quickbooks');
  const [cutover, setCutover] = useState(today());
  const [files, setFiles] = useState<SwitchFile[]>([]);
  const [existing, setExisting] = useState<ExistingAccount[]>([]);
  const [overrides, setOverrides] = useState<Record<string, Partial<AccountPlan>>>({});
  const [open, setOpen] = useState<string | null>(null);
  const [error, setError] = useState('');
  const [note, setNote] = useState('');
  const [thinking, setThinking] = useState(false);
  const [done, setDone] = useState<{ id: string; summary: any } | null>(null);
  const [proof, setProof] = useState<Proof | null>(null);
  const [proofFor, setProofFor] = useState<string | null>(null);
  const [past, setPast] = useState<PastImport[]>([]);
  const [links, setLinks] = useState<Record<string, string>>({});
  const [preview, setPreview] = useState<Preview | null>(null);
  const [suggested, setSuggested] = useState<SourceId | null>(null);
  const { busy, run } = useSubmit();
  const sourceInfo = SOURCES.find((x) => x.id === source) || SOURCES[0];

  const loadPast = () => rpc<PastImport[]>('public', 'switch_imports_list').then(setPast).catch(() => undefined);
  const loadAccounts = () => api.get('/api/accounting/accounts')
    .then((rows: any[]) => setExisting(rows.map((a) => ({ code: String(a.code), name: String(a.name), type: String(a.type) }))))
    .catch((err: any) => setError(`Could not read your chart of accounts: ${err.message}`));

  useEffect(() => { loadAccounts(); loadPast(); }, []);

  const plan = useMemo(() => (files.length ? buildPlan(files, { source, cutover, existing, overrides, links }) : null), [files, source, cutover, existing, overrides, links]);

  // What the database would match from earlier runs or records already in ErpJoy, before anything is saved
  useEffect(() => {
    if (!plan) { setPreview(null); return; }
    let live = true;
    const timer = setTimeout(() => {
      rpc<Preview>('public', 'switch_import_preview', { p_source: sourceInfo.label, p_payload: plan.payload })
        .then((p) => {
          if (!live) return;
          setPreview(p);
          const next = p?.account_links || {};
          setLinks((had) => (JSON.stringify(had) === JSON.stringify(next) ? had : next));
        })
        .catch(() => { if (live) setPreview(null); });
    }, 400);
    return () => { live = false; clearTimeout(timer); };
  // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [plan, source]);
  const errors = plan?.problems.filter((p) => p.severity === 'error') || [];
  const warnings = plan?.problems.filter((p) => p.severity === 'warning') || [];

  const matchWithClaude = async (list: SwitchFile[], quiet: boolean) => {
    const unsure = list.filter((f) => f.mappedBy !== 'you' && (!f.target || f.confidence < 1));
    if (!unsure.length) { if (!quiet) setNote('Every file is already fully matched.'); return list; }
    setThinking(true);
    try {
      const answers = await askClaude(unsure, sourceInfo.label);
      const byId = new Map(answers.map((a) => [unsure[a.index]?.id, a]));
      const next = list.map((f) => {
        const a = byId.get(f.id);
        if (!a || !a.target) return f;
        const confidence = scoreMapping(a.target, a.mapping);
        // Claude's answer is used only when it covers at least as much as the rules did
        if (a.target === f.target && confidence < f.confidence) return f;
        return { ...f, target: a.target, mapping: a.mapping, confidence, mappedBy: 'claude' as const };
      });
      setNote(`Claude looked at ${unsure.length} file${unsure.length === 1 ? '' : 's'}. Check the matches below.`);
      return next;
    } catch (err: any) {
      if (!quiet || err?.status !== 501) setNote(err.message || 'Claude couldn’t look at the files; the rule-based matches are kept.');
      return list;
    } finally {
      setThinking(false);
    }
  };

  const addFiles = async (event: ChangeEvent<HTMLInputElement>) => {
    const picked = Array.from(event.target.files || []);
    event.target.value = '';
    if (!picked.length) return;
    setError('');
    setNote('');
    setDone(null);
    const read: SwitchFile[] = [];
    for (const file of picked) {
      try {
        const rows = await readAny(file);
        if (!rows.length) throw new Error(`${file.name} is empty.`);
        if (rows.length > MAX_ROWS) throw new Error(`${file.name} has ${rows.length.toLocaleString()} rows. Split it into files of up to ${MAX_ROWS.toLocaleString()} rows.`);
        read.push(readFileRows(`${Date.now()}-${read.length}-${file.name}`, file.name, rows));
      } catch (err: any) {
        setError(err.message || `${file.name} could not be read. Save it as CSV or .xlsx and try again.`);
      }
    }
    const next = await matchWithClaude([...files, ...read], true);
    setFiles(next);
  };

  const setTarget = (id: string, target: Target | '') => setFiles((list) => list.map((f) => {
    if (f.id !== id) return f;
    if (!target) return { ...f, target: null, mapping: {}, confidence: 0, mappedBy: 'you' };
    const { mapping, confidence } = autoMap(target, f.headers);
    return { ...f, target, mapping, confidence, mappedBy: 'you' };
  }));
  const setColumn = (id: string, key: string, column: number) => setFiles((list) => list.map((f) => {
    if (f.id !== id || !f.target) return f;
    const mapping = { ...f.mapping, [key]: column };
    return { ...f, mapping, confidence: scoreMapping(f.target, mapping), mappedBy: 'you' };
  }));
  const remove = (id: string) => setFiles((list) => list.filter((f) => f.id !== id));
  const override = (key: string, change: Partial<AccountPlan>) => setOverrides((o) => ({ ...o, [key]: { ...o[key], ...change } }));

  const startOver = () => { setFiles([]); setOverrides({}); setNote(''); setError(''); setDone(null); };

  const importAll = () => run(async () => {
    if (!plan?.canImport) return;
    setError('');
    try {
      const result = await rpc<{ id: string; summary: any }>('public', 'switch_import_run', {
        p_source: sourceInfo.label, p_cutover: cutover, p_payload: plan.payload
      });
      setDone(result);
      // Keep the old trial balance with the import and compare it with our books on the switch date
      setProof(null);
      if (plan.payload.opening.length) {
        rpc<Proof>('public', 'switch_import_proof', { p_import: result.id, p_old: plan.payload.opening }).then(setProof).catch(() => setProof(null));
      }
      setFiles([]);
      setOverrides({});
      loadPast();
      loadAccounts();
      toast.success('You’ve switched', { detail: 'Everything came over in one go. You can undo it from this page.' });
      setTimeout(() => celebrate({}), 120);
    } catch (err: any) {
      setError(`${err.message} Nothing was imported, so you can fix this and try again.`);
    }
  });

  const undo = (item: PastImport | { id: string }) => run(async () => {
    if (!(await confirmDialog('Undo this whole import? Its invoices and bills are voided, the opening balances are reversed, and the records it added are removed or switched off.'))) return;
    setError('');
    try {
      const r = await rpc<any>('public', 'switch_import_undo', { p_import: item.id });
      toast.success('Import undone', { detail: `${r.voided} documents voided, ${r.deleted} records removed, ${r.switched_off} switched off.` });
      if (done?.id === item.id) setDone(null);
      loadPast();
      loadAccounts();
    } catch (err: any) {
      setError(err.message);
    }
  });

  // Each count, with what the database says is already in ErpJoy (matched, not added again)
  const already = (n?: NewMatched | NewKept) => (n ? ('matched' in n ? n.matched : n.kept) : 0);
  const counts = plan ? [
    ['Accounts to add', plan.payload.accounts.length, 0, ''],
    ['Customers', plan.payload.customers.length, already(preview?.customers), 'already in ErpJoy'],
    ['Vendors', plan.payload.vendors.length, already(preview?.vendors), 'already in ErpJoy'],
    ['Items', plan.payload.items.length, already(preview?.items), 'already in ErpJoy'],
    ['Open invoices', plan.payload.invoices.length, already(preview?.invoices), 'brought over before'],
    ['Unpaid bills', plan.payload.bills.length, already(preview?.bills), 'brought over before']
  ] as [string, number, number, string][] : [];
  const balanced = plan ? Math.abs(plan.totals.debit - plan.totals.credit) < 0.005 : false;

  return (
    <div className="stack">
      <ErrorNotice title="Import stopped" message={error} />

      <div className="card stack">
        <div>
          <h2 style={{ margin: 0 }}>1. Where are you coming from?</h2>
          <p className="muted small" style={{ margin: '4px 0 0' }}>{sourceInfo.howTo}</p>
        </div>
        <div className="form-grid">
          <label>From
            <select value={source} disabled={busy} onChange={(e) => setSource(e.target.value as SourceId)}>
              {SOURCES.map(({ id, label }) => <option key={id} value={id}>{label}</option>)}
            </select>
          </label>
          <label title="Opening balances, open invoices and unpaid bills are dated this day. Use the trial balance from the day before.">Switching on
            <input type="date" value={cutover} disabled={busy} onChange={(e) => setCutover(e.target.value)} />
          </label>
        </div>
        <label className={s.drop}>
          <Icon name="import" size={22} />
          <strong style={{ color: 'var(--text)' }}>{files.length ? `${files.length} file${files.length === 1 ? '' : 's'} added. Add more` : 'Choose your export files'}</strong>
          <span className="small">CSV or Excel (.xlsx). Pick several at once: trial balance, chart of accounts, customers, vendors, items, open invoices, unpaid bills.</span>
          <input type="file" multiple accept=".csv,.xlsx,text/csv,application/vnd.openxmlformats-officedocument.spreadsheetml.sheet" disabled={busy || thinking} onChange={addFiles} />
        </label>
        {thinking && <p className="muted small" aria-live="polite">Claude is reading the headers and first rows of the files it wasn’t sure about…</p>}
        {note && !thinking && <p className="muted small" aria-live="polite">{note}</p>}
      </div>

      {files.length > 0 && (
        <div className="card stack">
          <div className="row-actions" style={{ justifyContent: 'space-between' }}>
            <div>
              <h2 style={{ margin: 0 }}>2. Check what each file is</h2>
              <p className="muted small" style={{ margin: '4px 0 0' }}>Open a file to see or change which column holds what.</p>
            </div>
            <button disabled={busy || thinking} onClick={async () => setFiles(await matchWithClaude(files, false))}>{thinking ? 'Asking Claude…' : 'Ask Claude to match'}</button>
          </div>
          <div className="table-wrap">
            <table>
              <thead><tr><th>File</th><th>What it is</th><th className="num">Rows</th><th>Matched</th><th /></tr></thead>
              <tbody>
                {files.map((f) => (
                  <FileRow key={f.id} file={f} open={open === f.id} busy={busy}
                    onToggle={() => setOpen(open === f.id ? null : f.id)}
                    onTarget={(t) => setTarget(f.id, t)} onColumn={(k, c) => setColumn(f.id, k, c)} onRemove={() => remove(f.id)} />
                ))}
              </tbody>
            </table>
          </div>
        </div>
      )}

      {plan && (
        <div className="card stack">
          <div>
            <h2 style={{ margin: 0 }}>3. Preview</h2>
            <p className="muted small" style={{ margin: '4px 0 0' }}>Nothing is saved until you import. Then it all goes in at once, or not at all.</p>
          </div>

          <div className="stats">
            <div className="card">
              <div className="stat-label">Trial balance</div>
              <div className="stat-value">{money(plan.totals.debit)}</div>
              <div className="small muted">{plan.payload.opening.length ? (balanced ? 'Debits equal credits' : `Credits ${money(plan.totals.credit)}`) : 'No trial balance yet'}</div>
            </div>
            <div className="card">
              <div className="stat-label">Owed to you</div>
              <div className="stat-value">{money(plan.totals.receivables)}</div>
              <div className="small muted">{plan.payload.invoices.length} open invoices, {money(plan.totals.invoices)}</div>
            </div>
            <div className="card">
              <div className="stat-label">You owe</div>
              <div className="stat-value">{money(plan.totals.payables)}</div>
              <div className="small muted">{plan.payload.bills.length} unpaid bills, {money(plan.totals.bills)}</div>
            </div>
          </div>
          <div className="stats">
            {counts.map(([label, n, matched, what]) => (
              <div className="card" key={label}>
                <div className="stat-label">{label}</div>
                <div className="stat-value">{n.toLocaleString()}</div>
                {matched > 0 && <div className="small muted">{matched.toLocaleString()} {what}, matched not added</div>}
              </div>
            ))}
          </div>
          {preview?.replaces_opening && plan.payload.opening.length > 0 && (
            <p className="small" style={{ margin: 0 }}>
              <span className="badge pending">Re-run</span>{' '}
              You brought opening balances from {sourceInfo.label} on {formatDate(preview.replaces_opening.created_at)} (switch date {formatDate(preview.replaces_opening.cutover_date)}).
              Importing this trial balance replaces them: the earlier opening entry is reversed on its own date, so nothing is counted twice.
            </p>
          )}

          {(errors.length > 0 || warnings.length > 0) && (
            <div className="stack" style={{ gap: 6 }}>
              <h3 style={{ margin: 0 }}>{errors.length ? `${errors.length} to fix before importing` : 'Worth a look'}{errors.length && warnings.length ? `, ${warnings.length} to check` : ''}</h3>
              <ul style={{ margin: 0, paddingLeft: 18 }}>
                {[...errors, ...warnings].slice(0, 60).map((p, i) => (
                  <li key={i} className="small">
                    <span className={`badge ${p.severity === 'error' ? 'failed' : 'pending'}`}>{p.severity === 'error' ? 'Fix' : 'Check'}</span>{' '}
                    {p.file && <strong>{p.file}{p.row ? `, row ${p.row}` : ''}: </strong>}{p.message}
                  </li>
                ))}
              </ul>
            </div>
          )}

          {plan.accounts.length > 0 && (
            <>
              <h3 style={{ margin: 0 }}>Where each account goes</h3>
              <div className="table-wrap">
                <table>
                  <thead><tr><th>In {sourceInfo.label}</th><th>Type</th><th>In ErpJoy</th><th className="num">Opening balance</th></tr></thead>
                  <tbody>
                    {plan.accounts.map((a) => {
                      const line = plan.payload.opening.find((l) => l.code === a.code);
                      const share = a.action === 'existing' && plan.accounts.filter((x) => x.code === a.code).length > 1;
                      return (
                        <tr key={a.key}>
                          <td className="wrap">{a.sourceCode ? `${a.sourceCode} · ` : ''}{a.name}{a.sourceType ? <div className="small muted">{a.sourceType}</div> : null}</td>
                          <td>
                            {a.action === 'create' ? (
                              <select value={a.type || ''} disabled={busy} onChange={(e) => override(a.key, { type: e.target.value, isCash: e.target.value === 'asset' && a.isCash })}>
                                <option value="">Choose…</option>
                                {TYPES.map((t) => <option key={t} value={t}>{TYPE_LABEL[t]}</option>)}
                              </select>
                            ) : TYPE_LABEL[a.type || ''] || a.type}
                          </td>
                          <td>
                            <div className="row-actions" style={{ justifyContent: 'flex-start', flexWrap: 'nowrap' }}>
                              <select value={a.action === 'existing' ? a.code : '__new'} disabled={busy}
                                onChange={(e) => {
                                  const v = e.target.value;
                                  if (v === '__new') override(a.key, { action: 'create', code: a.sourceCode && !existing.some((x) => x.code === a.sourceCode) ? a.sourceCode : '', reason: 'New account' });
                                  else { const to = existing.find((x) => x.code === v); override(a.key, { action: 'existing', code: v, type: to?.type || a.type, reason: 'Chosen by you' }); }
                                }}>
                                <option value="__new">New account</option>
                                {existing.map((x) => <option key={x.code} value={x.code}>{x.code} {x.name}</option>)}
                              </select>
                              {a.action === 'create' && (
                                <input aria-label={`Code for ${a.name}`} style={{ width: 90 }} value={a.code} disabled={busy} onChange={(e) => override(a.key, { code: e.target.value.trim() })} />
                              )}
                            </div>
                            <div className="small muted">{a.reason}{share ? ', combined with the others going here' : ''}</div>
                          </td>
                          <td className="num">{line ? money(line.debit - line.credit) : <span className="muted">—</span>}</td>
                        </tr>
                      );
                    })}
                  </tbody>
                </table>
              </div>
              <p className="muted small" style={{ margin: 0 }}>Balances are debit positive, credit negative, and combined per ErpJoy account. Open invoices and bills come in dated the switch day, each noting its original number and date.</p>
            </>
          )}

          <div className="row-actions" style={{ justifyContent: 'flex-start' }}>
            <button className="primary" disabled={busy || thinking || !plan.canImport} onClick={importAll}>
              {busy ? 'Importing…' : errors.length ? `Fix ${errors.length} problem${errors.length === 1 ? '' : 's'} first` : 'Import everything'}
            </button>
            <button disabled={busy} onClick={startOver}>Start over</button>
          </div>
        </div>
      )}

      {done && (
        <div className="card stack">
          <h2 style={{ margin: 0 }}>Switched. Welcome to ErpJoy.</h2>
          <div className="table-wrap">
            <table>
              <thead><tr><th>What</th><th className="num">Added</th><th className="num">Matched, already here</th><th /></tr></thead>
              <tbody>
                {[
                  ['Accounts', done.summary.accounts, done.summary.accounts_kept, '/dashboard/accounting/accounts'],
                  ['Customers', done.summary.customers, done.summary.customers_kept, '/dashboard/accounting/customers'],
                  ['Vendors', done.summary.vendors, done.summary.vendors_kept, '/dashboard/accounting/vendors'],
                  ['Items', done.summary.items, done.summary.items_kept, '/dashboard/inventory'],
                  [`Open invoices${done.summary.invoices_total ? ` (${money(done.summary.invoices_total)})` : ''}`, done.summary.invoices, done.summary.invoices_kept, '/dashboard/accounting'],
                  [`Unpaid bills${done.summary.bills_total ? ` (${money(done.summary.bills_total)})` : ''}`, done.summary.bills, done.summary.bills_kept, '/dashboard/accounting/bills']
                ].map(([label, added, kept, href]) => (
                  <tr key={String(href)}>
                    <td>{label}</td>
                    <td className="num">{Number(added || 0).toLocaleString()}</td>
                    <td className="num">{Number(kept || 0).toLocaleString()}</td>
                    <td><Link href={String(href)}>Open</Link></td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
          <p className="muted small" style={{ margin: 0 }}>
            {done.summary.opening_total ? `Opening balances of ${money(done.summary.opening_total)} on each side were posted as one journal dated ${formatDate(cutover)}.` : 'No opening balances were posted.'}
            {done.summary.replaced?.length ? ' The opening balances from your earlier import were replaced, not added to.' : ''}
            {done.summary.items_repriced ? ` ${done.summary.items_repriced} item price${done.summary.items_repriced === 1 ? ' was' : 's were'} updated from the new file.` : ''}
            {' '}Run it again any time with newer files: what came over before is matched, not doubled.
          </p>
          {proof && <BalanceProof importId={done.id} initial={proof} />}
          <div className="row-actions" style={{ justifyContent: 'flex-start' }}>
            <Link className="button primary" href="/dashboard/brain/audit?run=1">Get your free AI staff audit</Link>
            <Link className="button" href="/dashboard/accounting/trial-balance">Check the trial balance</Link>
            <button disabled={busy} onClick={() => undo(done)}>Undo this import</button>
          </div>
        </div>
      )}

      {past.length > 0 && (
        <div className="card stack">
          <h2 style={{ margin: 0 }}>Earlier switches</h2>
          <div className="table-wrap">
            <table>
              <thead><tr><th>From</th><th>Switch date</th><th>Imported</th><th>What came over</th><th /></tr></thead>
              <tbody>
                {past.map((p) => (
                  <tr key={p.id}>
                    <td>{p.source}</td>
                    <td>{formatDate(p.cutover_date)}</td>
                    <td>{formatDate(p.created_at)}</td>
                    <td className="wrap small">
                      {p.summary?.accounts ?? 0} accounts, {p.summary?.customers ?? 0} customers, {p.summary?.vendors ?? 0} vendors, {p.summary?.items ?? 0} items, {p.summary?.invoices ?? 0} invoices, {p.summary?.bills ?? 0} bills
                    </td>
                    <td>{p.undone_at ? <span className="badge">Undone {formatDate(p.undone_at)}</span> : <>
                      <button className="small ghost" onClick={() => setProofFor(proofFor === p.id ? null : p.id)}>Check balances</button>{' '}
                      <button className="small" disabled={busy} onClick={() => undo(p)}>Undo</button></>}</td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
          {proofFor && <BalanceProof key={proofFor} importId={proofFor} />}
        </div>
      )}
    </div>
  );
}

function FileRow({ file, open, busy, onToggle, onTarget, onColumn, onRemove }: {
  file: SwitchFile; open: boolean; busy: boolean;
  onToggle: () => void; onTarget: (t: Target | '') => void; onColumn: (key: string, column: number) => void; onRemove: () => void;
}) {
  const percent = Math.round(file.confidence * 100);
  const by = file.mappedBy === 'claude' ? 'by Claude' : file.mappedBy === 'you' ? 'by you' : 'by rules';
  return (
    <>
      <tr>
        <td className="wrap"><button type="button" className="link" onClick={onToggle} aria-expanded={open}>{file.name}</button></td>
        <td>
          <select value={file.target || ''} disabled={busy} onChange={(e) => onTarget(e.target.value as Target | '')} aria-label={`What ${file.name} is`}>
            <option value="">Not sure, skip it</option>
            {TARGETS.map(({ id, label }) => <option key={id} value={id}>{label}</option>)}
          </select>
        </td>
        <td className="num">{file.body.length.toLocaleString()}</td>
        <td><span className={`badge ${percent === 100 ? 'done' : percent >= 60 ? 'pending' : 'failed'}`}>{file.target ? `${percent}% ${by}` : 'Unknown'}</span></td>
        <td><button type="button" className="small" disabled={busy} onClick={onRemove} aria-label={`Remove ${file.name}`}>Remove</button></td>
      </tr>
      {open && file.target && (
        <tr>
          <td colSpan={5}>
            <div className="form-grid">
              {fieldList(file.target).map(({ key, label, required }) => (
                <label key={key}>{label}{required ? ' *' : ''}
                  <select value={file.mapping[key] ?? -1} disabled={busy} onChange={(e) => onColumn(key, Number(e.target.value))}>
                    <option value={-1}>Not in this file</option>
                    {file.headers.map((h, i) => <option key={i} value={i}>{h || `Column ${i + 1}`}</option>)}
                  </select>
                </label>
              ))}
            </div>
            <div className="table-wrap" style={{ marginTop: 8 }}>
              <table>
                <thead><tr>{file.headers.map((h, i) => <th key={i}>{h || `Column ${i + 1}`}</th>)}</tr></thead>
                <tbody>{file.body.slice(0, 5).map((r, i) => <tr key={i}>{file.headers.map((_, c) => <td key={c} className="wrap">{r[c]}</td>)}</tr>)}</tbody>
              </table>
            </div>
          </td>
        </tr>
      )}
    </>
  );
}
