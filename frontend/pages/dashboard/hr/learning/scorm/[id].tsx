import Link from 'next/link';
import ErrorNotice from '@/components/ErrorNotice';
import { useRouter } from 'next/router';
import { useEffect, useRef, useState } from 'react';
import AppShell from '@/components/AppShell';
import { celebrate } from '@/components/Celebrate';
import HrNav from '@/components/HrNav';
import Icon from '@/components/Icon';
import Skeleton from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { queryId } from '@/lib/api';
import { rpc, rpcMaybe } from '@/lib/db';
import { TRAINING_STATES } from '@/lib/people';
import { getSupabase } from '@/lib/supabase';

// Plays a SCORM 1.2 course. A package is HTML and script somebody uploaded, so it runs in a sandboxed
// frame: an origin of its own that can't read this site's sign-in, storage or cookies, nor reach this
// page. Each course page carries its own SCORM API (lib/scormShim, added by /api/scorm/...) that
// answers the course at once from a copy of the values and reports every change here with
// postMessage. This page checks each message, keeps the real values and saves them. Passed or
// completed finishes the training, which issues the certificate and moves any learning path on.
// p_id is an assignment, or a course id when an owner or admin previews it (nothing is saved then).

export default function ScormPage() {
  return <AppShell><ScormApp /></AppShell>;
}

// What the course frame may do: run scripts, forms, pop-ups and dialogs. Never allow-same-origin.
const SANDBOX = 'allow-scripts allow-forms allow-popups allow-modals';

const base64url = (text: string) => {
  const bytes = new TextEncoder().encode(text);
  let binary = '';
  for (let i = 0; i < bytes.length; i += 8192) binary += String.fromCharCode(...Array.from(bytes.subarray(i, i + 8192)));
  return btoa(binary).replace(/\+/g, '-').replace(/\//g, '_').replace(/=+$/, '');
};
const newNonce = () => {
  const bytes = new Uint8Array(24);
  crypto.getRandomValues(bytes);
  return Array.from(bytes, (b) => b.toString(16).padStart(2, '0')).join('');
};

const STATUSES = ['passed', 'completed', 'failed', 'incomplete', 'browsed', 'not attempted'];
const ERRORS: Record<string, string> = {
  '0': 'No error', '101': 'General exception', '201': 'Invalid argument error', '202': 'Element cannot have children',
  '203': 'Element not an array - cannot have count', '301': 'Not initialized', '401': 'Not implemented error',
  '402': 'Invalid set value, element is a keyword', '403': 'Element is read only', '404': 'Element is write only', '405': 'Incorrect data type'
};
const CHILDREN: Record<string, string> = {
  'cmi.core._children': 'student_id,student_name,lesson_location,credit,lesson_status,entry,score,total_time,lesson_mode,exit,session_time',
  'cmi.core.score._children': 'raw,min,max',
  'cmi.objectives._children': 'id,score,status',
  'cmi.interactions._children': 'id,objectives,time,type,correct_responses,weighting,student_response,result,latency',
  'cmi.student_data._children': 'mastery_score,max_time_allowed,time_limit_action',
  'cmi.student_preference._children': 'audio,language,speed,text'
};
const READ_ONLY = new Set(['cmi.core.student_id', 'cmi.core.student_name', 'cmi.core.credit', 'cmi.core.entry', 'cmi.core.total_time',
  'cmi.core.lesson_mode', 'cmi.launch_data', 'cmi.comments_from_lms', 'cmi.student_data.mastery_score', 'cmi.student_data.max_time_allowed',
  'cmi.student_data.time_limit_action', 'cmi._version', 'cmi.objectives._count', 'cmi.interactions._count']);
const WRITE_ONLY = new Set(['cmi.core.exit', 'cmi.core.session_time']);

// "HHHH:MM:SS.SS" -> seconds
const toSeconds = (value: string) => {
  const m = /^(\d{2,4}):(\d{2}):(\d{2})(\.\d{1,2})?$/.exec(value.trim());
  return m ? Number(m[1]) * 3600 + Number(m[2]) * 60 + Number(m[3]) + Math.round(Number(m[4] || 0)) : null;
};
const toTime = (seconds: number) => {
  const h = Math.floor(seconds / 3600), m = Math.floor((seconds % 3600) / 60), s = Math.floor(seconds % 60);
  return `${String(h).padStart(4, '0')}:${String(m).padStart(2, '0')}:${String(s).padStart(2, '0')}.00`;
};
const isScore = (v: string) => v === '' || (/^-?\d+(\.\d+)?$/.test(v) && Number(v) >= 0 && Number(v) <= 100);

function ScormApp() {
  const router = useRouter();
  const id = queryId(router.query.id);
  const [data, setData] = useState<any>(null);
  const [error, setError] = useState('');
  // The frame's address for the current run of the player (holds this run's one-time code and first values)
  const [frame, setFrame] = useState<{ key: number; src: string } | null>(null);
  const [status, setStatus] = useState('');
  const [finished, setFinished] = useState(false);
  const [frameKey, setFrameKey] = useState(0);
  const [certificate, setCertificate] = useState('');
  const finishedRef = useRef(false);
  const saveRef = useRef<(finish: boolean) => Promise<void>>(undefined);
  const frameRef = useRef<HTMLIFrameElement>(null);
  const ticketRef = useRef('');

  // The sandboxed frame can't send this site's sign-in, so its files are opened by a sealed ticket for
  // this one course that goes in the path of the frame's address (/api/scorm/k/<ticket>/...)
  const openTicket = async (launchUrl: string) => {
    const where = /^\/api\/scorm\/([0-9a-f-]{36})\/([0-9a-f-]{36})\//i.exec(String(launchUrl || ''));
    if (!where) throw new Error('This course can’t be opened. Upload the package again.');
    const supabase = getSupabase();
    let session = (await supabase.auth.getSession()).data.session;
    // Files are read as this person while the sign-in lasts, so start the course with a fresh one
    if (session && (session.expires_at || 0) - Date.now() / 1000 < 45 * 60) {
      session = (await supabase.auth.refreshSession().catch(() => null))?.data.session || session;
    }
    const response = await fetch('/api/scorm/ticket', {
      method: 'POST',
      headers: { 'Content-Type': 'application/json', Authorization: `Bearer ${session?.access_token || ''}` },
      body: JSON.stringify({ tenant: where[1], course: where[2] })
    });
    const body = await response.json().catch(() => null);
    if (!response.ok || !body?.ticket) throw new Error(body?.error || 'Sign in again to open the course');
    ticketRef.current = String(body.ticket);
  };

  useEffect(() => {
    if (!id) return;
    let cancelled = false;
    (async () => {
      try {
        const launch = await rpcMaybe<any>('learning', 'scorm_launch', { p_id: id });
        // rpc() turns a null answer into { success: true }, so check for the course itself: no SCORM package means the normal player
        if (!launch || !launch.course) { router.replace(`/dashboard/hr/learning/take/${id}`); return; }
        await openTicket(launch.launch_url);
        if (cancelled) return;
        setData(launch);
        setStatus(launch.progress?.lesson_status || 'not attempted');
        setFinished(launch.assignment?.status === 'completed');
        finishedRef.current = launch.assignment?.status === 'completed';
        setCertificate(launch.assignment?.certificate_id || '');
      } catch (err: any) { if (!cancelled) setError(err.message); }
    })();
    return () => { cancelled = true; };
  }, [id]);

  // The SCORM 1.2 run-time behind the course: the real values, checked and saved here. The course
  // talks to it through messages from its sandboxed frame.
  useEffect(() => {
    if (!data) return;
    const saves = !data.preview && data.assignment?.is_mine && data.assignment?.status !== 'completed';
    const p = data.progress || {};
    const values: Record<string, string> = {
      'cmi._version': '3.4',
      'cmi.core.student_id': data.student?.id || 'preview',
      'cmi.core.student_name': data.student?.name || 'Preview',
      'cmi.core.lesson_location': p.lesson_location || '',
      'cmi.core.credit': saves ? 'credit' : 'no-credit',
      'cmi.core.lesson_status': p.lesson_status || 'not attempted',
      'cmi.core.entry': p.suspend_data || p.lesson_location ? 'resume' : 'ab-initio',
      'cmi.core.score.raw': p.score_raw == null ? '' : String(Number(p.score_raw)),
      'cmi.core.score.min': p.score_min == null ? '' : String(Number(p.score_min)),
      'cmi.core.score.max': p.score_max == null ? '' : String(Number(p.score_max)),
      'cmi.core.total_time': toTime(p.total_seconds || 0),
      'cmi.core.lesson_mode': saves ? 'normal' : 'browse',
      'cmi.core.exit': '', 'cmi.core.session_time': '',
      'cmi.suspend_data': p.suspend_data || '',
      'cmi.launch_data': '', 'cmi.comments': '', 'cmi.comments_from_lms': '',
      'cmi.student_data.mastery_score': data.course.pass_mark ? String(data.course.pass_mark) : '',
      'cmi.student_data.max_time_allowed': '', 'cmi.student_data.time_limit_action': 'continue,no message',
      'cmi.student_preference.audio': '0', 'cmi.student_preference.language': '', 'cmi.student_preference.speed': '0', 'cmi.student_preference.text': '0',
      'cmi.objectives._count': '0', 'cmi.interactions._count': '0'
    };
    let initialized = false, done = false, lastError = '0', dirty = false;
    const started = Date.now();
    const ok = () => { lastError = '0'; return 'true'; };
    const err = (code: string, result = 'false') => { lastError = code; return result; };

    const save = async (finish: boolean) => {
      if (!saves || (!dirty && !finish)) return;
      dirty = false;
      const reported = toSeconds(values['cmi.core.session_time'] || '');
      try {
        const result = await rpc('learning', 'scorm_save', {
          p_assignment: data.assignment.id,
          p_data: {
            lesson_status: values['cmi.core.lesson_status'], lesson_location: values['cmi.core.lesson_location'],
            score_raw: values['cmi.core.score.raw'], score_min: values['cmi.core.score.min'], score_max: values['cmi.core.score.max'],
            suspend_data: values['cmi.suspend_data'], finish,
            session_seconds: finish ? (reported ?? Math.round((Date.now() - started) / 1000)) : 0
          }
        });
        if (result.certificate_id) setCertificate(result.certificate_id);
        if (result.completed && !finishedRef.current) {
          finishedRef.current = true;
          setFinished(true);
          toast.success('Training finished', { detail: result.score != null ? `You scored ${result.score}%. Your certificate is ready.` : 'Your certificate is ready.' });
          celebrate();
        }
      } catch (e: any) {
        dirty = true;
        toast.error('Your progress couldn’t be saved', { detail: e.message });
      }
    };
    saveRef.current = save;

    // Interactions and objectives: kept for this session so the course can read them back
    const listCount = (prefix: 'objectives' | 'interactions', element: string) => {
      const m = new RegExp(`^cmi\\.${prefix}\\.(\\d+)\\.`).exec(element);
      if (m) values[`cmi.${prefix}._count`] = String(Math.max(Number(values[`cmi.${prefix}._count`]), Number(m[1]) + 1));
    };

    const api: Record<string, (...args: any[]) => string> = {
      LMSInitialize: (arg = '') => {
        if (arg !== '') return err('201');
        if (initialized) return err('101');
        initialized = true; done = false;
        if (values['cmi.core.lesson_status'] === 'not attempted') values['cmi.core.lesson_status'] = 'incomplete';
        setStatus(values['cmi.core.lesson_status']);
        return ok();
      },
      LMSFinish: (arg = '') => {
        if (arg !== '') return err('201');
        if (!initialized) return err('301');
        initialized = false; done = true;
        save(true);
        return ok();
      },
      LMSGetValue: (element: string) => {
        if (!initialized) return err('301', '');
        element = String(element || '');
        if (CHILDREN[element]) { lastError = '0'; return CHILDREN[element]; }
        if (element.endsWith('._children')) return err('202', '');
        if (WRITE_ONLY.has(element)) return err('404', '');
        if (element in values) { lastError = '0'; return values[element]; }
        if (/^cmi\.(objectives|interactions)\.\d+\./.test(element)) { lastError = '0'; return ''; }
        return err('401', '');
      },
      LMSSetValue: (element: string, value: any) => {
        if (!initialized) return err('301');
        element = String(element || '');
        const v = value == null ? '' : String(value);
        if (element.endsWith('._children') || element.endsWith('._count')) return err('402');
        if (READ_ONLY.has(element)) return err('403');
        if (element === 'cmi.core.lesson_status') {
          if (!STATUSES.includes(v) || v === 'not attempted') return err('405');
          setStatus(v);
        } else if (element.startsWith('cmi.core.score.')) {
          if (!isScore(v)) return err('405');
        } else if (element === 'cmi.core.session_time') {
          if (toSeconds(v) === null) return err('405');
        } else if (element === 'cmi.core.exit') {
          if (!['', 'time-out', 'suspend', 'logout'].includes(v)) return err('405');
        } else if (element === 'cmi.suspend_data') {
          if (v.length > 4096 * 4) return err('405');
        } else if (element === 'cmi.core.lesson_location') {
          if (v.length > 255) return err('405');
        } else if (/^cmi\.(objectives|interactions)\.\d+\./.test(element)) {
          listCount(element.startsWith('cmi.objectives') ? 'objectives' : 'interactions', element);
        } else if (!(element in values)) {
          return err('401');
        }
        values[element] = v;
        dirty = true;
        return ok();
      },
      LMSCommit: (arg = '') => {
        if (arg !== '') return err('201');
        if (!initialized && !done) return err('301');
        save(false);
        return ok();
      },
      LMSGetLastError: () => lastError,
      LMSGetErrorString: (code: string) => ERRORS[String(code)] || '',
      LMSGetDiagnostic: (code: string) => ERRORS[String(code || lastError)] || ''
    };

    // One-time code for this run of the player. It travels to the course in the address fragment
    // (never sent to a server) and every message from the course has to carry it.
    const nonce = newNonce();
    const version = String(data.version || '1.2');
    let closing = false;

    // Is this window the course frame, a frame inside it, or a pop-up one of them opened?
    const inCourse = (win: Window) => {
      const root = frameRef.current?.contentWindow;
      if (!root) return false;
      try {
        let w: Window | null = win;
        for (let i = 0; i < 20 && w; i++) {
          if (w === root) return true;
          if (w.parent && w.parent !== w) w = w.parent;
          else w = (w.opener as Window | null) || null;
        }
      } catch { /* not ours */ }
      return false;
    };

    const onMessage = (event: MessageEvent) => {
      const msg = event.data;
      // Course pages are sandboxed, so their origin is always "null"; anything else isn't a course page
      if (event.origin !== 'null' || !msg || typeof msg !== 'object' || msg.source !== 'getly-scorm' || typeof msg.type !== 'string') return;
      const from = event.source as Window | null;
      const known = typeof msg.nonce === 'string' && msg.nonce === nonce;
      if (msg.type === 'ready') {
        // A course page asks for the current values. Pages that started without the code (a frame or
        // pop-up inside the course) only get an answer when they really sit inside the course frame.
        if (!from || closing || (!known && !inCourse(from))) return;
        try { from.postMessage({ source: 'getly-scorm-host', type: 'init', nonce, version, data: values }, '*'); } catch { /* the page has gone */ }
        return;
      }
      if (!known) return;
      if (msg.type === 'initialize') api.LMSInitialize('');
      else if (msg.type === 'set') {
        if (typeof msg.key !== 'string' || msg.key.length > 255) return;
        const value = msg.value == null ? '' : String(msg.value);
        if (value.length > 65536) return;
        api.LMSSetValue(msg.key, value);
      } else if (msg.type === 'commit') api.LMSCommit('');
      else if (msg.type === 'terminate') api.LMSFinish('');
    };
    window.addEventListener('message', onMessage);

    const payload = base64url(JSON.stringify({ n: nonce, v: version, d: values }));
    const address = String(data.launch_url).replace(/^\/api\/scorm\//, `/api/scorm/k/${ticketRef.current}/`);
    setFrame({ key: frameKey, src: `${address}${address.includes('#') ? '&' : '#'}cmi=${payload}` });

    // Saves now and then, and when the person leaves without the course calling LMSFinish
    const timer = setInterval(() => { save(false); }, 60000);
    const leave = () => { if (initialized) save(true); };
    window.addEventListener('pagehide', leave);
    return () => {
      clearInterval(timer);
      window.removeEventListener('pagehide', leave);
      closing = true;
      setFrame(null);
      // The course's last messages (many only report time and status as their page closes) are still
      // on their way when the frame goes, so listen a moment longer before the final save
      setTimeout(() => {
        window.removeEventListener('message', onMessage);
        if (initialized) save(true);
      }, 400);
    };
  }, [data, frameKey]);

  if (!data) {
    return (
      <div className="stack">
        <HrNav />
        {error ? <ErrorNotice message={error} /> : <div className="card"><Skeleton width={320} height={26} /><Skeleton height={420} /></div>}
      </div>
    );
  }

  const assignment = data.assignment;
  const state = assignment ? TRAINING_STATES[finished ? 'completed' : assignment.state] : null;
  const labels: Record<string, string> = { passed: 'Passed', completed: 'Completed', failed: 'Not passed yet', incomplete: 'In progress', browsed: 'Looked through', 'not attempted': 'Not started' };

  return (
    <div className="stack">
      <HrNav />
      <div className="page-head">
        <div>
          <div className="muted small"><Link href="/dashboard/hr/learning">Learning</Link> / {data.preview ? 'Preview' : assignment.is_mine ? 'My training' : assignment.person}</div>
          <h1 style={{ margin: '4px 0' }}>{data.course.title}</h1>
          <div className="row-actions" style={{ justifyContent: 'flex-start' }}>
            {state && <span className={`badge ${state.badge}`}>{state.label}</span>}
            <span className="chip">SCORM {data.version === '1.2' ? '1.2' : data.version}</span>
            {status && <span className="chip">{labels[status] || status}</span>}
          </div>
        </div>
        <div className="row-actions">
          <button type="button" className="small" onClick={async () => {
            await saveRef.current?.(true);
            // A fresh ticket, so a course left open a long time loads its files again
            await openTicket(data.launch_url).catch((e: any) => toast.error('The course couldn’t be reopened', { detail: e.message }));
            setFrameKey((k) => k + 1);
          }}>Restart the player</button>
          {certificate && (
            <Link className="button primary always" href={`/dashboard/hr/learning/certificate/${certificate}`}><Icon name="star" size={15} /> Certificate</Link>
          )}
        </div>
      </div>
      {data.preview && <p className="notice">This is a preview. Nothing you do here is saved.</p>}
      {!data.preview && !assignment.is_mine && <p className="notice">You are looking at {assignment.person}&apos;s training. Only they can make progress on it.</p>}
      {finished && !data.preview && <p className="notice">This training is finished. You can go through the course again, but it won&apos;t change your result.</p>}
      {frame && frame.key === frameKey ? (
        <iframe key={frameKey} ref={frameRef} title={data.course.title} src={frame.src} sandbox={SANDBOX}
          style={{ width: '100%', height: '78vh', border: '1px solid var(--border)', borderRadius: 8, background: 'var(--surface)' }}
          allow="fullscreen; autoplay" allowFullScreen />
      ) : <Skeleton height={420} />}
      <p className="muted small">Your place, score and progress are saved as you go. Close the course with its own exit button when you can, so the time you spent is recorded.</p>
    </div>
  );
}
