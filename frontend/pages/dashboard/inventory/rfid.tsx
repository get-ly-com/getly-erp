import { FormEvent, useState } from 'react';
import { PageHead } from '@/components/AccountingKit';
import AppShell from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import InventoryNav, { SearchBox } from '@/components/InventoryNav';
import Stat from '@/components/ui/Stat';
import styles from '@/styles/inventory.module.css';
import { inv, useRpc } from '@/components/RetailKit';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { formatDate } from '@/lib/api';
import useSubmit from '@/lib/useSubmit';

const BLANK = { id: null as string | null, epc: '', item: '', location: '', serial: '', status: 'active' };

export default function RfidTags() {
  return <AppShell><RfidApp /></AppShell>;
}

function RfidApp() {
  const { data, error, reload } = useRpc<any>('inventory', 'rfid_overview');
  const [form, setForm] = useState(BLANK);
  const [codes, setCodes] = useState('');
  const [readAt, setReadAt] = useState('');
  const [result, setResult] = useState<any>(null);
  const [filter, setFilter] = useState('');
  const { busy, run } = useSubmit();
  const reads = useSubmit();

  const save = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      try {
        await inv('rfid_save_tag', { p_id: form.id, p_epc: form.epc, p_item: form.item, p_location: form.location || null,
          p_serial: form.serial, p_status: form.status });
        toast.success(form.id ? 'Tag saved' : 'Tag registered');
        setForm(BLANK);
        reload();
      } catch (err: any) {
        toast.error('Could not save the tag', { detail: err.message });
      }
    });
  };

  const logReads = (e: FormEvent) => {
    e.preventDefault();
    reads.run(async () => {
      try {
        const r = await inv('rfid_record_reads', { p_codes: codes, p_location: readAt || null });
        setResult(r);
        toast.success(`${r.known} of ${r.read} tags matched`);
        setCodes('');
        reload();
      } catch (err: any) {
        toast.error('Could not log the reads', { detail: err.message });
      }
    });
  };

  const tags: any[] = data?.tags || [];
  const stale = tags.filter((t) => t.stale);
  const shown = tags.filter((t) => !filter || `${t.epc} ${t.item} ${t.sku || ''} ${t.serial || ''}`.toLowerCase().includes(filter.toLowerCase()));

  return (
    <div className={`stack ${styles.screen}`}>
      <PageHead title="RFID tags" line="Link each RFID tag to an item, then paste what your reader saw to update where tags were last seen and spot missing or unknown tags." />
      <InventoryNav />
      <ErrorNotice title="Could not load RFID tags" message={error} onRetry={reload} />
      {!data ? <SkeletonTable rows={4} columns={5} /> : (
        <>
          <div className={styles.statRow}>
            <Stat label="Tags" value={tags.length} />
            <Stat label="Not seen for 30 days" value={stale.length} tone={stale.length ? 'warn' : 'good'} />
            <Stat label="Lost" value={tags.filter((t) => t.status === 'lost').length} />
          </div>

          <section className="card">
            <h2 style={{ marginTop: 0 }}>{form.id ? 'Change a tag' : 'Register a tag'}</h2>
            <form className="form-grid" onSubmit={save} style={{ alignItems: 'end' }}>
              <label>Tag code (EPC)<input required placeholder="E28011606000020812345678" value={form.epc} onChange={(e) => setForm({ ...form, epc: e.target.value })} /></label>
              <label>Item<select required value={form.item} onChange={(e) => setForm({ ...form, item: e.target.value })}>
                <option value="">Choose an item</option>
                {data.items.map((i: any) => <option key={i.id} value={i.id}>{i.name}{i.sku ? ` (${i.sku})` : ''}</option>)}
              </select></label>
              <label>Warehouse<select value={form.location} onChange={(e) => setForm({ ...form, location: e.target.value })}>
                <option value="">Not set</option>
                {data.locations.map((l: any) => <option key={l.id} value={l.id}>{l.name}</option>)}
              </select></label>
              <label>Serial number<input value={form.serial} onChange={(e) => setForm({ ...form, serial: e.target.value })} /></label>
              {form.id && <label>Status<select value={form.status} onChange={(e) => setForm({ ...form, status: e.target.value })}>
                <option value="active">In use</option><option value="lost">Lost</option><option value="retired">Retired</option>
              </select></label>}
              <div className="form-actions"><button disabled={busy} aria-busy={busy || undefined}>{busy ? 'Saving…' : form.id ? 'Save tag' : 'Register tag'}</button>
                {form.id && <button type="button" onClick={() => setForm(BLANK)}>Cancel</button>}</div>
            </form>
          </section>

          <section className="card">
            <h2 style={{ marginTop: 0 }}>Log a reader scan</h2>
            <p className="muted">Paste the tag codes your reader exported, one per line or separated by commas.</p>
            <form className="stack" onSubmit={logReads}>
              <label>Tag codes<textarea required rows={4} value={codes} onChange={(e) => setCodes(e.target.value)} /></label>
              <label>Read at<select value={readAt} onChange={(e) => setReadAt(e.target.value)}>
                <option value="">Not said</option>
                {data.locations.map((l: any) => <option key={l.id} value={l.id}>{l.name}</option>)}
              </select></label>
              <div className="form-actions"><button disabled={reads.busy} aria-busy={reads.busy || undefined}>{reads.busy ? 'Logging…' : 'Log scan'}</button></div>
            </form>
            {result && (
              <p role="status">{result.read} codes read, {result.known} matched registered tags{result.elsewhere ? `, ${result.elsewhere} were registered to another warehouse` : ''}.
                {result.unknown.length > 0 && <> Not registered: <span className="mono">{result.unknown.slice(0, 50).join(', ')}</span>{result.unknown.length > 50 ? ` and ${result.unknown.length - 50} more` : ''}.</>}</p>
            )}
          </section>

          <section className="card">
            <h2 style={{ marginTop: 0 }}>Registered tags</h2>
            <div className={styles.toolbar} style={{ marginBottom: 'var(--s-3)' }}>
              <SearchBox value={filter} onChange={setFilter} label="Find a tag" placeholder="Code, item or serial" />
            </div>
            {shown.length === 0 ? <EmptyState compact icon="inventory" title={tags.length ? 'No tags match' : 'No tags yet'} line={tags.length ? 'Try another search.' : 'Register your first tag in the form above.'} /> : (
              <div className="table-wrap">
                <table>
                  <thead><tr><th>Tag code</th><th>Item</th><th className={styles.hideSm}>Warehouse</th><th>Last seen</th><th className={styles.hideSm}>Why</th><th><span className="sr-only">Actions</span></th></tr></thead>
                  <tbody>{shown.slice(0, 300).map((t: any) => (
                    <tr key={t.id}>
                      <td className="mono">{t.epc}</td>
                      <td>{t.item}<span className="muted small"> {t.serial ? `#${t.serial}` : t.sku}</span></td>
                      <td className={styles.hideSm}>{t.location || '—'}</td>
                      <td>{t.last_seen_at ? `${formatDate(t.last_seen_at)}${t.last_seen_where ? ` · ${t.last_seen_where}` : ''}` : 'Never'}</td>
                      <td className={`wrap ${styles.hideSm}`}>{t.why}</td>
                      <td><button type="button" className="small" aria-label={`Edit tag ${t.epc}`} onClick={() => setForm({ id: t.id, epc: t.epc, item: t.item_id, location: t.location_id || '', serial: t.serial || '', status: t.status })}>Edit</button></td>
                    </tr>
                  ))}</tbody>
                </table>
              </div>
            )}
          </section>
        </>
      )}
    </div>
  );
}
