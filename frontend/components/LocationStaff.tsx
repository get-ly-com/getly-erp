import { useState } from 'react';
import ErrorNotice from '@/components/ErrorNotice';
import Modal from '@/components/Modal';
import { inv, useRpc } from '@/components/RetailKit';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import useSubmit from '@/lib/useSubmit';

type Person = { user_id: string; name: string; role: string; limited: boolean; places: string[] };
type Place = { id: string; name: string; active: boolean };

// Who can move stock where (inventory.location_staff, migration 8960)
export default function LocationStaff({ places }: { places: Place[] }) {
  const { data, error, reload } = useRpc<Person[]>('inventory', 'location_staff_overview');
  const [editing, setEditing] = useState<Person | null>(null);
  const nameOf = (id: string) => places.find((place) => place.id === id)?.name;
  const isManager = (person: Person) => person.role === 'owner' || person.role === 'admin';
  return (
    <>
      <ErrorNotice title="Could not load people" message={error} onRetry={reload} />
      {!data ? !error && <SkeletonTable rows={3} columns={3} /> : (
        <div className="table-wrap">
          <table>
            <thead><tr><th>Person</th><th>Can move stock at</th><th><span className="sr-only">Actions</span></th></tr></thead>
            <tbody>
              {data.map((person) => (
                <tr key={person.user_id}>
                  <td>{person.name}</td>
                  <td className="wrap">{isManager(person) ? <span className="muted">Everywhere (owner or admin)</span> : person.role === 'viewer' ? <span className="muted">Nowhere (view only)</span>
                    : person.places.length ? person.places.map(nameOf).filter(Boolean).join(', ') : 'Everywhere'}</td>
                  <td>{!isManager(person) && person.role !== 'viewer' && <div className="row-actions"><button type="button" className="small" aria-label={`Choose places for ${person.name}`} onClick={() => setEditing(person)}>Choose places</button></div>}</td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      )}
      {editing && <ChoosePlaces person={editing} places={places} onClose={() => setEditing(null)} onDone={reload} />}
    </>
  );
}

function ChoosePlaces({ person, places, onClose, onDone }: { person: Person; places: Place[]; onClose: () => void; onDone: () => Promise<void> }) {
  const [chosen, setChosen] = useState<string[]>(person.places);
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const toggle = (id: string) => setChosen((all) => (all.includes(id) ? all.filter((x) => x !== id) : [...all, id]));
  const save = () => run(async () => {
    try {
      await inv('set_location_staff', { p_user: person.user_id, p_locations: chosen });
      toast.success('Saved', { detail: chosen.length ? `${person.name} can move stock at ${chosen.length} ${chosen.length === 1 ? 'place' : 'places'}` : `${person.name} can move stock everywhere` });
      await onDone();
      onClose();
    } catch (err: any) {
      setError(err.message);
    }
  });
  return (
    <Modal title={`Places for ${person.name}`} onClose={onClose}>
      <p className="muted">Leave every box empty to allow all places. They can still see stock everywhere.</p>
      <div className="stack" style={{ gap: 8 }}>
        {places.filter((place) => place.active || chosen.includes(place.id)).map((place) => (
          <label key={place.id} className="check"><input type="checkbox" checked={chosen.includes(place.id)} onChange={() => toggle(place.id)} />{place.name}</label>
        ))}
      </div>
      <ErrorNotice message={error} />
      <div className="form-actions">
        <button type="button" className="primary" disabled={busy} aria-busy={busy || undefined} onClick={save}>{busy ? 'Saving…' : 'Save'}</button>
        <button type="button" onClick={onClose}>Cancel</button>
      </div>
    </Modal>
  );
}
