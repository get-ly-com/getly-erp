import { FormEvent, useEffect, useState } from 'react';
import MeetingRecorder, { Recording } from '@/components/MeetingRecorder';
import Modal from '@/components/Modal';
import { toast } from '@/components/Toast';
import { currentTenantId, rpc } from '@/lib/db';
import { getSupabase } from '@/lib/supabase';
import useSubmit from '@/lib/useSubmit';
import styles from '@/styles/core.module.css';
import { confirmDialog } from '@/components/ConfirmDialog';

// Notes and action items for one meeting. An action with a contact becomes a CRM task on that
// contact when saved, so whatever was agreed on the call shows up on their record.

type Action = { id?: string; title: string; due_on: string; contact_id: string; done: boolean; activity_id?: string | null };

export default function MeetingOutcome({ meeting, onClose, record }: { meeting: { id: string; title: string; contacts: { id: string; name: string }[] }; onClose: () => void; record?: boolean }) {
  const [notes, setNotes] = useState('');
  const [actions, setActions] = useState<Action[] | null>(null);
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const [transcript, setTranscript] = useState('');
  const [drafting, setDrafting] = useState('');
  const [recordings, setRecordings] = useState<any[]>([]);
  const [playing, setPlaying] = useState<Record<string, string>>({});

  // Sends the request as the signed-in person; the routes check the company themselves
  const post = async (path: string, body: Record<string, unknown>) => {
    const [{ data }, tenant] = await Promise.all([getSupabase().auth.getSession(), currentTenantId()]);
    const response = await fetch(path, {
      method: 'POST',
      headers: { 'Content-Type': 'application/json', Authorization: `Bearer ${data.session?.access_token || ''}` },
      body: JSON.stringify({ tenant, ...body })
    });
    const json = await response.json().catch(() => null);
    if (!response.ok) throw new Error(json?.error || 'That didn’t work. Please try again.');
    return json;
  };

  const loadRecordings = () => rpc<any[]>('scheduler', 'list_meeting_recordings', { p_meeting: meeting.id }).then(setRecordings).catch(() => setRecordings([]));

  // A recording made here: upload it, keep it if asked, then the same transcribe -> write-up flow as an upload
  const recorded = async ({ blob, type, seconds, keep }: Recording) => {
    setError('');
    if (blob.size > 500 * 1024 * 1024) { setError('That recording is over 500 MB, too big to upload. Record shorter parts.'); return; }
    let path = '';
    try {
      setDrafting('Uploading the recording…');
      const tenant = await currentTenantId();
      const ext = type.includes('mp4') ? 'mp4' : type.includes('ogg') ? 'ogg' : 'webm';
      path = `${tenant}/${meeting.id}/${Date.now()}-recording.${ext}`;
      const { error: upload } = await getSupabase().storage.from('meeting-audio').upload(path, blob, { contentType: type });
      if (upload) throw new Error(upload.message);
      if (keep) {
        await rpc('scheduler', 'save_meeting_recording', { p_meeting: meeting.id, p_data: { path, mime_type: type, bytes: blob.size, seconds } });
        loadRecordings();
      }
      setDrafting('Turning speech into text…');
      const result = await post('/api/meetings/transcribe', { path, keep });
      setTranscript(result.transcript);
      toast.success('Transcript ready', { detail: keep ? 'The recording is kept on this meeting.' : 'The recording was deleted; only the text is kept.' });
    } catch (err: any) {
      if (path && !keep) await getSupabase().storage.from('meeting-audio').remove([path]).catch(() => null);
      setError(keep && path ? `${err.message} The recording itself is saved on this meeting.` : err.message);
    } finally { setDrafting(''); }
  };

  const play = async (recording: any) => {
    const { data, error: signError } = await getSupabase().storage.from('meeting-audio').createSignedUrl(recording.path, 3600);
    if (signError || !data?.signedUrl) { toast.error('That recording couldn’t be opened'); return; }
    setPlaying((current) => ({ ...current, [recording.id]: data.signedUrl }));
  };

  const removeRecording = async (recording: any) => {
    if (!(await confirmDialog('Delete this recording? This can’t be undone.'))) return;
    try {
      const result = await rpc<{ path: string }>('scheduler', 'delete_meeting_recording', { p_recording: recording.id });
      await getSupabase().storage.from('meeting-audio').remove([result.path]).catch(() => null);
      setRecordings((list) => list.filter((r) => r.id !== recording.id));
      toast.success('Recording deleted');
    } catch (err: any) { toast.error('Couldn’t delete the recording', { detail: err.message }); }
  };

  // Recording -> text (Deepgram, per minute) -> notes and actions (Claude, per use). Nothing is saved until Save.
  const transcribe = async (file: File) => {
    setError('');
    if (file.size > 500 * 1024 * 1024) { setError('Recordings can be up to 500 MB'); return; }
    try {
      setDrafting('Uploading the recording…');
      const tenant = await currentTenantId();
      const path = `${tenant}/${meeting.id}/${Date.now()}-${file.name.replace(/[^A-Za-z0-9._-]/g, '_').slice(-80)}`;
      const { error: upload } = await getSupabase().storage.from('meeting-audio').upload(path, file, { contentType: file.type || 'audio/mpeg' });
      if (upload) throw new Error(upload.message);
      setDrafting('Turning speech into text…');
      const result = await post('/api/meetings/transcribe', { path });
      setTranscript(result.transcript);
      toast.success('Transcript ready', { detail: result.minutes ? `${result.minutes} minutes of audio. The recording was deleted; only the text is kept.` : undefined });
    } catch (err: any) { setError(err.message); }
    finally { setDrafting(''); }
  };

  const draft = async () => {
    setError('');
    try {
      setDrafting('Writing up the notes and actions…');
      const result = await post('/api/meetings/summarise', { meeting: meeting.id, transcript, contacts: meeting.contacts.map((c) => c.name) });
      const byName = new Map(meeting.contacts.map((c) => [c.name, c.id]));
      setNotes((current) => (current.trim() ? `${current.trim()}

${result.notes}` : result.notes).slice(0, 2000));
      setActions((list) => [...(list || []), ...result.actions.map((a: any) => ({ title: a.title, due_on: a.due_on || '', contact_id: byName.get(a.contact) || '', done: false }))]);
      toast.success(`Draft ready: ${result.actions.length} ${result.actions.length === 1 ? 'action' : 'actions'}`, { detail: 'Check them, then press Save.' });
    } catch (err: any) { setError(err.message); }
    finally { setDrafting(''); }
  };

  useEffect(() => {
    rpc<any>('scheduler', 'list_meeting_actions', { p_meeting: meeting.id })
      .then((data) => {
        setNotes(data?.notes || '');
        setActions((data?.actions || []).map((a: any) => ({ id: a.id, title: a.title, due_on: a.due_on || '', contact_id: a.contact_id || '', done: !!a.done_at, activity_id: a.activity_id })));
      })
      .catch((err) => { setError(err.message); setActions([]); });
    loadRecordings();
  }, [meeting.id]);

  const blank = (): Action => ({ title: '', due_on: '', contact_id: meeting.contacts.length === 1 ? meeting.contacts[0].id : '', done: false });
  const update = (index: number, patch: Partial<Action>) => setActions((list) => (list || []).map((a, i) => (i === index ? { ...a, ...patch } : a)));

  const save = (event: FormEvent) => {
    event.preventDefault();
    run(async () => {
      try {
        const result = await rpc<{ actions: number; tasks_created: number }>('scheduler', 'save_meeting_outcome', {
          p_meeting: meeting.id, p_notes: notes,
          p_actions: (actions || []).filter((a) => a.title.trim()).map((a) => ({ id: a.id || null, title: a.title, due_on: a.due_on || null, contact_id: a.contact_id || null, done: a.done }))
        });
        toast.success('Meeting notes saved', { detail: result.tasks_created ? `${result.tasks_created} ${result.tasks_created === 1 ? 'task' : 'tasks'} added to the contact's record in CRM` : undefined });
        onClose();
      } catch (err: any) { setError(err.message); }
    });
  };

  return (
    <Modal title={`Notes and actions: ${meeting.title}`} onClose={onClose}>
      <form className="stack" onSubmit={save}>
        {error && <p className="error">{error}</p>}
        <details className={styles.aiDraft} open={record || undefined}>
          <summary><strong>Draft with AI</strong> <span className="muted small">record the call, or use a recording or a transcript</span></summary>
          <div className="stack">
            <strong>Record this meeting</strong>
            <MeetingRecorder disabled={!!drafting} onDone={recorded} />
            <label htmlFor="meeting-audio">Upload a recording <span className="muted small">(MP3, M4A, WAV, WebM or MP4, up to 500 MB)</span></label>
            <input id="meeting-audio" type="file" accept="audio/*,video/mp4,video/webm" disabled={!!drafting} onChange={(e) => { const f = e.target.files?.[0]; if (f) transcribe(f); e.target.value = ''; }} />
            <label htmlFor="meeting-transcript">Or paste the transcript</label>
            <textarea id="meeting-transcript" rows={5} value={transcript} onChange={(e) => setTranscript(e.target.value)} placeholder="Paste a transcript from Zoom, Teams, Meet or any notetaker" />
            <div className={styles.actions}>
              <button type="button" className="small primary" disabled={!!drafting || transcript.trim().length < 40} onClick={draft}>Write notes and actions</button>
              {drafting && <span className="muted small" role="status">{drafting}</span>}
            </div>
            <p className="muted small">Pay per use: speech-to-text is charged per minute of audio and the write-up per use, with no monthly fee. Recordings are deleted as soon as they have been turned into text, unless you choose to keep one.</p>
          </div>
        </details>
        {recordings.length > 0 && (
          <div className="stack" style={{ gap: 8 }}>
            <strong>Recordings</strong>
            {recordings.map((r) => (
              <div key={r.id} className="stack" style={{ gap: 4 }}>
                <div className={styles.actions}>
                  <span className="small">{new Date(r.created_at).toLocaleString()}{r.seconds ? ` · ${Math.max(1, Math.round(r.seconds / 60))} min` : ''}{r.by ? ` · ${r.by}` : ''}</span>
                  {!playing[r.id] && <button type="button" className="small" onClick={() => play(r)}>Play</button>}
                  <button type="button" className="ghost small danger" onClick={() => removeRecording(r)}>Delete</button>
                </div>
                {playing[r.id] && (String(r.mime_type).startsWith('audio/')
                  ? <audio controls src={playing[r.id]} style={{ width: '100%' }} />
                  : <video controls src={playing[r.id]} style={{ width: '100%', maxHeight: 360, background: 'var(--text)', borderRadius: 'var(--r-md)' }} />)}
              </div>
            ))}
          </div>
        )}
        <label htmlFor="meeting-notes">Notes</label>
        <textarea id="meeting-notes" rows={5} maxLength={2000} value={notes} onChange={(e) => setNotes(e.target.value)} placeholder="What was discussed and decided" />
        <div>
          <strong>Action items</strong>
          <p className="muted small">Give an action a contact and it becomes a task on their CRM record.</p>
        </div>
        {actions === null ? <p className="muted">Loading…</p> : (
          <ul className={styles.actionList}>
            {actions.map((action, index) => (
              <li key={action.id || `new-${index}`}>
                <input type="checkbox" id={`action-done-${index}`} aria-label="Done" checked={action.done} onChange={(e) => update(index, { done: e.target.checked })} />
                <input id={`action-title-${index}`} aria-label="Action" placeholder="Send the proposal" maxLength={200} value={action.title} onChange={(e) => update(index, { title: e.target.value })} />
                <input id={`action-due-${index}`} type="date" aria-label="Due" value={action.due_on} onChange={(e) => update(index, { due_on: e.target.value })} />
                <select id={`action-contact-${index}`} aria-label="Contact" value={action.contact_id} disabled={!!action.activity_id} onChange={(e) => update(index, { contact_id: e.target.value })}>
                  <option value="">No contact</option>
                  {meeting.contacts.map((c) => <option key={c.id} value={c.id}>{c.name}</option>)}
                </select>
                <button type="button" className="ghost small" aria-label="Remove action" onClick={() => setActions((list) => (list || []).filter((_, i) => i !== index))}>Remove</button>
              </li>
            ))}
          </ul>
        )}
        <div className={styles.actions}>
          <button type="button" className="small" onClick={() => setActions((list) => [...(list || []), blank()])}>Add action</button>
        </div>
        <div className={styles.actions}>
          <button type="submit" className="primary" disabled={busy || actions === null}>Save</button>
          <button type="button" className="ghost" onClick={onClose}>Cancel</button>
        </div>
      </form>
    </Modal>
  );
}
