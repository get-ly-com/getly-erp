import Link from 'next/link';
import ErrorNotice from '@/components/ErrorNotice';
import { useRouter } from 'next/router';
import { ChangeEvent, DragEvent, useEffect, useMemo, useState } from 'react';
import AppShell, { useAccount } from '@/components/AppShell';
import { celebrate } from '@/components/Celebrate';
import EmptyState from '@/components/EmptyState';
import IntegrationsNav from '@/components/IntegrationsNav';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import {
  DateFormat, FIELDS, ImportKind, KIND_LABEL, PROVIDERS, Provider, cleanDate, cleanMoney, guessMapping, template
} from '@/lib/connectors';
import { downloadCsv, parseCsv } from '@/lib/csv';
import { rpc } from '@/lib/db';
import { intelligence } from '@/lib/intelligence';
import useSubmit from '@/lib/useSubmit';
import { excelDate, readXlsx } from '@/lib/xlsx';
import p from '@/styles/planning.module.css';
import gs from '@/styles/governance.module.css';
import Segmented from '@/components/ui/Segmented';

// The import wizard: choose what, bring a CSV or Excel file (or records from a connected app),
// match the columns, see a dry run that shows exactly what will be made, then import.
// planning.import_rows does the work. Its dry run makes each record inside a savepoint and rolls
// it back, so every check the books make has already run when you see the preview.

export default function ImportPage() {
  return <AppShell><Wizard /></AppShell>;
}

type Row = Record<string, string>;
type DryRow = { row: number; action: 'create' | 'skip' | 'error'; label: string; detail: string | null; amount: number | null };
type Dry = { dry_run: boolean; ok: boolean; rows: DryRow[]; create?: number; skip?: number; error?: number; debits?: number; credits?: number; message?: string };
type Step = 'choose' | 'map' | 'check' | 'done';

const KINDS: ImportKind[] = ['customers', 'vendors', 'items', 'opening_balances', 'invoices', 'bills', 'bank_lines'];
const MAX_ROWS = 2000;

function Wizard() {
  const router = useRouter();
  const account = useAccount();
  const manager = account?.role === 'owner' || account?.role === 'admin';
  const canEdit = account?.canEdit !== false;
  const provider = (typeof router.query.provider === 'string' && PROVIDERS[router.query.provider as Provider] ? router.query.provider : null) as Provider | null;
  const inbox = router.query.inbox === '1';

  const [step, setStep] = useState<Step>('choose');
  const [rowView, setRowView] = useState<'all' | 'error' | 'skip'>('all');
  const [kind, setKind] = useState<ImportKind>('customers');
  const [fileName, setFileName] = useState('');
  const [source, setSource] = useState<'csv' | 'excel' | Provider>('csv');
  const [table, setTable] = useState<string[][]>([]);
  const [mapping, setMapping] = useState<Record<string, number>>({});
  const [ready, setReady] = useState<Row[] | null>(null);
  const [inboxIds, setInboxIds] = useState<string[]>([]);
  const [note, setNote] = useState('');
  const [dateFormat, setDateFormat] = useState<DateFormat>('iso');
  const [options, setOptions] = useState<{ date: string; account_id: string; create_customers: boolean; create_vendors: boolean; already_counted: boolean }>({
    date: '', account_id: '', create_customers: true, create_vendors: true, already_counted: false
  });
  const [banks, setBanks] = useState<{ id: string; code: string; name: string }[]>([]);
  const [dry, setDry] = useState<Dry | null>(null);
  const [done, setDone] = useState<any>(null);
  const [problem, setProblem] = useState('');
  const [over, setOver] = useState(false);
  const busy = useSubmit();

  useEffect(() => {
    if (!account?.tenantId) return;
    rpc<any>('planning', 'connectors').then((d) => setBanks(d.bank_accounts || [])).catch(() => setBanks([]));
  }, [account?.tenantId]);

  // From a connector: fetch the records, already in import shape
  useEffect(() => {
    if (!router.isReady || !provider || !account?.tenantId) return;
    const k = (typeof router.query.kind === 'string' ? router.query.kind : '') as ImportKind;
    if (!PROVIDERS[provider].kinds.includes(k)) return;
    setKind(k); setSource(provider); setStep('check'); setReady(null); setDry(null);
    busy.run(async () => {
      try {
        const r = await intelligence<{ rows: Row[]; note: string; inbox_ids?: string[] }>('sync', { provider, kind: k, inbox });
        setNote(r.note || '');
        setInboxIds(r.inbox_ids || []);
        setFileName(`${PROVIDERS[provider].name}${inbox ? ' webhooks' : ''}`);
        if (!r.rows.length) { setReady([]); setProblem(`${PROVIDERS[provider].name} has nothing new of this kind to bring in.`); return; }
        setReady(r.rows.slice(0, MAX_ROWS));
        if (r.rows.length > MAX_ROWS) setNote(`Only the first ${MAX_ROWS} of ${r.rows.length} are shown; import again for the rest.`);
      } catch (err: any) { setProblem(err.message); setReady([]); }
    });
  }, [router.isReady, provider, router.query.kind, account?.tenantId]);

  const header = table[0] || [];
  const body = table.slice(1).filter((r) => r.some((c) => String(c).trim()));

  const readFile = async (file: File) => {
    setProblem(''); setDry(null);
    try {
      const excel = /\.xlsx$/i.test(file.name);
      if (/\.xls$/i.test(file.name)) throw new Error('Old .xls files can’t be read. Save it as .xlsx or CSV.');
      const rows = excel ? await readXlsx(file) : parseCsv(await file.text());
      const clean = rows.filter((r) => r.some((c) => String(c).trim()));
      if (clean.length < 2) throw new Error('The file needs a header row and at least one row of data.');
      if (clean.length - 1 > MAX_ROWS) throw new Error(`Import up to ${MAX_ROWS} rows at a time. Split the file and import it in parts.`);
      setTable(clean);
      setFileName(file.name);
      setSource(excel ? 'excel' : 'csv');
      setMapping(guessMapping(kind, clean[0]));
      setStep('map');
    } catch (err: any) { setProblem(err.message); }
  };

  const onFile = (event: ChangeEvent<HTMLInputElement>) => { const f = event.target.files?.[0]; if (f) readFile(f); event.target.value = ''; };
  const onDrop = (event: DragEvent) => { event.preventDefault(); setOver(false); const f = event.dataTransfer.files?.[0]; if (f) readFile(f); };

  const mapped: Row[] = useMemo(() => {
    if (ready) return ready;
    return body.map((line) => {
      const row: Row = {};
      for (const f of FIELDS[kind]) {
        const i = mapping[f.key];
        if (i === undefined || i < 0) continue;
        let value = String(line[i] ?? '').trim();
        if (f.kind === 'date') value = cleanDate(value, dateFormat, source === 'excel' ? excelDate : undefined);
        if (f.kind === 'money') value = cleanMoney(value);
        if (f.kind === 'int') value = cleanMoney(value).replace(/\.0+$/, '');
        row[f.key] = value;
      }
      return row;
    });
  }, [ready, body, kind, mapping, dateFormat, source]);

  const missing = FIELDS[kind].filter((f) => f.required && (mapping[f.key] === undefined || mapping[f.key] < 0) && !ready);
  const opts = () => ({
    date: options.date || null, account_id: options.account_id || null, create_customers: options.create_customers,
    create_vendors: options.create_vendors, already_counted: options.already_counted
  });

  const check = () => busy.run(async () => {
    setProblem('');
    try {
      const r = await rpc<Dry>('planning', 'import_rows', { p_source: source, p_kind: kind, p_rows: mapped, p_options: opts(), p_dry_run: true, p_file_name: fileName });
      setDry(r); setStep('check');
    } catch (err: any) { setProblem(err.message); }
  });

  useEffect(() => { if (step === 'check' && ready && ready.length && !dry && !busy.busy) check(); }, [ready]);

  const run = (from?: HTMLElement | null) => busy.run(async () => {
    try {
      const r = await rpc<any>('planning', 'import_rows', { p_source: source, p_kind: kind, p_rows: mapped, p_options: opts(), p_dry_run: false, p_file_name: fileName });
      if (inboxIds.length) await rpc('planning', 'inbox_done', { p_ids: inboxIds }).catch(() => null);
      setDone(r); setStep('done');
      if (r.created) { toast.success(`${r.created} ${KIND_LABEL[kind].split(' (')[0].toLowerCase()} imported`); celebrate({ from: from || undefined }); }
    } catch (err: any) { toast.error('The import didn’t finish', { detail: err.message }); }
  });

  const restart = () => {
    setStep('choose'); setTable([]); setMapping({}); setDry(null); setDone(null); setProblem(''); setReady(null); setNote(''); setInboxIds([]);
    if (provider) router.replace('/saas/integrations/import', undefined, { shallow: true });
  };

  const counts = dry ? {
    create: dry.create ?? dry.rows.filter((r) => r.action === 'create').length,
    skip: dry.skip ?? dry.rows.filter((r) => r.action === 'skip').length,
    error: dry.error ?? dry.rows.filter((r) => r.action === 'error').length
  } : null;
  const needsManager = kind === 'opening_balances' || kind === 'bank_lines';
  const steps: { key: Step; label: string }[] = [{ key: 'choose', label: 'Choose' }, { key: 'map', label: 'Match columns' }, { key: 'check', label: 'Dry run' }, { key: 'done', label: 'Imported' }];
  const order = steps.findIndex((s) => s.key === step);

  if (!canEdit) return <div className="stack"><IntegrationsNav /><div className="card"><EmptyState icon="import" title="Viewers can’t import" line="Ask someone with edit access to bring records in." /></div></div>;

  return (
    <div className="stack">
      <IntegrationsNav />
      <div className="page-head">
        <div>
          <h1>Import wizard</h1>
          <p className="muted">Bring in customers, vendors, stock, opening balances and what’s still owed. You see exactly what will be made before anything is.</p>
        </div>
        {step !== 'choose' && <button onClick={restart}>Start again</button>}
      </div>

      <ol className={p.wizardSteps} aria-label="Steps">
        {steps.filter((s) => !(provider && s.key === 'map')).map((s, i) => (
          <li key={s.key} aria-current={s.key === step ? 'step' : undefined} className={s.key === step ? p.on : steps.findIndex((x) => x.key === s.key) < order ? p.done : ''}><b>{i + 1}</b>{s.label}</li>
        ))}
      </ol>

      <ErrorNotice message={problem} onRetry={problem && step === 'check' ? check : undefined} />
      <p className="sr-only" role="status" aria-live="polite">{busy.busy ? (step === 'check' && dry ? 'Importing' : 'Checking') : step === 'done' && done ? `${done.created} imported` : ''}</p>

      {step === 'choose' && (
        <section className="card stack">
          <label>What are you bringing in?
            <select value={kind} onChange={(e) => setKind(e.target.value as ImportKind)}>
              {KINDS.map((k) => <option key={k} value={k} disabled={(k === 'opening_balances' || k === 'bank_lines') && !manager}>{KIND_LABEL[k]}{(k === 'opening_balances' || k === 'bank_lines') && !manager ? ' (owners and admins)' : ''}</option>)}
            </select>
          </label>
          <p className="muted small" style={{ margin: 0 }}>{
            kind === 'opening_balances' ? 'One balance per account on the day before you start in Get-ly. Bring what customers owe and what you owe as open invoices and bills instead, so each can be paid.'
              : kind === 'invoices' ? 'One row per invoice still unpaid, with what is still owed. Customers are matched by name.'
                : kind === 'bills' ? 'One row per bill you still have to pay, with what is still owed. Vendors are matched by name.'
                  : kind === 'items' ? 'Items are matched by SKU. Stock on hand comes in as opening stock at the cost you give.'
                    : kind === 'bank_lines' ? 'Lines from a bank statement, ready to match in Banking. Lines already there are skipped.'
                      : 'Names that are already in Get-ly, or repeated in the file, are skipped.'
          }</p>
          <div className={`${p.drop} ${over ? p.over : ''}`} onDragOver={(e) => { e.preventDefault(); setOver(true); }} onDragLeave={() => setOver(false)} onDrop={onDrop}>
            <strong style={{ color: 'var(--text)' }}>Drop a CSV or Excel (.xlsx) file here</strong>
            <label className={`button ${gs.fileButton}`}>Choose a file<input type="file" accept=".csv,.xlsx,text/csv" className="sr-only" onChange={onFile} /></label>
            <button type="button" className="link small" onClick={() => downloadCsv(`${kind}-template.csv`, template(kind))}>Download a template</button>
          </div>
          <p className="muted small" style={{ margin: 0 }}>Moving from QuickBooks, Xero or Shopify? <Link href="/saas/integrations/connectors">Connect it</Link> and bring records straight in.</p>
        </section>
      )}

      {step === 'map' && (
        <section className="card stack">
          <h3 className={p.cardTitle}>Match your columns <span>{fileName} · {body.length} rows</span></h3>
          <div className={p.mapGrid}>
            {FIELDS[kind].map((f) => (
              <div key={f.key} style={{ display: 'contents' }}>
                <span>{f.label}{f.required && <span className={p.bad}> *</span>}</span>
                <select value={mapping[f.key] ?? -1} onChange={(e) => setMapping({ ...mapping, [f.key]: Number(e.target.value) })} aria-label={f.label}>
                  <option value={-1}>Not in this file</option>
                  {header.map((h, i) => <option key={i} value={i}>{h || `Column ${i + 1}`}{body[0]?.[i] ? `  (e.g. ${String(body[0][i]).slice(0, 24)})` : ''}</option>)}
                </select>
              </div>
            ))}
          </div>
          {FIELDS[kind].some((f) => f.kind === 'date') && (
            <label>Dates are written as
              <select value={dateFormat} onChange={(e) => setDateFormat(e.target.value as DateFormat)}>
                <option value="iso">2026-01-31</option><option value="dmy">31/01/2026 (day first)</option><option value="mdy">01/31/2026 (month first)</option>
              </select>
            </label>
          )}
          <Options kind={kind} options={options} setOptions={setOptions} banks={banks} />
          {missing.length > 0 && <p className="muted small" style={{ margin: 0 }}>Choose a column for {missing.map((m) => m.label.toLowerCase()).join(', ')}.</p>}
          <div className="form-actions">
            <button onClick={() => setStep('choose')}>Back</button>
            <button className="primary" disabled={busy.busy || missing.length > 0 || (needsManager && !manager)} onClick={check}>{busy.busy ? 'Checking…' : 'Check with a dry run'}</button>
          </div>
        </section>
      )}

      {step === 'check' && (
        <section className="card stack">
          <h3 className={p.cardTitle}>Dry run <span>{fileName}{source !== 'csv' && source !== 'excel' ? '' : ` · ${KIND_LABEL[kind]}`}</span></h3>
          {provider && <Options kind={kind} options={options} setOptions={(o) => { setOptions(o); setDry(null); }} banks={banks} />}
          {note && <p className="notice small" style={{ margin: 0 }}>{note}</p>}
          {!dry && busy.busy && <SkeletonTable rows={5} columns={4} />}
          {provider && !dry && !busy.busy && ready && ready.length > 0 && <div><button className="primary" onClick={check}>Check with a dry run</button></div>}
          {dry && counts && (
            <>
              <div className={p.counts} role="status" aria-live="polite">
                <span className={p.rowCreate}><b>{counts.create}</b> will be made</span>
                <span className={p.rowSkip}><b>{counts.skip}</b> skipped</span>
                <span className={p.rowError}><b>{counts.error}</b> with problems</span>
                {kind === 'opening_balances' && <span>Debits <b>{dry.debits}</b>, credits <b>{dry.credits}</b></span>}
              </div>
              {dry.message && <p className={dry.ok ? 'notice' : 'error'} style={{ margin: 0 }}>{dry.message}</p>}
              <p className="muted small" style={{ margin: 0 }}>Nothing has been saved. Each row was really made and then undone, so the checks below are the books’ own.</p>
              {(counts.error > 0 || counts.skip > 0) && (
                <Segmented<'all' | 'error' | 'skip'> size="sm" label="Show rows" value={rowView} onChange={setRowView}
                  options={[{ value: 'all', label: `All (${dry.rows.length})` }, { value: 'error', label: `Problems (${counts.error})`, disabled: !counts.error }, { value: 'skip', label: `Skipped (${counts.skip})`, disabled: !counts.skip }]} />
              )}
              <div className="table-wrap" style={{ maxHeight: 420, overflow: 'auto' }} tabIndex={0} aria-label="Dry run rows">
                <table>
                  <thead><tr><th>Row</th><th>What happens</th><th>Record</th><th>Detail</th><th className="num">Amount</th></tr></thead>
                  <tbody>
                    {dry.rows.filter((r) => rowView === 'all' || r.action === rowView).map((r) => (
                      <tr key={r.row}>
                        <td className="num">{r.row}</td>
                        <td className={r.action === 'create' ? p.rowCreate : r.action === 'skip' ? p.rowSkip : p.rowError}>{r.action === 'create' ? 'Will be made' : r.action === 'skip' ? 'Skipped' : 'Problem'}</td>
                        <td className="wrap">{r.label}</td>
                        <td className="wrap muted small">{r.detail || ''}</td>
                        <td className="num">{r.amount === null || r.amount === undefined ? '' : Number(r.amount).toLocaleString(undefined, { maximumFractionDigits: 2 })}</td>
                      </tr>
                    ))}
                  </tbody>
                </table>
              </div>
              <div className="form-actions">
                {!provider && <button onClick={() => { setStep('map'); setDry(null); }}>Back to columns</button>}
                {counts.error > 0 && <button onClick={() => downloadCsv('import-problems.csv', [['row', 'record', 'problem'], ...dry.rows.filter((r) => r.action === 'error').map((r) => [r.row, r.label, r.detail || ''])])}>Download problems</button>}
                <button className="primary" disabled={busy.busy || counts.create === 0 || (kind === 'opening_balances' && !dry.ok)} onClick={(e) => run(e.currentTarget)}>
                  {busy.busy ? 'Importing…' : `Import ${counts.create}${counts.error ? `, leave out ${counts.error}` : ''}`}
                </button>
              </div>
            </>
          )}
        </section>
      )}

      {step === 'done' && done && (
        <div className="card">
          <EmptyState tone={done.failed ? 'plain' : 'done'} icon="check" title={`${done.created} imported`}
            line={`${done.skipped || 0} skipped${done.failed ? `, ${done.failed} had problems and were left out` : ''}. It’s in the import history on Connectors.`}
            action={{ label: 'Import more', onClick: restart }} secondary={{ label: 'See import history', href: '/saas/integrations/connectors' }} />
        </div>
      )}
    </div>
  );
}

function Options({ kind, options, setOptions, banks }: {
  kind: ImportKind; options: any; setOptions: (o: any) => void; banks: { id: string; code: string; name: string }[];
}) {
  if (kind === 'opening_balances') {
    return <label>Balances as at<input type="date" required value={options.date} onChange={(e) => setOptions({ ...options, date: e.target.value })} /></label>;
  }
  if (kind === 'bank_lines') {
    return (
      <label>Bank account
        <select required value={options.account_id} onChange={(e) => setOptions({ ...options, account_id: e.target.value })}>
          <option value="">Choose</option>
          {banks.map((b) => <option key={b.id} value={b.id}>{b.code} {b.name}</option>)}
        </select>
      </label>
    );
  }
  if (kind === 'invoices' || kind === 'bills') {
    return (
      <div className="stack" style={{ gap: 6 }}>
        <label style={{ display: 'flex', gap: 8, alignItems: 'center' }}>
          <input type="checkbox" checked={kind === 'invoices' ? options.create_customers : options.create_vendors}
            onChange={(e) => setOptions({ ...options, [kind === 'invoices' ? 'create_customers' : 'create_vendors']: e.target.checked })} />
          Add {kind === 'invoices' ? 'customers' : 'vendors'} that aren’t in Get-ly yet
        </label>
        <label style={{ display: 'flex', gap: 8, alignItems: 'flex-start' }}>
          <input type="checkbox" checked={options.already_counted} onChange={(e) => setOptions({ ...options, already_counted: e.target.checked })} />
          <span>These were already counted in my old books’ profit
            <span className="muted small" style={{ display: 'block' }}>One journal entry then moves them from this year’s {kind === 'invoices' ? 'sales' : 'costs'} to retained earnings, so they aren’t counted twice.</span>
          </span>
        </label>
      </div>
    );
  }
  return null;
}
