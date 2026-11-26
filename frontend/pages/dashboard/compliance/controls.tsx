import { FormEvent, useCallback, useEffect, useState } from 'react';
import AppShell, { useAccount } from '@/components/AppShell';
import ErrorNotice from '@/components/ErrorNotice';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';

export default function ComplianceControls() {
  return <AppShell><ControlsApp /></AppShell>;
}

const CATEGORIES = ['Financial controls', 'Tax', 'Data privacy', 'Information security', 'HR and payroll', 'Health and safety', 'Anti-bribery', 'Operations'];
const BLANK_TEST = { code: '', name: '', category: '', frequency: 'monthly', next_due_date: '', owner_name: '', jurisdiction: '', description: '' };

function ControlsApp() {
  const account = useAccount();
  const canEdit = !!account?.canEdit;
  const [tests, setTests] = useState<any[]>([]);
  const [status, setStatus] = useState<any>(null);
  const [error, setError] = useState('');
  const [selectedTest, setSelectedTest] = useState<any>(null);
  const [showForm, setShowForm] = useState(false);
  const [problem, setProblem] = useState('');
  const [adding, setAdding] = useState(false);
  const [draft, setDraft] = useState<any>(BLANK_TEST);
  const [addProblem, setAddProblem] = useState('');
  const { busy, run } = useSubmit();

  const addTest = (event: FormEvent) => {
    event.preventDefault();
    return run(async () => {
      setAddProblem('');
      try {
        await rpc('grc', 'compliance_test_create', {
          p_code: draft.code,
          p_name: draft.name,
          p_category: draft.category,
          p_frequency: draft.frequency,
          p_next_due_date: draft.next_due_date || null,
          p_owner_name: draft.owner_name,
          p_description: draft.description,
          p_jurisdiction: draft.jurisdiction
        });
        toast.success('Test added', { detail: `${draft.code.toUpperCase()} ${draft.name}` });
        setAdding(false);
        setDraft(BLANK_TEST);
        await load();
      } catch (err: any) {
        setAddProblem(err.message);
      }
    });
  };

  const load = useCallback(async () => {
    try {
      const testResults = await rpc('grc', 'compliance_tests');
      setTests(testResults || []);
      const statusResult = await rpc('grc', 'compliance_status');
      setStatus(statusResult);
      setError('');
    } catch (err: any) {
      setError(err.message);
    }
  }, []);

  useEffect(() => { load(); }, [load]);

  const submitTest = (event: FormEvent) => {
    event.preventDefault();
    if (!selectedTest) return;

    return run(async () => {
      setProblem('');
      try {
        await rpc('grc', 'compliance_run_test', {
          p_test_id: selectedTest.id,
          p_result: selectedTest.result,
          p_findings: selectedTest.findings,
          p_evidence_url: selectedTest.evidence_url,
          p_file_name: selectedTest.file_name
        });
        toast.success('Test recorded', { detail: `${selectedTest.name} result logged` });
        setShowForm(false);
        setSelectedTest(null);
        await load();
      } catch (err: any) {
        setProblem(err.message);
      }
    });
  };

  const head = (
    <div className="page-head">
      <div>
        <h1>Compliance controls</h1>
        <p className="muted">Track and audit compliance tests with evidence.</p>
      </div>
      {canEdit && !adding && <button className="primary" onClick={() => { setAdding(true); setAddProblem(''); }}>Add test</button>}
    </div>
  );

  const set = (key: string) => (e: any) => setDraft({ ...draft, [key]: e.target.value });
  const addForm = adding && (
    <section className="card">
      <h3>New compliance test</h3>
      <form onSubmit={addTest} className="stack">
        <div style={{ display: 'grid', gridTemplateColumns: 'repeat(auto-fit, minmax(220px, 1fr))', gap: '1rem' }}>
          <div>
            <label>Code</label>
            <input value={draft.code} onChange={set('code')} placeholder="e.g., AP-01" maxLength={30} required />
          </div>
          <div>
            <label>Name</label>
            <input value={draft.name} onChange={set('name')} placeholder="e.g., Supplier bank changes are approved" required />
          </div>
          <div>
            <label>Category</label>
            <input list="compliance-categories" value={draft.category} onChange={set('category')} placeholder="Pick or type one" required />
            <datalist id="compliance-categories">
              {CATEGORIES.map((c) => <option key={c} value={c} />)}
            </datalist>
          </div>
          <div>
            <label>How often</label>
            <select value={draft.frequency} onChange={set('frequency')}>
              <option value="weekly">Weekly</option>
              <option value="monthly">Monthly</option>
              <option value="quarterly">Quarterly</option>
              <option value="annually">Annually</option>
            </select>
          </div>
          <div>
            <label>First due</label>
            <input type="date" value={draft.next_due_date} onChange={set('next_due_date')} />
          </div>
          <div>
            <label>Owner</label>
            <input value={draft.owner_name} onChange={set('owner_name')} placeholder="Who runs this test" />
          </div>
          <div>
            <label>Law or standard (optional)</label>
            <input value={draft.jurisdiction} onChange={set('jurisdiction')} placeholder="e.g., SOX, GDPR, ISO 27001" />
          </div>
        </div>
        <div>
          <label>What to check</label>
          <textarea rows={3} value={draft.description} onChange={set('description')} placeholder="The steps someone follows to pass this test" />
        </div>
        {addProblem && <div style={{ color: '#d32f2f' }}>{addProblem}</div>}
        <div style={{ display: 'flex', gap: '1rem', justifyContent: 'flex-end' }}>
          <button type="button" onClick={() => { setAdding(false); setDraft(BLANK_TEST); }}>Cancel</button>
          <button type="submit" disabled={busy} className="primary">{busy ? 'Adding...' : 'Add test'}</button>
        </div>
      </form>
    </section>
  );

  if (error) return <div className="stack">{head}<ErrorNotice title="Controls didn't load" message={error} onRetry={load} /></div>;
  if (!tests || !status) return <div className="stack">{head}<SkeletonTable rows={6} columns={5} /></div>;

  const statusColor = (result: string) => {
    switch (result) {
      case 'pass': return '#4CAF50';
      case 'fail': return '#F44336';
      case 'partial': return '#FF9800';
      case 'pending': return '#9E9E9E';
      default: return '#999';
    }
  };

  return (
    <div className="stack">
      {head}

      <section className="card" style={{ display: 'grid', gridTemplateColumns: 'repeat(auto-fit, minmax(150px, 1fr))', gap: '1rem' }}>
        <div style={{ padding: '1rem', borderRadius: '4px', backgroundColor: '#f5f5f5' }}>
          <div style={{ fontSize: '1.5rem', fontWeight: 'bold', color: '#333' }}>{status.total_tests || 0}</div>
          <div style={{ fontSize: '0.875rem', color: '#666' }}>Total Tests</div>
        </div>
        <div style={{ padding: '1rem', borderRadius: '4px', backgroundColor: '#E8F5E9' }}>
          <div style={{ fontSize: '1.5rem', fontWeight: 'bold', color: '#4CAF50' }}>{status.passing || 0}</div>
          <div style={{ fontSize: '0.875rem', color: '#2E7D32' }}>Passing</div>
        </div>
        <div style={{ padding: '1rem', borderRadius: '4px', backgroundColor: '#FFEBEE' }}>
          <div style={{ fontSize: '1.5rem', fontWeight: 'bold', color: '#F44336' }}>{status.failing || 0}</div>
          <div style={{ fontSize: '0.875rem', color: '#C62828' }}>Failing</div>
        </div>
        <div style={{ padding: '1rem', borderRadius: '4px', backgroundColor: '#FFF3E0' }}>
          <div style={{ fontSize: '1.5rem', fontWeight: 'bold', color: '#FF9800' }}>{status.pending || 0}</div>
          <div style={{ fontSize: '0.875rem', color: '#E65100' }}>Pending</div>
        </div>
        <div style={{ padding: '1rem', borderRadius: '4px', backgroundColor: '#E0E0E0' }}>
          <div style={{ fontSize: '1.5rem', fontWeight: 'bold', color: '#333' }}>{status.overdue || 0}</div>
          <div style={{ fontSize: '0.875rem', color: '#555' }}>Overdue</div>
        </div>
        <div style={{ padding: '1rem', borderRadius: '4px', backgroundColor: '#E3F2FD' }}>
          <div style={{ fontSize: '1.5rem', fontWeight: 'bold', color: '#1976D2' }}>{status.compliance_score || 0}%</div>
          <div style={{ fontSize: '0.875rem', color: '#0D47A1' }}>Compliance</div>
        </div>
      </section>

      {addForm}

      {showForm && selectedTest && (
        <section className="card">
          <h3>Record Test: {selectedTest.name}</h3>
          <form onSubmit={submitTest} className="stack">
            <div>
              <label>Test Result</label>
              <select value={selectedTest.result || ''} onChange={(e) => setSelectedTest({ ...selectedTest, result: e.target.value })} required>
                <option value="">Select result</option>
                <option value="pass">Pass</option>
                <option value="fail">Fail</option>
                <option value="partial">Partial</option>
              </select>
            </div>
            <div>
              <label>Findings</label>
              <textarea rows={3} value={selectedTest.findings || ''} onChange={(e) => setSelectedTest({ ...selectedTest, findings: e.target.value })} placeholder="What did you find?" />
            </div>
            <div>
              <label>Evidence URL</label>
              <input type="url" value={selectedTest.evidence_url || ''} onChange={(e) => setSelectedTest({ ...selectedTest, evidence_url: e.target.value })} placeholder="Link to evidence file" />
            </div>
            <div>
              <label>File Name</label>
              <input type="text" value={selectedTest.file_name || ''} onChange={(e) => setSelectedTest({ ...selectedTest, file_name: e.target.value })} placeholder="Evidence file name" />
            </div>
            {problem && <div style={{ color: '#d32f2f' }}>{problem}</div>}
            <div style={{ display: 'flex', gap: '1rem', justifyContent: 'flex-end' }}>
              <button type="button" onClick={() => { setShowForm(false); setSelectedTest(null); }}>Cancel</button>
              <button type="submit" disabled={busy} className="primary">
                {busy ? 'Recording...' : 'Record Result'}
              </button>
            </div>
          </form>
        </section>
      )}

      <section className="card">
        <h3>Compliance Tests</h3>
        {tests.length === 0 ? (
          <p className="muted">No compliance tests yet.{canEdit ? ' Use Add test to set up your first control.' : ''}</p>
        ) : (
          <table style={{ width: '100%', borderCollapse: 'collapse' }}>
            <thead>
              <tr>
                <th style={{ padding: '0.75rem', textAlign: 'left', borderBottom: '2px solid #ddd' }}>Code</th>
                <th style={{ padding: '0.75rem', textAlign: 'left', borderBottom: '2px solid #ddd' }}>Name</th>
                <th style={{ padding: '0.75rem', textAlign: 'left', borderBottom: '2px solid #ddd' }}>Category</th>
                <th style={{ padding: '0.75rem', textAlign: 'left', borderBottom: '2px solid #ddd' }}>Owner</th>
                <th style={{ padding: '0.75rem', textAlign: 'center', borderBottom: '2px solid #ddd' }}>Status</th>
                <th style={{ padding: '0.75rem', textAlign: 'center', borderBottom: '2px solid #ddd' }}>Result</th>
                <th style={{ padding: '0.75rem', textAlign: 'center', borderBottom: '2px solid #ddd' }}>Action</th>
              </tr>
            </thead>
            <tbody>
              {tests.map((test: any) => (
                <tr key={test.id} style={{ borderBottom: '1px solid #eee' }}>
                  <td style={{ padding: '0.75rem' }}><strong>{test.code}</strong></td>
                  <td style={{ padding: '0.75rem' }}>{test.name}</td>
                  <td style={{ padding: '0.75rem' }}><span style={{ fontSize: '0.875rem', backgroundColor: '#f0f0f0', padding: '0.25rem 0.5rem', borderRadius: '3px' }}>{test.category}</span></td>
                  <td style={{ padding: '0.75rem' }}>{test.owner_name || '—'}</td>
                  <td style={{ padding: '0.75rem', textAlign: 'center' }}>
                    <span style={{
                      display: 'inline-block',
                      padding: '0.25rem 0.75rem',
                      borderRadius: '12px',
                      fontSize: '0.875rem',
                      backgroundColor: test.status === 'active' ? '#E8F5E9' : '#f5f5f5',
                      color: test.status === 'active' ? '#2E7D32' : '#666'
                    }}>
                      {test.status || 'active'}
                    </span>
                  </td>
                  <td style={{ padding: '0.75rem', textAlign: 'center' }}>
                    <span style={{
                      display: 'inline-block',
                      padding: '0.25rem 0.75rem',
                      borderRadius: '12px',
                      fontSize: '0.875rem',
                      backgroundColor: statusColor(test.last_result || 'pending') + '20',
                      color: statusColor(test.last_result || 'pending')
                    }}>
                      {test.last_result || 'pending'}
                    </span>
                  </td>
                  <td style={{ padding: '0.75rem', textAlign: 'center' }}>
                    {canEdit && (
                      <button
                        onClick={() => {
                          setSelectedTest({ ...test, result: '', findings: '', evidence_url: '', file_name: '' });
                          setShowForm(true);
                        }}
                        style={{ padding: '0.5rem 1rem', fontSize: '0.875rem' }}
                      >
                        Record
                      </button>
                    )}
                  </td>
                </tr>
              ))}
            </tbody>
          </table>
        )}
      </section>
    </div>
  );
}
