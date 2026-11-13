import Link from 'next/link';
import { useRouter } from 'next/router';
import { useCallback, useEffect, useState } from 'react';
import { PageHead } from '@/components/AccountingKit';
import AppShell, { useAccount } from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import Icon from '@/components/Icon';
import MarketingNav from '@/components/MarketingNav';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';
import { dayText, pctText } from '@/lib/marketing';
import useSubmit from '@/lib/useSubmit';
import m from '@/styles/marketing.module.css';

export default function LandingPages() {
  return <AppShell><PagesApp /></AppShell>;
}

type Row = { id: string; slug: string; title: string; status: string; views: number; leads: number; visitors: number; utm_campaign: string | null; updated_at: string; published_at: string | null };

const STARTER = [
  { type: 'hero', heading: 'Say what you offer in one line', text: 'One or two sentences on why it matters to the person reading.', button: 'Get started' },
  { type: 'text', heading: 'Why people choose us', text: 'A short paragraph or two. Keep it plain and specific.' },
  { type: 'form', heading: 'Tell us where to reach you', fields: ['name', 'email', 'company'], button: 'Send', consent: 'Email me news and offers. You can unsubscribe at any time.' }
];

function PagesApp() {
  const router = useRouter();
  const account = useAccount();
  const canEdit = account?.canEdit !== false;
  const [rows, setRows] = useState<Row[] | null>(null);
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();

  const load = useCallback(async () => {
    try {
      const data = await rpc<{ pages: Row[]; url: string }>('marketing', 'page_list');
      setRows(data.pages);
      setError('');
    } catch (err: any) { setError(err.message); }
  }, []);
  useEffect(() => { load(); }, [load]);

  const create = () => run(async () => {
    try {
      const slug = `page-${Math.random().toString(36).slice(2, 8)}`;
      const id = await rpc<string>('marketing', 'save_page', { p_id: null, p_data: { title: 'New landing page', slug, blocks: STARTER } });
      router.push(`/saas/marketing/page/${id}`);
    } catch (err: any) { toast.error('Couldn’t start a page', { detail: err.message }); }
  });

  const head = (
    <PageHead title="Landing pages" line="A simple page with a sign-up form. Every sign-up becomes a lead in your CRM, with the campaign that brought them.">
      {canEdit && <button className="primary" onClick={create} disabled={busy}>New landing page</button>}
    </PageHead>
  );

  if (error) return <div className="stack"><MarketingNav />{head}<div className="card"><EmptyState icon="error" title="Pages didn’t load" line={error} action={{ label: 'Try again', onClick: load }} /></div></div>;
  if (!rows) return <div className="stack"><MarketingNav />{head}<SkeletonTable rows={3} columns={5} /></div>;

  return (
    <div className="stack">
      <MarketingNav />
      {head}
      {rows.length === 0 ? (
        <div className="card"><EmptyState icon="lead" title="No landing pages yet" line="Make one for an ad, an event or a social post. It takes a couple of minutes."
          action={canEdit ? { label: 'New landing page', onClick: create } : undefined} /></div>
      ) : (
        <div className="card table-wrap">
          <table>
            <thead><tr><th>Page</th><th>Status</th><th className="num">Visitors</th><th className="num">Sign-ups</th><th className="num">Sign-up rate</th><th /></tr></thead>
            <tbody>
              {rows.map((row) => (
                <tr key={row.id}>
                  <td className="wrap"><Link href={`/saas/marketing/page/${row.id}`}><strong>{row.title}</strong></Link><div className="muted small">/lp/{row.slug}{row.utm_campaign ? ` · tag ${row.utm_campaign}` : ''}</div></td>
                  <td><span className={`badge ${row.status === 'published' ? 'active' : 'draft'}`}>{row.status === 'published' ? 'Live' : 'Draft'}</span>
                    <div className="muted small">{row.status === 'published' ? `Since ${dayText(row.published_at)}` : `Edited ${dayText(row.updated_at)}`}</div></td>
                  <td className="num">{row.visitors}</td>
                  <td className="num">{row.leads}</td>
                  <td className="num">{pctText(row.leads, row.visitors)}</td>
                  <td className="row-actions">
                    {row.status === 'published' && <a className="button small ghost" href={`/lp/${row.slug}`} target="_blank" rel="noreferrer"><Icon name="external" size={14} /> Open</a>}
                    <Link className="button small" href={`/saas/marketing/page/${row.id}`}>Edit</Link>
                  </td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      )}
      <p className={m.hint}>Add utm tags to the links you share (for example ?utm_source=linkedin&amp;utm_campaign=spring) and the attribution report shows which ones lead to sales.</p>
    </div>
  );
}
