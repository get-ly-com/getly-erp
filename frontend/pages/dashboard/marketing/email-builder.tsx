import { useCallback, useEffect, useState } from 'react';
import { PageHead, rowOpener } from '@/components/AccountingKit';
import AppShell, { useAccount } from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import MarketingNav from '@/components/MarketingNav';
import Segmented from '@/components/ui/Segmented';
import Modal from '@/components/Modal';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { rpc, rows } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import m from '@/styles/marketing.module.css';
import { confirmDialog } from '@/components/ConfirmDialog';

export default function EmailBuilder() {
  return <AppShell><EmailBuilderApp /></AppShell>;
}

type Block = { id: string; type: 'hero' | 'heading' | 'text' | 'button' | 'image' | 'divider'; data: Record<string, string> };
type Template = { id: string; name: string; subject: string; blocks: Block[]; updated_at: string };

const BLOCK_TYPES = [
  { type: 'hero' as const, label: 'Hero image' },
  { type: 'heading' as const, label: 'Heading' },
  { type: 'text' as const, label: 'Text' },
  { type: 'button' as const, label: 'Button' },
  { type: 'image' as const, label: 'Image' },
  { type: 'divider' as const, label: 'Divider' }
];

const BLOCK_FIELDS: Record<Block['type'], { key: string; label: string; long?: boolean; type?: string }[]> = {
  hero: [{ key: 'image_url', label: 'Image (https://)', type: 'url' }],
  heading: [{ key: 'text', label: 'Text', long: true }],
  text: [{ key: 'text', label: 'Text', long: true }],
  button: [{ key: 'label', label: 'Button text' }, { key: 'url', label: 'Link (https://)', type: 'url' }],
  image: [{ key: 'url', label: 'Image (https://)', type: 'url' }, { key: 'alt', label: 'Alt text' }],
  divider: []
};

function EmailBuilderApp() {
  const account = useAccount();
  const canEdit = account?.canEdit !== false;
  const [templates, setTemplates] = useState<Template[] | null>(null);
  const [editing, setEditing] = useState<Template | null>(null);
  const [error, setError] = useState('');
  const [q, setQ] = useState('');
  const [view, setView] = useState<'all' | 'ready' | 'unfinished'>('all');

  const load = useCallback(async () => {
    try { setTemplates(await rpc<Template[]>('marketing', 'email_templates_list', { p_search: '' })); setError(''); }
    catch (err: any) { setError(err.message); }
  }, []);

  useEffect(() => { load(); }, [load]);

  // A template with no subject or no blocks can't be used in a campaign yet.
  const unfinished = (t: Template) => !t.subject || t.blocks.length === 0;
  const term = q.trim().toLowerCase();
  const matches = (templates || []).filter((t) => !term || `${t.name} ${t.subject}`.toLowerCase().includes(term));
  const inView = (t: Template, v: typeof view) => v === 'all' || (v === 'unfinished' ? unfinished(t) : !unfinished(t));
  const shown = matches.filter((t) => inView(t, view));
  const todo = (templates || []).filter(unfinished);

  return (
    <div className="stack">
      <MarketingNav />
      <PageHead title="Email Builder" line="Drag-and-drop templates with personalization.">
        {canEdit && <button className="primary" onClick={() => setEditing({ id: '', name: '', subject: '', blocks: [], updated_at: '' })}>New template</button>}
      </PageHead>
      {error ? <ErrorNotice title="Couldn't load" message={error} onRetry={load} />
        : !templates ? <div aria-busy="true"><SkeletonTable rows={4} columns={2} /></div>
        : templates.length === 0 ? <div className="card"><EmptyState icon="envelope" title="No templates yet" line="Create an email template and customize it for campaigns and journeys." action={canEdit ? { label: 'Create template', onClick: () => setEditing({ id: '', name: '', subject: '', blocks: [], updated_at: '' }) } : undefined} /></div>
        : (<>
          {todo.length > 0 && (
            <section className="card" aria-labelledby="eb-next">
              <h2 id="eb-next" className={m.title}>Needs your attention</h2>
              <ul className={m.attention}>
                {todo.slice(0, 5).map((t) => (
                  <li key={t.id}><span><span className="badge warn">Unfinished</span> <strong>{t.name || 'Untitled'}</strong>: {!t.subject ? 'no subject line' : 'no content blocks'} yet.</span>
                    {canEdit && <button type="button" className="ghost" onClick={() => setEditing(t)}>Finish it<span className="sr-only">: {t.name}</span></button>}</li>
                ))}
              </ul>
            </section>
          )}
          <div className={m.toolbar}>
            <input type="search" value={q} onChange={(e) => setQ(e.target.value)} placeholder="Search by name or subject" aria-label="Search templates" />
            <Segmented label="Filter templates" value={view} onChange={setView} options={[
              { value: 'all', label: `All ${matches.length}` },
              { value: 'ready', label: `Ready ${matches.filter((t) => inView(t, 'ready')).length}` },
              { value: 'unfinished', label: `Unfinished ${matches.filter((t) => inView(t, 'unfinished')).length}` }
            ]} />
          </div>
          <p className="sr-only" role="status" aria-live="polite">{shown.length} {shown.length === 1 ? 'template' : 'templates'} shown</p>
          {shown.length === 0 ? <div className="card"><EmptyState compact icon="envelope" title="No templates match" action={{ label: 'Clear filters', onClick: () => { setQ(''); setView('all'); } }} /></div> : (
          <div className={m.grid}>{shown.map((t) => (
            <div key={t.id} className="card" {...rowOpener(() => canEdit && setEditing(t))} tabIndex={0} aria-label={`${canEdit ? 'Edit' : 'View'} ${t.name}`} style={{ cursor: canEdit ? 'pointer' : undefined }}>
              <div className={m.fields}>
                <div className={m.blockHead}><strong>{t.name}</strong>{unfinished(t) && <span className="badge warn">Unfinished</span>}</div>
                <span className="small muted">{t.subject || 'No subject yet'}</span>
                <span className="small muted">{t.blocks.length} blocks · Updated {new Date(t.updated_at).toLocaleDateString()}</span>
              </div>
            </div>
          ))}</div>
          )}
        </>)}
      {editing && <TemplateEditor template={editing} onClose={() => setEditing(null)} onDone={() => { setEditing(null); load(); }} />}
    </div>
  );
}

function TemplateEditor({ template, onClose, onDone }: { template: Template; onClose: () => void; onDone: () => void }) {
  const [name, setName] = useState(template.name || '');
  const [subject, setSubject] = useState(template.subject || '');
  const [blocks, setBlocks] = useState<Block[]>(template.blocks || []);
  const [editingBlock, setEditingBlock] = useState<number | null>(null);
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();

  const addBlock = (type: Block['type']) => setBlocks([...blocks, { id: Math.random().toString(), type, data: {} }]);
  const updateBlock = (i: number, patch: Partial<Block>) => setBlocks(blocks.map((b, ix) => ix === i ? { ...b, ...patch } : b));
  const removeBlock = (i: number) => setBlocks(blocks.filter((_, ix) => ix !== i));

  const submit = () => run(async () => {
    try {
      await rpc('marketing', 'email_template_save', { p_id: template.id || null, p_name: name, p_subject: subject, p_preview_text: '', p_blocks: blocks, p_settings: {} });
      toast.success('Saved'); onDone();
    } catch (err: any) { setError(err.message); }
  });

  return (
    <Modal title={template.id ? 'Edit template' : 'Create template'} onClose={onClose}>
      <div className={m.fields}>
        <label>Name<input value={name} onChange={(e) => setName(e.target.value)} required maxLength={120} /></label>
        <label>Subject<input value={subject} onChange={(e) => setSubject(e.target.value)} required maxLength={200} /></label>

        <div className={m.blockHead}><strong>Canvas</strong></div>
        <div className={m.canvas}>
          {blocks.length === 0 ? <p className="muted" style={{ textAlign: 'center', padding: 32, margin: 0 }}>Add blocks below to build the email</p> : null}
          {blocks.map((b, i) => (
            <div key={b.id} className={m.block}>
              <div style={{ display: 'flex', justifyContent: 'space-between', alignItems: 'center' }}>
                <strong>{BLOCK_TYPES.find(bt => bt.type === b.type)?.label}</strong>
                <div style={{ display: 'flex', gap: 8 }}>
                  <button type="button" className="small ghost" aria-expanded={editingBlock === i} onClick={() => setEditingBlock(editingBlock === i ? null : i)} aria-label={`Edit block ${i + 1}`}>Edit</button>
                  <button type="button" className="small ghost" onClick={async () => { if ((await confirmDialog('Remove this block?'))) removeBlock(i); }} aria-label={`Remove block ${i + 1}`}>Remove</button>
                </div>
              </div>
              {editingBlock === i && (
                <div style={{ marginTop: 12, paddingTop: 12, borderTop: '1px solid var(--border)' }}>
                  {BLOCK_FIELDS[b.type].map((f) => (
                    <label key={f.key} style={{ display: 'block', marginBottom: 8 }}>
                      {f.label}
                      {f.long ? (
                        <textarea rows={2} value={b.data[f.key] || ''} onChange={(e) => updateBlock(i, { data: { ...b.data, [f.key]: e.target.value } })} />
                      ) : (
                        <input value={b.data[f.key] || ''} onChange={(e) => updateBlock(i, { data: { ...b.data, [f.key]: e.target.value } })} type={f.type} />
                      )}
                    </label>
                  ))}
                </div>
              )}
            </div>
          ))}
        </div>

        <div className={m.blockHead}><strong>Add block</strong></div>
        <div style={{ display: 'grid', gridTemplateColumns: 'repeat(auto-fit, minmax(100px, 1fr))', gap: 8, marginBottom: 16 }}>
          {BLOCK_TYPES.map((bt) => (
            <button key={bt.type} type="button" className="small" onClick={() => addBlock(bt.type)} style={{ padding: '8px 12px' }}>
              + {bt.label}
            </button>
          ))}
        </div>

        {error && <div role="alert"><ErrorNotice message={error} /></div>}
        <div className="form-actions">
          <button className="primary" disabled={busy || !name || !subject} onClick={submit} aria-busy={busy || undefined}>{busy ? 'Saving…' : 'Save'}</button>
          <button type="button" onClick={onClose}>Cancel</button>
        </div>
      </div>
    </Modal>
  );
}
