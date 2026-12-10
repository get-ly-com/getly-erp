import { FormEvent, useCallback, useEffect, useState } from 'react';
import AppShell from '@/components/AppShell';
import { confirmDialog } from '@/components/ConfirmDialog';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import ShopNav from '@/components/ShopNav';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { count } from '@/lib/format';

// Shape of one testimonial on the shop home page
type Testimonial = { text: string; author: string; role?: string; photo_url?: string; stars?: number };
type Row = Testimonial & { id: string; sort: number };

const STARS = [1, 2, 3, 4, 5];

/**
 * Shop Testimonials Admin Page
 * Allows shop owners to manage customer testimonials with photos, ratings, and content.
 */
export default function TestimonialsAdmin() {
  return <AppShell><TestimonialsApp /></AppShell>;
}

// Opens the browser's file picker for one image and hands back the chosen file
function pickImage(onPick: (file: File) => void) {
  const input = document.createElement('input');
  input.type = 'file';
  input.accept = 'image/*';
  input.onchange = (e) => {
    const file = (e.target as HTMLInputElement).files?.[0];
    if (file) onPick(file);
  };
  input.click();
}

function TestimonialsApp() {
  const [testimonials, setTestimonials] = useState<Row[]>([]);
  const [loading, setLoading] = useState(true);
  const [error, setError] = useState('');
  const [newTestimonial, setNewTestimonial] = useState<Partial<Testimonial>>({});
  const [photoFile, setPhotoFile] = useState<File | null>(null);
  const [uploadingPhotoId, setUploadingPhotoId] = useState<string | null>(null);

  const loadTestimonials = useCallback(async () => {
    try {
      setLoading(true);
      // TODO: Implement actual API call to fetch testimonials
      // const response = await fetch('/api/shop/testimonials');
      // const data = await response.json();
      // setTestimonials(data);
      setTestimonials([]);
      setError('');
    } catch (err: any) {
      setError(err?.message || 'Testimonials could not be loaded.');
    } finally {
      setLoading(false);
    }
  }, []);

  useEffect(() => { loadTestimonials(); }, [loadTestimonials]);

  const handleAddTestimonial = async (e: FormEvent) => {
    e.preventDefault();
    if (!newTestimonial.text?.trim() || !newTestimonial.author?.trim()) {
      toast.error('Add the quote and the customer’s name');
      return;
    }
    try {
      // TODO: Implement actual API call to add testimonial
      // const response = await fetch('/api/shop/testimonials', {
      //   method: 'POST',
      //   headers: { 'Content-Type': 'application/json' },
      //   body: JSON.stringify(newTestimonial)
      // });
      // const data = await response.json();
      const photo_url = photoFile ? URL.createObjectURL(photoFile) : newTestimonial.photo_url;
      setTestimonials([...testimonials, { id: `t${Date.now()}`, sort: testimonials.length, ...(newTestimonial as Testimonial), photo_url }]);
      setNewTestimonial({});
      setPhotoFile(null);
      toast.success('Testimonial added', { detail: `From ${newTestimonial.author}` });
    } catch (err: any) {
      toast.error('Could not add the testimonial', { detail: err?.message });
    }
  };

  const handleDeleteTestimonial = async (row: Row) => {
    if (!(await confirmDialog(`Delete the testimonial from ${row.author}? This can’t be undone.`))) return;
    try {
      // TODO: Implement actual API call to delete testimonial
      // await fetch(`/api/shop/testimonials/${id}`, { method: 'DELETE' });
      setTestimonials(testimonials.filter((t) => t.id !== row.id));
      toast.success('Testimonial deleted');
    } catch (err: any) {
      toast.error('Could not delete the testimonial', { detail: err?.message });
    }
  };

  const handleUpdateTestimonial = (id: string, updates: Partial<Testimonial>) => {
    // TODO: Implement actual API call to update testimonial
    // await fetch(`/api/shop/testimonials/${id}`, { method: 'PATCH', body: JSON.stringify(updates) });
    setTestimonials((list) => list.map((t) => (t.id === id ? { ...t, ...updates } : t)));
  };

  const handlePhotoUpload = async (id: string, file: File) => {
    try {
      setUploadingPhotoId(id);
      const formData = new FormData();
      formData.append('file', file);
      // TODO: Implement actual API call to upload photo
      // const response = await fetch(`/api/shop/testimonials/${id}/photo`, { method: 'POST', body: formData });
      // const { photo_url } = await response.json();
      // For now, create a local object URL
      handleUpdateTestimonial(id, { photo_url: URL.createObjectURL(file) });
      toast.success('Photo added');
    } catch (err: any) {
      toast.error('Could not add the photo', { detail: err?.message });
    } finally {
      setUploadingPhotoId(null);
    }
  };

  const handleReorderTestimonials = (fromIdx: number, toIdx: number) => {
    if (toIdx < 0 || toIdx >= testimonials.length) return;
    const newList = [...testimonials];
    const [moved] = newList.splice(fromIdx, 1);
    newList.splice(toIdx, 0, moved);
    setTestimonials(newList.map((t, idx) => ({ ...t, sort: idx })));
    // TODO: Save new order to API
  };

  const stars = newTestimonial.stars || 0;

  return (
    <div className="stack">
      <ShopNav />
      <div className="page-head">
        <div>
          <h1>Testimonials</h1>
          <p className="muted">Add the quotes, ratings and photos your shop home page shows. Use the arrows to set the order they appear in.</p>
        </div>
      </div>

      <ErrorNotice title="Testimonials didn’t load" message={error} onRetry={loadTestimonials} />

      <section className="card">
        <h2>Add a testimonial</h2>
        <form onSubmit={handleAddTestimonial} className="form-grid">
          <label style={{ gridColumn: '1 / -1' }}>Customer quote
            <textarea required rows={4} value={newTestimonial.text || ''} onChange={(e) => setNewTestimonial({ ...newTestimonial, text: e.target.value })} placeholder="What did the customer say?" />
          </label>
          <label>Customer name
            <input required value={newTestimonial.author || ''} onChange={(e) => setNewTestimonial({ ...newTestimonial, author: e.target.value })} placeholder="e.g. Sara Ahmed" />
          </label>
          <label>Job title or role
            <input value={newTestimonial.role || ''} onChange={(e) => setNewTestimonial({ ...newTestimonial, role: e.target.value })} placeholder="Optional, e.g. Café owner" />
          </label>
          <fieldset className="field" style={{ border: 0, padding: 0, margin: 0 }}>
            <legend>Star rating</legend>
            <div role="group" aria-label="Star rating" className="row-actions" style={{ justifyContent: 'flex-start' }}>
              {STARS.map((star) => (
                <button
                  key={star}
                  type="button"
                  aria-label={`${star} star${star === 1 ? '' : 's'}`}
                  aria-pressed={stars === star}
                  onClick={() => setNewTestimonial({ ...newTestimonial, stars: star })}
                  style={{ color: stars >= star ? 'var(--warn)' : 'var(--muted)' }}
                >
                  {stars >= star ? '★' : '☆'}
                </button>
              ))}
            </div>
          </fieldset>
          <label>Photo (optional)
            <input type="file" accept="image/*" onChange={(e) => setPhotoFile(e.target.files?.[0] || null)} />
            {photoFile && <span className="muted small">{photoFile.name}</span>}
          </label>
          <div className="form-actions"><button type="submit" className="primary">Add testimonial</button></div>
        </form>
      </section>

      <section className="card stack">
        <h2>On your shop <span className="muted small">{count(testimonials.length)} {testimonials.length === 1 ? 'testimonial' : 'testimonials'}</span></h2>
        {loading ? (
          <div role="status" aria-label="Loading testimonials"><SkeletonTable rows={3} columns={2} /></div>
        ) : testimonials.length === 0 ? (
          <EmptyState icon="inbox" title="No testimonials yet" line="Add your first customer quote above. It shows on your shop home page." />
        ) : (
          <ul className="stack" aria-live="polite" style={{ listStyle: 'none', padding: 0, margin: 0 }}>
            {testimonials.map((t, idx) => (
              <li key={t.id} className="card stack">
                <div className="page-head">
                  <div className="row-actions" style={{ justifyContent: 'flex-start', alignItems: 'center' }}>
                    {t.photo_url && <img src={t.photo_url} alt={t.author} width={48} height={48} style={{ borderRadius: '50%', objectFit: 'cover' }} />}
                    <div>
                      <strong>{t.author}</strong>
                      {t.role && <div className="muted small">{t.role}</div>}
                    </div>
                  </div>
                  {t.stars ? <span aria-label={`${t.stars} out of 5 stars`} style={{ color: 'var(--warn)' }}>{'★'.repeat(t.stars)}{'☆'.repeat(5 - t.stars)}</span> : null}
                </div>
                <blockquote className="muted" style={{ margin: 0, fontStyle: 'italic' }}>{t.text}</blockquote>
                <div className="row-actions">
                  <button type="button" aria-label={`Move ${t.author} up`} disabled={idx === 0} onClick={() => handleReorderTestimonials(idx, idx - 1)}>↑</button>
                  <button type="button" aria-label={`Move ${t.author} down`} disabled={idx === testimonials.length - 1} onClick={() => handleReorderTestimonials(idx, idx + 1)}>↓</button>
                  {!t.photo_url && (
                    <button type="button" disabled={uploadingPhotoId === t.id} onClick={() => pickImage((file) => handlePhotoUpload(t.id, file))}>
                      {uploadingPhotoId === t.id ? 'Adding photo…' : 'Add photo'}
                    </button>
                  )}
                  <button type="button" className="danger" onClick={() => handleDeleteTestimonial(t)}>Delete</button>
                </div>
              </li>
            ))}
          </ul>
        )}
      </section>
    </div>
  );
}
