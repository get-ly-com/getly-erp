import { DragEvent, useRef, useState } from 'react';
import { toast } from '@/components/Toast';
import { shrinkImage } from '@/lib/shrinkImage';
import { getSupabase } from '@/lib/supabase';
import s from '@/styles/shop.module.css';

// Photos for the shop: drop files or click to upload (shop-media bucket, migration 1506), drag to reorder,
// the first one is the main photo. A pasted https:// link works too.
const TYPES = ['image/jpeg', 'image/png', 'image/webp', 'image/gif', 'image/avif'];
const MAX_MB = 8;

export default function MediaPicker({ tenantId, value, onChange, max = 9, folder = 'products', shrink, alts, onAlt }: {
  tenantId: string;
  value: string[];
  onChange: (urls: string[]) => void;
  max?: number;
  folder?: string;
  // Make big photos smaller before they are sent
  shrink?: boolean;
  // Alt text per photo link (migration 1513). When onAlt is given, each photo gets an "Alt text" box.
  alts?: Record<string, string>;
  onAlt?: (url: string, text: string) => void;
}) {
  const input = useRef<HTMLInputElement>(null);
  // The photos as they are now: some may be removed or added while an upload is still going
  const latest = useRef(value);
  latest.current = value;
  const [over, setOver] = useState(false);
  const [busy, setBusy] = useState(0);
  const [drag, setDrag] = useState<number | null>(null);
  const [link, setLink] = useState('');

  const upload = async (files: FileList | File[]) => {
    const list = Array.from(files).slice(0, Math.max(0, max - value.length));
    if (!list.length) { toast.error(`Up to ${max} ${max === 1 ? 'photo' : 'photos'}`); return; }
    const added: string[] = [];
    setBusy(list.length);
    for (const picked of list) {
      if (!TYPES.includes(picked.type)) { toast.error('Use a JPG, PNG, WebP, GIF or AVIF image', { detail: picked.name }); continue; }
      const file = shrink ? await shrinkImage(picked) : picked;
      if (file.size > MAX_MB * 1024 * 1024) { toast.error(`Keep photos under ${MAX_MB} MB`, { detail: file.name }); continue; }
      const ext = (file.name.split('.').pop() || 'jpg').toLowerCase().replace(/[^a-z0-9]/g, '').slice(0, 5) || 'jpg';
      const path = `${tenantId}/${folder}/${Date.now().toString(36)}-${Math.random().toString(36).slice(2, 8)}.${ext}`;
      const store = getSupabase().storage.from('shop-media');
      const { error } = await store.upload(path, file, { cacheControl: '31536000', upsert: false, contentType: file.type });
      if (error) { toast.error('Upload failed', { detail: error.message }); continue; }
      added.push(store.getPublicUrl(path).data.publicUrl);
    }
    setBusy(0);
    if (added.length) onChange(max === 1 ? added.slice(0, 1) : [...latest.current, ...added].slice(0, max));
  };

  const drop = (e: DragEvent) => {
    e.preventDefault();
    setOver(false);
    if (e.dataTransfer.files?.length) upload(e.dataTransfer.files);
  };
  const move = (from: number, to: number) => {
    if (from === to) return;
    const next = [...value];
    const [x] = next.splice(from, 1);
    next.splice(to, 0, x);
    onChange(next);
  };
  const addLink = () => {
    const u = link.trim();
    if (!/^https:\/\/\S+$/.test(u)) { toast.error('Paste a link that starts with https://'); return; }
    onChange(max === 1 ? [u] : [...value, u].slice(0, max));
    setLink('');
  };

  return (
    <div className={s.media}>
      {value.length > 0 && (
        <ul className={s.mediaGrid} aria-label="Photos">
          {value.map((u, i) => (
            <li key={`${u}-${i}`} draggable={value.length > 1} onDragStart={() => setDrag(i)} onDragOver={(e) => e.preventDefault()}
              onDrop={(e) => { e.preventDefault(); e.stopPropagation(); if (drag !== null) move(drag, i); setDrag(null); }}
              className={`${i === 0 && max > 1 ? s.mediaMain : ''} ${drag === i ? s.secDragging : ''}`}>
              <img src={u} alt={alts?.[u] || (i === 0 ? 'Main photo' : `Photo ${i + 1}`)} loading="lazy" referrerPolicy="no-referrer" />
              {i === 0 && max > 1 && <span className={s.mediaBadge}>Main</span>}
              <span className={s.mediaTools}>
                {i > 0 && max > 1 && <button type="button" className="small" onClick={() => move(i, 0)} aria-label={`Make photo ${i + 1} the main photo`}>Main</button>}
                <button type="button" className="small" onClick={() => onChange(value.filter((_, n) => n !== i))} aria-label={`Remove photo ${i + 1}`}>✕</button>
              </span>
            </li>
          ))}
        </ul>
      )}
      {onAlt && value.length > 0 && (<>
        <ol className={s.altList} aria-label="Alt text for each photo">
          {value.map((u, i) => {
            const id = `alt-${i}`;
            return (
              <li key={`alt-${u}-${i}`}>
                <img src={u} alt="" loading="lazy" referrerPolicy="no-referrer" />
                <label htmlFor={id}>
                  Alt text{i === 0 && max > 1 ? ' (main photo)' : ` (photo ${i + 1})`}
                  <input id={id} maxLength={250} value={alts?.[u] || ''} onChange={(e) => onAlt(u, e.target.value)}
                    aria-describedby="alt-hint" placeholder="What the photo shows, e.g. Blue linen shirt, folded, front view" />
                </label>
              </li>
            );
          })}
        </ol>
        <p id="alt-hint" className="muted small" style={{ margin: 0 }}>Screen readers read this out to shoppers who can’t see the photo. Describe what is in it in a few words.</p>
      </>)}
      {value.length < max && (
        <div className={`${s.drop} ${over ? s.dropOver : ''}`} onDragOver={(e) => { e.preventDefault(); setOver(true); }} onDragLeave={() => setOver(false)} onDrop={drop}
          onClick={() => input.current?.click()} role="button" tabIndex={0} onKeyDown={(e) => { if (e.key === 'Enter' || e.key === ' ') { e.preventDefault(); input.current?.click(); } }}
          aria-label={max === 1 ? 'Upload a photo' : 'Upload photos'}>
          <strong>{busy ? `Uploading ${busy}…` : max === 1 ? 'Drop a photo here, or click to choose' : 'Drop photos here, or click to choose'}</strong>
          <small>JPG, PNG, WebP up to {MAX_MB} MB{max > 1 ? ` · up to ${max} · drag to reorder, the first is the main photo` : ''}</small>
          <input ref={input} type="file" accept={TYPES.join(',')} multiple={max > 1} hidden onChange={(e) => { if (e.target.files) upload(e.target.files); e.target.value = ''; }} />
        </div>
      )}
      {value.length < max && (
        <div className={s.codeRow}>
          <input type="url" value={link} onChange={(e) => setLink(e.target.value)} placeholder="Or paste a photo link (https://…)" aria-label="Photo link" onKeyDown={(e) => { if (e.key === 'Enter') { e.preventDefault(); addLink(); } }} />
          <button type="button" className="small always" onClick={addLink} disabled={!link.trim()}>Add link</button>
        </div>
      )}
    </div>
  );
}
