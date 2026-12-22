import { useCallback, useEffect, useRef, useState } from 'react';
import ErrorNotice from '@/components/ErrorNotice';
import MediaPicker from '@/components/MediaPicker';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';
import styles from '@/styles/inventory.module.css';

const MAX_PHOTOS = 9;

// The main photo of each item. The list still opens when they can't be read.
export function useItemPhotos() {
  const [photos, setPhotos] = useState<Record<string, string>>({});
  const reload = useCallback(() => rpc<Record<string, string>>('inventory', 'item_photos').then((found) => setPhotos(found || {})).catch(() => undefined), []);
  useEffect(() => { reload(); }, [reload]);
  return { photos, reload };
}

// A photo whose link has stopped working shows the empty square, not a broken picture
export function ItemThumb({ url }: { url?: string }) {
  const [broken, setBroken] = useState('');
  return (
    <span className={styles.thumb} aria-hidden="true">
      {url && broken !== url && <img src={url} alt="" loading="lazy" decoding="async" referrerPolicy="no-referrer" onError={() => setBroken(url)} />}
    </span>
  );
}

export default function ItemPhotos({ item, tenantId, canEdit, onChanged }: {
  item: { id: string; name: string }; tenantId: string; canEdit: boolean; onChanged: () => void;
}) {
  const [photos, setPhotos] = useState<string[] | null>(null);
  const [error, setError] = useState('');
  const [editing, setEditing] = useState(false);
  // Saves go one after another, so a quick second change can't be overtaken by the first
  const queue = useRef<Promise<unknown>>(Promise.resolve());

  const load = useCallback(() => {
    setError('');
    return rpc<string[]>('inventory', 'item_photo_list', { p_item: item.id }).then(setPhotos).catch((err: any) => setError(err.message));
  }, [item.id]);
  useEffect(() => { load(); }, [load]);

  const save = (next: string[]) => {
    setPhotos(next);
    queue.current = queue.current.then(async () => {
      try {
        await rpc('inventory', 'set_item_photos', { p_item: item.id, p_photos: next });
        onChanged();
      } catch (err: any) {
        toast.error('Photos not saved', { detail: err.message });
        await load();
      }
    });
  };

  if (error) return <ErrorNotice title="Could not load the photos" message={error} onRetry={load} />;
  if (!photos || (!photos.length && !canEdit)) return null;
  return (
    <section className={styles.photos} aria-label="Photos">
      {!editing && photos.length > 0 && (
        <ul className={styles.photoStrip}>
          {photos.map((url, n) => (
            <li key={url}>
              <a href={url} target="_blank" rel="noopener noreferrer"><img src={url} alt={`${item.name}, photo ${n + 1}`} loading="lazy" referrerPolicy="no-referrer" /></a>
            </li>
          ))}
        </ul>
      )}
      {editing && (
        <>
          <MediaPicker tenantId={tenantId} value={photos} max={MAX_PHOTOS} shrink onChange={save} />
          <p className="muted small" style={{ margin: 0 }}>Your shop uses these photos too. Anyone who has a photo&apos;s link can open it.</p>
        </>
      )}
      {canEdit && <div><button type="button" className="small always" onClick={() => setEditing(!editing)}>{editing ? 'Done' : photos.length ? 'Edit photos' : 'Add photos'}</button></div>}
    </section>
  );
}
