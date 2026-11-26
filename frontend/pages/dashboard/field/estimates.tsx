import Link from 'next/link';
import { FormEvent, useEffect, useMemo, useState } from 'react';
import AppShell, { useAccount } from '@/components/AppShell';
import ErrorNotice from '@/components/ErrorNotice';
import { Facts, rowOpener } from '@/components/AccountingKit';
import Drawer from '@/components/Drawer';
import EmptyState from '@/components/EmptyState';
import FieldNav from '@/components/FieldNav';
import { PickedLine, PriceBookPicker, serviceLine } from '@/components/FieldPriceBook';
import Icon from '@/components/Icon';
import Modal from '@/components/Modal';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import Segmented from '@/components/ui/Segmented';
import Stat from '@/components/ui/Stat';
import s from '@/styles/field.module.css';
import { formatDate, money } from '@/lib/api';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import { whatsappLink } from '@/lib/whatsapp';
import { confirmDialog } from '@/components/ConfirmDialog';

export default function FieldEstimates() {
  return <AppShell><EstimatesApp /></AppShell>;
}

const STATUS: Record<string, [string, string]> = {
  draft: ['Draft', 'pending'], sent: ['Waiting for customer', 'waiting'], approved: ['Approved', 'approved'], declined: ['Declined', 'declined']
};

type Line = { description: string; quantity: string; unit_price: string; service_id?: string; item_id?: string };
type Option = { name: string; description: string; lines: Line[] };
const blankLine = (): Line => ({ description: '', quantity: '1', unit_price: '' });
const BLANK_OPTIONS: Option[] = ['Good', 'Better', 'Best'].map((name) => ({ name, description: '', lines: [blankLine()] }));

const publicLink = (token: string) => `${typeof window !== 'undefined' ? window.location.origin : ''}/estimate/${token}`;

function EstimatesApp() {
  const canEdit = !!useAccount()?.canEdit;
  const [data, setData] = useState<any>(null);
  const [error, setError] = useState('');
  const [editing, setEditing] = useState<any>(null);
  const [sharing, setSharing] = useState<any>(null);
  const [peek, setPeek] = useState<any>(null);
  const [show, setShow] = useState<'all' | 'draft' | 'sent' | 'approved' | 'declined'>('all');
  const [search, setSearch] = useState('');
  const { busy, run } = useSubmit();

  const load = async () => {
    try {
      setData(await rpc('field', 'list_estimates'));
      setError('');
    } catch (err: any) {
      setError(err.message);
    }
  };
  useEffect(() => { load(); }, []);

  const send = (estimate: any) => run(async () => {
    try {
      const sent = await rpc('field', 'send_estimate', { p_estimate: estimate.id });
      await load();
      setSharing(sent);
    } catch (err: any) {
      toast.error('The estimate wasn’t sent', { detail: err.message });
    }
  });

  const remove = (estimate: any) => run(async () => {
    if (!(await confirmDialog(`Delete ${estimate.label}? This can’t be undone.`))) return;
    try {
      await rpc('field', 'delete_estimate', { p_estimate: estimate.id });
      toast.success('Estimate deleted');
      await load();
    } catch (err: any) {
      toast.error('The estimate wasn’t deleted', { detail: err.message });
    }
  });

  const list: any[] = data?.estimates || [];
  const currency = data?.currency || 'USD';
  const waiting = list.filter((e) => e.status === 'sent').length;
  const approved = list.filter((e) => e.status === 'approved');
  const drafts = list.filter((e) => e.status === 'draft').length;
  const unopened = list.filter((e) => e.status === 'sent' && !e.viewed_at).length;
  const countOf = (key: string) => (key === 'all' ? list.length : list.filter((e) => e.status === key).length);
  const shown = useMemo(() => {
    const q = search.trim().toLowerCase();
    return list.filter((e) => (show === 'all' || e.status === show)
      && (!q || [e.label, e.title, e.customer_name].some((v) => String(v || '').toLowerCase().includes(q))));
  }, [list, show, search]);
  const filtered = show !== 'all' || !!search.trim();
  const clear = () => { setShow('all'); setSearch(''); };

  return (
    <div className="stack">
      <FieldNav />
      <div className="page-head">
        <div>
          <h1>Estimates</h1>
          <p className="muted">Give customers a Good, Better and Best option. They pick one and sign from a link, and the job is created for you.</p>
        </div>
        <div className="row-actions">
          <Link className="button ghost" href="/dashboard/field/estimate-follow-ups">Follow-ups{waiting ? ` (${waiting})` : ''}</Link>
          {canEdit && <button className="primary" onClick={() => setEditing({})}><Icon name="plus" size={16} /> New estimate</button>}
        </div>
      </div>
      <ErrorNotice message={error} onRetry={() => load()} />

      {data && list.length > 0 && (
        <div className={s.tiles}>
          <Stat label="Approved value" value={<span className={s.num}>{money(approved.reduce((sum, e) => sum + Number((e.options || []).find((o: any) => o.key === e.chosen_option)?.total || 0), 0), currency)}</span>}
            note={`${approved.length} approved`} tone={approved.length ? 'good' : undefined} />
          <Stat label="Waiting for customer" value={<span className={s.num}>{waiting}</span>} note={unopened ? `${unopened} not opened yet` : 'All opened'} tone={unopened ? 'warn' : undefined} />
          <Stat label="Drafts" value={<span className={s.num}>{drafts}</span>} note={drafts ? 'Not sent yet' : 'Nothing unsent'} tone={drafts ? 'warn' : undefined} />
        </div>
      )}

      {data && (drafts > 0 || unopened > 0) && (
        <div className={s.attention} role="note" aria-label="Needs attention">
          <Icon name="warn" size={16} />
          <span>
            <strong>Needs attention</strong>
            {[drafts ? `${drafts} ${drafts === 1 ? 'draft has' : 'drafts have'} not been sent` : '', unopened ? `${unopened} sent but not opened by the customer yet` : ''].filter(Boolean).join(' · ')}
          </span>
          {drafts > 0 && <button type="button" className="small" onClick={() => setShow('draft')}>Show drafts</button>}
          {unopened > 0 && <button type="button" className="small" onClick={() => setShow('sent')}>Show waiting</button>}
        </div>
      )}

      {data && list.length > 0 && (
        <div className={s.toolbar} role="search" aria-label="Find estimates">
          <input type="search" aria-label="Search estimates" placeholder="Search by number, work or customer" value={search} onChange={(e) => setSearch(e.target.value)} />
          <div className={s.segWrap}>
            <Segmented label="Show estimates" value={show} onChange={setShow}
              options={(['all', 'draft', 'sent', 'approved', 'declined'] as const).map((key) => ({
                value: key, label: `${key === 'all' ? 'All' : key === 'sent' ? 'Waiting' : STATUS[key][0]} (${countOf(key)})`
              }))} />
          </div>
          {filtered && <button type="button" className="small ghost" onClick={clear}>Clear filters</button>}
          <span className={`${s.toolbarEnd} ${s.num}`} role="status" aria-live="polite">{shown.length} {shown.length === 1 ? 'estimate' : 'estimates'}</span>
        </div>
      )}

      {!data && !error && <SkeletonTable rows={4} columns={5} />}
      {data && list.length === 0 && (
        <div className="card">
          <EmptyState icon="quote" title="No estimates yet" line="Offer up to three options so customers can choose the one that suits them."
            action={canEdit ? { label: 'New estimate', onClick: () => setEditing({}) } : undefined} />
        </div>
      )}
      {list.length > 0 && shown.length === 0 && (
        <div className="card">
          <EmptyState compact icon="search" title="No estimates match" line="Try another word or show every estimate." action={{ label: 'Clear filters', onClick: clear }} />
        </div>
      )}
      {shown.length > 0 && (
        <div className="card table-wrap">
          <table>
            <thead><tr><th>Estimate</th><th className={s.hidePhone}>Customer</th><th className={`num ${s.hidePhone}`}>Options</th><th>Status</th><th><span className="sr-only">Actions</span></th></tr></thead>
            <tbody>
              {shown.map((e) => (
                <tr key={e.id} {...rowOpener(() => setPeek(e))} aria-label={`Open ${e.label}`}>
                  <td><strong>{e.label}</strong><div className="muted">{e.title}</div><div className={`muted ${s.phoneOnly}`} style={{ fontSize: 'var(--text-xs)' }}>{e.customer_name}</div></td>
                  <td className={s.hidePhone}>{e.customer_name}</td>
                  <td className={`num ${s.hidePhone}`}>{e.low_total === e.high_total ? money(e.low_total, e.currency) : `${money(e.low_total, e.currency)} – ${money(e.high_total, e.currency)}`}</td>
                  <td>
                    <span className={`badge ${STATUS[e.status]?.[1] || ''}`}>{STATUS[e.status]?.[0] || e.status}</span>
                    {e.status === 'sent' && e.viewed_at && <div className="muted" style={{ fontSize: 'var(--text-xs)' }}>Opened {formatDate(e.viewed_at)}</div>}
                    {e.status === 'approved' && (
                      <div className="muted" style={{ fontSize: 'var(--text-xs)' }}>
                        {(e.options || []).find((o: any) => o.key === e.chosen_option)?.name} · signed by {e.signed_name}
                        {e.job_id && <> · <Link href={`/dashboard/field/jobs/${e.job_id}`}>{e.job_number}</Link></>}
                      </div>
                    )}
                    {e.status === 'declined' && e.decline_reason && <div className="muted" style={{ fontSize: 'var(--text-xs)' }}>“{e.decline_reason}”</div>}
                  </td>
                  <td className={s.rowActions}>
                    {canEdit && (e.status === 'draft' || e.status === 'sent') && <button className="small ghost" onClick={() => setEditing(e)} aria-label={`Edit ${e.label}`}>Edit</button>}
                    {canEdit && e.status === 'draft' && <button className="small" onClick={() => send(e)} disabled={busy} aria-busy={busy} aria-label={`Send ${e.label}`}>Send</button>}
                    {e.status !== 'draft' && <button className="small" onClick={() => setSharing(e)} aria-label={`Share link for ${e.label}`}>Link</button>}
                    {canEdit && e.status !== 'approved' && <button className="small ghost danger" onClick={() => remove(e)} disabled={busy} aria-label={`Delete ${e.label}`}>Delete</button>}
                  </td>
                </tr>
              ))}
            </tbody>
          </table>
          <Drawer open={!!peek} title={peek?.label} subtitle={peek?.title} onClose={() => setPeek(null)}
            footer={peek ? <>
              {peek.status !== 'draft' && <button onClick={() => { setSharing(peek); setPeek(null); }}>Link</button>}
              {canEdit && (peek.status === 'draft' || peek.status === 'sent') && <button className="primary" onClick={() => { setEditing(peek); setPeek(null); }}>Edit</button>}
            </> : undefined}>
            {peek && <Facts items={[
              ['Customer', peek.customer_name],
              ['Options', peek.low_total === peek.high_total ? money(peek.low_total, peek.currency) : `${money(peek.low_total, peek.currency)} – ${money(peek.high_total, peek.currency)}`],
              ['Status', STATUS[peek.status]?.[0] || peek.status],
              ['Opened', peek.viewed_at ? formatDate(peek.viewed_at) : null],
              ['Signed by', peek.signed_name],
              ['Job', peek.job_id ? <Link href={`/dashboard/field/jobs/${peek.job_id}`}>{peek.job_number}</Link> : null],
              ['Declined because', peek.decline_reason],
            ]} />}
          </Drawer>
        </div>
      )}

      {editing && <EstimateForm estimate={editing} jobTypes={data?.job_types || []} currency={currency}
        onClose={() => setEditing(null)} onSaved={async () => { setEditing(null); await load(); }} />}
      {sharing && <ShareModal estimate={sharing} onClose={() => setSharing(null)} />}
    </div>
  );
}

function ShareModal({ estimate, onClose }: { estimate: any; onClose: () => void }) {
  const link = publicLink(estimate.token);
  const text = `Hi ${String(estimate.customer_name || '').split(' ')[0]}, here is your estimate for ${estimate.title}. Pick the option that suits you and approve it here: ${link}`;
  const copy = async () => {
    try {
      await navigator.clipboard.writeText(link);
      toast.success('Link copied');
    } catch {
      toast.error('Copy didn’t work', { detail: 'Select the link and copy it yourself' });
    }
  };
  return (
    <Modal title={`Send ${estimate.label}`} onClose={onClose}>
      <p className="muted" style={{ marginTop: 0 }}>Anyone with this link can see the estimate and approve it, so send it only to {estimate.customer_name}.</p>
      <input readOnly value={link} onFocus={(e) => e.target.select()} aria-label="Estimate link" />
      <div className="form-actions">
        <button className="primary" onClick={copy}><Icon name="copy" size={15} /> Copy link</button>
        <a className="button" href={whatsappLink(estimate.customer_phone, text)} target="_blank" rel="noopener noreferrer">Send on WhatsApp</a>
        {estimate.customer_email && (
          <a className="button" href={`mailto:${encodeURIComponent(estimate.customer_email)}?subject=${encodeURIComponent(`Your estimate: ${estimate.title}`)}&body=${encodeURIComponent(text)}`}>Email</a>
        )}
        <a className="button ghost" href={link} target="_blank" rel="noopener noreferrer">Preview</a>
      </div>
    </Modal>
  );
}

function EstimateForm({ estimate, jobTypes, currency, onClose, onSaved }: {
  estimate: any; jobTypes: any[]; currency: string; onClose: () => void; onSaved: () => Promise<void>;
}) {
  const [form, setForm] = useState({
    title: estimate.title || '', customer_name: estimate.customer_name || '', customer_phone: estimate.customer_phone || '',
    customer_email: estimate.customer_email || '', site_address: estimate.site_address || '', job_type_id: estimate.job_type_id || '',
    notes: estimate.notes || '', valid_until: estimate.valid_until || ''
  });
  const [options, setOptions] = useState<Option[]>(estimate.options?.length
    ? estimate.options.map((o: any) => ({ name: o.name, description: o.description || '', lines: o.lines.map((l: any) => ({ description: l.description, quantity: String(l.quantity), unit_price: String(l.unit_price), service_id: l.service_id, item_id: l.item_id })) }))
    : BLANK_OPTIONS.map((o) => ({ ...o, lines: [blankLine()] })));
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const set = (key: string, value: string) => setForm((f) => ({ ...f, [key]: value }));
  const setOption = (i: number, change: Partial<Option>) => setOptions((list) => list.map((o, n) => (n === i ? { ...o, ...change } : o)));
  const setLine = (i: number, j: number, change: Partial<Line>) =>
    setOption(i, { lines: options[i].lines.map((l, n) => (n === j ? { ...l, ...change } : l)) });
  // A line from the price book fills an empty last line, or goes after the others
  const withLine = (o: Option, line: PickedLine): Option => {
    const last = o.lines[o.lines.length - 1];
    return { ...o, lines: last && !last.description.trim() && !last.unit_price ? [...o.lines.slice(0, -1), line] : [...o.lines, line] };
  };
  const pickTiers = (byTier: Record<string, any>) => setOptions((list) => {
    const next = [...list];
    (['good', 'better', 'best'] as const).forEach((tier, n) => {
      if (!byTier[tier]) return;
      while (next.length <= n) next.push({ name: ['Good', 'Better', 'Best'][next.length], description: '', lines: [blankLine()] });
      next[n] = withLine(next[n], serviceLine(byTier[tier]));
    });
    return next;
  });
  const total = (o: Option) => o.lines.reduce((sum, l) => sum + (Number(l.quantity) || 0) * (Number(l.unit_price) || 0), 0);

  const submit = (event: FormEvent) => {
    event.preventDefault();
    return run(async () => {
      try {
        await rpc('field', 'save_estimate', { p_estimate: estimate.id || null, p_data: { ...form, options } });
        toast.success(estimate.id ? 'Estimate saved' : 'Estimate created', { detail: 'Send it when you’re ready' });
        await onSaved();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };

  return (
    <Modal title={estimate.id ? `Edit ${estimate.label}` : 'New estimate'} onClose={onClose}>
      <form onSubmit={submit} style={{ display: 'grid', gap: 14 }}>
        <div className="form-grid">
          <label style={{ gridColumn: '1 / -1' }}>What is the work?<input required maxLength={200} value={form.title} onChange={(e) => set('title', e.target.value)} placeholder="Replace the boiler" /></label>
          <label>Customer name<input required maxLength={200} value={form.customer_name} onChange={(e) => set('customer_name', e.target.value)} /></label>
          <label>Phone (with country code)<input maxLength={40} value={form.customer_phone} onChange={(e) => set('customer_phone', e.target.value)} placeholder="+44 7700 900123" /></label>
          <label>Email<input type="email" maxLength={254} value={form.customer_email} onChange={(e) => set('customer_email', e.target.value)} /></label>
          <label>Site address<input maxLength={500} value={form.site_address} onChange={(e) => set('site_address', e.target.value)} /></label>
          <label>Job type
            <select value={form.job_type_id} onChange={(e) => set('job_type_id', e.target.value)}>
              <option value="">None</option>
              {jobTypes.map((t) => <option key={t.id} value={t.id}>{t.name}</option>)}
            </select>
          </label>
          <label>Valid until (optional)<input type="date" value={form.valid_until} onChange={(e) => set('valid_until', e.target.value)} /></label>
        </div>

        {options.map((o, i) => (
          <fieldset key={i} className="card" style={{ display: 'grid', gap: 8, margin: 0 }}>
            <legend style={{ fontWeight: 600 }}>Option {i + 1}</legend>
            <div className="form-grid">
              <label>Name<input maxLength={60} value={o.name} onChange={(e) => setOption(i, { name: e.target.value })} /></label>
              <label>Short description<input maxLength={500} value={o.description} onChange={(e) => setOption(i, { description: e.target.value })} placeholder="What makes this option different" /></label>
            </div>
            {o.lines.map((l, j) => (
              <div key={j} style={{ display: 'grid', gridTemplateColumns: 'minmax(0, 3fr) minmax(56px, 1fr) minmax(80px, 1.3fr) auto', gap: 6, alignItems: 'end' }}>
                <label>{j === 0 ? 'Line' : <span className="sr-only">Line</span>}<input maxLength={300} value={l.description} onChange={(e) => setLine(i, j, { description: e.target.value })} /></label>
                <label>{j === 0 ? 'Qty' : <span className="sr-only">Qty</span>}<input type="number" min="0.01" step="any" value={l.quantity} onChange={(e) => setLine(i, j, { quantity: e.target.value })} /></label>
                <label>{j === 0 ? 'Price' : <span className="sr-only">Price</span>}<input type="number" min="0" step="0.01" value={l.unit_price} onChange={(e) => setLine(i, j, { unit_price: e.target.value })} /></label>
                <button type="button" className="ghost small" aria-label="Remove line" disabled={o.lines.length === 1}
                  onClick={() => setOption(i, { lines: o.lines.filter((_, n) => n !== j) })}><Icon name="x" size={14} /></button>
              </div>
            ))}
            <div style={{ display: 'flex', justifyContent: 'space-between', alignItems: 'center', gap: 8, flexWrap: 'wrap' }}>
              <span style={{ display: 'flex', gap: 6 }}>
                <button type="button" className="small ghost" onClick={() => setOption(i, { lines: [...o.lines, blankLine()] })}><Icon name="plus" size={14} /> Add line</button>
                <PriceBookPicker onPick={(line) => setOptions((list) => list.map((x, n) => (n === i ? withLine(x, line) : x)))} onTiers={pickTiers} />
                {options.length > 1 && <button type="button" className="small ghost danger" onClick={() => setOptions(options.filter((_, n) => n !== i))}>Remove option</button>}
              </span>
              <strong className={s.num}>{money(total(o), currency)}</strong>
            </div>
          </fieldset>
        ))}
        {options.length < 3 && (
          <button type="button" className="ghost" onClick={() => setOptions([...options, { name: ['Good', 'Better', 'Best'][options.length], description: '', lines: [blankLine()] }])}>
            <Icon name="plus" size={15} /> Add an option
          </button>
        )}
        <label>Note for the customer (optional)<textarea rows={2} maxLength={2000} value={form.notes} onChange={(e) => set('notes', e.target.value)} /></label>
        <ErrorNotice message={error} />
        <div className="form-actions" style={{ marginTop: 0 }}>
          <button className="primary" disabled={busy} aria-busy={busy}>{busy ? 'Saving…' : estimate.id ? 'Save' : 'Create estimate'}</button>
          <button type="button" onClick={onClose}>Cancel</button>
        </div>
      </form>
    </Modal>
  );
}
