import { useState } from 'react';
import EmptyState from '@/components/EmptyState';
import { areaName, many, when, type Draft, type EditorData } from './data';

export function Drafts({
  data,
  busy,
  discard,
}: {
  data: EditorData;
  busy: boolean;
  discard: (drafts: Draft[] | null) => void;
}) {
  if (!data.drafts.length)
    return <EmptyState icon="check" title="No drafts" line="Changes wait here until somebody publishes them." />;
  const now = new Map(data.live.words.map(([area, source, words]) => [`${area}\n${source}`, words]));
  return (
    <section className="stack" aria-label="Drafts">
      <div className="card table-wrap">
        <table>
          <thead>
            <tr>
              <th>ErpJoy’s wording</th>
              <th>Where</th>
              <th>Now</th>
              <th>After publishing</th>
              <th>Changed by</th>
              <th>
                <span className="sr-only">Actions</span>
              </th>
            </tr>
          </thead>
          <tbody>
            {data.drafts.slice(0, 500).map((d) => (
              <tr key={`${d.area}\n${d.source}`}>
                <td className="wrap">{d.source}</td>
                <td>{areaName(d.area)}</td>
                <td className="wrap">{now.get(`${d.area}\n${d.source}`) ?? d.source}</td>
                <td className="wrap">{d.words ?? `${d.source} (ErpJoy’s wording)`}</td>
                <td className="wrap muted">
                  {d.by || 'Someone who left'}, {when(d.at)}
                </td>
                <td className="row-actions">
                  {data.can_edit && (
                    <button
                      type="button"
                      className="small ghost"
                      disabled={busy}
                      aria-label={`Remove the draft for ${d.source}`}
                      onClick={() => discard([d])}
                    >
                      Remove
                    </button>
                  )}
                </td>
              </tr>
            ))}
          </tbody>
        </table>
      </div>
      {data.drafts.length > 500 && (
        <p className="muted">
          The newest 500 of {data.drafts.length.toLocaleString()} are shown. Publishing includes them all.
        </p>
      )}
      {data.can_edit && (
        <div className="form-actions">
          <button type="button" className="danger" disabled={busy} onClick={() => discard(null)}>
            Remove all drafts
          </button>
        </div>
      )}
    </section>
  );
}

export function Versions({
  data,
  busy,
  restore,
}: {
  data: EditorData;
  busy: boolean;
  restore: (number: number) => void;
}) {
  if (!data.versions.length)
    return (
      <EmptyState
        icon="copy"
        title="Nothing published yet"
        line="Each time you publish, a version is kept here so you can go back."
      />
    );
  return (
    <section className="stack" aria-label="Versions">
      <div className="card table-wrap">
        <table>
          <thead>
            <tr>
              <th>Version</th>
              <th>Published</th>
              <th>By</th>
              <th className="num">Changes</th>
              <th className="num">Phrases changed in all</th>
              <th>Note</th>
              <th>
                <span className="sr-only">Actions</span>
              </th>
            </tr>
          </thead>
          <tbody>
            {data.versions.map((v) => (
              <tr key={v.number}>
                <td>
                  {v.number} {v.number === data.live.version && <span className="badge active">In use</span>}
                </td>
                <td>{when(v.at)}</td>
                <td className="wrap">{v.by || 'Someone who left'}</td>
                <td className="num">{v.changes.toLocaleString()}</td>
                <td className="num">{v.total.toLocaleString()}</td>
                <td className="wrap">{v.note}</td>
                <td className="row-actions">
                  {data.can_publish && v.number !== data.live.version && (
                    <button type="button" className="small" disabled={busy} onClick={() => restore(v.number)}>
                      Go back to this
                    </button>
                  )}
                </td>
              </tr>
            ))}
          </tbody>
        </table>
      </div>
      <p className="muted">The last 50 versions are kept. Going back doesn’t touch your drafts.</p>
      {data.can_publish && data.live.words.length > 0 && (
        <div className="form-actions">
          <button type="button" disabled={busy} onClick={() => restore(0)}>
            Use ErpJoy’s own wording
          </button>
        </div>
      )}
    </section>
  );
}

const ROLES = [
  { id: 'admin', name: 'Admins' },
  { id: 'accountant', name: 'Accountants' },
];

export function People({
  data,
  busy,
  save,
}: {
  data: EditorData;
  busy: boolean;
  save: (edit: string[], publish: string[]) => void;
}) {
  const [edit, setEdit] = useState(data.edit_roles);
  const [publish, setPublish] = useState(data.publish_roles);
  const flip = (list: string[], id: string) => (list.includes(id) ? list.filter((x) => x !== id) : [...list, id]);
  return (
    <form
      className="card stack"
      onSubmit={(e) => {
        e.preventDefault();
        save(edit, publish);
      }}
    >
      <h2>Who can change wording</h2>
      <p className="muted">You, the owner, always can. Viewers never can.</p>
      <table>
        <thead>
          <tr>
            <th>Role</th>
            <th>Write drafts</th>
            <th>Publish</th>
          </tr>
        </thead>
        <tbody>
          {ROLES.map(({ id, name }) => (
            <tr key={id}>
              <td>{name}</td>
              <td>
                <input
                  type="checkbox"
                  aria-label={`${name} can write drafts`}
                  checked={edit.includes(id)}
                  onChange={() => setEdit(flip(edit, id))}
                />
              </td>
              <td>
                <input
                  type="checkbox"
                  aria-label={`${name} can publish`}
                  checked={publish.includes(id)}
                  onChange={() => setPublish(flip(publish, id))}
                />
              </td>
            </tr>
          ))}
        </tbody>
      </table>
      <div className="form-actions">
        <button className="primary" disabled={busy}>
          Save
        </button>
      </div>
    </form>
  );
}

export const publishQuestion = (data: EditorData) =>
  `Publish ${many(data.drafts.length, 'change')}? Everyone in the company sees the new wording from the next page they open. You can go back to an earlier version at any time.`;
