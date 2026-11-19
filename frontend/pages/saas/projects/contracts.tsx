import Link from 'next/link';
import { useRouter } from 'next/router';
import { FormEvent, useEffect, useMemo, useState } from 'react';
import AppShell from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import Modal from '@/components/Modal';
import ProjectsNav from '@/components/ProjectsNav';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { formatDate, money, today } from '@/lib/api';
import { currentTenantId, rows, rpc } from '@/lib/db';
import { getSupabase } from '@/lib/supabase';
import useSubmit from '@/lib/useSubmit';

export default function Contracts() {
  return <AppShell><ContractsApp /></AppShell>;
}

type Tab = 'boq' | 'claims' | 'diary';
const BUCKET = 'site-diary';
const num = (value: any) => Number(value || 0);

// Splits pasted or CSV text into BOQ lines. Accepts tabs (from a spreadsheet) or commas, with or
// without a header row. Columns: section, description, unit, quantity, rate.
function parseBoq(text: string) {
  const split = (line: string) => {
    if (line.includes('\t')) return line.split('\t');
    const out: string[] = [];
    let cur = '';
    let quoted = false;
    for (let i = 0; i < line.length; i += 1) {
      const ch = line[i];
      if (ch === '"') {
        if (quoted && line[i + 1] === '"') { cur += '"'; i += 1; } else quoted = !quoted;
      } else if (ch === ',' && !quoted) { out.push(cur); cur = ''; } else cur += ch;
    }
    out.push(cur);
    return out;
  };
  const clean = (value: string | undefined) => (value || '').replace(/[,\s]/g, '');
  const lines = text.split(/\r?\n/).map((line) => line.trim()).filter(Boolean).map(split);
  if (lines.length && /description/i.test(lines[0].join(' '))) lines.shift();
  return lines.map((cells) => {
    const c = cells.map((cell) => cell.trim());
    if (c.length >= 5) return { section: c[0], description: c[1], unit: c[2], quantity: clean(c[3]), rate: clean(c[4]) };
    if (c.length === 4) return { section: 'General', description: c[0], unit: c[1], quantity: clean(c[2]), rate: clean(c[3]) };
    return { section: 'General', description: c[0], unit: 'item', quantity: clean(c[1]) || '1', rate: clean(c[2]) || '0' };
  }).filter((row) => row.description);
}

function ContractsApp() {
  const router = useRouter();
  const [projects, setProjects] = useState<any[] | null>(null);
  const [projectId, setProjectId] = useState('');
  const [data, setData] = useState<any>(null);
  const [tab, setTab] = useState<Tab>('boq');
  const [error, setError] = useState('');

  useEffect(() => {
    rpc('projects', 'construction_projects').then((list: any[]) => {
      setProjects(list);
      const wanted = typeof router.query.project === 'string' ? router.query.project : '';
      setProjectId(list.find((p) => p.id === wanted)?.id || list[0]?.id || '');
    }).catch((err) => setError(err.message));
  }, [router.query.project]);

  const load = async (id = projectId) => {
    if (!id) return;
    try {
      setData(await rpc('projects', 'construction_overview', { p_project: id }));
      setError('');
    } catch (err: any) {
      setError(err.message);
    }
  };

  useEffect(() => {
    setData(null);
    load(projectId);
  }, [projectId]);

  return (
    <div className="stack">
      <ProjectsNav />
      <div className="page-head">
        <div>
          <h1>Contracts</h1>
          <p className="muted">Bill of quantities, progress claims with retention, and the daily site diary for each job.</p>
        </div>
        {projects && projects.length > 0 && (
          <select value={projectId} onChange={(e) => setProjectId(e.target.value)} aria-label="Project" style={{ minWidth: 240 }}>
            {projects.map((p) => <option key={p.id} value={p.id}>{p.number} {p.name}</option>)}
          </select>
        )}
      </div>

      {error && <p className="error">{error}</p>}

      {projects && projects.length === 0 ? (
        <div className="card"><EmptyState icon="projects" title="No projects yet" line="Create a project first, then build its bill of quantities here." action={{ label: 'New project', href: '/saas/projects?new=1' }} /></div>
      ) : !data ? (error ? null : <SkeletonTable rows={5} columns={6} />) : (
        <>
          <div className="stats">
            <div className="card"><span className="muted">Contract value</span><strong>{money(data.contract_value)}</strong></div>
            <div className="card"><span className="muted">Billed to date</span><strong>{money(data.billed_to_date)}</strong></div>
            <div className="card"><span className="muted">Retention held</span><strong>{money(data.retention_held)}</strong></div>
            <div className="card"><span className="muted">Left to bill</span><strong>{money(data.left_to_bill)}</strong></div>
          </div>

          <div className="tabs" role="tablist" aria-label="Contract">
            {([['boq', 'Bill of quantities'], ['claims', 'Progress claims'], ['diary', 'Site diary']] as [Tab, string][]).map(([key, label]) => (
              <button key={key} type="button" role="tab" aria-selected={tab === key} className={tab === key ? 'active' : ''} onClick={() => setTab(key)}>{label}</button>
            ))}
          </div>

          {tab === 'boq' && <BoqTab data={data} reload={load} />}
          {tab === 'claims' && <ClaimsTab data={data} reload={load} />}
          {tab === 'diary' && <DiaryTab data={data} reload={load} />}
        </>
      )}
    </div>
  );
}

// ---------- Bill of quantities ----------

function BoqTab({ data, reload }: { data: any; reload: () => Promise<void> }) {
  const [editing, setEditing] = useState<any>(null);
  const [importing, setImporting] = useState(false);
  const { busy, run } = useSubmit();
  const boq: any[] = data.boq;
  const sections = useMemo(() => {
    const map = new Map<string, any[]>();
    for (const row of boq) map.set(row.section, [...(map.get(row.section) || []), row]);
    return Array.from(map.entries());
  }, [boq]);
  const cost = data.can_see_cost;

  const remove = (row: any) => run(async () => {
    if (!window.confirm(`Delete "${row.description}"?`)) return;
    try {
      await rpc('projects', 'delete_boq_line', { p_id: row.id });
      toast.success('Line deleted');
      await reload();
    } catch (err: any) {
      toast.error(err.message);
    }
  });

  return (
    <div className="stack">
      {data.can_edit && (
        <div style={{ display: 'flex', gap: 8, justifyContent: 'flex-end' }}>
          <button onClick={() => setImporting(true)}>Import or paste</button>
          <button className="primary" onClick={() => setEditing({ section: sections[sections.length - 1]?.[0] || 'General', unit: 'item', quantity: 1, rate: 0 })}>Add line</button>
        </div>
      )}
      {boq.length === 0 ? (
        <div className="card"><EmptyState icon="item" title="No bill of quantities yet" line="Paste it from a spreadsheet or add lines one by one. Each line is quantity times rate." /></div>
      ) : (
        <div className="card table-wrap">
          <table>
            <thead>
              <tr><th>Description</th><th>Unit</th><th style={{ textAlign: 'right' }}>Quantity</th><th style={{ textAlign: 'right' }}>Rate</th><th style={{ textAlign: 'right' }}>Amount</th><th style={{ textAlign: 'right' }}>Claimed</th>{cost && <th style={{ textAlign: 'right' }}>Actual cost</th>}{cost && <th style={{ textAlign: 'right' }}>Margin</th>}<th /></tr>
            </thead>
            <tbody>
              {sections.map(([section, lines]) => {
                const subtotal = lines.reduce((sum, row) => sum + num(row.amount), 0);
                const subcost = lines.reduce((sum, row) => sum + num(row.actual_cost), 0);
                return [
                  <tr key={`h-${section}`}><td colSpan={cost ? 9 : 7}><strong>{section}</strong></td></tr>,
                  ...lines.map((row) => (
                    <tr key={row.id}>
                      <td>{row.description}</td>
                      <td>{row.unit}</td>
                      <td style={{ textAlign: 'right' }}>{num(row.quantity)}</td>
                      <td style={{ textAlign: 'right' }}>{money(row.rate)}</td>
                      <td style={{ textAlign: 'right' }}>{money(row.amount)}</td>
                      <td style={{ textAlign: 'right' }}>{num(row.claimed_pct)}%</td>
                      {cost && <td style={{ textAlign: 'right' }}>{money(row.actual_cost)}</td>}
                      {cost && <td style={{ textAlign: 'right' }} className={num(row.amount) - num(row.actual_cost) < 0 ? 'error' : ''}>{money(num(row.amount) - num(row.actual_cost))}</td>}
                      <td style={{ textAlign: 'right', whiteSpace: 'nowrap' }}>
                        {data.can_edit && <><button className="link" onClick={() => setEditing(row)}>Edit</button>{' '}<button className="link" disabled={busy} onClick={() => remove(row)}>Delete</button></>}
                      </td>
                    </tr>
                  )),
                  <tr key={`t-${section}`}><td colSpan={4} className="muted">{section} total</td><td style={{ textAlign: 'right' }}><strong>{money(subtotal)}</strong></td><td />{cost && <td style={{ textAlign: 'right' }}>{money(subcost)}</td>}{cost && <td style={{ textAlign: 'right' }}>{money(subtotal - subcost)}</td>}<td /></tr>
                ];
              })}
              <tr><td colSpan={4}><strong>Bill of quantities total</strong></td><td style={{ textAlign: 'right' }}><strong>{money(data.boq_total)}</strong></td><td />{cost && <td style={{ textAlign: 'right' }}><strong>{money(data.actual_cost)}</strong></td>}{cost && <td style={{ textAlign: 'right' }}><strong>{money(num(data.boq_total) - num(data.actual_cost))}</strong></td>}<td /></tr>
            </tbody>
          </table>
        </div>
      )}
      {cost && (
        <p className="muted" style={{ margin: 0 }}>
          Actual cost is what you enter per line (materials, subcontracts). Labour logged on this project&apos;s timesheets so far costs {money(data.labour_cost)}, so total cost to date is {money(num(data.actual_cost) + num(data.labour_cost))} against {money(data.boq_total)}.
        </p>
      )}
      {editing && <BoqLineForm projectId={data.project.id} line={editing} cost={cost} onClose={() => setEditing(null)} onSaved={reload} />}
      {importing && <BoqImport projectId={data.project.id} onClose={() => setImporting(false)} onSaved={reload} />}
    </div>
  );
}

function BoqLineForm({ projectId, line, cost, onClose, onSaved }: { projectId: string; line: any; cost: boolean; onClose: () => void; onSaved: () => Promise<void> }) {
  const [form, setForm] = useState({ section: line.section || '', description: line.description || '', unit: line.unit || 'item', quantity: String(line.quantity ?? 1), rate: String(line.rate ?? 0), actual_cost: String(line.actual_cost ?? 0) });
  const { busy, run } = useSubmit();
  const set = (key: string) => (e: any) => setForm({ ...form, [key]: e.target.value });
  const submit = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      try {
        await rpc('projects', 'save_boq_line', {
          p_project: projectId, p_id: line.id || null, p_section: form.section, p_description: form.description, p_unit: form.unit,
          p_quantity: Number(form.quantity), p_rate: Number(form.rate), p_actual_cost: cost ? Number(form.actual_cost) : null
        });
        toast.success(line.id ? 'Line saved' : 'Line added');
        await onSaved();
        onClose();
      } catch (err: any) {
        toast.error(err.message);
      }
    });
  };
  return (
    <Modal title={line.id ? 'Edit line' : 'Add line'} onClose={onClose}>
      <form className="stack" onSubmit={submit}>
        <div className="form-grid">
          <label>Section<input value={form.section} onChange={set('section')} placeholder="Groundworks" /></label>
          <label>Unit<input value={form.unit} onChange={set('unit')} placeholder="m3" maxLength={20} /></label>
        </div>
        <label>Description<input value={form.description} onChange={set('description')} required maxLength={500} /></label>
        <div className="form-grid">
          <label>Quantity<input type="number" min="0" step="any" value={form.quantity} onChange={set('quantity')} required /></label>
          <label>Rate<input type="number" min="0" step="0.01" value={form.rate} onChange={set('rate')} required /></label>
        </div>
        {cost && <label>Actual cost so far<input type="number" min="0" step="0.01" value={form.actual_cost} onChange={set('actual_cost')} /></label>}
        <p className="muted" style={{ margin: 0 }}>Amount: {money(Number(form.quantity || 0) * Number(form.rate || 0))}</p>
        <div style={{ display: 'flex', gap: 8, justifyContent: 'flex-end' }}>
          <button type="button" onClick={onClose}>Cancel</button>
          <button className="primary" disabled={busy}>Save</button>
        </div>
      </form>
    </Modal>
  );
}

function BoqImport({ projectId, onClose, onSaved }: { projectId: string; onClose: () => void; onSaved: () => Promise<void> }) {
  const [text, setText] = useState('');
  const { busy, run } = useSubmit();
  const parsed = useMemo(() => parseBoq(text), [text]);
  const total = parsed.reduce((sum, row) => sum + Number(row.quantity || 0) * Number(row.rate || 0), 0);
  const readFile = async (file?: File) => { if (file) setText(await file.text()); };
  const submit = () => run(async () => {
    try {
      const result = await rpc('projects', 'import_boq', { p_project: projectId, p_lines: parsed });
      toast.success('Bill of quantities imported', { detail: `${result.added} lines` });
      await onSaved();
      onClose();
    } catch (err: any) {
      toast.error(err.message);
    }
  });
  return (
    <Modal title="Import a bill of quantities" onClose={onClose}>
      <div className="stack">
        <p className="muted" style={{ margin: 0 }}>Paste rows from a spreadsheet or choose a CSV file. Columns: section, description, unit, quantity, rate. A header row is skipped.</p>
        <input type="file" accept=".csv,text/csv,text/plain" onChange={(e) => readFile(e.target.files?.[0])} />
        <textarea rows={8} value={text} onChange={(e) => setText(e.target.value)} placeholder={'Groundworks\tExcavation\tm3\t120\t45\nFrame\tConcrete slab\tm3\t30\t210'} />
        {parsed.length > 0 && <p style={{ margin: 0 }}>{parsed.length} lines, worth {money(total)}. They are added after any lines you already have.</p>}
        <div style={{ display: 'flex', gap: 8, justifyContent: 'flex-end' }}>
          <button type="button" onClick={onClose}>Cancel</button>
          <button className="primary" disabled={busy || parsed.length === 0} onClick={submit}>Import {parsed.length || ''} lines</button>
        </div>
      </div>
    </Modal>
  );
}

// ---------- Progress claims ----------

const STATUS: Record<string, string> = { draft: 'Draft', sent: 'Sent', partial: 'Part paid', paid: 'Paid', void: 'Void' };

function ClaimsTab({ data, reload }: { data: any; reload: () => Promise<void> }) {
  const [claiming, setClaiming] = useState(false);
  const [terms, setTerms] = useState(false);
  const { busy, run } = useSubmit();
  const draft = data.claims.some((c: any) => c.invoice_status === 'draft');

  const release = () => run(async () => {
    const answer = window.prompt(`How much retention to release? Up to ${money(data.retention_held)} is held.`, String(num(data.retention_held)));
    if (answer === null) return;
    try {
      const result = await rpc('projects', 'release_retention', { p_project: data.project.id, p_amount: Number(answer), p_due_days: 30 });
      toast.success('Retention release invoice drafted', { detail: `${result.invoice_number} for ${money(result.amount)}` });
      await reload();
    } catch (err: any) {
      toast.error(err.message);
    }
  });

  return (
    <div className="stack">
      <div className="card" style={{ display: 'flex', gap: 16, alignItems: 'center', flexWrap: 'wrap' }}>
        <span>Retention: <strong>{num(data.retention_pct)}%</strong> of each claim</span>
        <span className="muted">Released so far {money(data.retention_released)}</span>
        <div style={{ flex: 1 }} />
        {data.can_bill && <button onClick={() => setTerms(true)}>Contract terms</button>}
        {data.can_bill && <button disabled={busy || draft || num(data.retention_held) <= 0} onClick={release}>Release retention</button>}
        {data.can_bill && <button className="primary" disabled={draft} onClick={() => setClaiming(true)}>New progress claim</button>}
      </div>
      {draft && <p className="muted" style={{ margin: 0 }}>A claim invoice is still a draft. Send or void it in Accounting before raising the next one. Totals count sent invoices only.</p>}
      {!data.can_bill && <p className="muted" style={{ margin: 0 }}>Only owners, admins and accountants can raise claims.</p>}

      {data.claims.length === 0 ? (
        <div className="card"><EmptyState icon="invoice" title="No claims yet" line="Each claim bills the work done since the last one and holds back retention until the job is handed over." /></div>
      ) : (
        <div className="card table-wrap">
          <table>
            <thead><tr><th>Claim</th><th>Period to</th><th style={{ textAlign: 'right' }}>Work to date</th><th style={{ textAlign: 'right' }}>This claim</th><th style={{ textAlign: 'right' }}>Retention</th><th style={{ textAlign: 'right' }}>Due now</th><th>Invoice</th></tr></thead>
            <tbody>
              {data.claims.map((c: any) => (
                <tr key={c.id}>
                  <td>{c.kind === 'release' ? `Retention release ${c.number}` : `Claim ${c.number}`}</td>
                  <td>{formatDate(c.period_end)}</td>
                  <td style={{ textAlign: 'right' }}>{c.kind === 'progress' ? money(c.gross_to_date) : ''}</td>
                  <td style={{ textAlign: 'right' }}>{c.kind === 'progress' ? money(c.period_gross) : ''}</td>
                  <td style={{ textAlign: 'right' }}>{c.kind === 'progress' ? `${money(c.retention_amount)} held` : `${money(c.retention_amount)} released`}</td>
                  <td style={{ textAlign: 'right' }}>{money(c.invoice_total ?? c.net_amount)}</td>
                  <td>{c.invoice_id ? <Link href={`/saas/accounting/invoice/${c.invoice_id}`}>{c.invoice_number}</Link> : ''} <span className="badge">{STATUS[c.invoice_status] || c.invoice_status}</span></td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      )}
      <p className="muted" style={{ margin: 0 }}>When a claim invoice is sent, the full value of work is booked as revenue and the retention goes to Retentions receivable. A release invoice moves it back to the customer&apos;s balance. Voiding an invoice reverses both.</p>
      {claiming && <ClaimForm data={data} onClose={() => setClaiming(false)} onSaved={reload} />}
      {terms && <TermsForm data={data} onClose={() => setTerms(false)} onSaved={reload} />}
    </div>
  );
}

function TermsForm({ data, onClose, onSaved }: { data: any; onClose: () => void; onSaved: () => Promise<void> }) {
  const [pct, setPct] = useState(String(num(data.retention_pct)));
  const [value, setValue] = useState(data.contract_value_set ? String(num(data.contract_value)) : '');
  const { busy, run } = useSubmit();
  const submit = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      try {
        await rpc('projects', 'set_contract_terms', { p_project: data.project.id, p_retention_pct: Number(pct), p_contract_value: value === '' ? null : Number(value) });
        toast.success('Contract terms saved');
        await onSaved();
        onClose();
      } catch (err: any) {
        toast.error(err.message);
      }
    });
  };
  return (
    <Modal title="Contract terms" onClose={onClose}>
      <form className="stack" onSubmit={submit}>
        <label>Retention percent<input type="number" min="0" max="50" step="0.01" value={pct} onChange={(e) => setPct(e.target.value)} required /></label>
        <label>Contract value<input type="number" min="0" step="0.01" value={value} onChange={(e) => setValue(e.target.value)} placeholder={`Leave empty to use the bill of quantities (${money(data.boq_total)})`} /></label>
        <p className="muted" style={{ margin: 0 }}>A new retention percent applies to claims raised from now on.</p>
        <div style={{ display: 'flex', gap: 8, justifyContent: 'flex-end' }}>
          <button type="button" onClick={onClose}>Cancel</button>
          <button className="primary" disabled={busy}>Save</button>
        </div>
      </form>
    </Modal>
  );
}

function ClaimForm({ data, onClose, onSaved }: { data: any; onClose: () => void; onSaved: () => Promise<void> }) {
  const boq: any[] = data.boq;
  const [pcts, setPcts] = useState<Record<string, string>>(() => Object.fromEntries(boq.map((row) => [row.id, String(num(row.claimed_pct))])));
  const [overall, setOverall] = useState('');
  const [periodEnd, setPeriodEnd] = useState(today());
  const [dueDays, setDueDays] = useState('30');
  const [taxRate, setTaxRate] = useState('');
  const [taxRates, setTaxRates] = useState<any[]>([]);
  const { busy, run } = useSubmit();

  useEffect(() => {
    rows('accounting', 'tax_rates').then(setTaxRates).catch(() => setTaxRates([]));
  }, []);

  const toDate = boq.length
    ? boq.reduce((sum, row) => sum + Math.round(num(row.amount) * Number(pcts[row.id] || 0)) / 100, 0)
    : Math.round(num(data.contract_value) * Number(overall || 0)) / 100;
  const period = Math.round((toDate - num(data.billed_to_date)) * 100) / 100;
  const retention = Math.round(period * num(data.retention_pct)) / 100;

  const submit = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      try {
        const result = await rpc('projects', 'create_progress_claim', {
          p_project: data.project.id, p_period_end: periodEnd,
          p_lines: boq.length ? boq.map((row) => ({ boq_line_id: row.id, pct: Number(pcts[row.id] || 0) })) : null,
          p_overall_pct: boq.length ? null : Number(overall), p_due_days: Number(dueDays), p_tax_rate: taxRate || null
        });
        toast.success('Claim invoice drafted', { detail: `${result.invoice_number}: ${money(result.invoice_total)} due now, ${money(result.retention)} held` });
        await onSaved();
        onClose();
      } catch (err: any) {
        toast.error(err.message);
      }
    });
  };

  return (
    <Modal title="New progress claim" onClose={onClose}>
      <form className="stack" onSubmit={submit}>
        <div className="form-grid">
          <label>Work up to<input type="date" value={periodEnd} onChange={(e) => setPeriodEnd(e.target.value)} required /></label>
          <label>Days to pay<input type="number" min="0" max="365" value={dueDays} onChange={(e) => setDueDays(e.target.value)} /></label>
        </div>
        {taxRates.length > 0 && (
          <label>Tax on work done<select value={taxRate} onChange={(e) => setTaxRate(e.target.value)}>
            <option value="">No tax</option>
            {taxRates.map((t) => <option key={t.id} value={t.id}>{t.name} ({num(t.rate)}%)</option>)}
          </select></label>
        )}
        {boq.length ? (
          <div className="table-wrap" style={{ maxHeight: 320, overflow: 'auto' }}>
            <table>
              <thead><tr><th>Line</th><th style={{ textAlign: 'right' }}>Amount</th><th style={{ textAlign: 'right' }}>Complete to date %</th></tr></thead>
              <tbody>
                {boq.map((row) => (
                  <tr key={row.id}>
                    <td>{row.section}: {row.description}</td>
                    <td style={{ textAlign: 'right' }}>{money(row.amount)}</td>
                    <td style={{ textAlign: 'right' }}><input type="number" min="0" max="100" step="0.01" style={{ width: 90 }} value={pcts[row.id]} onChange={(e) => setPcts({ ...pcts, [row.id]: e.target.value })} /></td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
        ) : (
          <label>Percent of the contract complete to date<input type="number" min="0" max="100" step="0.01" value={overall} onChange={(e) => setOverall(e.target.value)} required /></label>
        )}
        <div className="card" style={{ display: 'grid', gap: 4 }}>
          <span>Work to date {money(toDate)} less billed {money(data.billed_to_date)}</span>
          <span>This claim <strong>{money(period)}</strong>, retention held {money(retention)}, due now <strong>{money(period - retention)}</strong>{taxRate ? ' plus tax' : ''}</span>
        </div>
        <p className="muted" style={{ margin: 0 }}>This drafts an invoice. Nothing is posted to your books until you send it from Accounting.</p>
        <div style={{ display: 'flex', gap: 8, justifyContent: 'flex-end' }}>
          <button type="button" onClick={onClose}>Cancel</button>
          <button className="primary" disabled={busy || period <= 0}>Draft claim invoice</button>
        </div>
      </form>
    </Modal>
  );
}

// ---------- Site diary ----------

function DiaryTab({ data, reload }: { data: any; reload: () => Promise<void> }) {
  const [editing, setEditing] = useState<any>(null);
  const [urls, setUrls] = useState<Record<string, string>>({});
  const { busy, run } = useSubmit();
  const diary: any[] = data.diary;

  useEffect(() => {
    const paths = diary.flatMap((d) => d.photos || []);
    if (!paths.length) return;
    getSupabase().storage.from(BUCKET).createSignedUrls(paths, 3600).then(({ data: signed }) => {
      const out: Record<string, string> = {};
      for (const row of signed || []) if (row.path && row.signedUrl) out[row.path] = row.signedUrl;
      setUrls(out);
    });
  }, [diary]);

  const remove = (row: any) => run(async () => {
    if (!window.confirm(`Delete the diary for ${formatDate(row.entry_date)}?`)) return;
    try {
      await rpc('projects', 'delete_diary_entry', { p_id: row.id });
      if (row.photos?.length) await getSupabase().storage.from(BUCKET).remove(row.photos);
      toast.success('Diary entry deleted');
      await reload();
    } catch (err: any) {
      toast.error(err.message);
    }
  });

  return (
    <div className="stack">
      {data.can_edit && (
        <div style={{ display: 'flex', justifyContent: 'flex-end' }}>
          <button className="primary" onClick={() => setEditing(diary.find((d) => d.entry_date === today()) || { entry_date: today(), photos: [] })}>Today&apos;s diary</button>
        </div>
      )}
      {diary.length === 0 ? (
        <div className="card"><EmptyState icon="docs" title="No diary entries yet" line="Log the weather, who was on site, what got done and anything that held you up. It is your record if a delay is disputed." /></div>
      ) : diary.map((row) => (
        <div key={row.id} className="card stack">
          <div style={{ display: 'flex', gap: 12, alignItems: 'baseline', flexWrap: 'wrap' }}>
            <strong>{formatDate(row.entry_date)}</strong>
            {row.weather && <span className="badge">{row.weather}</span>}
            <span className="muted">{row.workforce} on site</span>
            <div style={{ flex: 1 }} />
            {data.can_edit && <><button className="link" onClick={() => setEditing(row)}>Edit</button><button className="link" disabled={busy} onClick={() => remove(row)}>Delete</button></>}
          </div>
          {row.work_done && <p style={{ margin: 0, whiteSpace: 'pre-wrap' }}>{row.work_done}</p>}
          {row.delays && <p style={{ margin: 0, whiteSpace: 'pre-wrap' }}><strong>Delays:</strong> {row.delays}</p>}
          {row.photos?.length > 0 && (
            <div style={{ display: 'flex', gap: 8, flexWrap: 'wrap' }}>
              {row.photos.map((path: string) => urls[path]
                ? <a key={path} href={urls[path]} target="_blank" rel="noreferrer"><img src={urls[path]} alt="Site photo" style={{ width: 96, height: 96, objectFit: 'cover', borderRadius: 6 }} /></a>
                : <span key={path} className="muted">Photo</span>)}
            </div>
          )}
        </div>
      ))}
      {editing && <DiaryForm projectId={data.project.id} entry={editing} onClose={() => setEditing(null)} onSaved={reload} />}
    </div>
  );
}

function DiaryForm({ projectId, entry, onClose, onSaved }: { projectId: string; entry: any; onClose: () => void; onSaved: () => Promise<void> }) {
  const [form, setForm] = useState({ entry_date: entry.entry_date, weather: entry.weather || '', workforce: String(entry.workforce ?? 0), work_done: entry.work_done || '', delays: entry.delays || '' });
  const [photos, setPhotos] = useState<string[]>(entry.photos || []);
  const [uploading, setUploading] = useState(false);
  const { busy, run } = useSubmit();
  const set = (key: string) => (e: any) => setForm({ ...form, [key]: e.target.value });

  const addPhotos = async (files: FileList | null) => {
    if (!files?.length) return;
    setUploading(true);
    try {
      const tenant = await currentTenantId();
      const added: string[] = [];
      for (const file of Array.from(files).slice(0, 20 - photos.length)) {
        const ext = (file.name.split('.').pop() || 'jpg').toLowerCase().replace(/[^a-z0-9]/g, '') || 'jpg';
        const path = `${tenant}/${projectId}/${Date.now()}-${Math.random().toString(36).slice(2, 8)}.${ext}`;
        const { error } = await getSupabase().storage.from(BUCKET).upload(path, file, { contentType: file.type || undefined, upsert: false });
        if (error) throw new Error(error.message.includes('row-level') ? 'You can’t add photos to this project' : 'A photo didn’t upload. Use JPG, PNG or WebP under 5 MB.');
        added.push(path);
      }
      setPhotos([...photos, ...added]);
    } catch (err: any) {
      toast.error(err.message);
    } finally {
      setUploading(false);
    }
  };

  const submit = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      try {
        await rpc('projects', 'save_diary_entry', {
          p_project: projectId, p_date: form.entry_date, p_weather: form.weather, p_workforce: Number(form.workforce || 0),
          p_work_done: form.work_done, p_delays: form.delays, p_photos: photos
        });
        const dropped = (entry.photos || []).filter((p: string) => !photos.includes(p));
        if (dropped.length) await getSupabase().storage.from(BUCKET).remove(dropped);
        toast.success('Diary saved');
        await onSaved();
        onClose();
      } catch (err: any) {
        toast.error(err.message);
      }
    });
  };

  return (
    <Modal title="Site diary" onClose={onClose}>
      <form className="stack" onSubmit={submit}>
        <div className="form-grid">
          <label>Day<input type="date" value={form.entry_date} max={today()} onChange={set('entry_date')} required disabled={Boolean(entry.id)} /></label>
          <label>Weather<input value={form.weather} onChange={set('weather')} placeholder="Dry, 18°C" maxLength={120} /></label>
          <label>People on site<input type="number" min="0" value={form.workforce} onChange={set('workforce')} /></label>
        </div>
        <label>Work done<textarea rows={4} value={form.work_done} onChange={set('work_done')} maxLength={5000} /></label>
        <label>Delays or problems<textarea rows={3} value={form.delays} onChange={set('delays')} maxLength={5000} placeholder="Rain stopped work after 2pm, steel delivery a day late" /></label>
        <label>Photos<input type="file" accept="image/jpeg,image/png,image/webp" multiple disabled={uploading || photos.length >= 20} onChange={(e) => addPhotos(e.target.files)} /></label>
        {photos.length > 0 && (
          <div style={{ display: 'flex', gap: 8, flexWrap: 'wrap' }}>
            {photos.map((path) => <button type="button" key={path} className="badge" onClick={() => setPhotos(photos.filter((p) => p !== path))}>{path.split('/').pop()} ×</button>)}
          </div>
        )}
        <div style={{ display: 'flex', gap: 8, justifyContent: 'flex-end' }}>
          <button type="button" onClick={onClose}>Cancel</button>
          <button className="primary" disabled={busy || uploading}>{uploading ? 'Uploading photos' : 'Save'}</button>
        </div>
      </form>
    </Modal>
  );
}
