import { useEffect, useState } from 'react';
import { toast } from '@/components/Toast';
import { parseCsv } from '@/lib/csv';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';

// Shared by the fishing, aquaculture and jewellery pages: CSV uploads read into objects keyed by
// lower-case header, and the device / provider feed links (vessel tracking, water sensors, bullion rates,
// purity testers) that push readings straight into Get-ly.

export const readCsvObjects = (text: string): Record<string, string>[] => {
  const [head, ...body] = parseCsv(text);
  if (!head) return [];
  const keys = head.map((h) => h.trim().toLowerCase().replace(/[^a-z0-9]+/g, '_').replace(/^_|_$/g, ''));
  return body
    .filter((r) => r.some((c) => c.trim() !== ''))
    .map((r) => Object.fromEntries(keys.map((k, i) => [k, (r[i] || '').trim()])));
};

export function CsvPicker({ label, columns, onRows }: { label: string; columns: string; onRows: (rows: Record<string, string>[], name: string) => void }) {
  return (
    <label className="field">
      <span>{label}</span>
      <input type="file" accept=".csv,text/csv" onChange={async (e) => {
        const file = e.target.files?.[0];
        if (!file) return;
        const rows = readCsvObjects(await file.text());
        if (rows.length === 0) toast.error('That file has no rows');
        onRows(rows, file.name);
        e.target.value = '';
      }} />
      <span className="muted small">Columns: {columns}</span>
    </label>
  );
}

const FEED_HELP: Record<string, { title: string; example: string }> = {
  vms: { title: 'Vessel tracking feed', example: '[{"vessel":"REG-123","at":"2026-11-13T06:00:00Z","lat":12.5,"lon":60.1,"speed_kn":8}]' },
  water: { title: 'Water sensor feed', example: '[{"unit":"Pond 1","at":"2026-11-13T06:00:00Z","temp_c":28,"do_mg_l":6.2,"ph":7.4}]' },
  bullion: { title: 'Bullion rate feed', example: '[{"metal":"gold","karat":"22K","purity":91.6,"rate":7450}]' },
  purity: { title: 'Purity tester feed', example: '[{"sample_ref":"S-101","device":"XRF-1","gold_pct":91.4,"silver_pct":4.9,"copper_pct":3.7}]' }
};

// Lists a feed's links and makes new ones. The link's secret is shown once.
export function FeedLinks({ feed, canManage }: { feed: 'vms' | 'water' | 'bullion' | 'purity'; canManage: boolean }) {
  const [list, setList] = useState<any[] | null>(null);
  const [label, setLabel] = useState('');
  const [secret, setSecret] = useState('');
  const { busy, run } = useSubmit();
  const load = () => rpc('commerce', 'ind_feed_list', { p_feed: feed }).then(setList).catch((err) => { toast.error(err.message); setList([]); });
  useEffect(() => { load(); }, [feed]); // eslint-disable-line react-hooks/exhaustive-deps
  const base = (process.env.NEXT_PUBLIC_SUPABASE_URL || '').replace(/\/+$/, '');
  const help = FEED_HELP[feed];
  return (
    <div className="card stack">
      <div>
        <strong>{help.title}</strong>
        <p className="muted small">A device or provider can send readings here on its own. Make a link, give the secret to whoever sets up the device, and readings appear on this page as they arrive.</p>
      </div>
      {list && list.length > 0 && (
        <div className="table-wrap"><table><thead><tr><th>Name</th><th>Last reading</th><th style={{ textAlign: 'right' }}>Sends</th><th /></tr></thead>
          <tbody>{list.map((f) => (
            <tr key={f.id}><td>{f.label || 'Unnamed'}{!f.active && <span className="muted"> (switched off)</span>}</td>
              <td>{f.last_used_at ? new Date(f.last_used_at).toLocaleString() : 'Nothing yet'}</td><td style={{ textAlign: 'right' }}>{f.pushes}</td>
              <td style={{ textAlign: 'right' }}>{canManage && f.active && <button className="link" disabled={busy} onClick={() => run(async () => {
                try { await rpc('commerce', 'ind_feed_revoke', { p_id: f.id }); toast.success('Link switched off'); load(); } catch (err: any) { toast.error(err.message); }
              })}>Switch off</button>}</td></tr>
          ))}</tbody></table></div>
      )}
      {canManage && (
        <form style={{ display: 'flex', gap: 8, alignItems: 'flex-end', flexWrap: 'wrap' }} onSubmit={(e) => { e.preventDefault(); run(async () => {
          try { const r: any = await rpc('commerce', 'ind_feed_create', { p_feed: feed, p_label: label }); setSecret(r.token); setLabel(''); load(); } catch (err: any) { toast.error(err.message); }
        }); }}>
          <label className="field" style={{ flex: 1, minWidth: 180 }}><span>Name for the new link</span><input value={label} onChange={(e) => setLabel(e.target.value)} placeholder="e.g. Main tracker" /></label>
          <button className="primary" disabled={busy}>Make a link</button>
        </form>
      )}
      {secret && (
        <div className="card" style={{ background: 'var(--surface-2, #f6f6f6)' }}>
          <p><strong>Copy this secret now.</strong> It will not be shown again.</p>
          <code style={{ wordBreak: 'break-all' }}>{secret}</code>
          <p className="muted small" style={{ marginTop: 8 }}>For whoever sets up the device: POST to <code>{base}/rest/v1/rpc/ind_feed_push</code> with headers <code>apikey</code> (the public key), <code>Content-Profile: commerce</code>, and body <code>{`{"p_token":"<secret>","p_rows":${help.example}}`}</code></p>
        </div>
      )}
    </div>
  );
}
