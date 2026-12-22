import { useState } from 'react';
import { toast } from '@/components/Toast';
import type { ShieldActions } from '@/components/shield/ShieldScreen';
import { Settings } from '@/lib/shieldScreen';

export default function ShieldSite({ settings, actions, onNewKey }: { settings: Settings; actions: ShieldActions; onNewKey: () => void }) {
  const [domains, setDomains] = useState(settings.domains.join('\n'));
  const origin = typeof window === 'undefined' ? '' : window.location.origin;
  const line = `<script src="${origin}/embed/shield.js" data-site="${settings.site_key}"></script>`;
  const copy = () => navigator.clipboard.writeText(line).then(() => toast.success('Copied'), () => toast.error('Copy didn’t work. Select the text and copy it.'));
  const ready = settings.site_key && settings.domains.length > 0;

  return (
    <div className="stack">
      <section className="card stack">
        <h2>1. Your website</h2>
        <label>Website domains (one per line; sub-domains are included)
          <textarea rows={3} value={domains} placeholder="yourshop.com" onChange={(e) => setDomains(e.target.value)} />
        </label>
        <div><button type="button" className="button primary" disabled={actions.busy}
          onClick={() => actions.save({ domains: domains.split(/[\s,]+/).filter(Boolean) }, 'Website saved')}>Save</button></div>
      </section>
      <section className="card stack">
        <h2>2. Paste one line</h2>
        {!ready ? <p className="muted">Save your website domain first and your line appears here.</p> : <>
          <p>Put this inside the <code>&lt;head&gt;</code> of your website’s main template, so it is on every page.</p>
          <textarea readOnly rows={3} value={line} aria-label="Line to paste" onFocus={(e) => e.target.select()} style={{ fontFamily: 'monospace' }} />
          <div className="row" style={{ gap: 8, flexWrap: 'wrap' }}>
            <button type="button" className="button primary" onClick={copy}>Copy</button>
            <button type="button" className="button ghost" disabled={actions.busy} onClick={onNewKey}>Make a new key</button>
          </div>
        </>}
        <p className="muted small">On your own website the check runs in the visitor’s browser, so it stops ordinary visitors but not someone who switches scripts off.
          Your ErpJoy shop, forms, booking, chat and landing pages are checked on our server and don’t need this line.</p>
      </section>
    </div>
  );
}
