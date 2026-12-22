import ErrorNotice from '@/components/ErrorNotice';
import Link from 'next/link';
import { useRouter } from 'next/router';
import { ChangeEvent, useCallback, useEffect, useMemo, useState } from 'react';
import AppShell from '@/components/AppShell';
import { toast } from '@/components/Toast';
import { api, today } from '@/lib/api';
import { DATE_FORMATS, downloadCsv, guessDateFormat, parseCsv, parseStatementDate } from '@/lib/csv';
import { rows as readRows, rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import { confirmDialog } from '@/components/ConfirmDialog';
import MigrationTieOut from '@/components/MigrationTieOut';

// Moving in from another system: AI reads the first rows of an export and suggests the mapping, the person checks
// it, then the database checks everything and imports in batches that can be undone. Simple lists can also go
// through /dashboard/import; this page adds opening balances, open invoices and bills, employees and undo.
// Rules live in supabase-migration-118-migration-import.sql; the AI call in accounting-service/migration-import.js.
export default function SetupImport() {
  return <AppShell><Migration /></AppShell>;
}

type Dataset = 'accounts' | 'trial_balance' | 'customers' | 'vendors' | 'items' | 'employees' | 'open_invoices' | 'open_bills';
type Account = { id: string; code: string; name: string; type: string };
type Detection = {
  source_system: string; source_confidence: number; dataset: Dataset; dataset_confidence: number;
  columns: Record<string, { column: number; confidence: number }>; accounts: Record<string, { code: string; confidence: number }>; notes: string | null;
};
type Summary = {
  counts: Record<string, number>; checks: Record<string, any>; issues: { level: 'error' | 'warning'; message: string }[]; can_import: boolean;
};
type Problem = { row_no: number; status: string; message: string; data: Record<string, string> };
type Batch = {
  id: string; source_system: string; dataset: Dataset; file_name: string; cutover_date: string; status: string;
  row_count: number; imported: number; created_at: string; created_by: string | null; counts: Record<string, number> | null;
};
type Template = { id: string; source_system: string; dataset: Dataset; name: string; column_map: Record<string, string>; account_map: Record<string, string> };

const SOURCES = [
  { id: 'quickbooks', label: 'QuickBooks' }, { id: 'xero', label: 'Xero' }, { id: 'tally', label: 'Tally' },
  { id: 'sage', label: 'Sage' }, { id: 'zoho', label: 'Zoho Books' }, { id: 'sap_b1', label: 'SAP Business One' },
  { id: 'odoo', label: 'Odoo' }, { id: 'excel', label: 'Excel or another system' }
];
const DATASETS: { id: Dataset; label: string; tip: string }[] = [
  { id: 'accounts', label: 'Chart of accounts', tip: 'Import this first, so balances have accounts to go to.' },
  { id: 'customers', label: 'Customers', tip: '' },
  { id: 'vendors', label: 'Vendors', tip: '' },
  { id: 'items', label: 'Items', tip: 'Items come in with no stock. Count or adjust stock after.' },
  { id: 'employees', label: 'Employees', tip: 'Without a start date, the cut-over date is used.' },
  { id: 'open_invoices', label: 'Open invoices (money owed to you)', tip: 'Import customers first. Only what is still unpaid.' },
  { id: 'open_bills', label: 'Open bills (money you owe)', tip: 'Import vendors first. Only what is still unpaid.' },
  { id: 'trial_balance', label: 'Opening trial balance', tip: 'Your balances on the day before the cut-over date.' }
];
const FIELDS: Record<Dataset, { key: string; label: string; required?: boolean }[]> = {
  accounts: [{ key: 'code', label: 'Account code', required: true }, { key: 'name', label: 'Account name', required: true }, { key: 'type', label: 'Account type', required: true }],
  trial_balance: [{ key: 'account_code', label: 'Account code' }, { key: 'account_name', label: 'Account name' }, { key: 'account_type', label: 'Account type' },
    { key: 'debit', label: 'Debit' }, { key: 'credit', label: 'Credit' }, { key: 'balance', label: 'Balance (debit is positive)' }],
  customers: [{ key: 'name', label: 'Name', required: true }, { key: 'email', label: 'Email' }, { key: 'phone', label: 'Phone' }, { key: 'address', label: 'Address' },
    { key: 'city', label: 'Town or city' }, { key: 'region', label: 'State or region' }, { key: 'postcode', label: 'Postcode or ZIP' }, { key: 'country', label: 'Country' }],
  vendors: [],
  items: [{ key: 'sku', label: 'SKU', required: true }, { key: 'name', label: 'Name', required: true }, { key: 'price', label: 'Selling price' }, { key: 'unit', label: 'Unit' }, { key: 'barcode', label: 'Barcode' }],
  employees: [{ key: 'first_name', label: 'First name' }, { key: 'last_name', label: 'Last name' }, { key: 'full_name', label: 'Full name' }, { key: 'email', label: 'Email' },
    { key: 'phone', label: 'Phone' }, { key: 'job_title', label: 'Job title' }, { key: 'start_date', label: 'Start date' }, { key: 'employment_type', label: 'Full time, part time or contractor' }],
  open_invoices: [{ key: 'number', label: 'Invoice number', required: true }, { key: 'customer', label: 'Customer', required: true }, { key: 'invoice_date', label: 'Invoice date' },
    { key: 'due_date', label: 'Due date' }, { key: 'open_amount', label: 'Amount still owed' }, { key: 'total', label: 'Invoice total' }, { key: 'currency', label: 'Currency' }, { key: 'exchange_rate', label: 'Exchange rate' }],
  open_bills: [{ key: 'number', label: 'Bill number', required: true }, { key: 'vendor', label: 'Vendor', required: true }, { key: 'bill_date', label: 'Bill date' },
    { key: 'due_date', label: 'Due date' }, { key: 'open_amount', label: 'Amount still owed' }, { key: 'total', label: 'Bill total' }, { key: 'currency', label: 'Currency' }, { key: 'exchange_rate', label: 'Exchange rate' }]
};
FIELDS.vendors = FIELDS.customers;
const DATE_FIELDS = ['start_date', 'invoice_date', 'bill_date', 'due_date'];
const MAX_ROWS = 20000;
const CHUNK = 1000;
const STATUS: Record<string, string> = { staged: 'Not checked', validated: 'Checked', importing: 'Part imported', imported: 'Imported', rolled_back: 'Undone' };
const pct = (n: number) => `${Math.round(n * 100)}%`;
const label = (list: { id: string; label: string }[], id: string) => list.find((x) => x.id === id)?.label || id;
const newId = () => (typeof crypto !== 'undefined' && 'randomUUID' in crypto ? crypto.randomUUID()
  : 'xxxxxxxx-xxxx-4xxx-8xxx-xxxxxxxxxxxx'.replace(/x/g, () => Math.floor(Math.random() * 16).toString(16)));

function Migration() {
  const [source, setSource] = useState('quickbooks');
  const [dataset, setDataset] = useState<Dataset>('accounts');
  const [cutover, setCutover] = useState(today());
  const [openItems, setOpenItems] = useState(true);
  const [fileName, setFileName] = useState('');
  const [headers, setHeaders] = useState<string[]>([]);
  const [body, setBody] = useState<string[][]>([]);
  const [mapping, setMapping] = useState<Record<string, number>>({});
  const [confidence, setConfidence] = useState<Record<string, number>>({});
  const [accountMap, setAccountMap] = useState<Record<string, string>>({});
  const [accountScore, setAccountScore] = useState<Record<string, number>>({});
  const [dateFormat, setDateFormat] = useState('YYYY-MM-DD');
  const [detection, setDetection] = useState<Detection | null>(null);
  const [aiNote, setAiNote] = useState('');
  const [batchId, setBatchId] = useState('');
  const [summary, setSummary] = useState<Summary | null>(null);
  const [problems, setProblems] = useState<Problem[]>([]);
  const [progress, setProgress] = useState<{ done: number; total: number } | null>(null);
  const [accounts, setAccounts] = useState<Account[]>([]);
  const [templates, setTemplates] = useState<Template[]>([]);
  const [history, setHistory] = useState<Batch[]>([]);
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();

  const fields = FIELDS[dataset];
  const needsAccounts = dataset === 'accounts' || dataset === 'trial_balance';

  const loadHistory = useCallback(() => rpc<Batch[]>('accounting', 'migration_list').then(setHistory).catch(() => undefined), []);
  useEffect(() => {
    loadHistory();
    readRows<Account>('accounting', 'accounts', (q) => q.order('code')).then(setAccounts).catch(() => undefined);
    readRows<Template>('accounting', 'migration_templates', (q) => q.order('name')).then(setTemplates).catch(() => undefined);
  }, [loadHistory]);

  // Links can open one list directly, such as ?dataset=employees
  const asked = useRouter().query.dataset;
  useEffect(() => {
    if (DATASETS.some(({ id }) => id === asked)) setDataset(asked as Dataset);
  }, [asked]);

  const clearCheck = () => { setSummary(null); setProblems([]); setProgress(null); };
  const reset = () => {
    setFileName(''); setHeaders([]); setBody([]); setMapping({}); setConfidence({}); setAccountMap({}); setAccountScore({});
    setDetection(null); setAiNote(''); setBatchId(''); clearCheck(); setError('');
  };

  // Their accounts as they appear in the file (code if there is one, else name)
  const theirAccounts = useMemo(() => {
    if (!needsAccounts) return [];
    const codeKey = dataset === 'accounts' ? 'code' : 'account_code';
    const nameKey = dataset === 'accounts' ? 'name' : 'account_name';
    const typeKey = dataset === 'accounts' ? 'type' : 'account_type';
    const at = (row: string[], key: string) => (mapping[key] >= 0 ? (row[mapping[key]] || '').trim() : '');
    const seen = new Map<string, { key: string; code: string; name: string; type: string }>();
    body.forEach((row) => {
      const code = at(row, codeKey); const name = at(row, nameKey);
      const key = code || name;
      if (key && !seen.has(key)) seen.set(key, { key, code, name, type: at(row, typeKey) });
    });
    return Array.from(seen.values());
  }, [needsAccounts, dataset, body, mapping]);

  const suggestAccounts = async (aiAccounts: Detection['accounts'], list = theirAccounts) => {
    if (!list.length) return;
    const missing = list.filter((a) => !aiAccounts[a.key]);
    const suggested = missing.length ? await rpc<{ key: string; code: string | null; confidence: number }[]>('accounting', 'migration_suggest_accounts', { p_labels: missing.slice(0, 5000) }) : [];
    const map: Record<string, string> = {}; const scores: Record<string, number> = {};
    Object.entries(aiAccounts).forEach(([key, v]) => { map[key] = v.code; scores[key] = v.confidence; });
    suggested.forEach((s) => { if (s.code) { map[s.key] = s.code; scores[s.key] = s.confidence; } });
    // A new chart of accounts keeps its own codes unless you map an account to one you already have
    if (dataset === 'accounts') Object.keys(map).forEach((k) => { if (map[k] === k) delete map[k]; });
    setAccountMap((old) => ({ ...map, ...old }));
    setAccountScore(scores);
  };

  const detect = (head: string[], rowsIn: string[][], name: string) => run(async () => {
    setAiNote('');
    try {
      const d: Detection = await api.post('/api/accounting/migration-import/detect', {
        file_name: name, headers: head, rows: rowsIn.slice(0, 20), hint_source: source, hint_dataset: dataset
      });
      setDetection(d);
      if (d.dataset !== dataset && d.dataset_confidence >= 0.6) {
        setAiNote(`This looks like ${label(DATASETS, d.dataset).toLowerCase()} (${pct(d.dataset_confidence)} sure). Switch above if that's right.`);
      }
      if (d.source_system !== source && d.source_confidence >= 0.7) setSource(d.source_system);
      const next: Record<string, number> = {}; const conf: Record<string, number> = {};
      FIELDS[dataset].forEach(({ key }) => { const c = d.columns[key]; next[key] = c ? c.column : -1; if (c) conf[key] = c.confidence; });
      setMapping(next); setConfidence(conf);
      if (needsAccounts) {
        // Accounts the AI didn't see (it only gets 20 rows) are matched in the database
        const list = listAccounts(next, rowsIn);
        await suggestAccounts(d.accounts, list);
      }
      if (d.notes) setAiNote((n) => [n, d.notes].filter(Boolean).join(' '));
    } catch (err: any) {
      setAiNote(`${err.message} Pick the columns below by hand.`);
      setMapping(Object.fromEntries(FIELDS[dataset].map(({ key, label: l }) => [key, head.findIndex((h) => h.toLowerCase() === l.toLowerCase())])));
    }
  });

  const listAccounts = (map: Record<string, number>, rowsIn: string[][]) => {
    const codeKey = dataset === 'accounts' ? 'code' : 'account_code';
    const nameKey = dataset === 'accounts' ? 'name' : 'account_name';
    const typeKey = dataset === 'accounts' ? 'type' : 'account_type';
    const at = (row: string[], key: string) => (map[key] >= 0 ? (row[map[key]] || '').trim() : '');
    const seen = new Map<string, { key: string; code: string; name: string; type: string }>();
    rowsIn.forEach((row) => { const key = at(row, codeKey) || at(row, nameKey); if (key && !seen.has(key)) seen.set(key, { key, code: at(row, codeKey), name: at(row, nameKey), type: at(row, typeKey) }); });
    return Array.from(seen.values());
  };

  const readFile = async (event: ChangeEvent<HTMLInputElement>) => {
    const file = event.target.files?.[0];
    event.target.value = '';
    if (!file) return;
    reset();
    if (/\.(xlsx|xls|xlsm)$/i.test(file.name)) {
      setError('Excel files can’t be read here yet. In Excel choose File > Save As > CSV (Comma delimited), then pick that file.');
      return;
    }
    try {
      const all = parseCsv(await file.text()).filter((r) => r.some((c) => c.trim()));
      if (all.length < 2) throw new Error('That file needs a header row and at least one row under it.');
      // Skip report titles above the real header row
      const headerAt = all.slice(0, 15).reduce((best, row, i) => (row.filter((c) => c.trim()).length > all[best].filter((c) => c.trim()).length ? i : best), 0);
      const head = all[headerAt].map((c) => c.replace(/^﻿/, '').trim());
      const rest = all.slice(headerAt + 1).filter((r) => !/^\s*total\b/i.test(r[0] || ''));
      if (rest.length > MAX_ROWS) throw new Error(`That file has ${rest.length.toLocaleString()} rows. Split it into files of up to ${MAX_ROWS.toLocaleString()} rows.`);
      setFileName(file.name); setHeaders(head); setBody(rest); setBatchId(newId());
      const dateCol = head.findIndex((h) => /date/i.test(h));
      if (dateCol >= 0) setDateFormat(guessDateFormat(rest.slice(0, 200).map((r) => r[dateCol] || '').filter(Boolean)));
      detect(head, rest, file.name);
    } catch (err: any) {
      setError(err.message || 'That file could not be read. Save it as CSV and try again.');
    }
  };

  const applyTemplate = (id: string) => {
    const t = templates.find((x) => x.id === id);
    if (!t) return;
    const next: Record<string, number> = {};
    fields.forEach(({ key }) => { next[key] = t.column_map[key] ? headers.indexOf(t.column_map[key]) : -1; });
    setMapping(next); setConfidence({}); setAccountMap({ ...accountMap, ...t.account_map }); clearCheck();
    toast.success(`Used the template “${t.name}”`);
  };

  const saveTemplate = () => run(async () => {
    const name = window.prompt('Name this mapping so you can use it again', `${label(SOURCES, source)} ${label(DATASETS, dataset).toLowerCase()}`);
    if (!name) return;
    const columnMap = Object.fromEntries(Object.entries(mapping).filter(([, i]) => i >= 0).map(([k, i]) => [k, headers[i]]));
    const saved = await rpc<Template>('accounting', 'migration_template_save', {
      p_source: source, p_dataset: dataset, p_name: name, p_column_map: columnMap, p_account_map: needsAccounts ? accountMap : {}
    });
    setTemplates((list) => [...list.filter((t) => t.id !== saved.id), saved]);
    toast.success('Mapping saved');
  });

  const mappedRows = () => body.map((row) => {
    const out: Record<string, string> = {};
    fields.forEach(({ key }) => {
      const i = mapping[key];
      if (i === undefined || i < 0) return;
      let value = (row[i] || '').trim();
      if (value && DATE_FIELDS.includes(key)) value = parseStatementDate(value, dateFormat) || `not a date: ${value}`;
      if (value) out[key] = value;
    });
    return out;
  });

  const check = () => run(async () => {
    setError(''); clearCheck();
    const missing = fields.filter((f) => f.required && !(mapping[f.key] >= 0));
    if (missing.length) { setError(`Choose a column for ${missing.map((f) => f.label.toLowerCase()).join(', ')}.`); return; }
    if (dataset === 'trial_balance' && !(mapping.debit >= 0 || mapping.credit >= 0 || mapping.balance >= 0)) {
      setError('Choose the debit and credit columns, or a balance column.'); return;
    }
    const data = mappedRows();
    const columnMap = Object.fromEntries(Object.entries(mapping).filter(([, i]) => i >= 0).map(([k, i]) => [k, headers[i]]));
    try {
      for (let at = 0; at < data.length || at === 0; at += CHUNK) {
        await rpc('accounting', 'migration_stage', {
          p_batch: batchId, p_source: source, p_dataset: dataset, p_file: fileName, p_cutover: cutover,
          p_options: { open_items: dataset === 'trial_balance' ? openItems : undefined, date_format: dateFormat },
          p_column_map: columnMap, p_account_map: needsAccounts ? accountMap : {}, p_ai: detection,
          p_rows: data.slice(at, at + CHUNK), p_first_row: at + 1
        });
        if (at + CHUNK >= data.length) break;
      }
      const s = await rpc<Summary>('accounting', 'migration_validate', { p_batch: batchId });
      setSummary(s);
      const detail = await rpc<{ problems: Problem[] }>('accounting', 'migration_get', { p_batch: batchId });
      setProblems(detail.problems || []);
      loadHistory();
    } catch (err: any) {
      setError(err.message);
    }
  });

  const start = () => run(async () => {
    setError('');
    const total = summary?.counts?.ok || 0;
    setProgress({ done: 0, total });
    try {
      for (let guard = 0; guard < 500; guard += 1) {
        const r = await rpc<{ finished: boolean; total_imported: number; failed: number }>('accounting', 'migration_import', { p_batch: batchId, p_limit: 200 });
        setProgress({ done: r.total_imported, total });
        if (r.finished) break;
      }
      const detail = await rpc<{ problems: Problem[] }>('accounting', 'migration_get', { p_batch: batchId });
      setProblems(detail.problems || []);
      toast.success('Import finished', { detail: `${label(DATASETS, dataset)} from ${fileName} are in. You can undo this import from the history below.` });
      setSummary(null);
      loadHistory();
      if (dataset === 'accounts') readRows<Account>('accounting', 'accounts', (q) => q.order('code')).then(setAccounts).catch(() => undefined);
    } catch (err: any) {
      setError(`${err.message} Nothing already imported is lost: press Import again to carry on.`);
    }
  });

  const undo = (b: Batch) => run(async () => {
    if (!(await confirmDialog(`Undo the import of ${b.file_name}? Everything it created is removed (invoices and bills are voided and journal entries reversed). This only works if nothing it created has been used since.`))) return;
    try {
      const r = await rpc<{ removed: number; deactivated: number }>('accounting', 'migration_rollback', { p_batch: b.id });
      toast.success('Import undone', { detail: r.deactivated ? `${r.deactivated} records are still linked to voided opening items, so they were hidden instead.` : undefined });
      loadHistory();
    } catch (err: any) {
      toast.error(err.message);
    }
  });

  const downloadProblems = () => downloadCsv(`${fileName.replace(/\.csv$/i, '')}-to-fix.csv`, [
    ['Row', 'Result', 'Reason', ...fields.map((f) => f.label)],
    ...problems.map((p) => [p.row_no, p.status, p.message, ...fields.map((f) => p.data?.[f.key] || '')])
  ]);

  const preview = useMemo(() => mappedRows().slice(0, 8), [body, mapping, dateFormat, dataset]); // eslint-disable-line react-hooks/exhaustive-deps
  const shown = fields.filter((f) => mapping[f.key] >= 0);
  const usable = templates.filter((t) => t.source_system === source && t.dataset === dataset);
  const tip = DATASETS.find((d) => d.id === dataset)?.tip;
  const percent = progress?.total ? Math.min(100, Math.round((progress.done / progress.total) * 100)) : 0;

  return (
    <div className="stack">
      <div className="page-head">
        <div>
          <h1>Move in from another system</h1>
          <p className="muted">Bring your accounts, balances, customers, vendors, items, staff and unpaid invoices and bills across in an afternoon. AI suggests how your file lines up; you check it before anything is saved.</p>
        </div>
        <Link className="button" href="/dashboard/import">Simple list import</Link>
      </div>

      <div className="card">
        <p className="small" style={{ margin: 0 }}><strong>Suggested order:</strong> chart of accounts, customers, vendors, items, employees, open invoices, open bills, then the opening trial balance.</p>
        <p className="muted small" style={{ margin: '4px 0 0' }}>
          Receivables and payables come from the open invoices and bills, so the trial balance leaves out Accounts Receivable and Accounts Payable
          and puts any difference in 3900 Opening Balance Equity. When everything matches your old system, that account ends at zero.
        </p>
      </div>

      {error && <ErrorNotice message={error} />}

      <div className="card stack">
        <h2 style={{ margin: 0 }}>1. Your file</h2>
        <div className="form-grid">
          <label>Coming from
            <select value={source} disabled={busy} onChange={(e) => setSource(e.target.value)}>
              {SOURCES.map((s) => <option key={s.id} value={s.id}>{s.label}</option>)}
            </select>
          </label>
          <label>What is in the file
            <select value={dataset} disabled={busy} onChange={(e) => { setDataset(e.target.value as Dataset); reset(); }}>
              {DATASETS.map((d) => <option key={d.id} value={d.id}>{d.label}</option>)}
            </select>
          </label>
          <label>Cut-over date
            <input type="date" value={cutover} disabled={busy} onChange={(e) => { setCutover(e.target.value); clearCheck(); }} />
          </label>
        </div>
        {tip && <p className="muted small" style={{ margin: 0 }}>{tip}</p>}
        {dataset === 'trial_balance' && (
          <label className="small" style={{ display: 'flex', gap: 8, alignItems: 'center' }}>
            <input type="checkbox" checked={openItems} disabled={busy} onChange={(e) => { setOpenItems(e.target.checked); clearCheck(); }} />
            Receivables and payables come from open invoices and bills (recommended)
          </label>
        )}
        <label className="button" style={{ alignSelf: 'flex-start' }}>
          {fileName ? `Read ${body.length.toLocaleString()} rows from ${fileName}. Pick another file` : 'Choose a CSV file'}
          <input type="file" accept=".csv,text/csv,.xlsx,.xls" hidden disabled={busy} onChange={readFile} />
        </label>
        <p className="muted small" style={{ margin: 0 }}>Excel file? Save it as CSV first (File &gt; Save As &gt; CSV). Up to {MAX_ROWS.toLocaleString()} rows.</p>
      </div>

      {headers.length > 0 && (
        <div className="card stack">
          <div style={{ display: 'flex', justifyContent: 'space-between', gap: 12, flexWrap: 'wrap' }}>
            <div>
              <h2 style={{ margin: 0 }}>2. Check which column is which</h2>
              {detection && <p className="muted small" style={{ margin: '4px 0 0' }}>AI thinks this is a {label(SOURCES, detection.source_system)} export ({pct(detection.source_confidence)} sure). It only saw the header and first 20 rows.</p>}
            </div>
            <div style={{ display: 'flex', gap: 8, flexWrap: 'wrap', alignItems: 'flex-end' }}>
              {usable.length > 0 && (
                <select defaultValue="" disabled={busy} onChange={(e) => applyTemplate(e.target.value)} aria-label="Use a saved mapping">
                  <option value="" disabled>Use a saved mapping</option>
                  {usable.map((t) => <option key={t.id} value={t.id}>{t.name}</option>)}
                </select>
              )}
              <button className="small" disabled={busy} onClick={() => detect(headers, body, fileName)}>Ask AI again</button>
              <button className="small" disabled={busy} onClick={saveTemplate}>Save this mapping</button>
            </div>
          </div>
          {aiNote && <p className="small" style={{ margin: 0 }}>{aiNote}</p>}
          <div className="table-wrap">
            <table>
              <thead><tr><th>Our field</th><th>Column in your file</th><th className="num">AI sure</th></tr></thead>
              <tbody>
                {fields.map((f) => (
                  <tr key={f.key}>
                    <td>{f.label}{f.required ? ' *' : ''}</td>
                    <td>
                      <select aria-label={`Column for ${f.label}`} value={mapping[f.key] ?? -1} disabled={busy} onChange={(e) => { setMapping({ ...mapping, [f.key]: Number(e.target.value) }); setConfidence({ ...confidence, [f.key]: 1 }); clearCheck(); }}>
                        <option value={-1}>Not in this file</option>
                        {headers.map((h, i) => <option key={i} value={i}>{h || `Column ${i + 1}`}</option>)}
                      </select>
                    </td>
                    <td className="num">{confidence[f.key] !== undefined ? <span className={confidence[f.key] < 0.7 ? 'error' : 'muted'}>{pct(confidence[f.key])}</span> : <span className="muted">—</span>}</td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
          {fields.some((f) => DATE_FIELDS.includes(f.key) && mapping[f.key] >= 0) && (
            <label className="small" style={{ maxWidth: 260 }}>Dates in this file are written as
              <select value={dateFormat} disabled={busy} onChange={(e) => { setDateFormat(e.target.value); clearCheck(); }}>
                {DATE_FORMATS.map((f) => <option key={f} value={f}>{f}</option>)}
              </select>
            </label>
          )}

          {needsAccounts && theirAccounts.length > 0 && (
            <>
              <h3 style={{ margin: 0 }}>{dataset === 'accounts' ? 'Accounts you already have' : 'Which of your accounts each balance goes to'}</h3>
              <p className="muted small" style={{ margin: 0 }}>
                {dataset === 'accounts' ? 'Map an account to one already here to skip creating it. Leave it as “Add as new” to create it.' : 'Every line needs an account. Import your chart of accounts first if accounts are missing.'}
              </p>
              <div className="table-wrap" style={{ maxHeight: 420, overflow: 'auto' }}>
                <table>
                  <thead><tr><th>Their account</th><th>Your account</th><th className="num">Sure</th></tr></thead>
                  <tbody>
                    {theirAccounts.map((a) => (
                      <tr key={a.key}>
                        <td className="wrap">{[a.code, a.name].filter(Boolean).join(' ')}{a.type && <span className="muted small"> · {a.type}</span>}</td>
                        <td>
                          <select aria-label={`ErpJoy account for ${[a.code, a.name].filter(Boolean).join(' ')}`} value={accountMap[a.key] || ''} disabled={busy} onChange={(e) => { setAccountMap({ ...accountMap, [a.key]: e.target.value }); setAccountScore({ ...accountScore, [a.key]: 1 }); clearCheck(); }}>
                            <option value="">{dataset === 'accounts' ? 'Add as new' : 'Choose an account'}</option>
                            {accounts.map((acc) => <option key={acc.id} value={acc.code}>{acc.code} {acc.name}</option>)}
                          </select>
                        </td>
                        <td className="num">{accountScore[a.key] !== undefined ? <span className={accountScore[a.key] < 0.7 ? 'error' : 'muted'}>{pct(accountScore[a.key])}</span> : <span className="muted">—</span>}</td>
                      </tr>
                    ))}
                  </tbody>
                </table>
              </div>
            </>
          )}

          <h3 style={{ margin: 0 }}>First rows, as they will be read</h3>
          <div className="table-wrap">
            <table>
              <thead><tr>{shown.map((f) => <th key={f.key}>{f.label}</th>)}</tr></thead>
              <tbody>
                {preview.map((r, i) => <tr key={i}>{shown.map((f) => <td key={f.key} className="wrap">{r[f.key] || <span className="muted">Empty</span>}</td>)}</tr>)}
                {!shown.length && <tr><td className="empty">Pick at least one column above</td></tr>}
              </tbody>
            </table>
          </div>
          <div><button className="primary" disabled={busy} onClick={check}>{busy && !progress ? 'Working…' : 'Check the file'}</button></div>
        </div>
      )}

      {(summary || progress) && (
        <div className="card stack">
          <h2 style={{ margin: 0 }}>3. Check and import</h2>
          {summary && (
            <>
              <p style={{ margin: 0 }} role="status" aria-live="polite">
                {(summary.counts.ok || 0).toLocaleString()} ready to import
                {summary.counts.duplicate ? `, ${summary.counts.duplicate} already here (skipped)` : ''}
                {summary.counts.skipped ? `, ${summary.counts.skipped} left out` : ''}
                {summary.counts.error ? `, ${summary.counts.error} with problems` : ''}.
              </p>
              {dataset === 'trial_balance' && summary.checks.debits !== undefined && (
                <p className="small" style={{ margin: 0 }}>
                  Debits {Number(summary.checks.debits).toLocaleString()} · Credits {Number(summary.checks.credits).toLocaleString()} ·{' '}
                  {summary.checks.balanced ? 'Balanced' : <span className="error">Not balanced</span>}
                  {summary.checks.open_items && ` · Receivables ${summary.checks.receivable} vs open invoices ${summary.checks.open_invoices} · Payables ${summary.checks.payable} vs open bills ${summary.checks.open_bills}`}
                </p>
              )}
              {summary.issues.map((i, n) => <p key={n} className={i.level === 'error' ? 'error' : 'small'} style={{ margin: 0 }}>{i.level === 'warning' ? 'Note: ' : ''}{i.message}</p>)}
            </>
          )}
          {progress && (
            <div>
              <div style={{ height: 8, borderRadius: 4, background: 'var(--border)', overflow: 'hidden' }}><span style={{ display: 'block', height: '100%', width: `${percent}%`, background: 'var(--accent)' }} /></div>
              <p className="muted small" role="status" aria-live="polite">{progress.done.toLocaleString()} of {progress.total.toLocaleString()} imported</p>
            </div>
          )}
          {problems.length > 0 && (
            <>
              <div className="table-wrap" style={{ maxHeight: 320, overflow: 'auto' }}>
                <table>
                  <thead><tr><th className="num">Row</th><th>Result</th><th>Why</th></tr></thead>
                  <tbody>{problems.slice(0, 200).map((p) => <tr key={p.row_no}><td className="num">{p.row_no}</td><td>{p.status === 'error' ? 'Problem' : p.status === 'duplicate' ? 'Already here' : 'Left out'}</td><td className="wrap">{p.message}</td></tr>)}</tbody>
                </table>
              </div>
              <div><button className="small" onClick={downloadProblems}>Download these rows</button></div>
            </>
          )}
          {summary && (
            <div style={{ display: 'flex', gap: 8 }}>
              <button className="primary" disabled={busy || !summary.can_import} onClick={start}>
                {busy ? 'Importing…' : `Import ${(summary.counts.ok || 0).toLocaleString()} ${dataset === 'trial_balance' ? 'balances as one journal entry' : 'rows'}`}
              </button>
              {!summary.can_import && <span className="muted small" style={{ alignSelf: 'center' }}>Fix the problems above, then check again.</span>}
            </div>
          )}
        </div>
      )}

      <div className="card stack">
        <h2 style={{ margin: 0 }}>Import history</h2>
        <div className="table-wrap">
          <table>
            <thead><tr><th>When</th><th>What</th><th>From</th><th>File</th><th className="num">Rows</th><th>Status</th><th /></tr></thead>
            <tbody>
              {history.map((b) => (
                <tr key={b.id}>
                  <td>{new Date(b.created_at).toLocaleDateString()}</td>
                  <td>{label(DATASETS, b.dataset)}</td>
                  <td>{label(SOURCES, b.source_system)}</td>
                  <td className="wrap">{b.file_name}<div className="muted small">Cut-over {b.cutover_date}{b.created_by ? ` · ${b.created_by}` : ''}</div></td>
                  <td className="num">{b.imported.toLocaleString()} / {b.row_count.toLocaleString()}</td>
                  <td>{STATUS[b.status] || b.status}</td>
                  <td>
                    <div className="row" style={{ gap: 6, flexWrap: 'wrap' }}>
                      {b.dataset === 'trial_balance' && b.status === 'imported' && <MigrationTieOut batchId={b.id} />}
                      {['imported', 'importing', 'staged', 'validated'].includes(b.status) && <button className="small" disabled={busy} onClick={() => undo(b)}>{b.status === 'imported' || b.status === 'importing' ? 'Undo' : 'Discard'}</button>}
                    </div>
                  </td>
                </tr>
              ))}
              {!history.length && <tr><td colSpan={7} className="empty">No imports yet</td></tr>}
            </tbody>
          </table>
        </div>
      </div>
    </div>
  );
}
