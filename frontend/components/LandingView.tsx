import { CSSProperties, FormEvent, useState } from 'react';
import Icon from '@/components/Icon';
import { FORM_FIELDS, FormField, PageBlock } from '@/lib/marketing';
import p from '@/styles/portal.module.css';

// One landing page, drawn the same way on the public page and in the builder's preview.
// onSubmit is left out in the preview, so the form there can't create a lead.

export type LandingPage = { title: string; description?: string | null; blocks: PageBlock[]; thanks: string; company: string; button_color?: string; address?: string | null };

const paragraphs = (text?: string) => (text || '').split(/\n\s*\n/).map((t) => t.trim()).filter(Boolean);

export type WebExperience = { id: string; headline?: string | null; text?: string | null; button?: string | null; url?: string | null; first_name?: string | null };

export default function LandingView({ page, onSubmit, experience, onCta }: { page: LandingPage; onSubmit?: (values: Record<string, string | boolean>) => Promise<string>; experience?: WebExperience | null; onCta?: () => void }) {
  const style = { '--lp-accent': page.button_color || undefined } as CSSProperties;
  const hasForm = page.blocks.some((b) => b.type === 'form');
  return (
    <div className={p.lp} style={style}>
      <header className={p.lpTop}>
        <div className={p.lpLogo} aria-hidden="true">{(page.company || '?').trim().charAt(0).toUpperCase()}</div>
        <strong>{page.company}</strong>
      </header>
      {page.blocks.map((block, i) => {
        if (block.type === 'hero') {
          // A matching experience swaps the banner for this visitor
          const first = page.blocks.findIndex((b) => b.type === 'hero') === i;
          const x = first ? experience : null;
          const fill = (v?: string | null) => (v || '').replace(/\{\{first_name\}\}/g, x?.first_name || 'there');
          const heading = x?.headline ? fill(x.headline) : block.heading || page.title;
          const text = x?.text ? fill(x.text) : block.text;
          const button = x?.button || block.button;
          return (
            <section key={i} className={`${p.hero} ${block.image ? '' : p.heroOnly}`}>
              <div>
                <h1>{heading}</h1>
                {text && <p>{text}</p>}
                {x?.url && button ? <a className={p.cta} href={x.url} onClick={onCta}>{button}</a>
                  : button && hasForm && <a className={p.cta} href="#signup" onClick={x ? onCta : undefined}>{button}</a>}
              </div>
              {/* eslint-disable-next-line @next/next/no-img-element */}
              {block.image && <img src={block.image} alt="" />}
            </section>
          );
        }
        if (block.type === 'text') {
          return (
            <section key={i} className={p.section}>
              {block.heading && <h2>{block.heading}</h2>}
              {paragraphs(block.text).map((t, n) => <p key={n}>{t}</p>)}
            </section>
          );
        }
        if (block.type === 'image') {
          // eslint-disable-next-line @next/next/no-img-element
          return block.image ? <section key={i} className={p.section}><img src={block.image} alt={block.alt || ''} /></section> : null;
        }
        if (block.type === 'features' || block.type === 'steps') {
          if (!block.items?.length) return null;
          return (
            <section key={i} className={p.wide}>
              {block.heading && <h2>{block.heading}</h2>}
              <div className={p.grid}>
                {block.items.map((it, n) => (
                  <div key={n} className={p.tile}>
                    {block.type === 'steps' && <div className={p.stepNo}>{n + 1}</div>}
                    <h3>{it.title}</h3>
                    {it.text && <p>{it.text}</p>}
                  </div>
                ))}
              </div>
            </section>
          );
        }
        if (block.type === 'proof') {
          // Only real quotes the owner added are shown; an empty block shows its prompt in the builder only
          const quotes = (block.items || []).filter((it) => it.title?.trim());
          if (!quotes.length) return onSubmit ? null : <section key={i} className={p.wide}><div className={p.proofHint}>{block.text || 'Add real quotes from customers here.'} (Hidden until you add one.)</div></section>;
          return (
            <section key={i} className={p.wide}>
              {block.heading && <h2>{block.heading}</h2>}
              <div className={p.grid}>
                {quotes.map((it, n) => <figure key={n} className={`${p.tile} ${p.quote}`}><blockquote>“{it.title}”</blockquote>{it.text && <figcaption>{it.text}</figcaption>}</figure>)}
              </div>
            </section>
          );
        }
        if (block.type === 'faq') {
          if (!block.items?.length) return null;
          return (
            <section key={i} className={p.faq}>
              {block.heading && <h2>{block.heading}</h2>}
              {block.items.map((it, n) => <details key={n}><summary>{it.title}</summary>{paragraphs(it.text).map((t, k) => <p key={k}>{t}</p>)}</details>)}
            </section>
          );
        }
        if (block.type === 'cta') {
          return (
            <section key={i} className={p.band}>
              <div className={p.bandIn}>
                {block.heading && <h2>{block.heading}</h2>}
                {block.text && <p>{block.text}</p>}
                {block.button && hasForm && <a className={p.cta} href="#signup">{block.button}</a>}
              </div>
            </section>
          );
        }
        if (block.type !== 'form') return null;
        return <SignupForm key={i} block={block} thanks={page.thanks} onSubmit={onSubmit} />;
      })}
      <footer className={p.lpFoot}>{page.company}{page.address ? ` · ${page.address}` : ''}</footer>
    </div>
  );
}

const TYPES: Record<FormField, string> = { name: 'text', email: 'email', phone: 'tel', company: 'text', message: 'text' };
const AUTO: Record<FormField, string> = { name: 'name', email: 'email', phone: 'tel', company: 'organization', message: 'off' };

function SignupForm({ block, thanks, onSubmit }: { block: Extract<PageBlock, { type: 'form' }>; thanks: string; onSubmit?: (values: Record<string, string | boolean>) => Promise<string> }) {
  const fields = FORM_FIELDS.filter((f) => f.key === 'email' || (block.fields || []).includes(f.key));
  const [values, setValues] = useState<Record<string, string | boolean>>({});
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState('');
  const [done, setDone] = useState('');

  const submit = async (e: FormEvent) => {
    e.preventDefault();
    if (!onSubmit || busy) return;
    setBusy(true);
    setError('');
    try {
      setDone(await onSubmit(values));
    } catch (err: any) {
      setError(err.message || 'That didn’t go through. Please try again.');
    } finally {
      setBusy(false);
    }
  };

  return (
    <section className={p.formWrap} id="signup">
      <div className={p.formCard}>
        {done ? (
          <div className={p.thanks} role="status">
            <span><Icon name="check" size={26} /></span>
            <h2>You’re all set</h2>
            <p className="muted" style={{ margin: 0 }}>{done || thanks}</p>
          </div>
        ) : (
          <form onSubmit={submit} style={{ display: 'grid', gap: 14 }}>
            {block.heading && <h2>{block.heading}</h2>}
            {fields.map((f) => (
              <label key={f.key}>{f.label}{f.key === 'email' ? '' : ' (optional)'}
                {f.key === 'message'
                  ? <textarea rows={3} maxLength={4000} value={String(values[f.key] || '')} onChange={(e) => setValues({ ...values, [f.key]: e.target.value })} />
                  : <input type={TYPES[f.key]} autoComplete={AUTO[f.key]} required={f.key === 'email'} aria-required={f.key === 'email' || undefined} maxLength={f.key === 'email' ? 254 : 200}
                      value={String(values[f.key] || '')} onChange={(e) => setValues({ ...values, [f.key]: e.target.value })} />}
              </label>
            ))}
            {block.consent && (
              <label className={p.consent}>
                <input type="checkbox" checked={Boolean(values.consent)} onChange={(e) => setValues({ ...values, consent: e.target.checked })} />
                <span>{block.consent}</span>
              </label>
            )}
            {error && <p className="error" role="alert">{error}</p>}
            <button className={p.cta} disabled={busy || !onSubmit} aria-busy={busy || undefined} title={onSubmit ? undefined : 'This is a preview'}>{busy ? 'Sending…' : block.button || 'Send'}</button>
          </form>
        )}
      </div>
    </section>
  );
}
