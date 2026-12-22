import { FormEvent, useState } from 'react';
import type { ShieldActions } from '@/components/shield/ShieldScreen';
import { BlockKind, DEFAULT_PAGE, PageText, pageText } from '@/lib/shield';
import { KIND_LABEL, Settings } from '@/lib/shieldScreen';

type PageKind = BlockKind | 'default';
const KINDS: PageKind[] = ['default', 'ip', 'range', 'country', 'browser', 'os', 'isp', 'referrer'];

export default function ShieldPages({ settings, actions }: { settings: Settings; actions: ShieldActions }) {
  const [kind, setKind] = useState<PageKind>('default');
  const [pages, setPages] = useState<Partial<Record<PageKind, PageText>>>(settings.pages || {});
  const [redirect, setRedirect] = useState(settings.redirect_url || '');
  const own = pages[kind] || {};
  const fallback = kind === 'default' ? DEFAULT_PAGE : { title: pages.default?.title || DEFAULT_PAGE.title, message: pages.default?.message || DEFAULT_PAGE.message };
  const edit = (change: PageText) => setPages({ ...pages, [kind]: { ...own, ...change } });
  const preview = pageText({ pages }, kind === 'default' ? ('' as BlockKind) : kind, '203.0.113.7');
  const save = (e: FormEvent) => { e.preventDefault(); actions.save({ pages, redirect_url: redirect.trim() || null }, 'Block page saved'); };

  return (
    <form className="stack" onSubmit={save}>
      <section className="card stack">
        <h2>What blocked visitors read</h2>
        <label>Message for
          <select value={kind} onChange={(e) => setKind(e.target.value as PageKind)}>
            {KINDS.map((k) => <option key={k} value={k}>{k === 'default' ? 'Everyone (unless set below)' : `Blocked by ${KIND_LABEL[k].toLowerCase()}`}{k !== 'default' && (pages[k]?.title || pages[k]?.message) ? ', own text' : ''}</option>)}
          </select>
        </label>
        <label>Heading<input maxLength={120} value={own.title || ''} placeholder={fallback.title} onChange={(e) => edit({ title: e.target.value })} /></label>
        <label>Text<textarea rows={4} maxLength={1000} value={own.message || ''} placeholder={fallback.message} onChange={(e) => edit({ message: e.target.value })} /></label>
        <p className="muted small" style={{ margin: 0 }}>Write {'{ip}'} to show the visitor their own address, so they can send it to you.</p>
        <div aria-label="Preview" style={{ border: '1px solid var(--border)', borderRadius: 10, padding: 24, maxWidth: 460 }}>
          <strong style={{ fontSize: 20 }}>{preview.title}</strong>
          <p style={{ marginBottom: 0, whiteSpace: 'pre-line', overflowWrap: 'anywhere' }}>{preview.message}</p>
        </div>
      </section>
      <section className="card stack">
        <h2>Or send them somewhere else</h2>
        <label>Send every blocked visitor to (optional)
          <input type="url" pattern="https://.*" title="Start with https://" placeholder="https://example.com/sorry" value={redirect} onChange={(e) => setRedirect(e.target.value)} />
        </label>
        <p className="muted small" style={{ margin: 0 }}>Leave empty to show the text above. A rule with its own address uses that one.</p>
      </section>
      <div><button type="submit" className="button primary" disabled={actions.busy}>Save</button></div>
    </form>
  );
}
