import { FormEvent, useEffect, useState } from 'react';
import ErrorNotice from '@/components/ErrorNotice';
import Modal from '@/components/Modal';
import { RecordFieldInputs, useRecordFields } from '@/components/RecordCustomFields';
import { inv } from '@/components/RetailKit';
import { toast } from '@/components/Toast';
import { api } from '@/lib/api';
import useSubmit from '@/lib/useSubmit';

type Details = { address: string; city: string; postcode: string; country: string; contact_name: string; phone: string; notes: string };
const blank: Details = { address: '', city: '', postcode: '', country: '', contact_name: '', phone: '', notes: '' };

// A warehouse, shop or van: its name, address, contact and your own custom fields (migration 8962)
export default function PlaceForm({ place, onClose, onSaved }: { place: any; onClose: () => void; onSaved: () => Promise<void> | void }) {
  const [name, setName] = useState(place.name);
  const [details, setDetails] = useState<Details | null>(place.id ? null : blank);
  const [error, setError] = useState('');
  const [unread, setUnread] = useState(false);
  const [attempt, setAttempt] = useState(0);
  const custom = useRecordFields('location', place.id);
  const set = (field: keyof Details, value: string) => setDetails((old) => ({ ...(old || blank), [field]: value }));

  useEffect(() => {
    if (!place.id) return;
    setUnread(false);
    inv<Record<string, Partial<Record<keyof Details, string | null>>>>('location_details').then((all) => {
      const saved = all[place.id] || {};
      setDetails(Object.fromEntries(Object.keys(blank).map((key) => [key, saved[key as keyof Details] || ''])) as Details);
    }).catch(() => setUnread(true));
  }, [place.id, attempt]);

  const { busy, run } = useSubmit();
  const submit = (event: FormEvent) => {
    event.preventDefault();
    return run(async () => {
      try {
        const saved = place.id
          ? await api.put(`/api/inventory/locations/${place.id}`, { name, active: place.active, is_main: false })
          : await api.post('/api/inventory/locations', { name });
        const id = place.id || saved.id;
        // The place itself is saved now, so a problem with the rest is reported without hiding that
        try {
          if (details && (place.id || Object.values(details).some(Boolean))) await inv('save_location_details', { p_location: id, p_data: details });
          await custom.save(id);
        } catch (err: any) {
          toast.error(`${name} is saved, but not all its details`, { detail: err.message });
        }
        await onSaved();
        onClose();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };

  const field = (key: keyof Details, label: string, max: number) => (
    <label>{label}<input maxLength={max} disabled={!details} value={details?.[key] || ''} onChange={(e) => set(key, e.target.value)} /></label>
  );

  return (
    <Modal title={place.id ? `Edit ${place.name}` : 'New place'} onClose={onClose}>
      <form onSubmit={submit}>
        <div className="form-grid">
          <label>Name<input required maxLength={80} placeholder="e.g. High Street shop" value={name} onChange={(e) => setName(e.target.value)} /></label>
          {field('address', 'Address', 300)}
          {field('city', 'Town or city', 80)}
          {field('postcode', 'Postcode', 20)}
          {field('country', 'Country', 80)}
          {field('contact_name', 'Contact person', 120)}
          {field('phone', 'Phone', 40)}
          {field('notes', 'Notes', 500)}
        </div>
        <RecordFieldInputs custom={custom} />
        <p className="muted">The address prints on delivery notes, goods received notes and transfers. Only owners and admins can add or change places.</p>
        {unread && <ErrorNotice title="The address didn’t load" message="You can still change the name. The address stays as it was." onRetry={() => setAttempt((n) => n + 1)} />}
        <ErrorNotice message={error} />
        <div className="form-actions">
          <button disabled={busy || (!details && !unread)} aria-busy={busy || undefined} className="primary">{busy ? 'Saving…' : 'Save'}</button>
          <button type="button" onClick={onClose}>Cancel</button>
        </div>
      </form>
    </Modal>
  );
}
