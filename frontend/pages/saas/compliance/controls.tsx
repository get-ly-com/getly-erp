import { FormEvent, useCallback, useEffect, useState } from 'react';
import AppShell, { useAccount } from '@/components/AppShell';
import ErrorNotice from '@/components/ErrorNotice';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { rpc, rows } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';

export default function ComplianceControls() {
  return <AppShell><ControlsApp /></AppShell>;
}

function ControlsApp() {
  const account = useAccount();
  const canEdit = !!account?.canEdit;
  const [tests, setTests] = useState<any[]>([]);
  const [status, setStatus] = useState<any>(null);
  const [error, setError] = useState('');
  const [selectedTest, setSelectedTest] = useState<any>(null);
  const [showForm, setShowForm] = useState(false);
  const [problem, setProblem] = useState('');
  const { busy, run } = useSubmit();

  const load = useCallback(async () => {
    try {
      const testResults = await rpc('compliance', 'get_tests');
      setTests(testResults || []);
      const statusResult = await rpc('compliance', 'get_status');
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
        const result = await rpc('compliance', 'run_test', {
          p_tenant: account?.tenant_id,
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
    </div>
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
          <p className="muted">No compliance tests defined yet. Add your first control test.</p>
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
