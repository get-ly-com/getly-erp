import Link from 'next/link';
import ErrorNotice from '@/components/ErrorNotice';
import { useRouter } from 'next/router';
import { DragEvent, FormEvent, useEffect, useState } from 'react';
import AppShell from '@/components/AppShell';
import { CandidateLink, useCandidateSettings } from '@/components/CandidateEmails';
import { celebrate } from '@/components/Celebrate';
import Drawer from '@/components/Drawer';
import HrNav from '@/components/HrNav';
import Icon from '@/components/Icon';
import Modal from '@/components/Modal';
import {
  ApplicantForm, HireForm, InterviewForm, JobForm, OfferForm, ScorecardForm
} from '@/components/RecruitForms';
import { CriteriaModal, Match, ScreeningSection, matchText } from '@/components/ScreeningChecklist';
import Skeleton, { SkeletonText } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { formatDate, isUuid, queryId } from '@/lib/api';
import { rpc } from '@/lib/db';
import { RECOMMEND, STAGES, WORK_MODES, WORK_TYPES, daysSince, stageOf, whenText } from '@/lib/people';
import { getSupabase } from '@/lib/supabase';
import useSubmit from '@/lib/useSubmit';
import s from '@/styles/people.module.css';
import { confirmDialog } from '@/components/ConfirmDialog';

export default function JobPage() {
  return <AppShell><JobApp /></AppShell>;
}

function JobApp() {
  const router = useRouter();
  const id = queryId(router.query.id);
  const [board, setBoard] = useState<any>(null);
  const [error, setError] = useState('');
  const [openId, setOpenId] = useState<string | null>(null);
  const [editing, setEditing] = useState(false);
  const [adding, setAdding] = useState(false);
  const [over, setOver] = useState<string | null>(null);
  const [templates, setTemplates] = useState<any[]>([]);
  // Screening checklist (1584). Null when it is not set up in the database: the board then looks as before.
  const [matches, setMatches] = useState<{ criteria: number; matches: Record<string, Match> } | null>(null);
  const [criteriaOpen, setCriteriaOpen] = useState(false);
  const [bestFirst, setBestFirst] = useState(false);

  const loadMatches = () => {
    if (id) rpc('hr', 'job_matches', { p_job: id }).then(setMatches).catch(() => setMatches(null));
  };
  const load = async () => {
    if (!id) return;
    loadMatches();
    try {
      setBoard(await rpc('hr', 'job_board', { p_job: id }));
      setError('');
    } catch (err: any) {
      setError(err.message);
    }
  };
  useEffect(() => { load(); }, [id]);
  useEffect(() => {
    const wanted = router.query.applicant;
    if (isUuid(wanted)) setOpenId(wanted);
  }, [router.query.applicant]);
  useEffect(() => {
    if (board?.is_manager) rpc('hr', 'recruiting').then((data) => setTemplates(data.templates || [])).catch(() => setTemplates([]));
  }, [board?.is_manager]);

  const setStatus = async (status: string) => {
    try {
      await rpc('hr', 'set_job_status', { p_job: id, p_status: status });
      toast.success(status === 'open' ? 'Job is open' : status === 'closed' ? 'Job closed' : 'Back to draft',
        { detail: status === 'open' ? (board.careers_slug ? 'It shows on your careers page now.' : 'Turn on your careers page to take applications online.') : undefined });
      await load();
    } catch (err: any) {
      toast.error('That did not go through', { detail: err.message });
    }
  };
  const remove = async () => {
    if (!(await confirmDialog('Delete this job?'))) return;
    try {
      await rpc('hr', 'delete_job', { p_job: id });
      toast.success('Job deleted');
      router.push('/dashboard/hr/recruitment');
    } catch (err: any) {
      toast.error('Could not delete', { detail: err.message });
    }
  };

  const move = async (applicantId: string, stage: string) => {
    const person = board.applicants.find((row: any) => row.id === applicantId);
    if (!person || person.stage === stage) return;
    if (stage === 'hired') {
      setOpenId(applicantId);
      toast.info('Use Hire to finish', { detail: 'It asks for the start date and pay, then adds them to People.' });
      return;
    }
    if (person.stage === 'hired') {
      toast.info('Already hired', { detail: `${person.full_name} is in People now.` });
      return;
    }
    let note = '';
    if (stage === 'rejected') {
      const reason = window.prompt(`Not moving forward with ${person.full_name}? Add a short reason for the team (optional).`, '');
      if (reason === null) return;
      note = reason;
    }
    setBoard({ ...board, applicants: board.applicants.map((row: any) => (row.id === applicantId ? { ...row, stage } : row)) });
    try {
      await rpc('hr', 'move_applicant', { p_applicant: applicantId, p_stage: stage, p_note: note || null });
      await load();
    } catch (err: any) {
      toast.error('Could not move them', { detail: err.message });
      await load();
    }
  };

  const onDrop = (event: DragEvent, stage: string) => {
    event.preventDefault();
    setOver(null);
    const applicantId = event.dataTransfer.getData('text/plain');
    if (applicantId) move(applicantId, stage);
  };

  if (!board) {
    return (
      <div className="stack">
        <HrNav />
        {error ? <ErrorNotice message={error} onRetry={() => load()} /> : <div className="card"><Skeleton width={280} height={26} /><SkeletonText lines={2} /></div>}
      </div>
    );
  }

  const job = board.job;
  const manager = board.is_manager;
  const matchOf = (applicantId: string) => matches?.matches?.[applicantId];
  const byStage = (stage: string) => {
    const rows = board.applicants.filter((row: any) => row.stage === stage);
    if (!bestFirst) return rows;
    return [...rows].sort((a: any, b: any) => (matchOf(b.id)?.pct ?? -1) - (matchOf(a.id)?.pct ?? -1));
  };

  return (
    <div className="stack">
      <HrNav />
      <div className="page-head">
        <div>
          <div className="muted small"><Link href="/dashboard/hr/recruitment">Recruitment</Link> / Job {job.job_number}</div>
          <h1 style={{ margin: '4px 0' }}>{job.title}</h1>
          <div className={s.chips}>
            <span className={`badge ${job.status === 'open' ? 'open' : job.status === 'closed' ? 'closed' : 'draft'}`}>{job.status === 'open' ? 'Open' : job.status === 'closed' ? 'Closed' : 'Draft'}</span>
            {[job.department, job.location, WORK_TYPES[job.employment_type], WORK_MODES[job.work_mode], job.salary_text].filter(Boolean).map((text: string) => <span key={text} className="chip">{text}</span>)}
            <span className="chip">{byStage('hired').length} of {job.openings} hired</span>
            {job.hiring_manager && <span className="chip">Hiring manager: {job.hiring_manager}</span>}
          </div>
        </div>
        {manager && (
          <div className="row-actions">
            {job.status === 'open' && board.careers_slug && <a className="button always" href={`/careers/${board.careers_slug}/${job.id}`} target="_blank" rel="noreferrer"><Icon name="external" size={14} /> Careers page</a>}
            <button onClick={() => setEditing(true)}>Edit</button>
            {matches && <button onClick={() => setCriteriaOpen(true)}>{matches.criteria ? `What this job needs (${matches.criteria})` : 'What this job needs'}</button>}
            {job.status !== 'open' && <button onClick={() => setStatus('open')}>Open job</button>}
            {job.status === 'open' && <button onClick={() => setStatus('closed')}>Close job</button>}
            {job.status === 'draft' && board.applicants.length === 0 && <button className="danger" onClick={remove}>Delete</button>}
            <button className="primary" onClick={() => setAdding(true)}>Add applicant</button>
          </div>
        )}
      </div>

      {board.applicants.length === 0 && (
        <p className="notice">
          No applicants yet. {job.status === 'open' ? (board.careers_slug ? 'Share your careers page, or add people yourself.' : 'Turn on your careers page in Recruitment to take applications online.') : 'Open the job to show it on your careers page.'}
        </p>
      )}

      {(() => {
        const stuck = board.applicants.filter((person: any) => !['hired', 'rejected'].includes(person.stage) && daysSince(person.stage_changed_at) >= 7);
        return stuck.length > 0 && (
          <p className="notice" role="status"><strong>Needs attention:</strong> {stuck.length === 1 ? `${stuck[0].full_name} has` : `${stuck.length} applicants have`} waited a week or more without moving. <button type="button" className="link" onClick={() => setOpenId(stuck[0].id)}>Open {stuck.length === 1 ? 'them' : 'the first'}</button></p>
        );
      })()}

      {matches && matches.criteria > 0 && board.applicants.length > 1 && (
        <label className="small" style={{ display: 'flex', gap: 6, alignItems: 'center' }}>
          <input type="checkbox" checked={bestFirst} onChange={(e) => setBestFirst(e.target.checked)} style={{ width: 'auto' }} />
          Best match first
        </label>
      )}

      <div className={s.board} aria-label="Applicants by stage">
        {STAGES.map((stage) => (
          <section key={stage.key} className={`${s.column} ${over === stage.key ? s.over : ''}`}
            onDragOver={(e) => { e.preventDefault(); setOver(stage.key); }} onDragLeave={() => setOver(null)} onDrop={(e) => onDrop(e, stage.key)}>
            <div className={s.columnHead}><span>{stage.label}</span><span className="count-pill">{byStage(stage.key).length}</span></div>
            {byStage(stage.key).map((person: any) => (
              <button key={person.id} type="button" className={s.cardItem} draggable={person.stage !== 'hired'}
                onDragStart={(e) => e.dataTransfer.setData('text/plain', person.id)} onClick={() => setOpenId(person.id)}
                aria-label={`${person.full_name}, ${stage.label}, ${daysSince(person.stage_changed_at)} days in this stage. Open to move, interview or hire.`}>
                <strong>{person.full_name}</strong>
                <span className={s.cardMeta}>
                  <span>{daysSince(person.stage_changed_at) === 0 ? 'Today' : `${daysSince(person.stage_changed_at)}d here`}</span>
                  {person.score && <span>Score {person.score}</span>}
                  {matchText(matchOf(person.id)) && <span>{matchText(matchOf(person.id))}</span>}
                  {(matchOf(person.id)?.missing_required ?? 0) > 0 && <span>{matchOf(person.id)!.missing_required} must-have missing</span>}
                  {person.has_cv && <span>CV</span>}
                  {person.offer && <span>Offer {person.offer}</span>}
                </span>
                {person.next_interview && <span className={s.cardMeta}><Icon name="clock" size={12} /> {whenText(person.next_interview)}</span>}
              </button>
            ))}
            {byStage(stage.key).length === 0 && <div className={s.empty}>{stage.key === 'hired' ? 'Use Hire on an applicant' : 'Drag someone here'}</div>}
          </section>
        ))}
      </div>
      <p className="muted small">Drag a card to move someone, or open it to book interviews, add scorecards, write an offer and hire.</p>

      <ApplicantDrawer applicantId={openId} templates={templates} onClose={() => {
        setOpenId(null);
        if (router.query.applicant) router.replace(`/dashboard/hr/recruitment/${id}`, undefined, { shallow: true });
      }} onChanged={load} onMove={move} onEditList={() => setCriteriaOpen(true)} screeningKey={matches?.criteria} />
      {criteriaOpen && <CriteriaModal jobId={job.id} onClose={() => setCriteriaOpen(false)} onSaved={() => { setCriteriaOpen(false); loadMatches(); }} />}
      {editing &&<JobForm job={job} onClose={() => setEditing(false)} onSaved={async () => { setEditing(false); await load(); }} />}
      {adding && <ApplicantForm jobId={job.id} onClose={() => setAdding(false)} onSaved={async () => { setAdding(false); await load(); }} />}
    </div>
  );
}

function ApplicantDrawer({ applicantId, templates, onClose, onChanged, onMove, onEditList, screeningKey }: {
  applicantId: string | null; templates: any[]; onClose: () => void; onChanged: () => void; onMove: (id: string, stage: string) => Promise<void>;
  onEditList: () => void; screeningKey?: number;
}) {
  const router = useRouter();
  const [detail, setDetail] = useState<any>(null);
  const [form, setForm] = useState<string | null>(null);
  const [letter, setLetter] = useState<any>(null);
  const [note, setNote] = useState('');

  const load = async () => {
    if (!applicantId) return;
    try {
      setDetail(await rpc('hr', 'applicant_detail', { p_applicant: applicantId }));
    } catch (err: any) {
      toast.error('Could not open this applicant', { detail: err.message });
      onClose();
    }
  };
  useEffect(() => {
    setDetail(null);
    setForm(null);
    load();
  }, [applicantId]);

  const changed = async () => {
    setForm(null);
    await Promise.all([load(), onChanged()]);
  };

  const openCv = async () => {
    const person = detail.applicant;
    if (person.cv_path) {
      const { data, error } = await getSupabase().storage.from('hr-documents').createSignedUrl(person.cv_path, 120);
      if (error || !data) return toast.error('Could not open the CV', { detail: error?.message });
      window.open(data.signedUrl, '_blank', 'noopener');
    } else if (person.cv_url) {
      window.open(person.cv_url, '_blank', 'noopener');
    }
  };

  const { settings: candidate } = useCandidateSettings();
  const { busy, run } = useSubmit();
  const addNote = (event: FormEvent) => {
    event.preventDefault();
    return run(async () => {
      try {
        await rpc('hr', 'add_applicant_note', { p_applicant: applicantId, p_body: note });
        setNote('');
        await load();
      } catch (err: any) {
        toast.error('Could not save the note', { detail: err.message });
      }
    });
  };
  const interview = (row: any, status: string) => run(async () => {
    if (status === 'cancelled' && !(await confirmDialog('Cancel this interview?'))) return;
    try {
      await rpc('hr', 'set_interview_status', { p_interview: row.id, p_status: status });
      await load();
    } catch (err: any) {
      toast.error('That did not go through', { detail: err.message });
    }
  });
  const offerStatus = (offer: any, status: string) => run(async () => {
    try {
      await rpc('hr', 'set_offer_status', { p_offer: offer.id, p_status: status });
      toast.success(status === 'accepted' ? 'Offer accepted' : status === 'sent' ? (candidate?.emails_on ? 'Offer sent' : 'Marked as sent') : `Offer ${status}`,
        { detail: status === 'accepted' ? 'Hire them to add them to People.' : status === 'sent' && candidate?.emails_on ? 'Their history below shows whether the email went out.' : undefined });
      await changed();
    } catch (err: any) {
      toast.error('That did not go through', { detail: err.message });
    }
  });

  const person = detail?.applicant;
  const manager = detail?.is_manager;
  const mine = detail?.scorecards.find((row: any) => row.mine);
  const liveOffer = detail?.offers.find((row: any) => ['draft', 'sent', 'accepted'].includes(row.status));

  return (
    <>
      <Drawer open={!!applicantId} title={person?.full_name || 'Applicant'} subtitle={person ? `${stageOf(person.stage).label} · applied ${formatDate(person.created_at)}` : ''}
        onClose={onClose} width={560}
        footer={person && manager && person.stage !== 'hired' ? (
          <div className="row-actions" style={{ justifyContent: 'flex-end' }}>
            {person.stage !== 'rejected' && <button className="danger" onClick={() => onMove(person.id, 'rejected').then(load)}>Not moving forward</button>}
            <button className="primary" onClick={() => setForm('hire')}><Icon name="check" size={15} /> Hire</button>
          </div>
        ) : person?.employee_id ? <Link className="button primary" href={`/dashboard/hr/employee/${person.employee_id}`}>Open in People</Link> : undefined}>
        {!detail ? <SkeletonText lines={6} /> : (
          <div className="stack">
            <div className={s.breakdown}>
              <div><span>Email</span><span><a href={`mailto:${person.email}`}>{person.email}</a></span></div>
              {person.phone && <div><span>Phone</span><span>{person.phone}</span></div>}
              <div><span>Came from</span><span>{person.source === 'careers' ? 'Careers page' : person.source === 'referral' ? 'Referral' : 'Added by the team'}</span></div>
              {(person.cv_path || person.cv_url) && <div><span>CV</span><span><button className="small" onClick={openCv}>{person.cv_name || 'Open CV'}</button></span></div>}
              {manager && candidate && <CandidateLink applicantId={person.id} />}
            </div>
            {person.cover_note && <blockquote className={s.letter} style={{ maxHeight: 200 }}>{person.cover_note}</blockquote>}
            {person.rejected_reason && <p className="muted small">Reason: {person.rejected_reason}</p>}

            {person.stage !== 'hired' && (
              <section className="stack" style={{ gap: 8 }}>
                <h3 style={{ margin: 0 }}>Stage</h3>
                <div className={s.stageRow}>
                  {STAGES.filter((stage) => !['hired', 'rejected'].includes(stage.key)).map((stage) => (
                    <button key={stage.key} className="small" aria-pressed={person.stage === stage.key}
                      disabled={!manager && stage.key === 'offer'} onClick={() => onMove(person.id, stage.key).then(load)}>{stage.label}</button>
                  ))}
                </div>
              </section>
            )}

            <ScreeningSection key={`${person.id}-${screeningKey ?? 0}`} applicantId={person.id} manager={!!manager} onEditList={onEditList} onChanged={onChanged} />

            <section className="stack" style={{ gap: 8 }}>
              <div style={{ display: 'flex', justifyContent: 'space-between', alignItems: 'center' }}>
                <h3 style={{ margin: 0 }}>Interviews</h3>
                {person.stage !== 'hired' && person.stage !== 'rejected' && <button className="small" onClick={() => setForm('interview')}>Book interview</button>}
              </div>
              {detail.interviews.length === 0 ? <p className="muted small" style={{ margin: 0 }}>None booked yet.</p> : detail.interviews.map((row: any) => (
                <div key={row.id} className="card" style={{ boxShadow: 'none', padding: 12, display: 'grid', gap: 6 }}>
                  <div style={{ display: 'flex', justifyContent: 'space-between', gap: 8, flexWrap: 'wrap' }}>
                    <strong>{whenText(row.starts_at)}</strong>
                    <span className={`badge ${row.status === 'scheduled' ? 'scheduled' : row.status === 'done' ? 'done' : 'cancelled'}`}>{row.status === 'scheduled' ? 'Booked' : row.status === 'done' ? 'Done' : 'Cancelled'}</span>
                  </div>
                  <div className="muted small">{row.kind === 'video' ? 'Video' : row.kind === 'phone' ? 'Phone' : 'In person'}, {row.duration_minutes} minutes
                    {row.interviewers?.length ? `, with ${row.interviewers.join(', ')}` : ''}{row.location ? `. ${row.location}` : ''}</div>
                  {row.status === 'scheduled' && (
                    <div className="row-actions" style={{ justifyContent: 'flex-start' }}>
                      {row.room_url && <a className="button small always" href={row.room_url} target="_blank" rel="noreferrer">Join video</a>}
                      <button className="small" disabled={busy} onClick={() => interview(row, 'done')}>Mark done</button>
                      <button className="small ghost" disabled={busy} onClick={() => interview(row, 'cancelled')}>Cancel</button>
                    </div>
                  )}
                </div>
              ))}
            </section>

            <section className="stack" style={{ gap: 8 }}>
              <div style={{ display: 'flex', justifyContent: 'space-between', alignItems: 'center' }}>
                <h3 style={{ margin: 0 }}>Scorecards{person.score ? ` · average ${person.score} of 5` : ''}</h3>
                <button className="small" onClick={() => setForm('score')}>{mine ? 'Change my scorecard' : 'Add scorecard'}</button>
              </div>
              {detail.scorecards.length === 0 ? <p className="muted small" style={{ margin: 0 }}>No scorecards yet.</p> : detail.scorecards.map((row: any) => (
                <div key={row.id} className="card" style={{ boxShadow: 'none', padding: 12, display: 'grid', gap: 4 }}>
                  <div style={{ display: 'flex', justifyContent: 'space-between', gap: 8 }}>
                    <strong>{row.author}</strong>
                    <span className={`badge ${row.recommendation.includes('yes') ? 'won' : 'declined'}`}>{RECOMMEND[row.recommendation]}</span>
                  </div>
                  <div className="muted small">Overall {row.overall} of 5{Object.entries(row.ratings || {}).map(([key, value]) => ` · ${key} ${value}`).join('')}</div>
                  {row.notes && <div className="small" style={{ whiteSpace: 'pre-wrap' }}>{row.notes}</div>}
                </div>
              ))}
            </section>

            {manager && (
              <section className="stack" style={{ gap: 8 }}>
                <div style={{ display: 'flex', justifyContent: 'space-between', alignItems: 'center' }}>
                  <h3 style={{ margin: 0 }}>Offer</h3>
                  {person.stage !== 'hired' && person.stage !== 'rejected' && <button className="small" onClick={() => setForm('offer')}>{liveOffer ? 'Write a new offer' : 'Write offer'}</button>}
                </div>
                {detail.offers.length === 0 ? <p className="muted small" style={{ margin: 0 }}>No offer yet.</p> : detail.offers.map((offer: any) => (
                  <div key={offer.id} className="card" style={{ boxShadow: 'none', padding: 12, display: 'grid', gap: 6 }}>
                    <div style={{ display: 'flex', justifyContent: 'space-between', gap: 8, flexWrap: 'wrap' }}>
                      <span>{formatDate(offer.created_at)}, starting {formatDate(offer.start_date)}</span>
                      <span className={`badge ${offer.status}`}>{offer.status[0].toUpperCase() + offer.status.slice(1)}</span>
                    </div>
                    <div className="row-actions" style={{ justifyContent: 'flex-start' }}>
                      <button className="small always" onClick={() => setLetter(offer)}>Read letter</button>
                      {offer.status === 'draft' && (!candidate?.emails_on || person.stage === 'offer') && <button className="small" disabled={busy} onClick={() => offerStatus(offer, 'sent')}>{candidate?.emails_on ? 'Send to candidate' : 'Mark as sent'}</button>}
                      {['draft', 'sent'].includes(offer.status) && <button className="small" disabled={busy} onClick={() => offerStatus(offer, 'accepted')}>Accepted</button>}
                      {['draft', 'sent'].includes(offer.status) && <button className="small ghost" disabled={busy} onClick={() => offerStatus(offer, 'declined')}>Declined</button>}
                    </div>
                  </div>
                ))}
              </section>
            )}

            <section className="stack" style={{ gap: 8 }}>
              <h3 style={{ margin: 0 }}>Notes and history</h3>
              <form onSubmit={addNote} style={{ display: 'flex', gap: 8 }}>
                <input aria-label="Add a note" placeholder="Add a note for the hiring team" maxLength={4000} value={note} onChange={(e) => setNote(e.target.value)} />
                <button className="small" disabled={busy || !note.trim()}>Add</button>
              </form>
              <ul className={s.timeline}>
                {detail.notes.map((row: any) => (
                  <li key={row.id} className={row.is_system ? s.system : ''}>
                    <span style={{ whiteSpace: 'pre-wrap' }}>{row.body}</span>
                    <span className="muted small">{row.author ? `${row.author}, ` : ''}{new Date(row.created_at).toLocaleString()}</span>
                  </li>
                ))}
              </ul>
            </section>
          </div>
        )}
      </Drawer>

      {detail && form === 'interview' && <InterviewForm applicantId={person.id} emailsOn={candidate?.emails_on} onClose={() => setForm(null)} onSaved={changed} />}
      {detail && form === 'score' && <ScorecardForm applicantId={person.id} interviews={detail.interviews} mine={mine} onClose={() => setForm(null)} onSaved={changed} />}
      {detail && form === 'offer' && <OfferForm applicantId={person.id} emailsOn={!!candidate?.emails_on} templates={templates} onClose={() => setForm(null)} onSaved={changed} />}
      {detail && form === 'hire' && (
        <HireForm detail={detail} onClose={() => setForm(null)} onSaved={async (result) => {
          setForm(null);
          toast.success(`${person.full_name} is hired`, { detail: result.job_closed ? 'Every opening is filled, so the job is closed.' : 'They are in People now.',
            action: { label: 'Open', onClick: () => router.push(`/dashboard/hr/employee/${result.employee.id}`) } });
          celebrate();
          await Promise.all([load(), onChanged()]);
        }} />
      )}
      {letter && (
        <Modal title="Offer letter" onClose={() => setLetter(null)}>
          <pre className={s.letter} id="offer-letter">{letter.body}</pre>
          <div className="form-actions">
            <button className="primary always" onClick={async () => {
              try {
                await navigator.clipboard.writeText(letter.body);
                toast.success('Letter copied', { detail: 'Paste it into an email or a document.' });
              } catch {
                toast.error('Could not copy', { detail: 'Select the text and copy it instead.' });
              }
            }}><Icon name="copy" size={14} /> Copy</button>
            <button className="always" onClick={() => {
              const page = window.open('', '_blank', 'width=800,height=900');
              if (!page) return;
              page.document.title = 'Offer letter';
              const pre = page.document.createElement('pre');
              pre.style.cssText = 'white-space:pre-wrap;font:15px/1.6 Georgia,serif;max-width:680px;margin:48px auto;';
              pre.textContent = letter.body;
              page.document.body.appendChild(pre);
              page.print();
            }}>Print</button>
            <button type="button" onClick={() => setLetter(null)}>Close</button>
          </div>
        </Modal>
      )}
    </>
  );
}
