import { FormEvent, useCallback, useEffect, useMemo, useState } from 'react';
import AppShell, { useAccount } from '@/components/AppShell';
import ErrorNotice from '@/components/ErrorNotice';
import { SkeletonStats, SkeletonTable } from '@/components/Skeleton';
import EmptyState from '@/components/EmptyState';
import { FilterPills, useSort, SortTh } from '@/components/AccountingKit';
import { formatDate } from '@/lib/api';
import { toast } from '@/components/Toast';
import Stat from '@/components/ui/Stat';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';

export default function ComplianceControls() {
  return <AppShell><ControlsApp /></AppShell>;
}

const CATEGORIES = ['Financial controls', 'Tax', 'Data privacy', 'Information security', 'HR and payroll', 'Health and safety', 'Anti-bribery', 'Operations'];
const RESULT_BADGE: Record<string, string> = { pass: 'done', fail: 'failed', partial: 'partial', pending: 'pending' };
const RESULT_LABEL: Record<string, string> = { pass: 'Pass', fail: 'Fail', partial: 'Partial', pending: 'Not run yet' };
type ResultFilter = 'all' | 'pass' | 'fail' | 'partial' | 'pending';
const n = (v: any) => Number(v || 0).toLocaleString();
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
  const [query, setQuery] = useState('');
  const [resultFilter, setResultFilter] = useState<ResultFilter>('all');
  const resultOf = (t: any): Exclude<ResultFilter, 'all'> => (t.last_result && RESULT_LABEL[t.last_result] ? t.last_result : 'pending');
  const shown = useMemo(() => {
    const q = query.trim().toLowerCase();
    return tests.filter((t) => (resultFilter === 'all' || resultOf(t) === resultFilter)
      && (!q || `${t.code} ${t.name} ${t.category} ${t.owner_name || ''}`.toLowerCase().includes(q)));
  }, [tests, query, resultFilter]);
  const { sorted, sort, toggle } = useSort(shown, (t: any, key) => (key === 'result' ? resultOf(t) : t[key]));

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
        <div className="form-grid">
          <label>Code<input value={draft.code} onChange={set('code')} placeholder="e.g., AP-01" maxLength={30} required /></label>
          <label>Name<input value={draft.name} onChange={set('name')} placeholder="e.g., Supplier bank changes are approved" required /></label>
          <label>Category
            <input list="compliance-categories" value={draft.category} onChange={set('category')} placeholder="Pick or type one" required />
            <datalist id="compliance-categories">
              {CATEGORIES.map((c) => <option key={c} value={c} />)}
            </datalist>
          </label>
          <label>How often
            <select value={draft.frequency} onChange={set('frequency')}>
              <option value="weekly">Weekly</option>
              <option value="monthly">Monthly</option>
              <option value="quarterly">Quarterly</option>
              <option value="annually">Annually</option>
            </select>
          </label>
          <label>First due<input type="date" value={draft.next_due_date} onChange={set('next_due_date')} /></label>
          <label>Owner<input value={draft.owner_name} onChange={set('owner_name')} placeholder="Who runs this test" /></label>
          <label>Law or standard (optional)<input value={draft.jurisdiction} onChange={set('jurisdiction')} placeholder="e.g., SOX, GDPR, ISO 27001" /></label>
        </div>
        <label>What to check<textarea rows={3} value={draft.description} onChange={set('description')} placeholder="The steps someone follows to pass this test" /></label>
        {addProblem && <p className="error" role="alert">{addProblem}</p>}
        <div className="actions">
          <button type="button" className="ghost" onClick={() => { setAdding(false); setDraft(BLANK_TEST); }}>Cancel</button>
          <button type="submit" disabled={busy} className="primary">{busy ? 'Adding…' : 'Add test'}</button>
        </div>
      </form>
    </section>
  );

  if (error) return <div className="stack">{head}<ErrorNotice title="Controls didn’t load" message={error} onRetry={load} /></div>;
  if (!tests || !status) return <div className="stack">{head}<div role="status" aria-label="Loading compliance controls" className="stack"><SkeletonStats count={6} /><SkeletonTable rows={6} columns={5} /></div></div>;

  const counts = tests.reduce((acc: Record<string, number>, t) => ({ ...acc, [resultOf(t)]: (acc[resultOf(t)] || 0) + 1 }), {});

  return (
    <div className="stack">
      {head}

      <div className="stats">
        <Stat label="Total tests" value={n(status.total_tests)} />
        <Stat label="Passing" value={n(status.passing)} tone="good" />
        <Stat label="Failing" value={n(status.failing)} tone={Number(status.failing) > 0 ? 'bad' : undefined} />
        <Stat label="Pending" value={n(status.pending)} tone={Number(status.pending) > 0 ? 'warn' : undefined} />
        <Stat label="Overdue" value={n(status.overdue)} tone={Number(status.overdue) > 0 ? 'bad' : undefined} />
        <Stat label="Compliance" value={`${Number(status.compliance_score || 0).toLocaleString(undefined, { maximumFractionDigits: 1 })}%`} />
      </div>

      {addForm}

      {showForm && selectedTest && (
        <section className="card">
          <h3>Record test: {selectedTest.name}</h3>
          <form onSubmit={submitTest} className="stack">
            <label>Test result
              <select value={selectedTest.result || ''} onChange={(e) => setSelectedTest({ ...selectedTest, result: e.target.value })} required>
                <option value="">Select result</option>
                <option value="pass">Pass</option>
                <option value="fail">Fail</option>
                <option value="partial">Partial</option>
              </select>
            </label>
            <label>Findings<textarea rows={3} value={selectedTest.findings || ''} onChange={(e) => setSelectedTest({ ...selectedTest, findings: e.target.value })} placeholder="What did you find?" /></label>
            <label>Evidence URL<input type="url" value={selectedTest.evidence_url || ''} onChange={(e) => setSelectedTest({ ...selectedTest, evidence_url: e.target.value })} placeholder="Link to evidence file" /></label>
            <label>File name<input type="text" value={selectedTest.file_name || ''} onChange={(e) => setSelectedTest({ ...selectedTest, file_name: e.target.value })} placeholder="Evidence file name" /></label>
            {problem && <p className="error" role="alert">{problem}</p>}
            <div className="actions">
              <button type="button" className="ghost" onClick={() => { setShowForm(false); setSelectedTest(null); }}>Cancel</button>
              <button type="submit" disabled={busy} className="primary">{busy ? 'Recording…' : 'Record result'}</button>
            </div>
          </form>
        </section>
      )}

      <section className="card stack">
        <h3>Compliance tests</h3>
        {tests.length === 0 ? (
          <EmptyState compact icon="governance" title="No compliance tests yet" line={canEdit ? 'Set up your first control: what to check, who checks it and how often.' : 'An editor sets up the controls to test.'}
            action={canEdit ? { label: 'Add test', onClick: () => { setAdding(true); setAddProblem(''); } } : undefined} />
        ) : (
          <>
            <label className="muted small">Find a test<input type="search" value={query} onChange={(e) => setQuery(e.target.value)} placeholder="Code, name, category or owner" /></label>
            <FilterPills<ResultFilter> label="Show tests by last result" value={resultFilter} onChange={setResultFilter} options={[
              { id: 'all', label: 'All', count: tests.length },
              { id: 'fail', label: 'Fail', count: counts.fail || 0 },
              { id: 'partial', label: 'Partial', count: counts.partial || 0 },
              { id: 'pending', label: 'Not run yet', count: counts.pending || 0 },
              { id: 'pass', label: 'Pass', count: counts.pass || 0 }
            ]} />
            {sorted.length === 0 ? (
              <EmptyState compact icon="search" title="No tests match" line={query ? `Nothing matches “${query}” with this filter.` : 'No tests have this result.'} action={{ label: 'Show all', onClick: () => { setQuery(''); setResultFilter('all'); } }} />
            ) : (
              <div className="table-wrap">
                <table>
                  <thead>
                    <tr>
                      <SortTh sortKey="code" sort={sort} onSort={toggle}>Code</SortTh>
                      <SortTh sortKey="name" sort={sort} onSort={toggle}>Name</SortTh>
                      <SortTh sortKey="category" sort={sort} onSort={toggle}>Category</SortTh>
                      <SortTh sortKey="owner_name" sort={sort} onSort={toggle}>Owner</SortTh>
                      <SortTh sortKey="next_due_date" sort={sort} onSort={toggle}>Next due</SortTh>
                      <SortTh sortKey="status" sort={sort} onSort={toggle}>Status</SortTh>
                      <SortTh sortKey="result" sort={sort} onSort={toggle}>Last result</SortTh>
                      {canEdit && <th><span className="sr-only">Actions</span></th>}
                    </tr>
                  </thead>
                  <tbody>
                    {sorted.map((test: any) => {
                      const result = resultOf(test);
                      return (
                        <tr key={test.id}>
                          <td><strong>{test.code}</strong></td>
                          <td className="wrap">{test.name}</td>
                          <td><span className="chip">{test.category}</span></td>
                          <td>{test.owner_name || '—'}</td>
                          <td>{test.next_due_date ? formatDate(test.next_due_date) : '—'}</td>
                          <td><span className={`badge ${test.status === 'active' || !test.status ? 'active' : 'inactive'}`}>{test.status || 'active'}</span></td>
                          <td><span className={`badge ${RESULT_BADGE[result]}`}>{RESULT_LABEL[result]}</span></td>
                          {canEdit && (
                            <td>
                              <button type="button" className="small" aria-label={`Record a result for ${test.code} ${test.name}`}
                                onClick={() => { setSelectedTest({ ...test, result: '', findings: '', evidence_url: '', file_name: '' }); setShowForm(true); }}>
                                Record
                              </button>
                            </td>
                          )}
                        </tr>
                      );
                    })}
                  </tbody>
                </table>
              </div>
            )}
          </>
        )}
      </section>
    </div>
  );
}
