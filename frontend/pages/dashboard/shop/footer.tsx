import { FormEvent, useCallback, useEffect, useState } from 'react';
import AppShell, { useAccount } from '@/components/AppShell';
import ErrorNotice from '@/components/ErrorNotice';
import Icon from '@/components/Icon';
import ShopNav from '@/components/ShopNav';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import s from '@/styles/shop.module.css';
import c from '@/styles/storeChrome.module.css';

export default function ShopFooter() {
  return <AppShell><FooterApp /></AppShell>;
}

type Social = { platform: 'twitter' | 'instagram' | 'facebook' | 'linkedin' | 'youtube' | 'tiktok'; url: string };
type FooterColumn = { title: string; links: { text: string; url: string }[] };
type FooterData = { about: string; social: Social[]; columns: FooterColumn[]; copyright: string };

const platforms = ['twitter', 'instagram', 'facebook', 'linkedin', 'youtube', 'tiktok'] as const;
const platformLabels: Record<string, string> = {
  twitter: 'Twitter',
  instagram: 'Instagram',
  facebook: 'Facebook',
  linkedin: 'LinkedIn',
  youtube: 'YouTube',
  tiktok: 'TikTok',
};

function FooterApp() {
  const account = useAccount();
  const canEdit = !!account?.canEdit;
  const [data, setData] = useState<FooterData | null>(null);
  const [form, setForm] = useState<FooterData | null>(null);
  const [error, setError] = useState('');
  const [problem, setProblem] = useState('');
  const { busy, run } = useSubmit();

  const load = useCallback(async () => {
    try {
      const result = await rpc('commerce', 'get_footer');
      setData(result);
      setForm(result);
      setError('');
    } catch (err: any) {
      setError(err.message);
    }
  }, []);
  useEffect(() => { load(); }, [load]);

  const submit = (event: FormEvent) => {
    event.preventDefault();
    return run(async () => {
      setProblem('');
      try {
        const result = await rpc('commerce', 'save_footer', { p_data: form });
        setData(result);
        setForm(result);
        toast.success('Footer saved', { detail: 'Your shop footer has been updated' });
      } catch (err: any) {
        setProblem(err.message);
      }
    });
  };

  const updateAbout = (value: string) => setForm((f) => f ? { ...f, about: value } : null);
  const updateCopyright = (value: string) => setForm((f) => f ? { ...f, copyright: value } : null);

  const addSocial = () => {
    setForm((f) => f ? { ...f, social: [...f.social, { platform: 'twitter', url: '' }] } : null);
  };
  const removeSocial = (index: number) => {
    setForm((f) => f ? { ...f, social: f.social.filter((_, i) => i !== index) } : null);
  };
  const updateSocial = (index: number, platform: Social['platform'], url: string) => {
    setForm((f) => f ? {
      ...f,
      social: f.social.map((s, i) => i === index ? { platform, url } : s)
    } : null);
  };

  const addColumn = () => {
    if (!form || form.columns.length >= 3) return;
    setForm((f) => f ? { ...f, columns: [...f.columns, { title: '', links: [] }] } : null);
  };
  const removeColumn = (index: number) => {
    setForm((f) => f ? { ...f, columns: f.columns.filter((_, i) => i !== index) } : null);
  };
  const updateColumn = (index: number, title: string) => {
    setForm((f) => f ? {
      ...f,
      columns: f.columns.map((col, i) => i === index ? { ...col, title } : col)
    } : null);
  };

  const addLink = (colIndex: number) => {
    setForm((f) => f ? {
      ...f,
      columns: f.columns.map((col, i) => i === colIndex ? { ...col, links: [...col.links, { text: '', url: '' }] } : col)
    } : null);
  };
  const removeLink = (colIndex: number, linkIndex: number) => {
    setForm((f) => f ? {
      ...f,
      columns: f.columns.map((col, i) => i === colIndex ? {
        ...col,
        links: col.links.filter((_, li) => li !== linkIndex)
      } : col)
    } : null);
  };
  const updateLink = (colIndex: number, linkIndex: number, text: string, url: string) => {
    setForm((f) => f ? {
      ...f,
      columns: f.columns.map((col, i) => i === colIndex ? {
        ...col,
        links: col.links.map((link, li) => li === linkIndex ? { text, url } : link)
      } : col)
    } : null);
  };

  const head = (
    <div className="page-head">
      <div>
        <h1>Shop footer</h1>
        <p className="muted">About text, social links, link columns, and copyright notice.</p>
      </div>
    </div>
  );

  if (error) return <div className="stack"><ShopNav />{head}<ErrorNotice title="Footer didn't load" message={error} onRetry={load} /></div>;
  if (!data || !form) return <div className="stack"><ShopNav />{head}<SkeletonTable rows={6} columns={2} /></div>;

  return (
    <div className="stack">
      <ShopNav />
      {head}
      <form onSubmit={submit} className="card">
        <div className="grid">
          {/* About */}
          <div>
            <label htmlFor="about">About the shop</label>
            <textarea
              id="about"
              value={form.about || ''}
              onChange={(e) => updateAbout(e.target.value)}
              placeholder="Tell customers about your business"
              rows={4}
              maxLength={1000}
              disabled={!canEdit || busy}
            />
            <small className="muted">{(form.about || '').length} / 1000 characters</small>
          </div>

          {/* Copyright */}
          <div>
            <label htmlFor="copyright">Copyright notice</label>
            <input
              id="copyright"
              type="text"
              value={form.copyright || ''}
              onChange={(e) => updateCopyright(e.target.value)}
              placeholder="© 2024 Your shop name"
              maxLength={200}
              disabled={!canEdit || busy}
            />
            <small className="muted">{(form.copyright || '').length} / 200 characters</small>
          </div>
        </div>

        {/* Social Links */}
        <div className={s.title}>
          <span>Social links</span>
          {form.social.length < 6 && canEdit && (
            <button type="button" className="btn btn-s" onClick={addSocial} disabled={busy}>
              <Icon name="plus" size={16} /> Add social link
            </button>
          )}
        </div>
        {form.social.length === 0 ? (
          <p className="muted">No social links yet. Add some to help customers connect.</p>
        ) : (
          <div className="stack-s">
            {form.social.map((social, idx) => (
              <div key={idx} className="grid" style={{ gridTemplateColumns: '150px 1fr auto' }}>
                <select
                  value={social.platform}
                  onChange={(e) => updateSocial(idx, e.target.value as Social['platform'], social.url)}
                  disabled={!canEdit || busy}
                >
                  {platforms.map((p) => (
                    <option key={p} value={p}>{platformLabels[p]}</option>
                  ))}
                </select>
                <input
                  type="url"
                  value={social.url}
                  onChange={(e) => updateSocial(idx, social.platform, e.target.value)}
                  placeholder="https://..."
                  disabled={!canEdit || busy}
                />
                {canEdit && (
                  <button type="button" className="btn btn-s btn-ghost" onClick={() => removeSocial(idx)} disabled={busy}>
                    <Icon name="trash-2" size={16} />
                  </button>
                )}
              </div>
            ))}
          </div>
        )}

        {/* Custom Columns */}
        <div className={s.title}>
          <span>Link columns</span>
          <span className="muted">{form.columns.length} / 3</span>
          {form.columns.length < 3 && canEdit && (
            <button type="button" className="btn btn-s" onClick={addColumn} disabled={busy}>
              <Icon name="plus" size={16} /> Add column
            </button>
          )}
        </div>
        {form.columns.length === 0 ? (
          <p className="muted">No link columns yet. Create sections to organize your footer links.</p>
        ) : (
          <div className="stack-s">
            {form.columns.map((column, colIdx) => (
              <div key={colIdx} className="card" style={{ padding: 'var(--s-3)' }}>
                <div style={{ display: 'flex', gap: '8px', alignItems: 'baseline', marginBottom: 'var(--s-2)' }}>
                  <input
                    type="text"
                    value={column.title}
                    onChange={(e) => updateColumn(colIdx, e.target.value)}
                    placeholder="Column title (e.g., Company)"
                    maxLength={50}
                    disabled={!canEdit || busy}
                    style={{ flex: 1 }}
                  />
                  {canEdit && (
                    <button type="button" className="btn btn-s btn-ghost" onClick={() => removeColumn(colIdx)} disabled={busy} title="Delete column">
                      <Icon name="trash-2" size={16} />
                    </button>
                  )}
                </div>

                {/* Links within column */}
                {column.links.length === 0 ? (
                  <p className="muted" style={{ fontSize: 'var(--text-sm)', margin: 0 }}>No links in this column yet.</p>
                ) : (
                  <div className="stack-s" style={{ marginBottom: 'var(--s-2)' }}>
                    {column.links.map((link, linkIdx) => (
                      <div key={linkIdx} className="grid" style={{ gridTemplateColumns: '1fr 1fr auto', gap: '8px' }}>
                        <input
                          type="text"
                          value={link.text}
                          onChange={(e) => updateLink(colIdx, linkIdx, e.target.value, link.url)}
                          placeholder="Link text"
                          disabled={!canEdit || busy}
                        />
                        <input
                          type="url"
                          value={link.url}
                          onChange={(e) => updateLink(colIdx, linkIdx, link.text, e.target.value)}
                          placeholder="https://..."
                          disabled={!canEdit || busy}
                        />
                        {canEdit && (
                          <button type="button" className="btn btn-s btn-ghost" onClick={() => removeLink(colIdx, linkIdx)} disabled={busy}>
                            <Icon name="trash-2" size={16} />
                          </button>
                        )}
                      </div>
                    ))}
                  </div>
                )}

                {canEdit && (
                  <button type="button" className="btn btn-s btn-ghost" onClick={() => addLink(colIdx)} disabled={busy} style={{ padding: '4px 8px' }}>
                    <Icon name="plus" size={14} /> Add link
                  </button>
                )}
              </div>
            ))}
          </div>
        )}

        {problem && (
          <div className="notice notice-error">
            <strong>Error:</strong> {problem}
          </div>
        )}

        {canEdit && (
          <button type="submit" className="btn btn-primary" disabled={busy}>
            {busy ? 'Saving...' : 'Save footer'}
          </button>
        )}
      </form>
    </div>
  );
}
