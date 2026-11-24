import { FormEvent, useEffect, useState } from 'react';
import Modal from '@/components/Modal';
import { toast } from '@/components/Toast';
import { clinic } from '@/components/ClinicKit';
import { api } from '@/lib/api';
import useSubmit from '@/lib/useSubmit';

const blank = { kind: 'person', name: '', contact_id: '', date_of_birth: '', sex: '', species: '', breed: '', colour: '', microchip: '', weight_kg: '', allergies: '', conditions: '', medications: '', notes: '' };

export default function PatientForm({ initial, onClose, onSaved }: { initial?: any; onClose: () => void; onSaved: (id: string) => void }) {
  const [form, setForm] = useState<any>(() => {
    const start: any = { ...blank };
    Object.keys(blank).forEach((key) => { if (initial && initial[key] != null) start[key] = String(initial[key]); });
    return { ...start, id: initial?.id };
  });
  const [contacts, setContacts] = useState<any[]>([]);
  const [error, setError] = useState('');
  const set = (field: string, value: any) => setForm({ ...form, [field]: value });
  const { busy, run } = useSubmit();

  useEffect(() => {
    api.get('/api/crm/contacts').then((list: any) => setContacts(Array.isArray(list) ? list : list?.contacts || [])).catch(() => setContacts([]));
  }, []);

  const submit = (event: FormEvent) => {
    event.preventDefault();
    return run(async () => {
      try {
        const id = await clinic<string>('patient_save', { p_patient: form });
        toast.success(form.id ? 'Record updated' : 'Patient added');
        onSaved(id);
        onClose();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };

  const animal = form.kind === 'animal';
  return (
    <Modal title={form.id ? `Edit ${initial?.name}` : 'Add a patient'} onClose={onClose}>
      <form onSubmit={submit}>
        <div className="form-grid">
          <label>This patient is
            <select value={form.kind} onChange={(e) => set('kind', e.target.value)}>
              <option value="person">A person</option>
              <option value="animal">An animal (pet)</option>
            </select>
          </label>
          <label>Name<input required maxLength={200} value={form.name} onChange={(e) => set('name', e.target.value)} /></label>
          <label>{animal ? 'Owner (contact)' : 'Contact (optional, used for billing and bookings)'}
            <select required={animal} value={form.contact_id} onChange={(e) => set('contact_id', e.target.value)}>
              <option value="">{animal ? 'Choose the owner' : 'No contact'}</option>
              {contacts.map((c) => <option key={c.id} value={c.id}>{c.name}{c.email ? ` (${c.email})` : ''}</option>)}
            </select>
          </label>
          <label>Date of birth<input type="date" value={form.date_of_birth} onChange={(e) => set('date_of_birth', e.target.value)} /></label>
          <label>Sex<input maxLength={40} value={form.sex} onChange={(e) => set('sex', e.target.value)} /></label>
          {animal && <>
            <label>Species<input maxLength={80} placeholder="Dog" value={form.species} onChange={(e) => set('species', e.target.value)} /></label>
            <label>Breed<input maxLength={120} value={form.breed} onChange={(e) => set('breed', e.target.value)} /></label>
            <label>Colour<input maxLength={80} value={form.colour} onChange={(e) => set('colour', e.target.value)} /></label>
            <label>Microchip<input maxLength={60} value={form.microchip} onChange={(e) => set('microchip', e.target.value)} /></label>
          </>}
          <label>Weight (kg)<input type="number" inputMode="decimal" min="0" step="0.01" value={form.weight_kg} onChange={(e) => set('weight_kg', e.target.value)} /></label>
        </div>
        {contacts.length === 0 && <p className="muted">No contacts yet. Add one in CRM first if you want to bill or book this patient.</p>}
        <label style={{ marginTop: 12 }}>Allergies<textarea rows={2} value={form.allergies} onChange={(e) => set('allergies', e.target.value)} placeholder="None known" /></label>
        <label>Conditions<textarea rows={2} value={form.conditions} onChange={(e) => set('conditions', e.target.value)} /></label>
        <label>Medications<textarea rows={2} value={form.medications} onChange={(e) => set('medications', e.target.value)} /></label>
        <label>Other notes<textarea rows={2} value={form.notes} onChange={(e) => set('notes', e.target.value)} /></label>
        {error && <p className="error">{error}</p>}
        <div className="form-actions">
          <button disabled={busy} className="primary">Save</button>
          <button type="button" onClick={onClose}>Cancel</button>
        </div>
      </form>
    </Modal>
  );
}
