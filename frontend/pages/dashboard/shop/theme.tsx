import { FormEvent, useCallback, useEffect, useState } from 'react';
import AppShell, { useAccount } from '@/components/AppShell';
import ErrorNotice from '@/components/ErrorNotice';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import ShopNav from '@/components/ShopNav';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import s from '@/styles/shop.module.css';

export default function ShopTheme() {
  return <AppShell><ThemeApp /></AppShell>;
}

const toForm = (theme: any) => ({
  id: theme.id || '',
  name: theme.name || 'My Theme',
  primary_color: theme.colors?.primary || '#000000',
  secondary_color: theme.colors?.secondary || '#FFFFFF',
  accent_color: theme.colors?.accent || '#0066CC',
  text_color: theme.colors?.text || '#333333',
  background_color: theme.colors?.background || '#FFFFFF',
  font_family: theme.fonts?.family || 'system-ui',
  font_size_base: theme.fonts?.baseSize || 16,
  logo_url: theme.logo_url || '',
  favicon_url: theme.favicon_url || ''
});

function ThemeApp() {
  const account = useAccount();
  const canEdit = !!account?.canEdit;
  const [theme, setTheme] = useState<any>(null);
  const [form, setForm] = useState<any>(null);
  const [error, setError] = useState('');
  const [problem, setProblem] = useState('');
  const { busy, run } = useSubmit();
  const set = (key: string, value: any) => setForm((current: any) => ({ ...current, [key]: value }));

  const load = useCallback(async () => {
    try {
      const result = await rpc('commerce', 'get_theme');
      setTheme(result);
      setForm(toForm(result));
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
        const result = await rpc('commerce', 'save_theme', {
          p_data: {
            id: form.id,
            name: form.name,
            colors: {
              primary: form.primary_color,
              secondary: form.secondary_color,
              accent: form.accent_color,
              text: form.text_color,
              background: form.background_color
            },
            fonts: {
              family: form.font_family,
              baseSize: parseInt(form.font_size_base)
            },
            logo_url: form.logo_url,
            favicon_url: form.favicon_url
          }
        });
        setTheme(result);
        setForm(toForm(result));
        toast.success('Theme saved', { detail: 'Your shop theme has been updated' });
      } catch (err: any) {
        setProblem(err.message);
      }
    });
  };

  const head = (
    <div className="page-head">
      <div>
        <h1>Shop theme</h1>
        <p className="muted">Customize your shop's colors, fonts, and branding.</p>
      </div>
    </div>
  );

  if (error) return <div className="stack"><ShopNav />{head}<ErrorNotice title="Theme didn't load" message={error} onRetry={load} /></div>;
  if (!theme || !form) return <div className="stack"><ShopNav />{head}<SkeletonTable rows={8} columns={2} /></div>;

  return (
    <div className="stack">
      <ShopNav />
      {head}

      <form onSubmit={submit} className="stack">
        <fieldset disabled={!canEdit} style={{ border: 0, padding: 0, margin: 0 }} className="stack">
          <section className="card">
            <h3 className={s.title}>Theme Name</h3>
            <input
              type="text"
              placeholder="My Custom Theme"
              value={form.name}
              onChange={(e) => set('name', e.target.value)}
              required
            />
          </section>

          <section className="card">
            <h3 className={s.title}>Colors</h3>
            <div style={{ display: 'grid', gridTemplateColumns: '1fr 1fr', gap: '1rem' }}>
              <div>
                <label>Primary Color</label>
                <div style={{ display: 'flex', gap: '0.5rem', alignItems: 'center' }}>
                  <input
                    type="color"
                    value={form.primary_color}
                    onChange={(e) => set('primary_color', e.target.value)}
                    style={{ width: '50px', height: '50px', cursor: 'pointer' }}
                  />
                  <input
                    type="text"
                    value={form.primary_color}
                    onChange={(e) => set('primary_color', e.target.value)}
                    placeholder="#000000"
                  />
                </div>
              </div>

              <div>
                <label>Secondary Color</label>
                <div style={{ display: 'flex', gap: '0.5rem', alignItems: 'center' }}>
                  <input
                    type="color"
                    value={form.secondary_color}
                    onChange={(e) => set('secondary_color', e.target.value)}
                    style={{ width: '50px', height: '50px', cursor: 'pointer' }}
                  />
                  <input
                    type="text"
                    value={form.secondary_color}
                    onChange={(e) => set('secondary_color', e.target.value)}
                    placeholder="#FFFFFF"
                  />
                </div>
              </div>

              <div>
                <label>Accent Color</label>
                <div style={{ display: 'flex', gap: '0.5rem', alignItems: 'center' }}>
                  <input
                    type="color"
                    value={form.accent_color}
                    onChange={(e) => set('accent_color', e.target.value)}
                    style={{ width: '50px', height: '50px', cursor: 'pointer' }}
                  />
                  <input
                    type="text"
                    value={form.accent_color}
                    onChange={(e) => set('accent_color', e.target.value)}
                    placeholder="#0066CC"
                  />
                </div>
              </div>

              <div>
                <label>Text Color</label>
                <div style={{ display: 'flex', gap: '0.5rem', alignItems: 'center' }}>
                  <input
                    type="color"
                    value={form.text_color}
                    onChange={(e) => set('text_color', e.target.value)}
                    style={{ width: '50px', height: '50px', cursor: 'pointer' }}
                  />
                  <input
                    type="text"
                    value={form.text_color}
                    onChange={(e) => set('text_color', e.target.value)}
                    placeholder="#333333"
                  />
                </div>
              </div>

              <div>
                <label>Background Color</label>
                <div style={{ display: 'flex', gap: '0.5rem', alignItems: 'center' }}>
                  <input
                    type="color"
                    value={form.background_color}
                    onChange={(e) => set('background_color', e.target.value)}
                    style={{ width: '50px', height: '50px', cursor: 'pointer' }}
                  />
                  <input
                    type="text"
                    value={form.background_color}
                    onChange={(e) => set('background_color', e.target.value)}
                    placeholder="#FFFFFF"
                  />
                </div>
              </div>
            </div>
          </section>

          <section className="card">
            <h3 className={s.title}>Typography</h3>
            <div style={{ display: 'grid', gridTemplateColumns: '1fr 1fr', gap: '1rem' }}>
              <div>
                <label>Font Family</label>
                <select value={form.font_family} onChange={(e) => set('font_family', e.target.value)}>
                  <option value="system-ui">System Default</option>
                  <option value="'Segoe UI', Tahoma, Geneva, Verdana, sans-serif">Segoe UI</option>
                  <option value="'Helvetica Neue', Helvetica, Arial, sans-serif">Helvetica</option>
                  <option value="Georgia, serif">Georgia</option>
                  <option value="'Courier New', monospace">Courier New</option>
                </select>
              </div>
              <div>
                <label>Base Font Size (px)</label>
                <input
                  type="number"
                  min="12"
                  max="20"
                  value={form.font_size_base}
                  onChange={(e) => set('font_size_base', e.target.value)}
                />
              </div>
            </div>
          </section>

          <section className="card">
            <h3 className={s.title}>Branding</h3>
            <div>
              <label>Logo URL</label>
              <input
                type="url"
                placeholder="https://example.com/logo.png"
                value={form.logo_url}
                onChange={(e) => set('logo_url', e.target.value)}
              />
            </div>
            <div>
              <label>Favicon URL</label>
              <input
                type="url"
                placeholder="https://example.com/favicon.ico"
                value={form.favicon_url}
                onChange={(e) => set('favicon_url', e.target.value)}
              />
            </div>
          </section>

          <section className="card" style={{
            backgroundColor: form.background_color,
            color: form.text_color,
            border: `2px solid ${form.primary_color}`
          }}>
            <h3 style={{ color: form.accent_color }}>Theme Preview</h3>
            <p>This is how your shop will look with these colors.</p>
            <div style={{
              backgroundColor: form.secondary_color,
              padding: '1rem',
              marginTop: '1rem',
              borderRadius: '4px'
            }}>
              <button style={{
                backgroundColor: form.primary_color,
                color: form.text_color,
                padding: '0.5rem 1rem',
                border: 'none',
                borderRadius: '4px',
                cursor: 'pointer'
              }}>
                Sample Button
              </button>
            </div>
          </section>

          {problem && <div className="notice" style={{ color: '#d32f2f' }}>{problem}</div>}
        </fieldset>

        <div style={{ display: 'flex', gap: '1rem', justifyContent: 'flex-end' }}>
          <button type="submit" disabled={busy} className="primary">
            {busy ? 'Saving...' : 'Save Theme'}
          </button>
        </div>
      </form>
    </div>
  );
}
