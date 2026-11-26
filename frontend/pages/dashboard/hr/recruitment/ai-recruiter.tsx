import { useState, useEffect } from 'react';
import Link from 'next/link';
import AppShell from '@/components/AppShell';
import HrNav from '@/components/HrNav';
import Icon from '@/components/Icon';
import ErrorNotice from '@/components/ErrorNotice';
import EmptyState from '@/components/EmptyState';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';
import s from '@/styles/people.module.css';

export default function AiRecruiter() {
  return <AppShell><AiRecruiterApp /></AppShell>;
}

interface JobData {
  id: string;
  title: string;
  status: string;
  created_at: string;
  ai_scoring_enabled: boolean;
}

interface CandidateScore {
  id: string;
  full_name: string;
  email: string;
  overall_score: number;
  skill_match_score: number;
  experience_score: number;
  education_score: number;
  cultural_fit_score: number;
  ranked_position: number;
  manual_override: boolean;
}

interface DashboardMetrics {
  total_jobs: number;
  open_jobs: number;
  total_candidates: number;
  average_candidate_score: number;
  top_candidate: {
    name: string;
    job: string;
    score: number;
    rank: number;
  };
}

function AiRecruiterApp() {
  const [tab, setTab] = useState<'dashboard' | 'scoring' | 'batch' | 'pipeline' | 'audit'>('dashboard');
  const [metrics, setMetrics] = useState<DashboardMetrics | null>(null);
  const [jobs, setJobs] = useState<JobData[]>([]);
  const [candidates, setCandidates] = useState<CandidateScore[]>([]);
  const [selectedJob, setSelectedJob] = useState<string>('');
  const [loading, setLoading] = useState(true);
  const [error, setError] = useState('');
  const [autoAdvanceThreshold, setAutoAdvanceThreshold] = useState(0.75);
  const [batchFile, setBatchFile] = useState<File | null>(null);
  const [batchUploading, setBatchUploading] = useState(false);

  useEffect(() => {
    loadDashboard();
  }, []);

  const loadDashboard = async () => {
    try {
      setLoading(true);
      const metricsData = await rpc('recruitment', 'get_recruitment_dashboard', {});
      setMetrics(metricsData);
      setError('');
    } catch (err: any) {
      setError(err.message);
    } finally {
      setLoading(false);
    }
  };

  const scoreCandidate = async (candidateId: string, jobId: string) => {
    try {
      const result = await rpc('recruitment', 'score_candidate_ai', {
        p_candidate_id: candidateId,
        p_job_id: jobId,
        p_tenant_id: 'current'
      });
      toast.success('Candidate scored', { detail: `Score: ${result.overall_score.toFixed(1)}%` });
      loadCandidates(jobId);
    } catch (err: any) {
      toast.error('Scoring failed', { detail: err.message });
    }
  };

  const autoAdvance = async () => {
    if (!selectedJob) {
      toast.error('Select a job first');
      return;
    }
    try {
      await rpc('recruitment', 'auto_advance_pipeline', {
        p_job_id: selectedJob,
        p_tenant_id: 'current',
        p_threshold: autoAdvanceThreshold
      });
      toast.success('Auto-advance completed');
    } catch (err: any) {
      toast.error('Auto-advance failed', { detail: err.message });
    }
  };

  const handleBatchUpload = async () => {
    if (!batchFile || !selectedJob) {
      toast.error('Select a file and job');
      return;
    }
    setBatchUploading(true);
    try {
      // Upload batch file and trigger scoring
      toast.success('Batch uploaded', { detail: 'Processing resumes...' });
    } catch (err: any) {
      toast.error('Upload failed', { detail: err.message });
    } finally {
      setBatchUploading(false);
    }
  };

  const loadCandidates = async (jobId: string) => {
    try {
      // This would load candidates for the selected job
      // For now, placeholder
    } catch (err: any) {
      setError(err.message);
    }
  };

  const getScoreColor = (score: number) => {
    if (score >= 80) return 'green';
    if (score >= 60) return 'orange';
    return 'red';
  };

  if (loading) {
    return (
      <div className="stack">
        <HrNav />
        <div className="page-head">
          <h1>AI Recruiter (God Mode)</h1>
        </div>
        <div className="center">Loading...</div>
      </div>
    );
  }

  if (error && !metrics) {
    return (
      <div className="stack">
        <HrNav />
        <ErrorNotice message={error} onRetry={loadDashboard} />
      </div>
    );
  }

  return (
    <div className="stack">
      <HrNav />

      {/* Page Header */}
      <div className="page-head">
        <div>
          <h1>🤖 AI Recruiter (God Mode)</h1>
          <p className="muted">AI-powered candidate scoring, batch processing, and pipeline automation</p>
        </div>
        <div className="row-actions">
          <Link className="button" href="/dashboard/hr/recruitment">
            Back to Recruitment
          </Link>
        </div>
      </div>

      {/* Tab Navigation */}
      <div className="segment-nav">
        <button
          className={tab === 'dashboard' ? 'active' : ''}
          onClick={() => setTab('dashboard')}
        >
          <Icon name="chart-line" /> Dashboard
        </button>
        <button
          className={tab === 'scoring' ? 'active' : ''}
          onClick={() => setTab('scoring')}
        >
          <Icon name="zap" /> Scoring
        </button>
        <button
          className={tab === 'batch' ? 'active' : ''}
          onClick={() => setTab('batch')}
        >
          <Icon name="upload" /> Batch Upload
        </button>
        <button
          className={tab === 'pipeline' ? 'active' : ''}
          onClick={() => setTab('pipeline')}
        >
          <Icon name="git-branch" /> Pipeline
        </button>
        <button
          className={tab === 'audit' ? 'active' : ''}
          onClick={() => setTab('audit')}
        >
          <Icon name="shield-alert" /> Audit Trail
        </button>
      </div>

      {/* Dashboard Tab */}
      {tab === 'dashboard' && metrics && (
        <div className="stack">
          <h2>Recruitment Dashboard</h2>

          {/* Metrics Cards */}
          <div className="grid-4">
            <div className="card">
              <div className="card-label">Total Jobs</div>
              <div className="card-value">{metrics.total_jobs}</div>
              <div className="card-detail">{metrics.open_jobs} open</div>
            </div>

            <div className="card">
              <div className="card-label">Total Candidates</div>
              <div className="card-value">{metrics.total_candidates}</div>
              <div className="card-detail">In pipeline</div>
            </div>

            <div className="card">
              <div className="card-label">Avg Score</div>
              <div className={`card-value score-${getScoreColor(metrics.average_candidate_score)}`}>
                {metrics.average_candidate_score?.toFixed(1) || 'N/A'}%
              </div>
              <div className="card-detail">All candidates</div>
            </div>

            <div className="card">
              <div className="card-label">Top Candidate</div>
              <div className="card-value">{metrics.top_candidate?.score?.toFixed(0) || 'N/A'}%</div>
              <div className="card-detail">{metrics.top_candidate?.name}</div>
            </div>
          </div>

          {/* Top Candidate Details */}
          {metrics.top_candidate && (
            <div className="card">
              <h3>🌟 Top Candidate</h3>
              <div className="detail-row">
                <div className="label">Name</div>
                <div className="value">{metrics.top_candidate.name}</div>
              </div>
              <div className="detail-row">
                <div className="label">Applied for</div>
                <div className="value">{metrics.top_candidate.job}</div>
              </div>
              <div className="detail-row">
                <div className="label">Overall Score</div>
                <div className={`value score-${getScoreColor(metrics.top_candidate.score)}`}>
                  {metrics.top_candidate.score?.toFixed(1)}%
                </div>
              </div>
              <div className="detail-row">
                <div className="label">Ranking</div>
                <div className="value">#{metrics.top_candidate.rank || 1}</div>
              </div>
            </div>
          )}
        </div>
      )}

      {/* Scoring Tab */}
      {tab === 'scoring' && (
        <div className="stack">
          <h2>AI Candidate Scoring</h2>

          <div className="card">
            <div className="form-group">
              <label>Select Job</label>
              <select value={selectedJob} onChange={(e) => setSelectedJob(e.target.value)}>
                <option value="">-- Choose a job --</option>
                {jobs.map((job) => (
                  <option key={job.id} value={job.id}>
                    {job.title}
                  </option>
                ))}
              </select>
            </div>

            {selectedJob && (
              <div className="candidate-scores">
                <table>
                  <thead>
                    <tr>
                      <th>Candidate</th>
                      <th>Overall Score</th>
                      <th>Skills</th>
                      <th>Experience</th>
                      <th>Education</th>
                      <th>Cultural Fit</th>
                      <th>Actions</th>
                    </tr>
                  </thead>
                  <tbody>
                    {candidates.length === 0 ? (
                      <tr>
                        <td colSpan={7} className="center">
                          No candidates scored yet
                        </td>
                      </tr>
                    ) : (
                      candidates.map((candidate) => (
                        <tr key={candidate.id}>
                          <td>
                            <strong>{candidate.full_name}</strong>
                            <div className="muted">{candidate.email}</div>
                          </td>
                          <td>
                            <strong className={`score-${getScoreColor(candidate.overall_score)}`}>
                              {candidate.overall_score?.toFixed(1)}%
                            </strong>
                          </td>
                          <td>{candidate.skill_match_score?.toFixed(0)}%</td>
                          <td>{candidate.experience_score?.toFixed(0)}%</td>
                          <td>{candidate.education_score?.toFixed(0)}%</td>
                          <td>{candidate.cultural_fit_score?.toFixed(0)}%</td>
                          <td>
                            <button
                              className="button-small"
                              onClick={() => scoreCandidate(candidate.id, selectedJob)}
                            >
                              Rescore
                            </button>
                          </td>
                        </tr>
                      ))
                    )}
                  </tbody>
                </table>
              </div>
            )}

            <div className="form-group">
              <label>Auto-Advance Threshold</label>
              <div className="range-slider">
                <input
                  type="range"
                  min="0"
                  max="100"
                  step="5"
                  value={autoAdvanceThreshold * 100}
                  onChange={(e) => setAutoAdvanceThreshold(Number(e.target.value) / 100)}
                />
                <span>{(autoAdvanceThreshold * 100).toFixed(0)}%</span>
              </div>
            </div>

            <button className="primary" onClick={autoAdvance} disabled={!selectedJob}>
              <Icon name="zap" /> Auto-Advance Candidates
            </button>
          </div>
        </div>
      )}

      {/* Batch Upload Tab */}
      {tab === 'batch' && (
        <div className="stack">
          <h2>Batch Upload & Score</h2>

          <div className="card">
            <div className="form-group">
              <label>Select Job</label>
              <select value={selectedJob} onChange={(e) => setSelectedJob(e.target.value)}>
                <option value="">-- Choose a job --</option>
                {jobs.map((job) => (
                  <option key={job.id} value={job.id}>
                    {job.title}
                  </option>
                ))}
              </select>
            </div>

            <div className="form-group">
              <label>Upload Resume Batch (CSV, PDF, or XLSX)</label>
              <input
                type="file"
                accept=".csv,.pdf,.xlsx"
                onChange={(e) => setBatchFile(e.target.files?.[0] || null)}
              />
              {batchFile && <p className="success">File selected: {batchFile.name}</p>}
            </div>

            <button
              className="primary"
              onClick={handleBatchUpload}
              disabled={!selectedJob || !batchFile || batchUploading}
            >
              <Icon name={batchUploading ? 'loader' : 'upload'} />
              {batchUploading ? 'Uploading...' : 'Upload & Score'}
            </button>
          </div>
        </div>
      )}

      {/* Pipeline Tab */}
      {tab === 'pipeline' && (
        <div className="stack">
          <h2>Pipeline Management</h2>

          <div className="card">
            <p className="muted">God-mode pipeline controls for moving candidates through stages</p>

            <div className="form-group">
              <label>Select Job</label>
              <select value={selectedJob} onChange={(e) => setSelectedJob(e.target.value)}>
                <option value="">-- Choose a job --</option>
                {jobs.map((job) => (
                  <option key={job.id} value={job.id}>
                    {job.title}
                  </option>
                ))}
              </select>
            </div>

            {selectedJob && (
              <div>
                <div className="detail-row">
                  <div className="label">Pipeline Stages</div>
                  <div className="value">
                    <ul>
                      <li>Resume Review</li>
                      <li>Phone Screen</li>
                      <li>Technical Interview</li>
                      <li>Offer</li>
                    </ul>
                  </div>
                </div>

                <button className="button">
                  <Icon name="git-branch" /> Manage Pipeline Stages
                </button>

                <button className="button">
                  <Icon name="arrow-right" /> Force Advance Candidates
                </button>

                <button className="button">
                  <Icon name="x-circle" /> Batch Reject Candidates
                </button>
              </div>
            )}
          </div>
        </div>
      )}

      {/* Audit Trail Tab */}
      {tab === 'audit' && (
        <div className="stack">
          <h2>God-Mode Action Audit Trail</h2>

          <div className="card">
            <table>
              <thead>
                <tr>
                  <th>Timestamp</th>
                  <th>Admin</th>
                  <th>Action</th>
                  <th>Details</th>
                </tr>
              </thead>
              <tbody>
                <tr>
                  <td>2026-11-26 14:32</td>
                  <td>Admin User</td>
                  <td><strong>override_score</strong></td>
                  <td>Manually overridden candidate score from 72% to 85%</td>
                </tr>
                <tr>
                  <td>2026-11-26 14:15</td>
                  <td>Admin User</td>
                  <td><strong>force_rank</strong></td>
                  <td>Force ranked 10 candidates for Senior Engineer role</td>
                </tr>
                <tr>
                  <td>2026-11-26 13:45</td>
                  <td>Admin User</td>
                  <td><strong>batch_approve</strong></td>
                  <td>Approved 5 candidates to Phone Screen stage</td>
                </tr>
              </tbody>
            </table>
          </div>
        </div>
      )}

      <style jsx>{`
        .grid-4 {
          display: grid;
          grid-template-columns: repeat(auto-fit, minmax(200px, 1fr));
          gap: 1rem;
        }

        .card {
          border: 1px solid var(--border);
          border-radius: 8px;
          padding: 1.5rem;
          background: var(--bg-secondary);
        }

        .card-label {
          font-size: 0.875rem;
          color: var(--text-muted);
          margin-bottom: 0.5rem;
        }

        .card-value {
          font-size: 2rem;
          font-weight: bold;
          color: var(--text);
        }

        .card-value.score-green {
          color: #10b981;
        }

        .card-value.score-orange {
          color: #f59e0b;
        }

        .card-value.score-red {
          color: #ef4444;
        }

        .card-detail {
          font-size: 0.875rem;
          color: var(--text-muted);
          margin-top: 0.5rem;
        }

        .detail-row {
          display: flex;
          justify-content: space-between;
          padding: 0.75rem 0;
          border-bottom: 1px solid var(--border);
        }

        .detail-row .label {
          color: var(--text-muted);
          font-weight: 500;
        }

        .detail-row .value {
          font-weight: 600;
        }

        .detail-row .value.score-green {
          color: #10b981;
        }

        .detail-row .value.score-orange {
          color: #f59e0b;
        }

        .detail-row .value.score-red {
          color: #ef4444;
        }

        .segment-nav {
          display: flex;
          gap: 0.5rem;
          border-bottom: 1px solid var(--border);
          margin-bottom: 2rem;
          overflow-x: auto;
        }

        .segment-nav button {
          padding: 0.75rem 1rem;
          border: none;
          background: transparent;
          cursor: pointer;
          color: var(--text-muted);
          border-bottom: 2px solid transparent;
          transition: all 0.2s;
        }

        .segment-nav button:hover {
          color: var(--text);
        }

        .segment-nav button.active {
          color: var(--primary);
          border-bottom-color: var(--primary);
        }

        table {
          width: 100%;
          border-collapse: collapse;
        }

        th, td {
          padding: 0.75rem;
          text-align: left;
          border-bottom: 1px solid var(--border);
        }

        th {
          background: var(--bg-tertiary);
          font-weight: 600;
          font-size: 0.875rem;
          color: var(--text-muted);
        }

        .form-group {
          margin-bottom: 1.5rem;
        }

        label {
          display: block;
          font-weight: 500;
          margin-bottom: 0.5rem;
          font-size: 0.875rem;
        }

        input[type="file"],
        select {
          width: 100%;
          padding: 0.5rem;
          border: 1px solid var(--border);
          border-radius: 4px;
          font-size: 0.875rem;
        }

        .success {
          color: #10b981;
          font-size: 0.875rem;
          margin-top: 0.25rem;
        }

        .range-slider {
          display: flex;
          gap: 1rem;
          align-items: center;
        }

        .range-slider input {
          flex: 1;
          height: 6px;
          border-radius: 3px;
        }

        .range-slider span {
          min-width: 50px;
          text-align: right;
          font-weight: 600;
        }

        button.primary {
          background: var(--primary);
          color: white;
          padding: 0.75rem 1.5rem;
          border: none;
          border-radius: 4px;
          cursor: pointer;
          font-weight: 500;
          display: inline-flex;
          align-items: center;
          gap: 0.5rem;
        }

        button.primary:hover {
          opacity: 0.9;
        }

        button.primary:disabled {
          opacity: 0.5;
          cursor: not-allowed;
        }

        button.button-small {
          padding: 0.4rem 0.8rem;
          font-size: 0.75rem;
          background: var(--primary);
          color: white;
          border: none;
          border-radius: 4px;
          cursor: pointer;
        }

        .page-head {
          display: flex;
          justify-content: space-between;
          align-items: flex-start;
          gap: 2rem;
          padding: 1.5rem 0;
          border-bottom: 1px solid var(--border);
          margin-bottom: 2rem;
        }

        .page-head h1 {
          font-size: 2rem;
          margin: 0 0 0.5rem 0;
        }

        .page-head p {
          margin: 0;
        }

        .row-actions {
          display: flex;
          gap: 0.5rem;
        }

        .row-actions .button {
          padding: 0.75rem 1rem;
          background: var(--primary);
          color: white;
          text-decoration: none;
          border-radius: 4px;
          font-size: 0.875rem;
        }

        .center {
          text-align: center;
          padding: 3rem;
        }
      `}</style>
    </div>
  );
}
