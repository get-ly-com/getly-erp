import React, { useState, useEffect } from 'react';
import { confirmDialog } from '@/components/ConfirmDialog';
// Shape of one testimonial on the shop home page
type Testimonial = { text: string; author: string; role?: string; photo_url?: string; stars?: number };

/**
 * Shop Testimonials Admin Page
 * Allows shop owners to manage customer testimonials with photos, ratings, and content.
 */
export default function TestimonialsAdmin() {
  const [testimonials, setTestimonials] = useState<(Testimonial & { id: string; sort: number })[]>([]);
  const [loading, setLoading] = useState(true);
  const [editing, setEditing] = useState<string | null>(null);
  const [newTestimonial, setNewTestimonial] = useState<Partial<Testimonial>>({});
  const [photoFile, setPhotoFile] = useState<File | null>(null);
  const [uploadingPhotoId, setUploadingPhotoId] = useState<string | null>(null);

  useEffect(() => {
    loadTestimonials();
  }, []);

  const loadTestimonials = async () => {
    try {
      setLoading(true);
      // TODO: Implement actual API call to fetch testimonials
      // const response = await fetch('/api/shop/testimonials');
      // const data = await response.json();
      // setTestimonials(data);
      setTestimonials([]);
    } catch (error) {
      console.error('Failed to load testimonials:', error);
    } finally {
      setLoading(false);
    }
  };

  const handleAddTestimonial = async () => {
    if (!newTestimonial.text || !newTestimonial.author) {
      alert('Please fill in text and author fields');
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

      setTestimonials([...testimonials, {
        id: `t${Date.now()}`,
        sort: testimonials.length,
        ...newTestimonial as Testimonial
      }]);

      setNewTestimonial({});
      setPhotoFile(null);
    } catch (error) {
      console.error('Failed to add testimonial:', error);
      alert('Failed to add testimonial');
    }
  };

  const handleDeleteTestimonial = async (id: string) => {
    if (!(await confirmDialog('Delete this testimonial?'))) return;

    try {
      // TODO: Implement actual API call to delete testimonial
      // await fetch(`/api/shop/testimonials/${id}`, { method: 'DELETE' });

      setTestimonials(testimonials.filter(t => t.id !== id));
    } catch (error) {
      console.error('Failed to delete testimonial:', error);
      alert('Failed to delete testimonial');
    }
  };

  const handleUpdateTestimonial = async (id: string, updates: Partial<Testimonial>) => {
    try {
      // TODO: Implement actual API call to update testimonial
      // await fetch(`/api/shop/testimonials/${id}`, {
      //   method: 'PATCH',
      //   headers: { 'Content-Type': 'application/json' },
      //   body: JSON.stringify(updates)
      // });

      setTestimonials(testimonials.map(t =>
        t.id === id ? { ...t, ...updates } : t
      ));

      setEditing(null);
    } catch (error) {
      console.error('Failed to update testimonial:', error);
      alert('Failed to update testimonial');
    }
  };

  const handlePhotoUpload = async (id: string) => {
    if (!photoFile) return;

    try {
      setUploadingPhotoId(id);

      const formData = new FormData();
      formData.append('file', photoFile);

      // TODO: Implement actual API call to upload photo
      // const response = await fetch(`/api/shop/testimonials/${id}/photo`, {
      //   method: 'POST',
      //   body: formData
      // });
      // const { photo_url } = await response.json();

      // For now, create a local object URL
      const photo_url = URL.createObjectURL(photoFile);

      await handleUpdateTestimonial(id, { photo_url });
      setPhotoFile(null);
    } catch (error) {
      console.error('Failed to upload photo:', error);
      alert('Failed to upload photo');
    } finally {
      setUploadingPhotoId(null);
    }
  };

  const handleReorderTestimonials = (fromIdx: number, toIdx: number) => {
    const newList = [...testimonials];
    const [moved] = newList.splice(fromIdx, 1);
    newList.splice(toIdx, 0, moved);

    // Update sort order
    const updated = newList.map((t, idx) => ({ ...t, sort: idx }));
    setTestimonials(updated);

    // TODO: Save new order to API
  };

  if (loading) return <div>Loading...</div>;

  return (
    <div style={styles.container}>
      <h1>Manage Testimonials</h1>
      <p>Add and manage customer testimonials to display on your shop</p>

      {/* Add new testimonial form */}
      <section style={styles.section}>
        <h2>Add New Testimonial</h2>
        <form
          onSubmit={(e) => {
            e.preventDefault();
            handleAddTestimonial();
          }}
          style={styles.form}
        >
          <div>
            <label>Customer Quote *</label>
            <textarea
              value={newTestimonial.text || ''}
              onChange={(e) => setNewTestimonial({ ...newTestimonial, text: e.target.value })}
              placeholder="What did the customer say?"
              style={styles.textarea}
              required
            />
          </div>

          <div>
            <label>Author Name *</label>
            <input
              type="text"
              value={newTestimonial.author || ''}
              onChange={(e) => setNewTestimonial({ ...newTestimonial, author: e.target.value })}
              placeholder="Customer name"
              required
            />
          </div>

          <div>
            <label>Job Title / Role</label>
            <input
              type="text"
              value={newTestimonial.role || ''}
              onChange={(e) => setNewTestimonial({ ...newTestimonial, role: e.target.value })}
              placeholder="e.g., CEO, Small Business Owner"
            />
          </div>

          <div>
            <label>Star Rating</label>
            <div style={styles.ratingInput}>
              {[1, 2, 3, 4, 5].map((star) => (
                <button
                  key={star}
                  type="button"
                  onClick={() => setNewTestimonial({ ...newTestimonial, stars: star })}
                  style={{
                    ...styles.starButton,
                    color: (newTestimonial.stars || 0) >= star ? '#ffc107' : '#ccc'
                  }}
                >
                  ★
                </button>
              ))}
            </div>
          </div>

          <div>
            <label>Photo (optional)</label>
            <input
              type="file"
              accept="image/*"
              onChange={(e) => setPhotoFile(e.target.files?.[0] || null)}
            />
            {photoFile && <span>{photoFile.name}</span>}
          </div>

          <button type="submit" style={styles.primaryButton}>
            Add Testimonial
          </button>
        </form>
      </section>

      {/* Testimonials list */}
      <section style={styles.section}>
        <h2>Testimonials ({testimonials.length})</h2>
        {testimonials.length === 0 ? (
          <p>No testimonials yet. Add one above!</p>
        ) : (
          <div style={styles.list}>
            {testimonials.map((testimonial, idx) => (
              <div key={testimonial.id} style={styles.testimonialItem}>
                <div style={styles.testimonialHeader}>
                  <div style={styles.authorInfo}>
                    {testimonial.photo_url && (
                      <img
                        src={testimonial.photo_url}
                        alt={testimonial.author}
                        style={styles.photo}
                      />
                    )}
                    <div>
                      <strong>{testimonial.author}</strong>
                      {testimonial.role && <div style={styles.role}>{testimonial.role}</div>}
                    </div>
                  </div>
                  <div style={styles.rating}>
                    {testimonial.stars && (
                      <span>{'★'.repeat(testimonial.stars)}{'☆'.repeat(5 - testimonial.stars)}</span>
                    )}
                  </div>
                </div>

                <p style={styles.text}>{testimonial.text}</p>

                <div style={styles.actions}>
                  {!testimonial.photo_url && (
                    <button
                      onClick={() => {
                        setUploadingPhotoId(testimonial.id);
                        const input = document.createElement('input');
                        input.type = 'file';
                        input.accept = 'image/*';
                        input.onchange = (e) => {
                          const file = (e.target as HTMLInputElement).files?.[0];
                          if (file) {
                            setPhotoFile(file);
                            // Handle upload
                          }
                        };
                        input.click();
                      }}
                      style={styles.secondaryButton}
                      disabled={uploadingPhotoId === testimonial.id}
                    >
                      {uploadingPhotoId === testimonial.id ? 'Uploading...' : 'Add Photo'}
                    </button>
                  )}

                  <button
                    onClick={() => handleDeleteTestimonial(testimonial.id)}
                    style={styles.deleteButton}
                  >
                    Delete
                  </button>
                </div>
              </div>
            ))}
          </div>
        )}
      </section>
    </div>
  );
}

const styles = {
  container: {
    maxWidth: '900px',
    margin: '0 auto',
    padding: '2rem 1rem',
    fontFamily: '-apple-system, BlinkMacSystemFont, "Segoe UI", sans-serif'
  },
  section: {
    marginBottom: '3rem',
    padding: '1.5rem',
    border: '1px solid #e0e0e0',
    borderRadius: '8px',
    backgroundColor: '#fafafa'
  },
  form: {
    display: 'grid',
    gap: '1.5rem',
    marginTop: '1rem'
  },
  textarea: {
    width: '100%',
    padding: '0.75rem',
    minHeight: '100px',
    fontFamily: 'inherit',
    border: '1px solid #ccc',
    borderRadius: '4px',
    fontSize: '1rem'
  },
  ratingInput: {
    display: 'flex',
    gap: '0.5rem',
    marginTop: '0.5rem'
  },
  starButton: {
    background: 'none',
    border: 'none',
    cursor: 'pointer',
    fontSize: '1.5rem',
    padding: '0.25rem'
  },
  primaryButton: {
    padding: '0.75rem 1.5rem',
    backgroundColor: '#000',
    color: '#fff',
    border: 'none',
    borderRadius: '4px',
    cursor: 'pointer',
    fontSize: '1rem',
    fontWeight: '600'
  },
  secondaryButton: {
    padding: '0.5rem 1rem',
    backgroundColor: '#f0f0f0',
    border: '1px solid #ccc',
    borderRadius: '4px',
    cursor: 'pointer',
    fontSize: '0.9rem'
  },
  deleteButton: {
    padding: '0.5rem 1rem',
    backgroundColor: '#ff4444',
    color: '#fff',
    border: 'none',
    borderRadius: '4px',
    cursor: 'pointer',
    fontSize: '0.9rem'
  },
  list: {
    display: 'grid',
    gap: '1rem',
    marginTop: '1rem'
  },
  testimonialItem: {
    padding: '1rem',
    backgroundColor: '#fff',
    border: '1px solid #e0e0e0',
    borderRadius: '6px'
  },
  testimonialHeader: {
    display: 'flex',
    justifyContent: 'space-between',
    alignItems: 'center',
    marginBottom: '1rem'
  },
  authorInfo: {
    display: 'flex',
    alignItems: 'center',
    gap: '1rem'
  },
  photo: {
    width: '50px',
    height: '50px',
    borderRadius: '50%',
    objectFit: 'cover' as const
  },
  role: {
    fontSize: '0.9rem',
    color: '#666'
  },
  rating: {
    fontSize: '1.2rem',
    color: '#ffc107'
  },
  text: {
    margin: '0 0 1rem',
    lineHeight: '1.6',
    color: '#333',
    fontStyle: 'italic'
  },
  actions: {
    display: 'flex',
    gap: '0.5rem',
    justifyContent: 'flex-end'
  }
};
