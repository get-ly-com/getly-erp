import { useEffect, useRef, useState } from 'react';

// Records a meeting in the browser, with no recording service to pay for: the shared tab or screen
// (with its sound, which carries the other people on the call) mixed with this person's microphone.
// Audio only unless the recording is being kept, so files stay small for transcription.

export type Recording = { blob: Blob; type: string; seconds: number; keep: boolean };

const pick = (types: string[]) => types.find((t) => typeof MediaRecorder !== 'undefined' && MediaRecorder.isTypeSupported(t)) || '';
const clock = (s: number) => `${Math.floor(s / 3600) ? `${Math.floor(s / 3600)}:` : ''}${String(Math.floor((s % 3600) / 60)).padStart(2, '0')}:${String(s % 60).padStart(2, '0')}`;

export default function MeetingRecorder({ disabled, onDone }: { disabled?: boolean; onDone: (recording: Recording) => void }) {
  const [phase, setPhase] = useState<'idle' | 'recording' | 'paused'>('idle');
  const [seconds, setSeconds] = useState(0);
  const [keep, setKeep] = useState(false);
  const [error, setError] = useState('');
  const [note, setNote] = useState('');
  const [support, setSupport] = useState({ screen: false, mic: false, recorder: false });
  const live = useRef<{ recorder: MediaRecorder; streams: MediaStream[]; ctx: AudioContext | null; chunks: Blob[]; keep: boolean } | null>(null);
  const elapsed = useRef({ total: 0, since: 0 });

  useEffect(() => {
    const media = typeof navigator !== 'undefined' ? navigator.mediaDevices : undefined;
    setSupport({
      screen: !!media && typeof (media as any).getDisplayMedia === 'function',
      mic: !!media && typeof media.getUserMedia === 'function',
      recorder: typeof MediaRecorder !== 'undefined'
    });
    return () => cleanup();
  }, []);

  useEffect(() => {
    if (phase !== 'recording') return;
    const timer = setInterval(() => setSeconds(Math.floor((elapsed.current.total + Date.now() - elapsed.current.since) / 1000)), 500);
    return () => clearInterval(timer);
  }, [phase]);

  const cleanup = () => {
    const current = live.current;
    if (!current) return;
    current.streams.forEach((s) => s.getTracks().forEach((t) => t.stop()));
    current.ctx?.close().catch(() => null);
  };

  const start = async (withScreen: boolean) => {
    setError(''); setNote('');
    const streams: MediaStream[] = [];
    try {
      let display: MediaStream | null = null;
      if (withScreen) {
        display = await (navigator.mediaDevices as any).getDisplayMedia({ video: true, audio: true });
        streams.push(display!);
      }
      let mic: MediaStream | null = null;
      try {
        mic = await navigator.mediaDevices.getUserMedia({ audio: { echoCancellation: true, noiseSuppression: true } });
        streams.push(mic);
      } catch {
        if (!display) throw new Error('Allow microphone access to record');
        setNote('Your microphone isn’t being recorded, only the shared tab’s sound.');
      }
      if (display && !display.getAudioTracks().length) {
        setNote('No sound is coming from the shared screen. To hear the other people, share the meeting’s tab and tick “Share tab audio”.');
      }

      // Mix every sound into one track
      const Ctx = window.AudioContext || (window as any).webkitAudioContext;
      const ctx: AudioContext = new Ctx();
      const mix = ctx.createMediaStreamDestination();
      [display, mic].forEach((s) => { if (s && s.getAudioTracks().length) ctx.createMediaStreamSource(s).connect(mix); });

      const video = keep && display ? display.getVideoTracks() : [];
      const stream = new MediaStream([...video, ...mix.stream.getAudioTracks()]);
      const type = video.length
        ? pick(['video/webm;codecs=vp9,opus', 'video/webm;codecs=vp8,opus', 'video/webm', 'video/mp4'])
        : pick(['audio/webm;codecs=opus', 'audio/webm', 'audio/mp4', 'audio/ogg']);
      const recorder = new MediaRecorder(stream, { ...(type ? { mimeType: type } : {}), audioBitsPerSecond: 64000, ...(video.length ? { videoBitsPerSecond: 600000 } : {}) });
      const chunks: Blob[] = [];
      recorder.ondataavailable = (e) => { if (e.data.size) chunks.push(e.data); };
      recorder.onstop = () => {
        const finalType = (recorder.mimeType || type || (video.length ? 'video/webm' : 'audio/webm')).split(';')[0];
        const blob = new Blob(chunks, { type: finalType });
        const secs = Math.round((elapsed.current.total + (elapsed.current.since ? Date.now() - elapsed.current.since : 0)) / 1000);
        const wasKept = live.current?.keep || false;
        cleanup();
        live.current = null;
        elapsed.current = { total: 0, since: 0 };
        setPhase('idle'); setSeconds(0);
        if (blob.size < 1000) { setError('Nothing was recorded'); return; }
        onDone({ blob, type: finalType, seconds: secs, keep: wasKept });
      };
      // Stopping the share from the browser's own bar stops the recording
      display?.getVideoTracks()[0]?.addEventListener('ended', () => { if (recorder.state !== 'inactive') recorder.stop(); });
      live.current = { recorder, streams, ctx, chunks, keep: keep && !!display };
      elapsed.current = { total: 0, since: Date.now() };
      recorder.start(1000);
      setPhase('recording');
    } catch (err: any) {
      streams.forEach((s) => s.getTracks().forEach((t) => t.stop()));
      if (err?.name === 'NotAllowedError') setError('Recording was cancelled or not allowed');
      else setError(err?.message || 'Recording couldn’t start in this browser');
    }
  };

  const pause = () => {
    const r = live.current?.recorder;
    if (!r) return;
    if (r.state === 'recording') {
      r.pause();
      elapsed.current.total += Date.now() - elapsed.current.since;
      elapsed.current.since = 0;
      setPhase('paused');
    } else if (r.state === 'paused') {
      r.resume();
      elapsed.current.since = Date.now();
      setPhase('recording');
    }
  };

  const stop = () => {
    const r = live.current?.recorder;
    if (r && r.state !== 'inactive') {
      if (r.state === 'paused') { r.resume(); elapsed.current.since = Date.now(); }
      r.stop();
    }
  };

  if (!support.recorder || (!support.screen && !support.mic)) {
    return <p className="muted small">This browser can&apos;t record. Use a recent Chrome, Edge or Firefox on a computer, or upload a recording instead.</p>;
  }

  return (
    <div className="stack" style={{ gap: 8 }}>
      {error && <p className="error">{error}</p>}
      {phase === 'idle' ? (
        <>
          <div className="row-actions" style={{ justifyContent: 'flex-start' }}>
            {support.screen && <button type="button" className="small primary" disabled={disabled} onClick={() => start(true)}>Record</button>}
            {support.mic && <button type="button" className="small" disabled={disabled} onClick={() => start(false)}>{support.screen ? 'Record my microphone only' : 'Record with my microphone'}</button>}
          </div>
          {support.screen
            ? <p className="muted small">Choose the meeting&apos;s tab and tick “Share tab audio” so everyone on the call is heard, not just you.</p>
            : <p className="muted small">This browser can&apos;t record a tab or screen (phones and some browsers can&apos;t), so only your microphone is recorded.</p>}
          <label className="muted small" style={{ display: 'flex', gap: 6, alignItems: 'center' }}>
            <input type="checkbox" checked={keep} disabled={disabled} onChange={(e) => setKeep(e.target.checked)} />
            Keep the recording (with the screen) on this meeting
          </label>
          <p className="muted small">{keep
            ? 'The recording is stored privately for people in your company to play back, until someone deletes it.'
            : 'By default the recording is deleted as soon as it has been turned into text.'} Tell everyone on the call before you record.</p>
        </>
      ) : (
        <div className="row-actions" style={{ justifyContent: 'flex-start', alignItems: 'center' }}>
          <span role="timer" aria-live="off" style={{ fontVariantNumeric: 'tabular-nums', fontWeight: 600 }}>
            <span aria-hidden="true" style={{ color: phase === 'recording' ? 'var(--danger)' : 'inherit' }}>●</span> {clock(seconds)}{phase === 'paused' ? ' (paused)' : ''}
          </span>
          <button type="button" className="small" onClick={pause}>{phase === 'paused' ? 'Resume' : 'Pause'}</button>
          <button type="button" className="small primary" onClick={stop}>Stop and transcribe</button>
        </div>
      )}
      {note && <p className="muted small" role="status">{note}</p>}
    </div>
  );
}
