import { FormEvent, useCallback, useEffect, useState } from 'react';
import { PageHead, FilterPills, rowOpener } from '@/components/AccountingKit';
import ErrorNotice from '@/components/ErrorNotice';
import AppShell, { useAccount } from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import MarketingNav from '@/components/MarketingNav';
import Modal from '@/components/Modal';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';
import { dayText } from '@/lib/marketing';
import useSubmit from '@/lib/useSubmit';
import m from '@/styles/marketing.module.css';
import { confirmDialog } from '@/components/ConfirmDialog';

// Content library: images, reusable blocks and ready-made messages for every channel, in one place.
// Copy any item into a campaign, journey step or experience.

export default function Content() {
  return <AppShell><ContentApp /></AppShell>;
}

type Kind = 'image' | 'block' | 'email' | 'sms' | 'whatsapp' | 'push' | 'snippet';
type Item = { id: string; kind: Kind; name: string; folder: string | null; data: Record<string, string>; tags: string[]; updated_at: string };
const KINDS: { id: '' | Kind; label: string }[] = [
  { id: '', label: 'All' }, { id: 'email', label: 'Emails' }, { id: 'sms', label: 'Texts' }, { id: 'whatsapp', label: 'WhatsApp' },
  { id: 'push', label: 'Push and in-app' }, { id: 'block', label: 'Blocks' }, { id: 'image', label: 'Images' }, { id: 'snippet', label: 'Snippets' }
];
const FIELDS: Record<Kind, { key: string; label: string; long?: boolean }[]> = {
  email: [{ key: 'subject', label: 'Subject' }, { key: 'preheader', label: 'Preview text' }, { key: 'text', label: 'Message', long: true }, { key: 'button', label: 'Button' }, { key: 'url', label: 'Link' }],
  sms: [{ key: 'text', label: 'Text', long: true }],
  whatsapp: [{ key: 'text', label: 'Message (for a template)', long: true }],
  push: [{ key: 'title', label: 'Title' }, { key: 'text', label: 'Message', long: true }, { key: 'url', label: 'Link' }],
  block: [{ key: 'heading', label: 'Heading' }, { key: 'text', label: 'Text', long: true }, { key: 'button', label: 'Button' }, { key: 'url', label: 'Link' }],
  image: [{ key: 'url', label: 'Image link (https://)' }, { key: 'alt', label: 'Describe the image (for screen readers)' }],
  snippet: [{ key: 'text', label: 'Text', long: true }]
};
const label = (k: Kind) => KINDS.find((x) => x.id === k)?.label || k;
const asText = (i: Item) => FIELDS[i.kind].map((f) => i.data[f.key]).filter(Boolean).join('\n\n');

function ContentApp() {
  const account = useAccount();
  const canEdit = account?.canEdit !== false;
  const [kind, setKind] = useState<'' | Kind>('');
  const [search, setSearch] = useState('');
  const [items, setItems] = useState<Item[] | null>(null);
  const [error, setError] = useState('');
  const [editing, setEditing] = useState<Partial<Item> | null>(null);

  const load = useCallback(async () => {
    // Ask for every type so each filter can show its count; the type filter is applied below.
    try { setItems(await rpc<Item[]>('marketing', 'content_list', { p_kind: '', p_search: search })); setError(''); }
    catch (err: any) { setError(err.message); }
  }, [search]);
  useEffect(() => { const t = setTimeout(load, 200); return () => clearTimeout(t); }, [load]);

  const shown = items ? items.filter((i) => !kind || i.kind === kind) : null;
  const copy = (i: Item) => navigator.clipboard.writeText(i.kind === 'image' ? i.data.url : asText(i))
    .then(() => toast.success('Copied', { detail: 'Paste it into a campaign, journey step or experience.' }), () => toast.error('Couldn’t copy'));

  return (
    <div className="stack">
      <MarketingNav />
      <PageHead title="Content" line="Images, reusable blocks and ready-made messages for every channel, kept in one place.">
        {canEdit && <button className="primary" onClick={() => setEditing({ kind: kind || 'email', data: {}, tags: [] })}>Add content</button>}
      </PageHead>
      {items && items.some((i) => i.kind === 'image' && !i.data.alt) && (
        <section className="card" aria-labelledby="ct-next">
          <h2 id="ct-next" className={m.title}>Needs your attention</h2>
          <ul className={m.attention}>
            {items.filter((i) => i.kind === 'image' && !i.data.alt).slice(0, 5).map((i) => (
              <li key={i.id}><span><span className="badge warn">No description</span> <strong>{i.name}</strong>: screen readers can’t describe this image.</span>
                {canEdit && <button type="button" className="ghost" onClick={() => setEditing(i)}>Describe it<span className="sr-only">: {i.name}</span></button>}</li>
            ))}
          </ul>
        </section>
      )}
      <div className={m.toolbar}>
        <input type="search" aria-label="Search content by name, folder or tag" placeholder="Search name, folder or tag" value={search} onChange={(e) => setSearch(e.target.value)} />
        <FilterPills label="Type" value={kind} onChange={(v) => setKind(v as any)}
          options={KINDS.map((k) => ({ id: k.id, label: k.label, count: items ? items.filter((i) => !k.id || i.kind === k.id).length : undefined }))} />
      </div>
      {shown && <p className="sr-only" role="status" aria-live="polite">{shown.length} {shown.length === 1 ? 'item' : 'items'} shown</p>}
      {error ? <ErrorNotice title="The library didn’t load" message={error} onRetry={load} />
        : !shown ? <div aria-busy="true"><SkeletonTable rows={4} columns={3} /></div>
        : shown.length === 0 ? <div className="card">{search || kind
          ? <EmptyState icon="inbox" title="Nothing matches" line="Nothing fits this search and type." action={{ label: 'Clear filters', onClick: () => { setSearch(''); setKind(''); } }} />
          : <EmptyState icon="inbox" title="The library is empty" line="Save the emails, texts, images and blocks you use again and again." action={canEdit ? { label: 'Add content', onClick: () => setEditing({ kind: kind || 'email', data: {}, tags: [] }) } : undefined} />}</div>
        : (
          <div className={m.grid}>{shown.map((i) => (
            <div key={i.id} className="card" {...rowOpener(() => canEdit && setEditing(i))} tabIndex={0} aria-label={`${canEdit ? 'Edit' : 'View'} ${i.name}`} style={{ cursor: canEdit ? 'pointer' : undefined }}>
              <div className={m.fields}>
                <div className={m.blockHead}><strong>{i.name}</strong><span className="badge draft">{label(i.kind)}</span></div>
                {/* eslint-disable-next-line @next/next/no-img-element */}
                {i.kind === 'image' && i.data.url && <img src={i.data.url} alt={i.data.alt || ''} style={{ width: '100%', maxHeight: 160, objectFit: 'cover', borderRadius: 8 }} />}
                {i.kind !== 'image' && <span className="small muted" style={{ whiteSpace: 'pre-wrap' }}>{asText(i).slice(0, 220)}</span>}
                <span className="small muted">{[i.folder, ...i.tags.map((t) => `#${t}`)].filter(Boolean).join(' · ')}{(i.folder || i.tags.length) ? ' · ' : ''}{dayText(i.updated_at)}</span>
                <div className={m.row} onClick={(e) => e.stopPropagation()}><button className="small" onClick={() => copy(i)} aria-label={`Copy ${i.name}`}>Copy</button></div>
              </div>
            </div>
          ))}</div>
        )}
      {editing && <ItemModal item={editing} onClose={() => setEditing(null)} onDone={() => { setEditing(null); load(); }} />}
    </div>
  );
}

function ItemModal({ item, onClose, onDone }: { item: Partial<Item>; onClose: () => void; onDone: () => void }) {
  const [kind, setKind] = useState<Kind>(item.kind || 'email');
  const [name, setName] = useState(item.name || '');
  const [folder, setFolder] = useState(item.folder || '');
  const [tags, setTags] = useState((item.tags || []).join(', '));
  const [data, setData] = useState<Record<string, string>>(item.data || {});
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const submit = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      try {
        await rpc('marketing', 'content_save', { p_id: item.id || null, p_data: { kind, name, folder, tags: tags.split(',').map((t) => t.trim()).filter(Boolean), data } });
        toast.success('Saved to the library'); onDone();
      } catch (err: any) { setError(err.message); }
    });
  };
  const remove = () => run(async () => {
    if (!item.id || !(await confirmDialog(`Delete “${item.name}” from the library?`))) return;
    try { await rpc('marketing', 'content_delete', { p_id: item.id }); toast.info('Deleted'); onDone(); }
    catch (err: any) { setError(err.message); }
  });
  return (
    <Modal title={item.id ? 'Edit content' : 'Add content'} onClose={onClose}>
      <form onSubmit={submit} className={m.fields}>
        {!item.id && <label>Type<select value={kind} onChange={(e) => setKind(e.target.value as Kind)}>{KINDS.filter((k) => k.id).map((k) => <option key={k.id} value={k.id}>{k.label}</option>)}</select></label>}
        <label>Name<input value={name} onChange={(e) => setName(e.target.value)} required maxLength={120} /></label>
        {FIELDS[kind].map((f) => (
          <label key={f.key}>{f.label}{f.long
            ? <textarea rows={4} value={data[f.key] || ''} onChange={(e) => setData({ ...data, [f.key]: e.target.value })} />
            : <input value={data[f.key] || ''} onChange={(e) => setData({ ...data, [f.key]: e.target.value })} type={f.key === 'url' ? 'url' : 'text'} />}</label>
        ))}
        <div className={m.row}>
          <label className={m.grow}>Folder<input value={folder} onChange={(e) => setFolder(e.target.value)} placeholder="Black Friday" /></label>
          <label className={m.grow}>Tags<input value={tags} onChange={(e) => setTags(e.target.value)} placeholder="sale, vip" /></label>
        </div>
        <span className={m.hint}>Personal tokens work anywhere: {'{{first_name}}'}, {'{{company}}'}, {'{{recommendations}}'}, {'{{offer_text}}'}.</span>
        {error && <div role="alert"><ErrorNotice message={error} /></div>}
        <div className="form-actions">
          <button className="primary" disabled={busy} aria-busy={busy || undefined}>{busy ? 'Saving…' : 'Save'}</button><button type="button" onClick={onClose}>Cancel</button>
          {item.id && <button type="button" className="ghost" onClick={remove} disabled={busy}>Delete</button>}
        </div>
      </form>
    </Modal>
  );
}
