import { FormEvent, useEffect, useState } from 'react';
import AppShell from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import HrNav from '@/components/HrNav';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { confirmDialog } from '@/components/ConfirmDialog';
import { api } from '@/lib/api';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';

// Candidate matching: read a CV, score people against a job, find interview times the whole panel
// is free for, and book or cancel video interviews. Server side: hr-service /recruit/* (rules only, no AI).
export default function RecruitMatch() {
  return <AppShell><RecruitMatchApp /></AppShell>;
}

type Profile = { name: string | null; email: string | null; phone: string | null; skills: string[]; years_experience: number | null; education: { highest: string | null; keywords: string[] } };
type Candidate = { key: string; name: string; skills: string[]; years: number | null };
type Scored = Candidate & { result: any };
type Slot = { start: string; end: string };

const list = (text: string) => text.split(',').map((item) => item.trim()).filter(Boolean);
const when = (iso: string) => new Date(iso).toLocaleString(undefined, { weekday: 'short', day: 'numeric', month: 'short', hour: '2-digit', minute: '2-digit' });
const localInput = (date: Date) => new Date(date.getTime() - date.getTimezoneOffset() * 60000).toISOString().slice(0, 16);
const DAY_MS = 24 * 60 * 60 * 1000;

// Working hours each day of the window, as availability blocks for one interviewer
const workingBlocks = (employeeId: string, from: Date, to: Date, startHour: number, endHour: number) => {
  const blocks: any[] = [];
  for (let day = new Date(from.getFullYear(), from.getMonth(), from.getDate()); day < to; day = new Date(day.getTime() + DAY_MS)) {
    if (day.getDay() === 0 || day.getDay() === 6) continue;
    const start = new Date(day); start.setHours(startHour, 0, 0, 0);
    const end = new Date(day); end.setHours(endHour, 0, 0, 0);
    blocks.push({ employee_id: employeeId, start: start.toISOString(), end: end.toISOString() });
  }
  return blocks;
};

function RecruitMatchApp() {
  const [jobs, setJobs] = useState<any[] | null>(null);
  const [people, setPeople] = useState<any[]>([]);
  const [interviews, setInterviews] = useState<any[] | null>(null);
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();

  const load = async () => {
    try {
      const [recruiting, staff, booked] = await Promise.all([rpc('hr', 'recruiting'), api.get('/api/hr/employees'), api.get('/api/hr/recruit/interviews')]);
      setJobs(recruiting?.jobs || []);
      setPeople(staff || []);
      setInterviews(booked || []);
      setError('');
    } catch (err: any) {
      setError(err.message);
    }
  };
  useEffect(() => { load(); }, []);

  // CV reader
  const [cv, setCv] = useState('');
  const [profile, setProfile] = useState<Profile | null>(null);
  const parse = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      try {
        setProfile(await api.post('/api/hr/recruit/parse-resume', { text: cv }));
      } catch (err: any) {
        toast.error('Could not read that CV', { detail: err.message });
      }
    });
  };

  // Matching
  const [required, setRequired] = useState('');
  const [nice, setNice] = useState('');
  const [minYears, setMinYears] = useState('');
  const [candidates, setCandidates] = useState<Candidate[]>([]);
  const [scored, setScored] = useState<Scored[] | null>(null);
  const [manual, setManual] = useState({ name: '', skills: '', years: '' });
  const addCandidate = (c: Omit<Candidate, 'key'>) => {
    setCandidates((rows) => [...rows, { ...c, key: `${Date.now()}-${rows.length}` }]);
    setScored(null);
  };
  const addFromProfile = () => {
    if (!profile) return;
    addCandidate({ name: profile.name || 'Unnamed candidate', skills: profile.skills, years: profile.years_experience });
    toast.success('Added to the shortlist');
  };
  const addManual = (e: FormEvent) => {
    e.preventDefault();
    if (!manual.name.trim()) return;
    addCandidate({ name: manual.name.trim(), skills: list(manual.skills), years: manual.years === '' ? null : Number(manual.years) });
    setManual({ name: '', skills: '', years: '' });
  };
  const score = () => run(async () => {
    try {
      const requirement = { required_skills: list(required), nice_skills: list(nice), min_years: minYears === '' ? 0 : Number(minYears) };
      const results = await Promise.all(candidates.map((c) => api.post('/api/hr/recruit/match', { candidate: { skills: c.skills, years_experience: c.years }, requirement })));
      setScored(candidates.map((c, i) => ({ ...c, result: results[i] })).sort((a, b) => (b.result.score ?? -1) - (a.result.score ?? -1)));
    } catch (err: any) {
      toast.error('Could not score the shortlist', { detail: err.message });
    }
  });

  // Interview slots
  const [jobId, setJobId] = useState('');
  const [applicants, setApplicants] = useState<any[]>([]);
  const [applicantId, setApplicantId] = useState('');
  const [panel, setPanel] = useState<string[]>([]);
  const [windowStart, setWindowStart] = useState(() => localInput(new Date()));
  const [windowEnd, setWindowEnd] = useState(() => localInput(new Date(Date.now() + 7 * DAY_MS)));
  const [duration, setDuration] = useState('45');
  const [hours, setHours] = useState({ from: '9', to: '17' });
  const [slots, setSlots] = useState<Slot[] | null>(null);
  const [link, setLink] = useState('');

  const pickJob = async (id: string) => {
    setJobId(id); setApplicantId(''); setApplicants([]); setSlots(null);
    if (!id) return;
    try {
      const board = await rpc('hr', 'job_board', { p_job: id });
      setApplicants((board?.applicants || []).filter((a: any) => !['hired', 'rejected'].includes(a.stage)));
    } catch (err: any) {
      toast.error('Could not load applicants', { detail: err.message });
    }
  };
  const togglePanel = (id: string) => { setPanel((rows) => (rows.includes(id) ? rows.filter((r) => r !== id) : [...rows, id])); setSlots(null); };

  const suggest = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      try {
        const from = new Date(windowStart);
        const to = new Date(windowEnd);
        const availability = panel.flatMap((id) => workingBlocks(id, from, to, Number(hours.from), Number(hours.to)));
        const result = await api.post('/api/hr/recruit/interview-slots', {
          applicant_id: applicantId, panel_ids: panel, window_start: from.toISOString(), window_end: to.toISOString(),
          duration_minutes: Number(duration), count: 8, min_notice_minutes: 60, availability
        });
        setSlots(result.slots || []);
      } catch (err: any) {
        toast.error('Could not find times', { detail: err.message });
      }
    });
  };

  const book = (slot: Slot) => run(async () => {
    try {
      await api.post('/api/hr/recruit/interviews', { applicant_id: applicantId, job_id: jobId || null, panel_ids: panel, starts_at: slot.start, ends_at: slot.end, meeting_link: link.trim() || null });
      toast.success('Interview booked', { detail: when(slot.start) });
      setSlots(null);
      setInterviews(await api.get('/api/hr/recruit/interviews'));
    } catch (err: any) {
      toast.error('Could not book that time', { detail: err.message });
    }
  });

  const cancel = async (row: any) => {
    if (!(await confirmDialog(`Cancel the interview on ${when(row.starts_at)}?`))) return;
    run(async () => {
      try {
        await api.post(`/api/hr/recruit/interviews/${row.id}/cancel`, {});
        toast.success('Interview cancelled');
        setInterviews(await api.get('/api/hr/recruit/interviews'));
      } catch (err: any) {
        toast.error('Could not cancel', { detail: err.message });
      }
    });
  };

  const nameOf = (id: string) => people.find((p) => p.id === id)?.name || 'Former staff';
  const applicantName = (id: string) => applicants.find((a) => a.id === id)?.full_name || 'Applicant';

  const head = (
    <div className="page-head">
      <div>
        <h1>Candidate matching</h1>
        <p className="muted">Read a CV, score people against a job, and book interviews at times the whole panel is free.</p>
      </div>
    </div>
  );

  if (!jobs) return <div className="stack"><HrNav />{head}{error ? <ErrorNotice title="Candidate matching didn’t load" message={error} onRetry={load} /> : <SkeletonTable rows={5} columns={3} />}</div>;

  return (
    <div className="stack">
      <HrNav />
      {head}
      {error && <ErrorNotice message={error} onRetry={load} />}

      <section className="card stack">
        <h2>Read a CV</h2>
        <p className="muted small">Paste the CV as plain text. It is read once and not saved.</p>
        <form className="stack" onSubmit={parse}>
          <textarea aria-label="CV text" rows={8} value={cv} onChange={(e) => setCv(e.target.value)} placeholder="Paste CV text here" />
          <div className="row-actions"><button className="primary" disabled={busy || !cv.trim()}>{busy ? 'Reading…' : 'Read CV'}</button></div>
        </form>
        {profile && (
          <div className="stack">
            <dl className="small">
              <div><dt>Name</dt><dd>{profile.name || 'Not found'}</dd></div>
              <div><dt>Email</dt><dd>{profile.email || 'Not found'}</dd></div>
              <div><dt>Phone</dt><dd>{profile.phone || 'Not found'}</dd></div>
              <div><dt>Experience</dt><dd>{profile.years_experience === null ? 'Not found' : `${profile.years_experience} years`}</dd></div>
              <div><dt>Education</dt><dd>{profile.education?.highest || 'Not found'}</dd></div>
            </dl>
            <div className="row-actions" style={{ justifyContent: 'flex-start', flexWrap: 'wrap' }}>
              {profile.skills.length ? profile.skills.map((s) => <span key={s} className="chip">{s}</span>) : <span className="muted">No known skills found</span>}
            </div>
            <div className="row-actions"><button onClick={addFromProfile}>Add to shortlist</button></div>
          </div>
        )}
      </section>

      <section className="card stack">
        <h2>Match candidates to a job</h2>
        <div className="grid two">
          <label>Must-have skills<input value={required} onChange={(e) => { setRequired(e.target.value); setScored(null); }} placeholder="e.g. Excel, Bookkeeping" /></label>
          <label>Nice-to-have skills<input value={nice} onChange={(e) => { setNice(e.target.value); setScored(null); }} placeholder="e.g. Xero" /></label>
          <label>Minimum years<input type="number" min={0} value={minYears} onChange={(e) => { setMinYears(e.target.value); setScored(null); }} /></label>
        </div>
        <form className="row-actions" style={{ justifyContent: 'flex-start', flexWrap: 'wrap' }} onSubmit={addManual}>
          <input aria-label="Candidate name" placeholder="Candidate name" value={manual.name} onChange={(e) => setManual({ ...manual, name: e.target.value })} style={{ width: 180 }} />
          <input aria-label="Skills" placeholder="Skills, comma separated" value={manual.skills} onChange={(e) => setManual({ ...manual, skills: e.target.value })} style={{ width: 240 }} />
          <input aria-label="Years" type="number" min={0} placeholder="Years" value={manual.years} onChange={(e) => setManual({ ...manual, years: e.target.value })} style={{ width: 90 }} />
          <button disabled={!manual.name.trim()}>Add</button>
        </form>
        {candidates.length === 0 ? (
          <EmptyState icon="users" compact title="No one on the shortlist yet" line="Read a CV above or add a candidate by hand." />
        ) : (
          <>
            <table>
              <thead><tr><th>Candidate</th><th>Score</th><th>Why</th><th /></tr></thead>
              <tbody>
                {(scored || candidates.map((c) => ({ ...c, result: null }))).map((c) => (
                  <tr key={c.key}>
                    <td><b>{c.name}</b><div className="muted small">{c.skills.join(', ') || 'No skills listed'}{c.years !== null ? `, ${c.years} years` : ''}</div></td>
                    <td>{c.result ? (c.result.score === null ? 'No rules set' : <b>{c.result.score}</b>) : '–'}</td>
                    <td className="small">{c.result ? <MatchReasons r={c.result} /> : <span className="muted">Not scored yet</span>}</td>
                    <td><button className="small ghost" onClick={() => { setCandidates((rows) => rows.filter((r) => r.key !== c.key)); setScored(null); }}>Remove</button></td>
                  </tr>
                ))}
              </tbody>
            </table>
            <div className="row-actions"><button className="primary" disabled={busy} onClick={score}>{busy ? 'Scoring…' : 'Score shortlist'}</button></div>
          </>
        )}
      </section>

      <section className="card stack">
        <h2>Find interview times</h2>
        {jobs.length === 0 ? (
          <EmptyState icon="briefcase" compact title="No jobs yet" line="Post a job in Recruitment, then come back to book interviews." />
        ) : (
          <form className="stack" onSubmit={suggest}>
            <div className="grid two">
              <label>Job<select value={jobId} onChange={(e) => pickJob(e.target.value)}><option value="">Choose a job</option>{jobs.map((j) => <option key={j.id} value={j.id}>{j.title}</option>)}</select></label>
              <label>Applicant<select value={applicantId} disabled={!jobId} onChange={(e) => { setApplicantId(e.target.value); setSlots(null); }}>
                <option value="">{jobId && applicants.length === 0 ? 'No applicants in progress' : 'Choose an applicant'}</option>
                {applicants.map((a) => <option key={a.id} value={a.id}>{a.full_name}</option>)}
              </select></label>
              <label>From<input type="datetime-local" value={windowStart} onChange={(e) => setWindowStart(e.target.value)} /></label>
              <label>To<input type="datetime-local" value={windowEnd} onChange={(e) => setWindowEnd(e.target.value)} /></label>
              <label>Length (minutes)<input type="number" min={15} max={240} step={5} value={duration} onChange={(e) => setDuration(e.target.value)} /></label>
              <label>Panel working hours<span className="row-actions" style={{ justifyContent: 'flex-start' }}>
                <input aria-label="Start hour" type="number" min={0} max={23} value={hours.from} onChange={(e) => setHours({ ...hours, from: e.target.value })} style={{ width: 70 }} /> to
                <input aria-label="End hour" type="number" min={1} max={24} value={hours.to} onChange={(e) => setHours({ ...hours, to: e.target.value })} style={{ width: 70 }} /> Mon–Fri
              </span></label>
            </div>
            <fieldset>
              <legend>Interview panel</legend>
              {people.length === 0 ? <span className="muted">No staff yet.</span> : (
                <div className="row-actions" style={{ justifyContent: 'flex-start', flexWrap: 'wrap' }}>
                  {people.map((p) => <label key={p.id} className="chip"><input type="checkbox" checked={panel.includes(p.id)} onChange={() => togglePanel(p.id)} /> {p.name}</label>)}
                </div>
              )}
            </fieldset>
            <div className="row-actions"><button className="primary" disabled={busy || !applicantId || panel.length === 0}>{busy ? 'Looking…' : 'Suggest times'}</button></div>
          </form>
        )}
        {slots && (slots.length === 0 ? (
          <EmptyState icon="calendar" compact title="No time works for everyone" line="Widen the window, shorten the interview, or change the panel." />
        ) : (
          <div className="stack">
            <label>Video meeting link (optional)<input value={link} maxLength={500} placeholder="https://meet.example.com/…" onChange={(e) => setLink(e.target.value)} /></label>
            <ul className="stack" style={{ listStyle: 'none', padding: 0 }}>
              {slots.map((s) => (
                <li key={s.start} className="row-actions" style={{ justifyContent: 'space-between' }}>
                  <span>{when(s.start)} – {new Date(s.end).toLocaleTimeString(undefined, { hour: '2-digit', minute: '2-digit' })}</span>
                  <button className="small primary" disabled={busy} onClick={() => book(s)}>Book with {applicantName(applicantId)}</button>
                </li>
              ))}
            </ul>
          </div>
        ))}
      </section>

      <section className="card stack">
        <h2>Interviews</h2>
        {!interviews ? <SkeletonTable rows={3} columns={4} /> : interviews.length === 0 ? (
          <EmptyState icon="calendar" compact title="No interviews booked" line="Find a time above and book it." />
        ) : (
          <table>
            <thead><tr><th>When</th><th>Panel</th><th>Link</th><th>Status</th><th /></tr></thead>
            <tbody>
              {interviews.map((row) => (
                <tr key={row.id}>
                  <td>{when(row.starts_at)}</td>
                  <td className="small">{(row.panel_ids || []).map(nameOf).join(', ')}</td>
                  <td className="small">{row.meeting_link ? <a href={row.meeting_link} target="_blank" rel="noreferrer">Join</a> : <span className="muted">None</span>}</td>
                  <td>{row.status === 'cancelled' ? 'Cancelled' : row.status === 'booked' ? 'Booked' : row.status}</td>
                  <td>{row.status === 'booked' && <button className="small ghost" disabled={busy} onClick={() => cancel(row)}>Cancel</button>}</td>
                </tr>
              ))}
            </tbody>
          </table>
        )}
      </section>
    </div>
  );
}

function MatchReasons({ r }: { r: any }) {
  const lines: string[] = [];
  if (r.required?.total) lines.push(`Has ${r.required.matched} of ${r.required.total} must-have skills`);
  if (r.nice?.total) lines.push(`Has ${r.nice.matched} of ${r.nice.total} nice-to-have skills`);
  if (r.experience) lines.push(r.experience.years === null ? 'Experience not known' : `${r.experience.years} years against ${r.experience.min_years} wanted${r.experience.met ? '' : ' (short)'}`);
  if (r.missing_required?.length) lines.push(`Missing: ${r.missing_required.join(', ')}`);
  return <ul style={{ margin: 0, paddingLeft: 16 }}>{lines.map((line) => <li key={line}>{line}</li>)}</ul>;
}
