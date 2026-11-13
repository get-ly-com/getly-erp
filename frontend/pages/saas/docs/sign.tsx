import Link from 'next/link';
import ErrorNotice from '@/components/ErrorNotice';
import { FormEvent, useEffect, useMemo, useState } from 'react';
import AppShell from '@/components/AppShell';
import DocsNav from '@/components/DocsNav';
import { SaveTemplate, SignForm, UseTemplate } from '@/components/DocsSign';
import { DocsIcon, Pill, SIGNER_STATUS, SIGN_STATUS, ago, openFile, select, useDocsAccess } from '@/components/DocsUi';
import Drawer from '@/components/Drawer';
import EmptyState from '@/components/EmptyState';
import Icon from '@/components/Icon';
import Modal from '@/components/Modal';
import { SkeletonStats, SkeletonTable, SkeletonText } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { formatDate } from '@/lib/api';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import d from '@/styles/docs.module.css';

export default function ESign() {
  return <AppShell><SignApp /></AppShell>;
}

const FILTERS = [
  { key: 'open', label: 'In progress' },
  { key: 'draft', label: 'Drafts' },
  { key: 'sent', label: 'Waiting' },
  { key: 'completed', label: 'Signed' },
  { key: 'all', label: 'All' }
];

const EVENT_WORDS: Record<string, string> = {
  created: 'Draft created', sent: 'Sent for signing', viewed: 'Opened', signed: 'Signed', declined: 'Declined',
  cancelled: 'Cancelled', reminded: 'Reminder', completed: 'Everyone signed', certified: 'Signed copy saved'
};

function SignApp() {
  const { canEdit } = useDocsAccess();
  const [list, setList] = useState<any[] | null>(null);
  const [templates, setTemplates] = useState<any[] | null>(null);
  const [error, setError] = useState('');
  const [tab, setTab] = useState<'requests' | 'templates'>('requests');
  const [show, setShow] = useState('open');
  const [search, setSearch] = useState('');
  const [creating, setCreating] = useState(false);
  const [openId, setOpenId] = useState<string | null>(null);
  const [using, setUsing] = useState<any>(null);

  const load = async () => {
    try {
      setList(await rpc<any[]>('docs', 'sign_list'));
      setError('');
    } catch (err: any) {
      setError(err.message);
      setList([]);
    }
  };
  const loadTemplates = () =>
    select('sign_templates', 'id,name,roles,fields,sequential,message,document_id,created_at', (q) => q.is('deleted_at', null).order('name'))
      .then(setTemplates).catch(() => setTemplates([]));

  useEffect(() => {
    load();
    loadTemplates();
  }, []);

  const counts = useMemo(() => {
    const c: Record<string, number> = {};
    for (const row of list || []) c[row.status] = (c[row.status] || 0) + 1;
    return c;
  }, [list]);

  const shown = (list || []).filter((row) => {
    if (show === 'open') return row.status === 'draft' || row.status === 'sent';
    if (show === 'all') return true;
    return row.status === show;
  }).filter((row) => {
    const words = search.trim().toLowerCase();
    return !words || `${row.title} ${row.signers.map((s: any) => s.name).join(' ')}`.toLowerCase().includes(words);
  });

  const removeTemplate = async (template: any) => {
    try {
      await rpc('docs', 'sign_template_delete', { p_template: template.id });
      toast.success('Template deleted', { detail: template.name });
      loadTemplates();
    } catch (err: any) {
      toast.error('Not deleted', { detail: err.message });
    }
  };

  if (list && !canEdit && error) {
    return (
      <div className="stack">
        <DocsNav />
        <div className="card"><EmptyState icon="info" title="E-sign is for editors" line="Owners, admins and accountants send documents for signature. Ask one of them if you need something signed." /></div>
      </div>
    );
  }

  return (
    <div className="stack">
      <DocsNav />
      <div className="page-head">
        <div>
          <h1>E-sign</h1>
          <p className="muted">Send a PDF for signature, see who has signed, and keep a full record of every step.</p>
        </div>
        {canEdit && <button className="primary" onClick={() => setCreating(true)}><Icon name="plus" size={16} /> New signing request</button>}
      </div>

      <ErrorNotice message={error} onRetry={() => { load(); }} />

      {!list ? <SkeletonStats count={4} /> : (
        <div className={d.tiles}>
          <button type="button" className={d.tile} onClick={() => { setTab('requests'); setShow('draft'); }}>
            <span className={d.tileLabel}><DocsIcon name="pen" size={15} /> Drafts</span>
            <span className={d.tileValue}>{counts.draft || 0}</span>
            <span className={d.tileNote}>Ready to check and send</span>
          </button>
          <button type="button" className={`${d.tile} ${counts.sent ? d.tileWarn : ''}`} onClick={() => { setTab('requests'); setShow('sent'); }}>
            <span className={d.tileLabel}><Icon name="clock" size={15} /> Waiting for signatures</span>
            <span className={d.tileValue}>{counts.sent || 0}</span>
            <span className={d.tileNote}>Sent and not finished</span>
          </button>
          <button type="button" className={`${d.tile} ${d.tileGood}`} onClick={() => { setTab('requests'); setShow('completed'); }}>
            <span className={d.tileLabel}><Icon name="check" size={15} /> Signed</span>
            <span className={d.tileValue}>{counts.completed || 0}</span>
            <span className={d.tileNote}>Signed copies saved to Documents</span>
          </button>
          <button type="button" className={d.tile} onClick={() => setTab('templates')}>
            <span className={d.tileLabel}><DocsIcon name="layers" size={15} /> Templates</span>
            <span className={d.tileValue}>{templates ? templates.length : '·'}</span>
            <span className={d.tileNote}>Reuse your usual contracts</span>
          </button>
        </div>
      )}

      <div className="tabs" role="tablist">
        <button type="button" role="tab" aria-selected={tab === 'requests'} className={tab === 'requests' ? 'active' : ''} onClick={() => setTab('requests')}>Requests</button>
        <button type="button" role="tab" aria-selected={tab === 'templates'} className={tab === 'templates' ? 'active' : ''} onClick={() => setTab('templates')}>Templates</button>
      </div>

      {tab === 'requests' ? (
        <>
          <div className={d.toolbar}>
            <input type="search" aria-label="Search signing requests" placeholder="Search by title or signer" value={search} onChange={(e) => setSearch(e.target.value)} />
            <span className="sr-only" role="status" aria-live="polite">{list ? `${shown.length} ${shown.length === 1 ? 'request' : 'requests'} shown` : ''}</span>
            <div className={d.segmented} role="group" aria-label="Show">
              {FILTERS.map((f) => <button key={f.key} type="button" aria-pressed={show === f.key} onClick={() => setShow(f.key)}>{f.label}</button>)}
            </div>
          </div>
          {!list ? <SkeletonTable rows={4} columns={5} /> : list.length === 0 ? (
            <div className="card">
              <EmptyState icon="quote" title="Nothing sent for signing yet" line="Pick a PDF from Documents, say who signs and where, and send it. You’ll see each signature come in."
                action={canEdit ? { label: 'New signing request', onClick: () => setCreating(true) } : undefined}
                secondary={{ label: 'Go to Documents', href: '/saas/docs' }} />
            </div>
          ) : shown.length === 0 ? (
            <div className="card"><EmptyState compact icon="search" title="Nothing here" line="Try another filter." action={{ label: 'Show all', onClick: () => { setShow('all'); setSearch(''); } }} /></div>
          ) : (
            <div className="card table-wrap">
              <table>
                <thead><tr><th>Request</th><th>Signers</th><th>Status</th><th className={d.hideSm}>Sent</th><th className={d.hideSm}>Created</th></tr></thead>
                <tbody>
                  {shown.map((row) => {
                    const signed = row.signers.filter((s: any) => s.status === 'signed').length;
                    return (
                      <tr key={row.id} className={d.clickRow} onClick={() => setOpenId(row.id)}>
                        <td className="wrap">
                          <div className={d.nameCell}>
                            <span className={d.fileBadge} style={{ ['--tone' as any]: 'var(--danger)' }}><DocsIcon name="sign" size={16} /></span>
                            <button type="button" className={d.nameButton} onClick={(e) => { e.stopPropagation(); setOpenId(row.id); }}>{row.title}</button>
                          </div>
                        </td>
                        <td>
                          <div className={d.signerDots} aria-label={`${signed} of ${row.signers.length} signed`}>
                            {row.signers.map((s: any) => <span key={s.id} className={`${d.dot} ${d[`dot_${s.status}`] || ''}`} title={`${s.name}: ${SIGNER_STATUS[s.status]?.[1] || s.status}`} />)}
                            <span className="muted">{row.signers.length ? `${signed}/${row.signers.length} signed` : 'No signers'}</span>
                          </div>
                        </td>
                        <td><Pill map={SIGN_STATUS} status={row.status} /></td>
                        <td className={d.hideSm}>{row.sent_at ? formatDate(row.sent_at) : <span className="muted">—</span>}</td>
                        <td className={d.hideSm}>{ago(row.created_at)}</td>
                      </tr>
                    );
                  })}
                </tbody>
              </table>
            </div>
          )}
        </>
      ) : !templates ? <SkeletonTable rows={3} columns={3} /> : templates.length === 0 ? (
        <div className="card">
          <EmptyState icon="copy" title="No templates yet" line="Open a request you send often and choose “Save as a template”. Next time it is two clicks." />
        </div>
      ) : (
        <div className={d.cardGrid}>
          {templates.map((t) => (
            <div key={t.id} className={d.templateCard}>
              <span className={d.fileBadge} style={{ ['--tone' as any]: 'var(--accent)' }}><DocsIcon name="layers" size={16} /></span>
              <strong>{t.name}</strong>
              <span className="muted">{(t.roles || []).join(', ') || 'One signer'} · {(t.fields || []).length} fields{t.sequential ? ' · in order' : ''}</span>
              {canEdit && (
                <div className={d.inlineActions}>
                  <button type="button" className="primary" onClick={() => setUsing(t)}>Use</button>
                  <button type="button" className="danger" onClick={() => removeTemplate(t)}>Delete</button>
                </div>
              )}
            </div>
          ))}
        </div>
      )}

      <SignDrawer id={openId} onClose={() => setOpenId(null)} onChanged={() => { load(); loadTemplates(); }} />

      {creating && <SignForm onClose={() => setCreating(false)} onSaved={(id) => { load(); setOpenId(id); }} />}
      {using && <UseTemplate template={using} onClose={() => setUsing(null)} onSaved={(id) => { setTab('requests'); load(); setOpenId(id); }} />}
    </div>
  );
}

// ---------- One request ----------

function SignDrawer({ id, onClose, onChanged }: { id: string | null; onClose: () => void; onChanged: () => void }) {
  const [detail, setDetail] = useState<any>(null);
  const [editing, setEditing] = useState(false);
  const [confirmSend, setConfirmSend] = useState(false);
  const [cancelling, setCancelling] = useState(false);
  const [templating, setTemplating] = useState(false);
  const { busy, run } = useSubmit();

  const load = async (requestId = id) => {
    if (!requestId) return;
    try {
      setDetail(await rpc('docs', 'sign_get', { p_request: requestId }));
    } catch (err: any) {
      toast.error('That request didn’t load', { detail: err.message });
    }
  };

  useEffect(() => {
    setDetail(null);
    load();
  }, [id]);

  const changed = async () => {
    await load();
    onChanged();
  };

  const send = () => run(async () => {
    try {
      await rpc('docs', 'sign_send', { p_request: detail.id });
      toast.success('Sent for signing', { detail: detail.sequential ? `${detail.signers[0]?.name} signs first` : `${detail.signers.length} people can sign now` });
      setConfirmSend(false);
      await changed();
    } catch (err: any) {
      toast.error('Not sent', { detail: err.message });
    }
  });

  const remind = (signer: any) => run(async () => {
    try {
      await rpc('docs', 'sign_remind', { p_request: detail.id, p_signer: signer.id });
      toast.success('Reminder noted', { detail: `${signer.name}${signer.email ? ` (${signer.email})` : ''}` });
      await load();
    } catch (err: any) {
      toast.error('No reminder', { detail: err.message });
    }
  });

  const open = !!id;
  const status = detail?.status;
  const signed = detail ? detail.signers.filter((s: any) => s.status === 'signed').length : 0;

  return (
    <>
      <Drawer open={open} title={detail?.title || 'Signing request'} subtitle={detail ? <Pill map={SIGN_STATUS} status={status} /> : undefined} onClose={onClose} width={560}
        footer={detail && (
          <div className={d.drawerFoot}>
            {status === 'draft' && <button className="primary" disabled={busy} onClick={() => setConfirmSend(true)}><DocsIcon name="send" size={15} /> Send for signing</button>}
            {status === 'draft' && <button onClick={() => setEditing(true)}><DocsIcon name="pen" size={15} /> Edit</button>}
            {status === 'completed' && detail.final_document_id && <Link className="button primary" href={`/saas/docs?doc=${detail.final_document_id}`}>Open signed copy</Link>}
            {detail.source_path && <button onClick={() => openFile(detail.source_path).catch((err) => toast.error(err.message))}><Icon name="external" size={15} /> View PDF</button>}
            {detail.signers.length > 0 && <button onClick={() => setTemplating(true)}><DocsIcon name="layers" size={15} /> Save as a template</button>}
            {(status === 'draft' || status === 'sent') && <button className="danger" onClick={() => setCancelling(true)}>Cancel request</button>}
          </div>
        )}>
        {!detail ? <SkeletonText lines={6} /> : (
          <div className="stack">
            {detail.final_error && <p className="error">The signed copy could not be made: {detail.final_error}</p>}
            {detail.closed_reason && <p className={d.notice}>{status === 'declined' ? 'Declined' : 'Cancelled'}: {detail.closed_reason}</p>}
            <div className={d.progressRow}>
              <div className={d.progressBar} role="progressbar" aria-label="Signatures collected" aria-valuemin={0} aria-valuemax={detail.signers.length || 1} aria-valuenow={signed}>
                <span style={{ width: `${detail.signers.length ? (signed / detail.signers.length) * 100 : 0}%` }} />
              </div>
              <span className="muted">{signed} of {detail.signers.length} signed</span>
            </div>
            {detail.message && <blockquote className={d.quote}>{detail.message}</blockquote>}
            <dl className={d.facts}>
              <dt>Order</dt><dd>{detail.sequential ? 'One after another' : 'Anyone, any order'}</dd>
              <dt>Created</dt><dd>{formatDate(detail.created_at)}</dd>
              {detail.sent_at && <><dt>Sent</dt><dd>{formatDate(detail.sent_at)}</dd></>}
              {detail.expires_at && <><dt>Link ends</dt><dd>{formatDate(detail.expires_at)}</dd></>}
              {detail.completed_at && <><dt>Finished</dt><dd>{formatDate(detail.completed_at)}</dd></>}
            </dl>

            <div className={d.section}>
              <h3>Signers</h3>
              {detail.signers.length === 0 ? <p className="muted">No one yet. Edit the draft to add who signs.</p> : (
                <ol className={d.signerList}>
                  {detail.signers.map((s: any) => {
                    const fields = detail.fields.filter((f: any) => f.signer === s.position);
                    return (
                      <li key={s.id}>
                        <span className={`${d.stepNo} ${s.status === 'signed' ? d.stepDone : ''}`}>{s.status === 'signed' ? <Icon name="check" size={13} /> : s.position}</span>
                        <div className={d.nameStack}>
                          <strong>{s.name}</strong>
                          <span className="muted">{[s.email, s.phone].filter(Boolean).join(' · ') || 'No contact details'}</span>
                          <span className="muted">{fields.map((f: any) => `${f.kind} on page ${f.page}`).join(', ') || 'No fields'}</span>
                          {s.signed_at && <span className="muted">Signed {formatDate(s.signed_at)}</span>}
                          {s.decline_reason && <span className="error" style={{ margin: 0 }}>“{s.decline_reason}”</span>}
                        </div>
                        <div className={d.signerSide}>
                          {status !== 'draft' && <Pill map={SIGNER_STATUS} status={s.status} />}
                          {status === 'sent' && s.status === 'ready' && <button type="button" disabled={busy} onClick={() => remind(s)}>Remind</button>}
                        </div>
                      </li>
                    );
                  })}
                </ol>
              )}
            </div>

            <div className={d.section}>
              <h3><DocsIcon name="history" size={16} /> What happened</h3>
              <ol className={d.timeline}>
                {detail.events.map((e: any, n: number) => (
                  <li key={n}>
                    <span className={`${d.timelineDot} ${d[`ev_${e.event}`] || ''}`} />
                    <div className={d.nameStack}>
                      <span><strong>{EVENT_WORDS[e.event] || e.event}</strong>{e.signer ? ` · ${e.signer}` : ''}</span>
                      {e.detail && <span className="muted">{e.detail}</span>}
                      <span className="muted">{new Date(e.at).toLocaleString()}{e.ip ? ` · ${e.ip}` : ''}</span>
                    </div>
                  </li>
                ))}
              </ol>
            </div>
          </div>
        )}
      </Drawer>

      {editing && detail && <SignForm request={detail} onClose={() => setEditing(false)} onSaved={() => changed()} />}
      {templating && detail && <SaveTemplate request={detail} onClose={() => setTemplating(false)} onSaved={onChanged} />}
      {confirmSend && detail && (
        <Modal title="Send for signing?" onClose={() => setConfirmSend(false)}>
          <p>{detail.sequential ? `${detail.signers[0]?.name || 'The first signer'} signs first, then the others in order.` : 'Everyone can sign at once.'} After sending, the document and fields can’t change.</p>
          <div className="form-actions">
            <button className="primary" disabled={busy} onClick={send}>Send now</button>
            <button type="button" onClick={() => setConfirmSend(false)}>Not yet</button>
          </div>
        </Modal>
      )}
      {cancelling && detail && <CancelForm request={detail} onClose={() => setCancelling(false)} onDone={changed} />}
    </>
  );
}

function CancelForm({ request, onClose, onDone }: { request: any; onClose: () => void; onDone: () => void }) {
  const [reason, setReason] = useState('');
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const submit = (event: FormEvent) => {
    event.preventDefault();
    return run(async () => {
      try {
        await rpc('docs', 'sign_cancel', { p_request: request.id, p_reason: reason });
        toast.info('Request cancelled', { detail: request.title });
        onDone();
        onClose();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };
  return (
    <Modal title="Cancel this request?" onClose={onClose}>
      <form onSubmit={submit}>
        <p className="muted">Signers can no longer open it. Signatures already given are kept in the record.</p>
        <label>Reason (optional)<textarea rows={2} maxLength={1000} value={reason} onChange={(e) => setReason(e.target.value)} placeholder="Terms changed, sending a new version" /></label>
        <ErrorNotice message={error} />
        <div className="form-actions">
          <button disabled={busy} className="danger">Cancel request</button>
          <button type="button" onClick={onClose}>Keep it</button>
        </div>
      </form>
    </Modal>
  );
}
