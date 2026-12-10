import { CSSProperties, FormEvent, useCallback, useEffect, useMemo, useState } from 'react';
import AppShell, { useAccount } from '@/components/AppShell';
import ErrorNotice from '@/components/ErrorNotice';
import { SkeletonTable } from '@/components/Skeleton';
import EmptyState from '@/components/EmptyState';
import Stat from '@/components/ui/Stat';
import { FilterPills, useSort, SortTh } from '@/components/AccountingKit';
import { formatDate } from '@/lib/api';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';

export default function TaxFiling() {
  return <AppShell><TaxFilingApp /></AppShell>;
}

const JURISDICTIONS = ['HMRC (UK)', 'ZATCA (Saudi Arabia)', 'FTA (UAE)', 'IRS (US Federal)', 'CRA (Canada)', 'ATO (Australia)', 'FBR (Pakistan)', 'GOSI (Saudi Arabia)'];
const TAX_TYPES: { value: string; label: string }[] = [
  { value: 'income', label: 'Income tax withheld' },
  { value: 'social_security', label: 'Social security / pension' },
  { value: 'unemployment', label: 'Unemployment' },
  { value: 'sales', label: 'Sales tax / VAT' },
  { value: 'custom', label: 'Other' }
];
const taxLabel = (value: string) => TAX_TYPES.find((t) => t.value === value)?.label || value;
const OPEN_STATUSES = ['draft', 'ready', 'overdue'];
// Tax authorities and short names people type into the jurisdiction box.
const JURISDICTION_ALIASES: [RegExp, string][] = [
  [/\b(hmrc|uk|u\.k\.)\b/i, 'GB'], [/\b(irs|usa|us|u\.s\.)\b/i, 'US'], [/\b(zatca|gosi|ksa)\b/i, 'SA'],
  [/\b(fta|uae)\b/i, 'AE'], [/\bcra\b/i, 'CA'], [/\bato\b/i, 'AU'], [/\bfbr\b/i, 'PK'], [/\b(ird)\b/i, 'NZ']
];
const countryForJurisdiction = (text: string, countries: { code: string; name: string }[]) => {
  const lower = text.toLowerCase();
  const byName = [...countries].sort((a, b) => b.name.length - a.name.length).find((c) => lower.includes(c.name.toLowerCase()));
  if (byName) return byName.code;
  const alias = JURISDICTION_ALIASES.find(([pattern]) => pattern.test(text));
  return alias ? alias[1] : '';
};
const STATUS_BADGE: Record<string, string> = { paid: 'paid', accepted: 'accepted', submitted: 'sent', ready: 'pending', draft: 'new', overdue: 'overdue' };
type Show = 'all' | 'open' | 'overdue' | 'filed';
const GROUP_BOX: CSSProperties = { padding: 'var(--s-4, 1rem)', border: '1px solid var(--border)', borderRadius: 8, minWidth: 0 };
const BLANK_FILING = { jurisdiction: '', period: '', tax_type: 'income', due_date: '', amount_due: '', notes: '' };

function TaxFilingApp() {
  const account = useAccount();
  const canEdit = !!account?.canEdit;
  const [filings, setFilings] = useState<any[]>([]);
  const [error, setError] = useState('');
  const [problem, setProblem] = useState('');
  const [selectedFiling, setSelectedFiling] = useState<any>(null);
  const [showForm, setShowForm] = useState(false);
  const [adding, setAdding] = useState(false);
  const [draft, setDraft] = useState<any>(BLANK_FILING);
  const [addProblem, setAddProblem] = useState('');
  const [checklist, setChecklist] = useState<any>(null);
  const [checklistCountry, setChecklistCountry] = useState('');
  const [checklistError, setChecklistError] = useState('');
  const [checklistFilingId, setChecklistFilingId] = useState('');
  const [ticks, setTicks] = useState<Record<string, { at: string; by: string }>>({});
  const { busy, run } = useSubmit();
  const [loaded, setLoaded] = useState(false);
  const [query, setQuery] = useState('');
  const [show, setShow] = useState<Show>('all');
  const isOpen = (f: any) => OPEN_STATUSES.includes(f.status);
  const listed = useMemo(() => {
    const q = query.trim().toLowerCase();
    return filings.filter((f) => (show === 'all' || (show === 'overdue' ? f.is_overdue : show === 'open' ? isOpen(f) : !isOpen(f)))
      && (!q || `${f.jurisdiction} ${taxLabel(f.tax_type)} ${f.period} ${f.status}`.toLowerCase().includes(q)));
  }, [filings, query, show]);
  const { sorted, sort, toggle } = useSort(listed, (f: any, key) => (key === 'amount_due' ? (f.amount_due == null ? null : Number(f.amount_due)) : key === 'tax_type' ? taxLabel(f.tax_type) : f[key]));

  const loadChecklist = useCallback(async (country: string) => {
    try {
      const result = await rpc('hr', 'tax_filing_checklist', { p_country: country || null });
      setChecklist(result);
      setChecklistError('');
    } catch (err: any) {
      setChecklistError(err.message);
    }
  }, []);

  useEffect(() => { loadChecklist(checklistCountry); }, [loadChecklist, checklistCountry]);

  const applyTicks = (rows: any[]) => {
    const next: Record<string, { at: string; by: string }> = {};
    (rows || []).forEach((row) => { next[`${row.group}|${row.step}`] = { at: row.at, by: row.by }; });
    setTicks(next);
  };

  const loadTicks = useCallback(async (filingId: string) => {
    if (!filingId) { setTicks({}); return; }
    try {
      applyTicks(await rpc('hr', 'filing_checklist_ticks', { p_filing_id: filingId }));
    } catch (err: any) {
      toast.error("Ticks didn't load", { detail: err.message });
    }
  }, []);

  useEffect(() => { loadTicks(checklistFilingId); }, [loadTicks, checklistFilingId]);

  // Start on the first filing still waiting to be filed.
  useEffect(() => {
    if (checklistFilingId && filings.some((f) => f.id === checklistFilingId)) return;
    const open = filings.find((f) => OPEN_STATUSES.includes(f.status)) || filings[0];
    setChecklistFilingId(open ? open.id : '');
  }, [filings, checklistFilingId]);

  // Show the checklist for the filing's own country when its jurisdiction names one.
  const [countryList, setCountryList] = useState<any[] | null>(null);
  useEffect(() => { if (!countryList && checklist?.countries) setCountryList(checklist.countries); }, [checklist, countryList]);
  useEffect(() => {
    const filing = filings.find((f) => f.id === checklistFilingId);
    if (!filing || !countryList) return;
    const code = countryForJurisdiction(filing.jurisdiction || '', countryList);
    if (code) setChecklistCountry(code);
  }, [checklistFilingId, filings, countryList]);

  const toggleStep = async (group: string, step: string, done: boolean) => {
    const key = `${group}|${step}`;
    const before = ticks;
    const next = { ...ticks };
    if (done) next[key] = { at: new Date().toISOString(), by: 'you' }; else delete next[key];
    setTicks(next);
    try {
      applyTicks(await rpc('hr', 'filing_checklist_tick', { p_filing_id: checklistFilingId, p_group: group, p_step: step, p_done: done }));
    } catch (err: any) {
      setTicks(before);
      toast.error("Couldn't save that tick", { detail: err.message });
    }
  };

  const addFiling = (event: FormEvent) => {
    event.preventDefault();
    return run(async () => {
      setAddProblem('');
      try {
        await rpc('hr', 'tax_filing_create', {
          p_jurisdiction: draft.jurisdiction,
          p_period: draft.period,
          p_tax_type: draft.tax_type,
          p_due_date: draft.due_date || null,
          p_amount_due: draft.amount_due === '' ? null : Number(draft.amount_due),
          p_notes: draft.notes
        });
        toast.success('Filing added', { detail: `${draft.jurisdiction} ${draft.period}` });
        setAdding(false);
        setDraft(BLANK_FILING);
        await load();
      } catch (err: any) {
        setAddProblem(err.message);
      }
    });
  };
  const set = (key: string) => (e: any) => setDraft({ ...draft, [key]: e.target.value });

  const load = useCallback(async () => {
    try {
      const result = await rpc('hr', 'tax_filings_upcoming');
      setFilings(result || []);
      setError('');
      setLoaded(true);
    } catch (err: any) {
      setError(err.message);
    }
  }, []);

  useEffect(() => { load(); }, [load]);

  const submitFiling = (event: FormEvent) => {
    event.preventDefault();
    if (!selectedFiling) return;

    return run(async () => {
      setProblem('');
      try {
        await rpc('hr', 'tax_filing_submit', {
          p_filing_id: selectedFiling.id,
          p_filing_reference: selectedFiling.filing_reference,
          p_evidence_url: selectedFiling.evidence_url,
          p_notes: selectedFiling.notes
        });
        toast.success('Filing submitted', { detail: `${selectedFiling.jurisdiction} ${selectedFiling.tax_type} filed` });
        setShowForm(false);
        setSelectedFiling(null);
        await load();
      } catch (err: any) {
        setProblem(err.message);
      }
    });
  };

  const head = (
    <div className="page-head">
      <div>
        <h1>Tax filing</h1>
        <p className="muted">Track and manage tax filings by jurisdiction and period.</p>
      </div>
      {canEdit && !adding && <button className="primary" onClick={() => { setAdding(true); setAddProblem(''); }}>Add filing</button>}
    </div>
  );

  const addForm = adding && (
    <section className="card">
      <h3>New tax filing</h3>
      <form onSubmit={addFiling} className="stack">
        <div className="form-grid">
          <label>Tax authority or region
            <input list="tax-jurisdictions" value={draft.jurisdiction} onChange={set('jurisdiction')} placeholder="Pick or type one" required />
            <datalist id="tax-jurisdictions">
              {JURISDICTIONS.map((j) => <option key={j} value={j} />)}
            </datalist>
          </label>
          <label>Tax type
            <select value={draft.tax_type} onChange={set('tax_type')}>
              {TAX_TYPES.map((t) => <option key={t.value} value={t.value}>{t.label}</option>)}
            </select>
          </label>
          <label>Period<input value={draft.period} onChange={set('period')} placeholder="e.g., Q4 2026 or Nov 2026" required /></label>
          <label>Due date<input type="date" value={draft.due_date} onChange={set('due_date')} required /></label>
          <label>Amount due (optional)<input type="number" inputMode="decimal" min="0" step="0.01" value={draft.amount_due} onChange={set('amount_due')} placeholder="0.00" /></label>
        </div>
        <label>Notes<textarea rows={2} value={draft.notes} onChange={set('notes')} placeholder="Anything the person filing needs to know" /></label>
        {addProblem && <p className="error" role="alert">{addProblem}</p>}
        <div className="actions">
          <button type="button" className="ghost" onClick={() => { setAdding(false); setDraft(BLANK_FILING); }}>Cancel</button>
          <button type="submit" disabled={busy} className="primary">{busy ? 'Adding…' : 'Add filing'}</button>
        </div>
      </form>
    </section>
  );

  if (error) return <div className="stack">{head}<ErrorNotice title="Filings didn’t load" message={error} onRetry={load} /></div>;
  if (!loaded) return <div className="stack">{head}<div role="status" aria-label="Loading tax filings"><SkeletonTable rows={6} columns={5} /></div></div>;

  const completed = filings.filter((f) => f.status === 'paid' || f.status === 'accepted').length;
  const pending = filings.filter((f) => isOpen(f) && !f.is_overdue).length;
  const overdue = filings.filter((f) => f.is_overdue).length;

  return (
    <div className="stack">
      {head}

      <div className="stats">
        <Stat label="Completed" value={completed.toLocaleString()} tone={completed > 0 ? 'good' : undefined} />
        <Stat label="Pending" value={pending.toLocaleString()} tone={pending > 0 ? 'warn' : undefined} />
        <Stat label="Overdue" value={overdue.toLocaleString()} tone={overdue > 0 ? 'bad' : undefined} />
      </div>

      {addForm}

      {showForm && selectedFiling && (
        <section className="card">
          <h3>Submit filing: {selectedFiling.jurisdiction} · {taxLabel(selectedFiling.tax_type)}</h3>
          <form onSubmit={submitFiling} className="stack">
            <label>Filing reference number
              <input type="text" value={selectedFiling.filing_reference || ''} onChange={(e) => setSelectedFiling({ ...selectedFiling, filing_reference: e.target.value })} placeholder="e.g., 1234567890" required />
            </label>
            <label>Evidence or confirmation URL
              <input type="url" value={selectedFiling.evidence_url || ''} onChange={(e) => setSelectedFiling({ ...selectedFiling, evidence_url: e.target.value })} placeholder="Link to filed confirmation" />
            </label>
            <label>Notes
              <textarea rows={3} value={selectedFiling.notes || ''} onChange={(e) => setSelectedFiling({ ...selectedFiling, notes: e.target.value })} placeholder="Any additional notes about this filing" />
            </label>
            {problem && <p className="error" role="alert">{problem}</p>}
            <div className="actions">
              <button type="button" className="ghost" onClick={() => { setShowForm(false); setSelectedFiling(null); }}>Cancel</button>
              <button type="submit" disabled={busy} className="primary">{busy ? 'Submitting…' : 'Mark as submitted'}</button>
            </div>
          </form>
        </section>
      )}

      <section className="card stack">
        <h3>Filing calendar</h3>
        {filings.length === 0 ? (
          <EmptyState compact icon="scheduler" title="No filings on the calendar yet" line={canEdit ? 'Put your first return on the calendar and ErpJoy counts down to its due date.' : 'An editor adds the returns to file.'}
            action={canEdit ? { label: 'Add filing', onClick: () => { setAdding(true); setAddProblem(''); } } : undefined} />
        ) : (
          <>
            <label className="muted small">Find a filing<input type="search" value={query} onChange={(e) => setQuery(e.target.value)} placeholder="Authority, tax type or period" /></label>
            <FilterPills<Show> label="Show filings" value={show} onChange={setShow} options={[
              { id: 'all', label: 'All', count: filings.length },
              { id: 'open', label: 'To file', count: filings.filter(isOpen).length },
              { id: 'overdue', label: 'Overdue', count: overdue },
              { id: 'filed', label: 'Filed', count: filings.filter((f) => !isOpen(f)).length }
            ]} />
            {sorted.length === 0 ? (
              <EmptyState compact tone={show === 'overdue' && !query ? 'done' : 'plain'} icon="search" title={show === 'overdue' && !query ? 'Nothing overdue' : 'No filings match'}
                line={query ? `Nothing matches “${query}” in this view.` : undefined} action={{ label: 'Show all', onClick: () => { setQuery(''); setShow('all'); } }} />
            ) : (
              <div className="table-wrap">
                <table>
                  <thead>
                    <tr>
                      <SortTh sortKey="jurisdiction" sort={sort} onSort={toggle}>Jurisdiction</SortTh>
                      <SortTh sortKey="tax_type" sort={sort} onSort={toggle}>Tax type</SortTh>
                      <SortTh sortKey="period" sort={sort} onSort={toggle}>Period</SortTh>
                      <SortTh sortKey="due_date" sort={sort} onSort={toggle}>Due date</SortTh>
                      <SortTh sortKey="status" sort={sort} onSort={toggle}>Status</SortTh>
                      <SortTh numeric sortKey="amount_due" sort={sort} onSort={toggle}>Amount due</SortTh>
                      <th><span className="sr-only">Actions</span></th>
                    </tr>
                  </thead>
                  <tbody>
                    {sorted.map((filing: any) => (
                      <tr key={filing.id}>
                        <td><strong>{filing.jurisdiction}</strong></td>
                        <td>{taxLabel(filing.tax_type)}</td>
                        <td>{filing.period}</td>
                        <td>
                          {filing.due_date ? formatDate(filing.due_date) : '—'}
                          {isOpen(filing) && (
                            <div className="muted small">
                              {filing.is_overdue ? <span className="badge overdue">Overdue</span> : `${Number(filing.days_until_due).toLocaleString()} ${Number(filing.days_until_due) === 1 ? 'day' : 'days'} left`}
                            </div>
                          )}
                        </td>
                        <td><span className={`badge ${filing.is_overdue ? 'overdue' : STATUS_BADGE[filing.status] || ''}`}>{filing.status}</span></td>
                        <td className="num">
                          {filing.amount_due ? Number(filing.amount_due).toLocaleString(undefined, { minimumFractionDigits: 2, maximumFractionDigits: 2 }) : '—'}
                        </td>
                        <td>
                          {canEdit && isOpen(filing) && (
                            <button type="button" className="small" aria-label={`Submit ${filing.jurisdiction} ${taxLabel(filing.tax_type)} for ${filing.period}`}
                              onClick={() => { setSelectedFiling({ ...filing, filing_reference: '', evidence_url: '', notes: '' }); setShowForm(true); }}>
                              Submit
                            </button>
                          )}
                          {!isOpen(filing) && <span className="muted small">Filed</span>}
                        </td>
                      </tr>
                    ))}
                  </tbody>
                </table>
              </div>
            )}
          </>
        )}
      </section>

      <section className="card stack">
        <div className="page-head">
          <div>
            <h3>Filing checklist{checklist?.country_name ? ` for ${checklist.country_name}` : ''}</h3>
            <p className="muted">
              Built from the {checklist?.country_name || 'country'} tax pack{checklist && !checklist.verified ? ' (not yet verified, so check with a local adviser)' : ''}.
            </p>
          </div>
          <div className="row-actions">
            {filings.length > 0 && (
              <label>
                Filing
                <select value={checklistFilingId} onChange={(e) => setChecklistFilingId(e.target.value)}>
                  {filings.map((f: any) => (
                    <option key={f.id} value={f.id}>{f.jurisdiction} · {taxLabel(f.tax_type)} · {f.period}</option>
                  ))}
                </select>
              </label>
            )}
            {checklist?.countries && (
              <label>
                Country
                <select value={checklist.country} onChange={(e) => setChecklistCountry(e.target.value)}>
                  {checklist.countries.map((c: any) => <option key={c.code} value={c.code}>{c.name}</option>)}
                </select>
              </label>
            )}
          </div>
        </div>
        {!checklistFilingId && (
          <p className="muted">
            {canEdit ? 'Add a filing above to start ticking steps off. Ticks are saved against each filing.' : 'Steps can be ticked off once a filing is on the calendar.'}
          </p>
        )}
        {checklistError && <ErrorNotice title="Checklist didn’t load" message={checklistError} onRetry={() => loadChecklist(checklistCountry)} />}
        {!checklist && !checklistError && <div role="status" aria-label="Loading checklist"><SkeletonTable rows={3} columns={3} /></div>}
        {checklist && (() => {
          const filing = filings.find((f: any) => f.id === checklistFilingId);
          const matches = (key: string) => {
            switch (filing?.tax_type) {
              case 'income': return key === 'payroll_income_tax';
              case 'social_security': return key === 'social_security';
              case 'sales': return key.startsWith('indirect_') || key === 'einvoicing';
              default: return true;
            }
          };
          const shown = checklist.groups.filter((g: any) => matches(g.key));
          const groups = shown.length ? shown : checklist.groups;
          if (groups.length === 0) return <EmptyState compact icon="docs" title="No checklist for this country yet" line="Pick another country, or check the filing steps with a local adviser." />;
          return (
            <div className="form-grid" aria-live="polite">
              {groups.map((group: any) => {
                const done = group.steps.filter((step: string) => ticks[`${group.key}|${step}`]).length;
                return (
                  <div key={group.key} className="stack" style={GROUP_BOX}>
                    <div className="page-head">
                      <h4>{group.title}</h4>
                      <span className={`badge ${done === group.steps.length && done > 0 ? 'done' : ''}`}>{done.toLocaleString()} of {group.steps.length.toLocaleString()}</span>
                    </div>
                    <div className="muted small">{[group.frequency, group.due].filter(Boolean).join(' · ')}</div>
                    {group.detail && <p className="small">{group.detail}</p>}
                    <div className="stack">
                      {group.steps.map((step: string) => {
                        const tick = ticks[`${group.key}|${step}`];
                        return (
                          <label key={step} className="check">
                            <input type="checkbox" checked={!!tick} disabled={!canEdit || !checklistFilingId} onChange={(e) => toggleStep(group.key, step, e.target.checked)} />
                            <span>
                              {tick ? <s>{step}</s> : step}
                              {tick && <span className="muted small"> · {tick.by}{tick.at ? `, ${formatDate(tick.at)}` : ''}</span>}
                            </span>
                          </label>
                        );
                      })}
                    </div>
                  </div>
                );
              })}
            </div>
          );
        })()}
      </section>
    </div>
  );
}
