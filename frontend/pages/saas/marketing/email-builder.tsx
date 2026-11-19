import { useCallback, useEffect, useState } from 'react';
import { PageHead, rowOpener } from '@/components/AccountingKit';
import AppShell, { useAccount } from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import MarketingNav from '@/components/MarketingNav';
import Modal from '@/components/Modal';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { rpc, rows } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import m from '@/styles/marketing.module.css';

export default function EmailBuilder() {
  return <AppShell><EmailBuilderApp /></AppShell>;
}

type Block = { id: string; type: 'hero' | 'heading' | 'text' | 'button' | 'image' | 'divider'; data: Record<string, string> };
type Template = { id: string; name: string; subject: string; blocks: Block[]; updated_at: string };

const BLOCK_TYPES = [
  { type: 'hero' as const, label: 'Hero image', icon: '🖼️' },
  { type: 'heading' as const, label: 'Heading', icon: '📝' },
  { type: 'text' as const, label: 'Text', icon: '📄' },
  { type: 'button' as const, label: 'Button', icon: '🔗' },
  { type: 'image' as const, label: 'Image', icon: '📸' },
  { type: 'divider' as const, label: 'Divider', icon: '➖' }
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

  const load = useCallback(async () => {
    try { setTemplates(await rpc<Template[]>('marketing', 'email_templates_list', { p_search: '' })); setError(''); }
    catch (err: any) { setError(err.message); }
  }, []);

  useEffect(() => { load(); }, [load]);

  return (
    <div className="stack">
      <MarketingNav />
      <PageHead title="Email Builder" line="Drag-and-drop templates with personalization.">
        {canEdit && <button className="primary" onClick={() => setEditing({ id: '', name: '', subject: '', blocks: [], updated_at: '' })}>New template</button>}
      </PageHead>
      {error ? <div className="card"><EmptyState icon="error" title="Couldn't load" line={error} action={{ label: 'Try again', onClick: load }} /></div>
        : !templates ? <SkeletonTable rows={4} columns={2} />
        : templates.length === 0 ? <div className="card"><EmptyState icon="envelope" title="No templates yet" line="Create an email template and customize it for campaigns and journeys." action={canEdit ? { label: 'Create template', onClick: () => setEditing({ id: '', name: '', subject: '', blocks: [], updated_at: '' }) } : undefined} /></div>
        : (
          <div className={m.grid}>{templates.map((t) => (
            <div key={t.id} className="card" {...rowOpener(() => canEdit && setEditing(t))} tabIndex={0} style={{ cursor: canEdit ? 'pointer' : undefined }}>
              <div className={m.fields}>
                <div className={m.blockHead}><strong>{t.name}</strong></div>
                <span className="small muted">{t.subject}</span>
                <span className="small muted">{t.blocks.length} blocks · Updated {new Date(t.updated_at).toLocaleDateString()}</span>
              </div>
            </div>
          ))}</div>
        )}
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
        <div style={{ minHeight: 400, border: '1px solid #ddd', borderRadius: 8, padding: 16, backgroundColor: '#fafafa', marginBottom: 16 }}>
          {blocks.length === 0 ? <div style={{ color: '#999', textAlign: 'center', padding: 32 }}>Drag or add blocks below</div> : null}
          {blocks.map((b, i) => (
            <div key={b.id} style={{ marginBottom: 12, padding: 12, border: '1px solid #e0e0e0', borderRadius: 4, backgroundColor: 'white' }}>
              <div style={{ display: 'flex', justifyContent: 'space-between', alignItems: 'center' }}>
                <strong>{BLOCK_TYPES.find(bt => bt.type === b.type)?.label}</strong>
                <div style={{ display: 'flex', gap: 8 }}>
                  <button type="button" className="small ghost" onClick={() => setEditingBlock(editingBlock === i ? null : i)}>Edit</button>
                  <button type="button" className="small ghost" onClick={() => removeBlock(i)}>Remove</button>
                </div>
              </div>
              {editingBlock === i && (
                <div style={{ marginTop: 12, paddingTop: 12, borderTop: '1px solid #e0e0e0' }}>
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
              {bt.icon} {bt.label}
            </button>
          ))}
        </div>

        {error && <ErrorNotice message={error} />}
        <div className="form-actions">
          <button className="primary" disabled={busy || !name || !subject} onClick={submit}>Save</button>
          <button type="button" onClick={onClose}>Cancel</button>
        </div>
      </div>
    </Modal>
  );
}
