import Head from 'next/head';
import { useEffect, useState } from 'react';
import AppShell from '@/components/AppShell';
import DiscussNav from '@/components/DiscussNav';
import ErrorNotice from '@/components/ErrorNotice';
import Skeleton from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';

// Team chat settings for owners and admins: how long messages are kept, and exporting a channel.

type Settings = {
  retention_days: number | null;
  total_messages: number;
  channels: { id: string; name: string; private: boolean; archived: boolean; messages: number }[];
};

const KEEP = [
  { label: 'Forever', days: null },
  { label: '10 years', days: 3650 },
  { label: '7 years', days: 2555 },
  { label: '3 years', days: 1095 },
  { label: '1 year', days: 365 },
  { label: '6 months', days: 182 },
  { label: '90 days', days: 90 }
];

const csvCell = (v: unknown) => {
  const t = v == null ? '' : String(v);
  return /[",\n\r]/.test(t) || /^[=+\-@]/.test(t) ? `"${(/^[=+\-@]/.test(t) ? `'${t}` : t).replace(/"/g, '""')}"` : t;
};

function download(name: string, text: string, type: string) {
  const url = URL.createObjectURL(new Blob([text], { type }));
  const a = document.createElement('a');
  a.href = url; a.download = name; a.click();
  window.setTimeout(() => URL.revokeObjectURL(url), 1000);
}

export default function ChatSettings() {
  const [data, setData] = useState<Settings | null>(null);
  const [error, setError] = useState('');
  const [busy, setBusy] = useState('');

  const load = () => rpc<Settings>('discuss', 'admin_settings').then((d) => { setData(d); setError(''); }).catch((e) => setError(e.message));
  useEffect(() => { load(); }, []);

  const setKeep = async (value: string) => {
    const days = value === '' ? null : Number(value);
    if (days !== null && !window.confirm(`Messages older than ${KEEP.find((k) => k.days === days)?.label} will be cleared for everyone, every night, from tonight. This can’t be undone. Go ahead?`)) return;
    setBusy('keep');
    try { setData(await rpc<Settings>('discuss', 'set_retention', { p_days: days })); toast.success('Saved'); }
    catch (err: any) { toast.error('That wasn’t saved', { detail: err.message }); }
    finally { setBusy(''); }
  };

  const exportChannel = async (id: string, format: 'csv' | 'json') => {
    setBusy(id);
    try {
      const x = await rpc<any>('discuss', 'export_channel', { p_channel: id });
      const stamp = new Date().toISOString().slice(0, 10);
      if (format === 'json') {
        download(`${x.channel}-${stamp}.json`, JSON.stringify(x, null, 2), 'application/json');
      } else {
        const rows = [['When', 'From', 'Message', 'Reply to', 'Files'], ...(x.messages || []).map((m: any) => [m.at, m.from, m.text, m.thread_of || '', (m.files || []).join('; ')])];
        download(`${x.channel}-${stamp}.csv`, rows.map((r) => r.map(csvCell).join(',')).join('\r\n'), 'text/csv');
      }
    } catch (err: any) {
      toast.error('The export didn’t work', { detail: err.message });
    } finally {
      setBusy('');
    }
  };

  return (
    <AppShell>
      <Head><title>Chat settings • Team chat • ErpJoy</title></Head>
      <div className="stack">
        <div className="page-head">
          <div>
            <h1>Chat settings</h1>
            <p className="muted">For owners and admins: how long messages are kept, and exporting conversations.</p>
          </div>
        </div>
        <DiscussNav />
        {error && <ErrorNotice title="Chat settings didn’t open" message={error} onRetry={load} />}
        {!data && !error && <Skeleton height={160} />}
        {data && (
          <>
            <section className="card" style={{ display: 'grid', gap: 10 }}>
              <h2 style={{ margin: 0 }}>Keep messages</h2>
              <p className="muted small" style={{ margin: 0 }}>Older messages are cleared every night. Files stay in storage; only the message is cleared. {data.total_messages.toLocaleString()} messages today.</p>
              <select aria-label="Keep messages for" style={{ maxWidth: 240 }} disabled={busy === 'keep'}
                value={data.retention_days == null ? '' : String(data.retention_days)} onChange={(e) => setKeep(e.target.value)}>
                {KEEP.map((k) => <option key={k.label} value={k.days == null ? '' : String(k.days)}>{k.label}</option>)}
                {data.retention_days != null && !KEEP.some((k) => k.days === data.retention_days) && <option value={String(data.retention_days)}>{data.retention_days} days</option>}
              </select>
            </section>
            <section className="card" style={{ display: 'grid', gap: 10 }}>
              <h2 style={{ margin: 0 }}>Export a channel</h2>
              <p className="muted small" style={{ margin: 0 }}>Up to 50,000 messages, oldest first. Direct messages can only be exported by the people in them.</p>
              <table className="table">
                <thead><tr><th>Channel</th><th>Messages</th><th /></tr></thead>
                <tbody>
                  {data.channels.map((c) => (
                    <tr key={c.id}>
                      <td>#{c.name}{c.private ? ' 🔒' : ''}{c.archived ? <span className="muted small"> (archived)</span> : null}</td>
                      <td>{c.messages.toLocaleString()}</td>
                      <td style={{ textAlign: 'right', whiteSpace: 'nowrap' }}>
                        <button type="button" className="ghost small" disabled={!!busy} onClick={() => exportChannel(c.id, 'csv')}>CSV</button>{' '}
                        <button type="button" className="ghost small" disabled={!!busy} onClick={() => exportChannel(c.id, 'json')}>JSON</button>
                      </td>
                    </tr>
                  ))}
                </tbody>
              </table>
            </section>
          </>
        )}
      </div>
    </AppShell>
  );
}
