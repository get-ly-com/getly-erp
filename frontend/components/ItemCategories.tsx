import { FormEvent, useState } from 'react';
import { confirmDialog } from '@/components/ConfirmDialog';
import ErrorNotice from '@/components/ErrorNotice';
import Modal from '@/components/Modal';
import { api } from '@/lib/api';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';

export type Category = { id: string; name: string; parent_id: string | null; path: string; items: number };

// A category filter also matches the sub-categories under it
export const inCategory = (categories: Category[], itemCategory: string | null, wanted: string) =>
  itemCategory === wanted || categories.some((row) => row.id === itemCategory && row.parent_id === wanted);

type Draft = { id: string | null; name: string; parent: string };
const blank: Draft = { id: null, name: '', parent: '' };

export default function ItemCategories({ rows, onClose, onSaved }: { rows: Category[]; onClose: () => void; onSaved: () => Promise<void> | void }) {
  const [adding, setAdding] = useState<Draft>(blank);
  const [editing, setEditing] = useState<Draft | null>(null);
  const [error, setError] = useState('');
  const mains = rows.filter((row) => !row.parent_id);
  const hasSubs = (id: string | null) => rows.some((row) => row.parent_id === id);

  const { busy, run: once } = useSubmit();
  // One action at a time, so a double click cannot repeat it
  const run = (action: () => Promise<unknown>) => once(async () => {
    try {
      await action();
      await onSaved();
      setError('');
      return true;
    } catch (err: any) {
      setError(err.message);
      return false;
    }
  });
  const save = (draft: Draft) => rpc('inventory', 'save_category', { p_id: draft.id, p_name: draft.name, p_parent: draft.parent || null });

  const add = async (event: FormEvent) => {
    event.preventDefault();
    if (await run(() => save(adding))) setAdding({ ...blank, parent: adding.parent });
  };
  const change = async (event: FormEvent) => {
    event.preventDefault();
    if (editing && await run(() => save(editing))) setEditing(null);
  };
  const remove = async (row: Category) => {
    const subs = hasSubs(row.id) ? ' Its sub-categories become main categories.' : '';
    if (!(await confirmDialog(`Delete the category ${row.name}? Its ${row.items} items stay, without a category.${subs}`))) return;
    run(() => api.delete(`/api/inventory/categories/${row.id}`));
  };

  const parentSelect = (draft: Draft, set: (parent: string) => void, label: string) => (
    <select aria-label={label} value={draft.parent} disabled={Boolean(draft.id) && hasSubs(draft.id)} onChange={(e) => set(e.target.value)}>
      <option value="">Main category</option>
      {mains.filter((row) => row.id !== draft.id).map((row) => <option key={row.id} value={row.id}>Under {row.name}</option>)}
    </select>
  );

  return (
    <Modal title="Categories" onClose={onClose}>
      <form className="report-filters" onSubmit={add}>
        <label>New category<input required maxLength={80} value={adding.name} onChange={(e) => setAdding({ ...adding, name: e.target.value })} /></label>
        <label>Where it goes{parentSelect(adding, (parent) => setAdding({ ...adding, parent }), 'Where the new category goes')}</label>
        <button disabled={busy} className="primary" style={{ alignSelf: 'end' }}>Add</button>
      </form>
      <ErrorNotice message={error} />
      {rows.length === 0 ? <p className="empty">No categories yet</p> : (
        <div className="table-wrap">
          <table>
            <thead><tr><th>Name</th><th className="num">Items</th><th><span className="sr-only">Actions</span></th></tr></thead>
            <tbody>
              {rows.map((row) => (
                <tr key={row.id}>
                  <td style={{ paddingLeft: row.parent_id ? 28 : undefined }}>
                    {editing?.id === row.id ? (
                      <form onSubmit={change} className="row-actions" style={{ flexWrap: 'wrap' }}>
                        <input aria-label="Category name" required maxLength={80} value={editing.name} onChange={(e) => setEditing({ ...editing, name: e.target.value })} />
                        {parentSelect(editing, (parent) => setEditing({ ...editing, parent }), `Where ${row.name} goes`)}
                        <button disabled={busy} className="primary">Save</button>
                        <button type="button" onClick={() => setEditing(null)}>Cancel</button>
                      </form>
                    ) : row.name}
                  </td>
                  <td className="num">{row.items}</td>
                  <td>
                    <div className="row-actions">
                      <button type="button" aria-label={`Change category ${row.name}`} onClick={() => setEditing({ id: row.id, name: row.name, parent: row.parent_id || '' })}>Change</button>
                      <button type="button" className="danger" disabled={busy} aria-label={`Delete category ${row.name}`} onClick={() => remove(row)}>Delete</button>
                    </div>
                  </td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      )}
      <div className="form-actions"><button type="button" onClick={onClose}>Close</button></div>
    </Modal>
  );
}
