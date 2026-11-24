import { FormEvent, useCallback, useEffect, useState } from 'react';
import AppShell, { useAccount } from '@/components/AppShell';
import ErrorNotice from '@/components/ErrorNotice';
import { SkeletonTable } from '@/components/Skeleton';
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

  const statusColor = (status: string, isOverdue: boolean) => {
    if (isOverdue) return '#F44336';
    switch (status) {
      case 'paid': return '#4CAF50';
      case 'accepted': return '#4CAF50';
      case 'submitted': return '#2196F3';
      case 'ready': return '#FF9800';
      case 'draft': return '#9E9E9E';
      case 'overdue': return '#F44336';
      default: return '#999';
    }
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
        <div style={{ display: 'grid', gridTemplateColumns: 'repeat(auto-fit, minmax(200px, 1fr))', gap: '1rem' }}>
          <div>
            <label>Tax authority or region</label>
            <input list="tax-jurisdictions" value={draft.jurisdiction} onChange={set('jurisdiction')} placeholder="Pick or type one" required />
            <datalist id="tax-jurisdictions">
              {JURISDICTIONS.map((j) => <option key={j} value={j} />)}
            </datalist>
          </div>
          <div>
            <label>Tax type</label>
            <select value={draft.tax_type} onChange={set('tax_type')}>
              {TAX_TYPES.map((t) => <option key={t.value} value={t.value}>{t.label}</option>)}
            </select>
          </div>
          <div>
            <label>Period</label>
            <input value={draft.period} onChange={set('period')} placeholder="e.g., Q4 2026 or Nov 2026" required />
          </div>
          <div>
            <label>Due date</label>
            <input type="date" value={draft.due_date} onChange={set('due_date')} required />
          </div>
          <div>
            <label>Amount due (optional)</label>
            <input type="number" min="0" step="0.01" value={draft.amount_due} onChange={set('amount_due')} placeholder="0.00" />
          </div>
        </div>
        <div>
          <label>Notes</label>
          <textarea rows={2} value={draft.notes} onChange={set('notes')} placeholder="Anything the person filing needs to know" />
        </div>
        {addProblem && <div style={{ color: '#d32f2f' }}>{addProblem}</div>}
        <div style={{ display: 'flex', gap: '1rem', justifyContent: 'flex-end' }}>
          <button type="button" onClick={() => { setAdding(false); setDraft(BLANK_FILING); }}>Cancel</button>
          <button type="submit" disabled={busy} className="primary">{busy ? 'Adding...' : 'Add filing'}</button>
        </div>
      </form>
    </section>
  );

  if (error) return <div className="stack">{head}<ErrorNotice title="Filings didn't load" message={error} onRetry={load} /></div>;
  if (!filings) return <div className="stack">{head}<SkeletonTable rows={6} columns={5} /></div>;

  return (
    <div className="stack">
      {head}

      {addForm}

      {showForm && selectedFiling && (
        <section className="card">
          <h3>Submit Filing: {selectedFiling.jurisdiction} - {taxLabel(selectedFiling.tax_type)}</h3>
          <form onSubmit={submitFiling} className="stack">
            <div>
              <label>Filing Reference Number</label>
              <input
                type="text"
                value={selectedFiling.filing_reference || ''}
                onChange={(e) => setSelectedFiling({ ...selectedFiling, filing_reference: e.target.value })}
                placeholder="e.g., 1234567890"
                required
              />
            </div>
            <div>
              <label>Evidence/Confirmation URL</label>
              <input
                type="url"
                value={selectedFiling.evidence_url || ''}
                onChange={(e) => setSelectedFiling({ ...selectedFiling, evidence_url: e.target.value })}
                placeholder="Link to filed confirmation"
              />
            </div>
            <div>
              <label>Notes</label>
              <textarea
                rows={3}
                value={selectedFiling.notes || ''}
                onChange={(e) => setSelectedFiling({ ...selectedFiling, notes: e.target.value })}
                placeholder="Any additional notes about this filing"
              />
            </div>
            {problem && <div style={{ color: '#d32f2f' }}>{problem}</div>}
            <div style={{ display: 'flex', gap: '1rem', justifyContent: 'flex-end' }}>
              <button type="button" onClick={() => { setShowForm(false); setSelectedFiling(null); }}>Cancel</button>
              <button type="submit" disabled={busy} className="primary">
                {busy ? 'Submitting...' : 'Mark as Submitted'}
              </button>
            </div>
          </form>
        </section>
      )}

      <section className="card">
        <h3>Filing Calendar</h3>
        {filings.length === 0 ? (
          <p className="muted">No filings on the calendar yet.{canEdit ? ' Use Add filing to put your first return on the calendar.' : ''}</p>
        ) : (
          <table style={{ width: '100%', borderCollapse: 'collapse' }}>
            <thead>
              <tr>
                <th style={{ padding: '0.75rem', textAlign: 'left', borderBottom: '2px solid #ddd' }}>Jurisdiction</th>
                <th style={{ padding: '0.75rem', textAlign: 'left', borderBottom: '2px solid #ddd' }}>Tax Type</th>
                <th style={{ padding: '0.75rem', textAlign: 'left', borderBottom: '2px solid #ddd' }}>Period</th>
                <th style={{ padding: '0.75rem', textAlign: 'center', borderBottom: '2px solid #ddd' }}>Due Date</th>
                <th style={{ padding: '0.75rem', textAlign: 'center', borderBottom: '2px solid #ddd' }}>Status</th>
                <th style={{ padding: '0.75rem', textAlign: 'right', borderBottom: '2px solid #ddd' }}>Amount Due</th>
                <th style={{ padding: '0.75rem', textAlign: 'center', borderBottom: '2px solid #ddd' }}>Action</th>
              </tr>
            </thead>
            <tbody>
              {filings.map((filing: any) => (
                <tr key={filing.id} style={{ borderBottom: '1px solid #eee', backgroundColor: filing.is_overdue ? '#FFF5F5' : undefined }}>
                  <td style={{ padding: '0.75rem' }}><strong>{filing.jurisdiction}</strong></td>
                  <td style={{ padding: '0.75rem' }}>{taxLabel(filing.tax_type)}</td>
                  <td style={{ padding: '0.75rem' }}>{filing.period}</td>
                  <td style={{ padding: '0.75rem', textAlign: 'center' }}>
                    {filing.due_date}
                    <div style={{ fontSize: '0.75rem', color: '#666', marginTop: '0.25rem' }}>
                      {filing.is_overdue ? '⚠️ OVERDUE' : `${filing.days_until_due} days`}
                    </div>
                  </td>
                  <td style={{ padding: '0.75rem', textAlign: 'center' }}>
                    <span style={{
                      display: 'inline-block',
                      padding: '0.25rem 0.75rem',
                      borderRadius: '12px',
                      fontSize: '0.875rem',
                      backgroundColor: statusColor(filing.status, filing.is_overdue) + '20',
                      color: statusColor(filing.status, filing.is_overdue),
                      fontWeight: filing.is_overdue ? 'bold' : 'normal'
                    }}>
                      {filing.status}
                    </span>
                  </td>
                  <td style={{ padding: '0.75rem', textAlign: 'right' }}>
                    {filing.amount_due ? Number(filing.amount_due).toLocaleString(undefined, { minimumFractionDigits: 2, maximumFractionDigits: 2 }) : '—'}
                  </td>
                  <td style={{ padding: '0.75rem', textAlign: 'center' }}>
                    {canEdit && OPEN_STATUSES.includes(filing.status) && (
                      <button
                        onClick={() => {
                          setSelectedFiling({ ...filing, filing_reference: '', evidence_url: '', notes: '' });
                          setShowForm(true);
                        }}
                        style={{ padding: '0.5rem 1rem', fontSize: '0.875rem' }}
                      >
                        Submit
                      </button>
                    )}
                    {!OPEN_STATUSES.includes(filing.status) && (
                      <span style={{ fontSize: '0.875rem', color: '#666' }}>Filed</span>
                    )}
                  </td>
                </tr>
              ))}
            </tbody>
          </table>
        )}
      </section>

      <section className="card stack">
        <div style={{ display: 'flex', flexWrap: 'wrap', gap: '1rem', alignItems: 'flex-end', justifyContent: 'space-between' }}>
          <div style={{ minWidth: 0 }}>
            <h3 style={{ margin: 0 }}>Filing checklist{checklist?.country_name ? ` for ${checklist.country_name}` : ''}</h3>
            <p className="muted" style={{ margin: '0.25rem 0 0' }}>
              Built from the {checklist?.country_name || 'country'} tax pack{checklist && !checklist.verified ? ' (not yet verified, so check with a local adviser)' : ''}.
            </p>
          </div>
          <div style={{ display: 'flex', flexWrap: 'wrap', gap: '1rem' }}>
            {filings.length > 0 && (
              <label style={{ minWidth: 220 }}>
                Filing
                <select value={checklistFilingId} onChange={(e) => setChecklistFilingId(e.target.value)}>
                  {filings.map((f: any) => (
                    <option key={f.id} value={f.id}>{f.jurisdiction} · {taxLabel(f.tax_type)} · {f.period}</option>
                  ))}
                </select>
              </label>
            )}
            {checklist?.countries && (
              <label style={{ minWidth: 200 }}>
                Country
                <select value={checklist.country} onChange={(e) => setChecklistCountry(e.target.value)}>
                  {checklist.countries.map((c: any) => <option key={c.code} value={c.code}>{c.name}</option>)}
                </select>
              </label>
            )}
          </div>
        </div>
        {!checklistFilingId && (
          <p className="muted" style={{ margin: 0 }}>
            {canEdit ? 'Add a filing above to start ticking steps off. Ticks are saved against each filing.' : 'Steps can be ticked off once a filing is on the calendar.'}
          </p>
        )}
        {checklistError && <ErrorNotice title="Checklist didn't load" message={checklistError} onRetry={() => loadChecklist(checklistCountry)} />}
        {!checklist && !checklistError && <SkeletonTable rows={3} columns={3} />}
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
          return (
            <div style={{ display: 'grid', gridTemplateColumns: 'repeat(auto-fill, minmax(280px, 1fr))', gap: '1rem' }}>
              {groups.map((group: any) => {
                const done = group.steps.filter((step: string) => ticks[`${group.key}|${step}`]).length;
                return (
                  <div key={group.key} style={{ padding: '1rem', border: '1px solid var(--border, #e5e5e5)', borderRadius: '8px', minWidth: 0 }}>
                    <div style={{ display: 'flex', justifyContent: 'space-between', gap: '0.5rem' }}>
                      <h4 style={{ margin: 0 }}>{group.title}</h4>
                      <span className="muted" style={{ fontSize: '0.8rem', whiteSpace: 'nowrap' }}>{done}/{group.steps.length}</span>
                    </div>
                    <div className="muted" style={{ fontSize: '0.8rem', marginTop: '0.25rem' }}>
                      {[group.frequency, group.due].filter(Boolean).join(' · ')}
                    </div>
                    {group.detail && <p style={{ fontSize: '0.85rem', margin: '0.5rem 0 0' }}>{group.detail}</p>}
                    <div style={{ marginTop: '0.75rem', display: 'grid', gap: '0.4rem' }}>
                      {group.steps.map((step: string) => {
                        const tick = ticks[`${group.key}|${step}`];
                        return (
                          <label key={step} style={{ display: 'flex', gap: '0.5rem', alignItems: 'flex-start', fontWeight: 'normal' }}>
                            <input
                              type="checkbox"
                              checked={!!tick}
                              disabled={!canEdit || !checklistFilingId}
                              onChange={(e) => toggleStep(group.key, step, e.target.checked)}
                              style={{ marginTop: '0.2rem' }}
                            />
                            <span>
                              <span style={{ textDecoration: tick ? 'line-through' : undefined }}>{step}</span>
                              {tick && (
                                <span className="muted" style={{ display: 'block', fontSize: '0.75rem' }}>
                                  {tick.by}{tick.at ? ` · ${new Date(tick.at).toLocaleDateString()}` : ''}
                                </span>
                              )}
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

      <section className="card">
        <h3>Filing Summary</h3>
        <div style={{ display: 'grid', gridTemplateColumns: 'repeat(auto-fit, minmax(150px, 1fr))', gap: '1rem' }}>
          <div style={{ padding: '1rem', borderRadius: '4px', backgroundColor: '#E8F5E9' }}>
            <div style={{ fontSize: '1.5rem', fontWeight: 'bold', color: '#4CAF50' }}>
              {filings.filter(f => f.status === 'paid' || f.status === 'accepted').length}
            </div>
            <div style={{ fontSize: '0.875rem', color: '#2E7D32' }}>Completed</div>
          </div>
          <div style={{ padding: '1rem', borderRadius: '4px', backgroundColor: '#FFF3E0' }}>
            <div style={{ fontSize: '1.5rem', fontWeight: 'bold', color: '#FF9800' }}>
              {filings.filter(f => OPEN_STATUSES.includes(f.status) && !f.is_overdue).length}
            </div>
            <div style={{ fontSize: '0.875rem', color: '#E65100' }}>Pending</div>
          </div>
          <div style={{ padding: '1rem', borderRadius: '4px', backgroundColor: '#FFEBEE' }}>
            <div style={{ fontSize: '1.5rem', fontWeight: 'bold', color: '#F44336' }}>
              {filings.filter(f => f.is_overdue).length}
            </div>
            <div style={{ fontSize: '0.875rem', color: '#C62828' }}>Overdue</div>
          </div>
        </div>
      </section>
    </div>
  );
}
