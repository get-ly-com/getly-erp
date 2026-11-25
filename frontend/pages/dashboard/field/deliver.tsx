import { FormEvent, PointerEvent, useEffect, useRef, useState } from 'react';
import AppShell from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import Icon from '@/components/Icon';
import FieldNav from '@/components/FieldNav';
import { signedUrls, uploadJobFile } from '@/components/FieldParts';
import { useRpc } from '@/components/RetailKit';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import s from '@/styles/field.module.css';

export default function Deliver() {
  return <AppShell><DeliverApp /></AppShell>;
}

const when = (v: string) => new Date(v).toLocaleString(undefined, { dateStyle: 'medium', timeStyle: 'short' });

// Built for a driver's phone: pick the drop, take a photo, get a signature, done. Time and place are added for you.
function DeliverApp() {
  const { data, error, reload } = useRpc<any>('field', 'delivery_runs');
  const [job, setJob] = useState<any>(null);

  const pending = (data?.jobs || []).filter((j: any) => !j.pod);
  if (error) return <div className="stack"><FieldNav /><ErrorNotice title="Couldn’t load today’s drops" message={error} onRetry={reload} /></div>;
  return (
    <div className="stack">
      <FieldNav />
      <div className="page-head"><div><h1>Proof of delivery</h1><p className="muted">Photo, signature, time and location for every drop.</p></div></div>
      {data && !job && (
        <p className={`${s.num}`} role="status" aria-live="polite" style={{ margin: 0, fontWeight: 600 }}>
          {pending.length ? `${pending.length} ${pending.length === 1 ? 'drop' : 'drops'} still need proof` : 'Every drop has its proof'}
        </p>
      )}
      {!data ? <SkeletonTable rows={4} columns={2} /> : job ? (
        <Capture job={job} onCancel={() => setJob(null)} onDone={() => { setJob(null); reload(); }} />
      ) : (
        <>
          {!data.is_driver && !data.is_manager && <div className={s.callout}><Icon name="info" size={16} /><span>You aren&apos;t set up as a driver yet. Ask an admin to add you under Field service, Settings.</span></div>}
          {pending.length === 0 ? (
            <div className="card"><EmptyState tone="done" icon="field" title="No drops waiting" line={data.is_driver ? 'Every delivery assigned to you today has its proof.' : 'Jobs assigned to drivers for today show here.'}
              action={{ label: 'Check again', onClick: reload }} secondary={{ label: 'See the board', href: '/dashboard/field/dispatch' }} /></div>
          ) : (
            <div className="stack">
              {pending.map((j: any) => (
                <button key={j.id} type="button" className="card" style={{ textAlign: 'left', display: 'block', width: '100%', padding: 16, minHeight: 44 }} onClick={() => setJob(j)}
                  aria-label={`Record proof for job ${j.number}, ${j.customer_name}`}>
                  <b>#{j.number} {j.customer_name}</b>
                  <span className="muted small" style={{ display: 'block' }}>{j.title}{j.site_address ? ` · ${j.site_address}` : ''}</span>
                  {j.scheduled_start && <span className="muted small">{when(j.scheduled_start)}</span>}
                </button>
              ))}
            </div>
          )}
          {data.recent.length > 0 && <Recent rows={data.recent} />}
        </>
      )}
    </div>
  );
}

function Recent({ rows }: { rows: any[] }) {
  const [urls, setUrls] = useState<Record<string, string>>({});
  useEffect(() => {
    signedUrls(rows.flatMap((r) => [r.photo_path, r.signature_path].filter(Boolean))).then(setUrls).catch(() => setUrls({}));
  }, [rows]);
  return (
    <section className="card">
      <h2 style={{ marginTop: 0 }}>Delivered</h2>
      <div className="table-wrap"><table>
        <thead><tr><th>Job</th><th>When</th><th className={s.hidePhone}>Received by</th><th className={s.hidePhone}>Where</th><th>Photo</th><th className={s.hidePhone}>Signature</th></tr></thead>
        <tbody>{rows.map((r) => (
          <tr key={r.job_id}>
            <td>#{r.number} {r.customer_name}</td><td className={s.num}>{when(r.delivered_at)}</td><td className={s.hidePhone}>{r.received_by || <span className="muted">Signed</span>}</td>
            <td className={s.hidePhone}>{r.lat != null ? <a href={`https://www.google.com/maps?q=${r.lat},${r.lng}`} target="_blank" rel="noreferrer">Map</a> : <span className="muted">No location</span>}</td>
            <td>{urls[r.photo_path] ? <a href={urls[r.photo_path]} target="_blank" rel="noreferrer"><img src={urls[r.photo_path]} alt={`Delivery ${r.number}`} style={{ width: 56, height: 56, objectFit: 'cover', borderRadius: 6 }} /></a> : null}</td>
            <td className={s.hidePhone}>{r.signature_path && urls[r.signature_path] ? <img src={urls[r.signature_path]} alt="Signature" style={{ height: 40, background: '#fff', borderRadius: 4 }} /> : null}</td>
          </tr>
        ))}</tbody>
      </table></div>
    </section>
  );
}

function Capture({ job, onCancel, onDone }: { job: any; onCancel: () => void; onDone: () => void }) {
  const [photo, setPhoto] = useState<File | null>(null);
  const [preview, setPreview] = useState('');
  const [name, setName] = useState('');
  const [note, setNote] = useState('');
  const [inked, setInked] = useState(false);
  const [place, setPlace] = useState<{ lat: number; lng: number; accuracy: number } | null>(null);
  const [placeNote, setPlaceNote] = useState('Finding your location…');
  const canvas = useRef<HTMLCanvasElement>(null);
  const drawing = useRef(false);
  const { busy, run } = useSubmit();

  useEffect(() => {
    if (!navigator.geolocation) { setPlaceNote('This phone can’t share its location. The delivery still saves.'); return; }
    navigator.geolocation.getCurrentPosition(
      (p) => { setPlace({ lat: p.coords.latitude, lng: p.coords.longitude, accuracy: p.coords.accuracy }); setPlaceNote(''); },
      () => setPlaceNote('Location is off. Turn it on for a stronger proof; the delivery still saves without it.'),
      { enableHighAccuracy: true, timeout: 15000, maximumAge: 60000 }
    );
  }, []);

  useEffect(() => {
    if (!photo) { setPreview(''); return; }
    const url = URL.createObjectURL(photo);
    setPreview(url);
    return () => URL.revokeObjectURL(url);
  }, [photo]);

  useEffect(() => {
    const pad = canvas.current;
    if (!pad) return;
    const ratio = window.devicePixelRatio || 1;
    pad.width = pad.offsetWidth * ratio;
    pad.height = pad.offsetHeight * ratio;
    const ctx = pad.getContext('2d');
    if (!ctx) return;
    ctx.scale(ratio, ratio);
    ctx.lineWidth = 2.2;
    ctx.lineCap = 'round';
    ctx.lineJoin = 'round';
    ctx.strokeStyle = '#111';
  }, []);

  const point = (e: PointerEvent<HTMLCanvasElement>) => {
    const box = e.currentTarget.getBoundingClientRect();
    return [e.clientX - box.left, e.clientY - box.top];
  };
  const down = (e: PointerEvent<HTMLCanvasElement>) => {
    const ctx = e.currentTarget.getContext('2d');
    if (!ctx) return;
    e.currentTarget.setPointerCapture(e.pointerId);
    drawing.current = true;
    const [x, y] = point(e);
    ctx.beginPath(); ctx.moveTo(x, y); ctx.lineTo(x + 0.1, y + 0.1); ctx.stroke();
    setInked(true);
  };
  const move = (e: PointerEvent<HTMLCanvasElement>) => {
    if (!drawing.current) return;
    const ctx = e.currentTarget.getContext('2d');
    if (!ctx) return;
    const [x, y] = point(e);
    ctx.lineTo(x, y); ctx.stroke();
  };
  const clear = () => {
    const pad = canvas.current;
    pad?.getContext('2d')?.clearRect(0, 0, pad.width, pad.height);
    setInked(false);
  };

  const signatureBlob = async () => {
    const pad = canvas.current;
    if (!pad || !inked) return null;
    const flat = document.createElement('canvas');
    flat.width = pad.width; flat.height = pad.height;
    const ctx = flat.getContext('2d');
    if (ctx) { ctx.fillStyle = '#fff'; ctx.fillRect(0, 0, flat.width, flat.height); ctx.drawImage(pad, 0, 0); }
    return new Promise<Blob | null>((resolve) => flat.toBlob(resolve, 'image/png'));
  };

  const save = (e: FormEvent) => {
    e.preventDefault();
    if (!photo) return toast.error('Take a photo of the parcel at the door first');
    if (!inked && !name.trim()) return toast.error('Get a signature, or write who took the parcel');
    run(async () => {
      try {
        const ext = (photo.name.split('.').pop() || 'jpg').toLowerCase().replace(/[^a-z0-9]/g, '') || 'jpg';
        const photoPath = await uploadJobFile(job.id, photo, ext, 'pod');
        const sig = await signatureBlob();
        const sigPath = sig ? await uploadJobFile(job.id, sig, 'png', 'pod-signature') : null;
        const r = await rpc('field', 'record_delivery', { p_job: job.id, p_photo: photoPath, p_signature: sigPath, p_received_by: name, p_note: note,
          p_lat: place?.lat ?? null, p_lng: place?.lng ?? null, p_accuracy: place ? Math.round(place.accuracy) : null });
        toast.success(`Delivered #${job.number}`, { detail: when(r.delivered_at) });
        onDone();
      } catch (err: any) {
        toast.error('The delivery didn’t save', { detail: err.message });
      }
    });
  };

  return (
    <form className="stack" onSubmit={save}>
      <section className="card">
        <h2 style={{ marginTop: 0 }}>#{job.number} {job.customer_name}</h2>
        <p className="muted small">{job.site_address}{job.customer_phone && <> · <a href={`tel:${job.customer_phone}`}>{job.customer_phone}</a></>}</p>
      </section>
      <section className="card">
        <h3 style={{ marginTop: 0 }}>1. Photo</h3>
        <label className={s.upload} style={{ position: 'relative' }}>
          <input type="file" accept="image/*" capture="environment" onChange={(e) => setPhoto(e.target.files?.[0] || null)} aria-label="Take a photo" />
          <span>{photo ? 'Retake photo' : 'Take a photo'}</span>
        </label>
        {preview && <img src={preview} alt="Parcel at the door" style={{ maxWidth: '100%', maxHeight: 260, borderRadius: 8, marginTop: 8 }} />}
      </section>
      <section className="card">
        <h3 style={{ marginTop: 0 }}>2. Signature</h3>
        <canvas ref={canvas} className={s.signPad} aria-label="Signature pad. Sign with a finger, or type who took the parcel below." role="img"
          onPointerDown={down} onPointerMove={move} onPointerUp={() => { drawing.current = false; }} onPointerLeave={() => { drawing.current = false; }} />
        <div className="form-actions"><button type="button" className="small" onClick={clear} disabled={!inked} style={{ minHeight: 44 }}>Clear signature</button></div>
        <label>Received by<input placeholder="Name of the person who took it" value={name} onChange={(e) => setName(e.target.value)} /></label>
        <label>Note<input placeholder="Left with security, etc." value={note} onChange={(e) => setNote(e.target.value)} /></label>
      </section>
      <p className="small muted" role="status" aria-live="polite">{place ? `Location found, accurate to about ${Math.round(place.accuracy)} m. The time is added when you save.` : placeNote}</p>
      <div className="form-actions">
        <button className="primary" disabled={busy} aria-busy={busy} style={{ minHeight: 48, flex: 1 }}>{busy ? 'Saving…' : 'Delivered'}</button>
        <button type="button" onClick={onCancel} disabled={busy}>Back</button>
      </div>
    </form>
  );
}
