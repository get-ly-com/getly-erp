import { useEffect, useState } from 'react';
import { rpc } from '@/lib/db';
import { toast } from '@/components/Toast';

// Shop > Channels: the shop's product feed links for Google, Meta and TikTok (see pages/api/shop/feed/[slug].ts)
const CHANNELS = [
  { name: 'Google Shopping', where: 'Merchant Center > Products > Add products > Add from a file > Enter a link to your file', format: 'xml' },
  { name: 'Facebook and Instagram', where: 'Commerce Manager > Catalogue > Data sources > Add items > Data feed > Scheduled feed', format: 'xml' },
  { name: 'TikTok Shop', where: 'TikTok Ads Manager > Assets > Catalogues > Add products > Data feed > Scheduled feed', format: 'xml' },
  { name: 'Spreadsheet (CSV)', where: 'For other channels or tools that read a CSV file', format: 'csv' }
];

export default function ProductFeedsCard() {
  const [slug, setSlug] = useState('');
  const [origin, setOrigin] = useState('');
  const [problem, setProblem] = useState('');
  useEffect(() => {
    setOrigin(window.location.origin);
    rpc('commerce', 'get_settings').then((s: any) => setSlug(s?.slug || '')).catch((err: any) => setProblem(err.message));
  }, []);
  const link = (format: string) => `${origin}/api/shop/feed/${slug}${format === 'csv' ? '?format=csv' : ''}`;
  const copy = (text: string) => navigator.clipboard?.writeText(text).then(() => toast.success('Link copied'), () => toast.error('Copy didn’t work. Select the link and copy it.'));

  return (
    <section className="card" aria-labelledby="feeds-title">
      <h2 id="feeds-title">Product feeds</h2>
      <p className="muted" style={{ marginTop: 0 }}>Show your products in Google Shopping, Facebook and Instagram shops, and TikTok. Each channel checks the link on a schedule, so prices, sales and stock stay up to date by themselves.</p>
      {problem ? <p className="muted">{problem}</p> : !slug ? (
        <p className="muted">Turn on your online shop in Shop &gt; Settings first. Then your feed links appear here.</p>
      ) : (
        <div className="table-wrap">
          <table>
            <thead><tr><th>Channel</th><th>Where to paste the link</th><th /></tr></thead>
            <tbody>
              {CHANNELS.map((c) => (
                <tr key={c.name}>
                  <td><strong>{c.name}</strong></td>
                  <td className="small">{c.where}<div className="muted" style={{ wordBreak: 'break-all' }}>{link(c.format)}</div></td>
                  <td><button type="button" className="small" onClick={() => copy(link(c.format))}>Copy link</button></td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      )}
      <p className="muted small" style={{ marginBottom: 0 }}>Products need a photo to be listed. Products with options list each option separately. <a href={slug ? link('xml') : undefined} target="_blank" rel="noreferrer">Open the feed</a></p>
    </section>
  );
}
