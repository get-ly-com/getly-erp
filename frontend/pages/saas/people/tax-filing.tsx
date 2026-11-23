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

const JURISDICTIONS = ['US Federal', 'California', 'New York', 'Texas', 'Florida', 'Illinois', 'UK', 'Canada', 'Australia'];
const TAX_TYPES = ['Income', 'Social Security', 'Unemployment', 'Sales Tax', 'VAT'];

function TaxFilingApp() {
  const account = useAccount();
  const canEdit = !!account?.canEdit;
  const [filings, setFilings] = useState<any[]>([]);
  const [error, setError] = useState('');
  const [problem, setProblem] = useState('');
  const [selectedFiling, setSelectedFiling] = useState<any>(null);
  const [showForm, setShowForm] = useState(false);
  const [checklist, setChecklist] = useState<any[]>([]);
  const { busy, run } = useSubmit();

  const load = useCallback(async () => {
    try {
      const result = await rpc('payroll', 'get_upcoming_filings');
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
        const result = await rpc('payroll', 'submit_filing', {
          p_tenant: account?.tenant_id,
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
    </div>
  );

  if (error) return <div className="stack">{head}<ErrorNotice title="Filings didn't load" message={error} onRetry={load} /></div>;
  if (!filings) return <div className="stack">{head}<SkeletonTable rows={6} columns={5} /></div>;

  return (
    <div className="stack">
      {head}

      {showForm && selectedFiling && (
        <section className="card">
          <h3>Submit Filing: {selectedFiling.jurisdiction} - {selectedFiling.tax_type}</h3>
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
          <p className="muted">No upcoming filings. All filings are current.</p>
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
                  <td style={{ padding: '0.75rem' }}>{filing.tax_type}</td>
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
                    {filing.amount_due ? `$${Number(filing.amount_due).toFixed(2)}` : '—'}
                  </td>
                  <td style={{ padding: '0.75rem', textAlign: 'center' }}>
                    {canEdit && filing.status === 'draft' && (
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
                    {filing.status !== 'draft' && (
                      <span style={{ fontSize: '0.875rem', color: '#666' }}>Filed</span>
                    )}
                  </td>
                </tr>
              ))}
            </tbody>
          </table>
        )}
      </section>

      <section className="card">
        <h3>Filing Checklist</h3>
        <div style={{ display: 'grid', gridTemplateColumns: 'repeat(auto-fill, minmax(300px, 1fr))', gap: '1rem' }}>
          <div style={{ padding: '1rem', backgroundColor: '#f5f5f5', borderRadius: '4px' }}>
            <h4>Quarterly Income Tax - Q4 2026</h4>
            <div style={{ marginTop: '1rem' }}>
              <label><input type="checkbox" defaultChecked /> Gather payroll records</label><br />
              <label><input type="checkbox" /> Calculate quarterly estimated tax</label><br />
              <label><input type="checkbox" /> Review deductions</label><br />
              <label><input type="checkbox" /> Submit to tax authority</label><br />
            </div>
          </div>

          <div style={{ padding: '1rem', backgroundColor: '#f5f5f5', borderRadius: '4px' }}>
            <h4>Annual W-3/W-2s - 2026</h4>
            <div style={{ marginTop: '1rem' }}>
              <label><input type="checkbox" /> Compile employee information</label><br />
              <label><input type="checkbox" /> Verify SSNs and addresses</label><br />
              <label><input type="checkbox" /> Generate W-2 forms</label><br />
              <label><input type="checkbox" /> Mail to employees by Jan 31</label><br />
            </div>
          </div>

          <div style={{ padding: '1rem', backgroundColor: '#f5f5f5', borderRadius: '4px' }}>
            <h4>Payroll Tax Deposit - Monthly</h4>
            <div style={{ marginTop: '1rem' }}>
              <label><input type="checkbox" /> Calculate tax withholding</label><br />
              <label><input type="checkbox" /> Verify EFTPS setup</label><br />
              <label><input type="checkbox" /> Submit to IRS/State</label><br />
              <label><input type="checkbox" /> Confirm receipt</label><br />
            </div>
          </div>
        </div>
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
              {filings.filter(f => f.status === 'draft').length}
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
