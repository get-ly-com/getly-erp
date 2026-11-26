import Link from 'next/link';
import { useRouter } from 'next/router';
import { useEffect, useState } from 'react';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';

// "Ready-made templates" panel at the foot of every module page (AppShell).
// It finds the module from the page address (the longest module path that matches)
// and lists that module's templates for the company's trade, with copy and a link
// to the full Templates page for editing.

type Tpl = { module: string; module_name: string; path: string | null; kind: string; key: string; title: string; body: Record<string, unknown>; saved: boolean; source: string };

const cache = new Map<string, Promise<Tpl[]>>();
const load = (tenant: string) => {
  if (!cache.has(tenant)) {
    cache.set(tenant, rpc<{ items: Tpl[] }>('core', 'templates_page').then((p) => p?.items || []).catch(() => { cache.delete(tenant); return []; }));
  }
  return cache.get(tenant)!;
};

const KIND: Record<string, string> = { email: 'Email', sms: 'Text', document: 'Document', checklist: 'Checklist', workflow: 'Workflow', report: 'Report' };

function asText(t: Tpl) {
  const lines = [t.title, ''];
  for (const [k, v] of Object.entries(t.body)) {
    if (Array.isArray(v)) lines.push(...v.map((x) => `- ${typeof x === 'string' ? x.replace(/_/g, ' ') : JSON.stringify(x)}`), '');
    else if (typeof v === 'string') lines.push(k === 'subject' ? `Subject: ${v}` : v, '');
  }
  return lines.join('\n').trim();
}

export default function ModuleTemplates({ tenantId }: { tenantId: string }) {
  const { pathname, asPath } = useRouter();
  const [items, setItems] = useState<Tpl[] | null>(null);
  const [open, setOpen] = useState(false);
  const [shown, setShown] = useState<string | null>(null);

  useEffect(() => {
    if (!tenantId) return;
    let live = true;
    load(tenantId).then((rows) => { if (live) setItems(rows); });
    return () => { live = false; };
  }, [tenantId]);
  useEffect(() => { setOpen(false); setShown(null); }, [pathname]);

  if (!items || pathname.startsWith('/dashboard/templates')) return null;
  const path = asPath.split(/[?#]/)[0];
  let best = '';
  for (const t of items) {
    const p = t.path || '';
    if (p.length > best.length && (path === p || path.startsWith(`${p}/`))) best = p;
  }
  if (!best || best === '/dashboard') return null;
  const mine = items.filter((t) => t.path === best);
  if (!mine.length) return null;
  const { module, module_name } = mine[0];
  const ownCount = mine.filter((t) => t.source !== 'base').length;

  const copy = async (t: Tpl) => {
    try { await navigator.clipboard.writeText(asText(t)); toast.success('Copied'); }
    catch { toast.error('Your browser blocked copying. Open it on the Templates page instead.'); }
  };

  return (
    <section className="card" aria-label={`Ready-made templates for ${module_name}`} style={{ marginTop: 24 }}>
      <div style={{ display: 'flex', justifyContent: 'space-between', alignItems: 'center', gap: 12, flexWrap: 'wrap' }}>
        <div>
          <strong>Ready-made templates for {module_name}</strong>
          <p className="muted small" style={{ margin: '2px 0 0' }}>
            {mine.length} ready{ownCount ? `, ${ownCount} written for your trade or sector` : ''}. Copy one, or edit it on the Templates page.
          </p>
        </div>
        <div style={{ display: 'flex', gap: 6 }}>
          <button type="button" className="small ghost" aria-expanded={open} onClick={() => setOpen(!open)}>{open ? 'Hide' : 'Show templates'}</button>
          <Link className="small ghost button" href={`/dashboard/templates?module=${encodeURIComponent(module)}`}>All and edit</Link>
        </div>
      </div>
      {open && (
        <ul style={{ listStyle: 'none', margin: '12px 0 0', padding: 0, display: 'grid', gap: 6 }}>
          {mine.map((t) => {
            const id = `${t.kind}/${t.key}`;
            return (
              <li key={id} style={{ borderTop: '1px solid var(--border)', paddingTop: 6 }}>
                <div style={{ display: 'flex', justifyContent: 'space-between', alignItems: 'center', gap: 8, flexWrap: 'wrap' }}>
                  <button type="button" className="ghost small" aria-expanded={shown === id} onClick={() => setShown(shown === id ? null : id)} style={{ textAlign: 'left' }}>
                    {t.title}
                  </button>
                  <span style={{ display: 'flex', gap: 6, alignItems: 'center' }}>
                    <span className="badge">{KIND[t.kind] || t.kind.replace(/_/g, ' ')}</span>
                    {t.saved && <span className="badge approved">Our version</span>}
                    <button type="button" className="small ghost" onClick={() => copy(t)}>Copy</button>
                  </span>
                </div>
                {shown === id && <pre className="small" style={{ whiteSpace: 'pre-wrap', margin: '6px 0 0', fontFamily: 'inherit' }}>{asText(t)}</pre>}
              </li>
            );
          })}
        </ul>
      )}
    </section>
  );
}
