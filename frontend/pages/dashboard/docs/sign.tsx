import Link from 'next/link';
import { useRouter } from 'next/router';
import ErrorNotice from '@/components/ErrorNotice';
import { FormEvent, useEffect, useMemo, useState } from 'react';
import AppShell from '@/components/AppShell';
import DocsNav from '@/components/DocsNav';
import { SaveTemplate, UseTemplate } from '@/components/DocsSign';
import SignSettingsForm from '@/components/sign/SignSettingsForm';
import { DocsIcon, Pill, SIGNER_STATUS, SIGN_STATUS, ago, openFile, select, useDocsAccess } from '@/components/DocsUi';
import Drawer from '@/components/Drawer';
import EmptyState from '@/components/EmptyState';
import Icon from '@/components/Icon';
import Modal from '@/components/Modal';
import { SkeletonStats, SkeletonTable, SkeletonText } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import Segmented from '@/components/ui/Segmented';
import Stat from '@/components/ui/Stat';
import { formatDate } from '@/lib/api';
import { rpc } from '@/lib/db';
import { partnerPost } from '@/lib/partnerApi';
import { downloadSigned } from '@/lib/signFiles';
import useSubmit from '@/lib/useSubmit';
import d from '@/styles/docs.module.css';
import { confirmDialog } from '@/components/ConfirmDialog';

export default function ESign() {
  return <AppShell><SignApp /></AppShell>;
}

type Show = 'open' | 'draft' | 'sent' | 'declined' | 'completed' | 'all';
const FILTERS: { key: Show; label: string }[] = [
  { key: 'open', label: 'In progress' },
  { key: 'draft', label: 'Drafts' },
  { key: 'sent', label: 'Waiting' },
  { key: 'declined', label: 'Declined' },
  { key: 'completed', label: 'Signed' },
  { key: 'all', label: 'All' }
];

const EVENT_WORDS: Record<string, string> = {
  created: 'Draft created', sent: 'Sent for signing', viewed: 'Opened', signed: 'Signed', declined: 'Declined',
  cancelled: 'Cancelled', reminded: 'Reminder', completed: 'Everyone signed', certified: 'Signed copy saved',
  verify_sent: 'Code sent', verified: 'Identity confirmed', verify_failed: 'Wrong code', emailed: 'Emailed', email_failed: 'Email not sent',
  downloaded: 'Downloaded', blocked: 'Download refused', accepted: 'Record updated', record_failed: 'Record not updated'
};

function SignApp() {
  const { canEdit, isManager } = useDocsAccess();
  const router = useRouter();
  const [list, setList] = useState<any[] | null>(null);
  const [templates, setTemplates] = useState<any[] | null>(null);
  const [error, setError] = useState('');
  const [tab, setTab] = useState<'requests' | 'templates'>('requests');
  const [show, setShow] = useState<Show>('open');
  const [search, setSearch] = useState('');
  const [settings, setSettings] = useState(false);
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
  // A link from the builder, a quote, an invoice or a contract can open one request
  useEffect(() => {
    if (typeof router.query.open === 'string') setOpenId(router.query.open);
  }, [router.query.open]);
  const closeRequest = () => {
    setOpenId(null);
    if (router.query.open) router.replace('/dashboard/docs/sign', undefined, { shallow: true });
  };

  const counts = useMemo(() => {
    const c: Record<string, number> = {};
    for (const row of list || []) c[row.status] = (c[row.status] || 0) + 1;
    return c;
  }, [list]);

  const fits = (row: any, f: Show) => (f === 'open' ? row.status === 'draft' || row.status === 'sent' : f === 'all' ? true : row.status === f);
  const searched = (list || []).filter((row) => {
    const words = search.trim().toLowerCase();
    return !words || `${row.title} ${row.signers.map((s: any) => s.name).join(' ')}`.toLowerCase().includes(words);
  });
  const shown = searched.filter((row) => fits(row, show));
  const countOf = (f: Show) => searched.filter((row) => fits(row, f)).length;

  // What needs a nudge: sent more than 3 days ago and still unsigned, links about to run out, and declines
  const DAY = 86400000;
  const waitingLong = (list || []).filter((row) => row.status === 'sent' && row.sent_at && Date.now() - new Date(row.sent_at).getTime() > 3 * DAY)
    .sort((a, b) => a.sent_at.localeCompare(b.sent_at));
  const expiring = (list || []).filter((row) => row.status === 'sent' && row.expires_at && new Date(row.expires_at).getTime() - Date.now() < 7 * DAY);
  const declined = (list || []).filter((row) => row.status === 'declined');

  const removeTemplate = async (template: any) => {
    if (!(await confirmDialog(`Delete the template “${template.name}”? Requests already sent are not affected.`))) return;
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
      <div className={`stack ${d.page}`}>
        <DocsNav />
        <div className="card"><EmptyState icon="info" title="E-sign is for editors" line="Owners, admins and accountants send documents for signature. Ask one of them if you need something signed." /></div>
      </div>
    );
  }

  return (
    <div className={`stack ${d.page}`}>
      <DocsNav />
      <div className="page-head">
        <div>
          <h1>E-sign</h1>
          <p className="muted">Send a PDF for signature, see who has signed, and keep a full record of every step.</p>
        </div>
        <div className="row-actions">
          {isManager && <button onClick={() => setSettings(true)}>Settings</button>}
          {canEdit && <Link className="button primary" href="/dashboard/docs/sign-builder"><Icon name="plus" size={16} /> New signing request</Link>}
        </div>
      </div>

      <ErrorNotice message={error} onRetry={() => { load(); }} />

      {!list ? <div aria-busy="true"><SkeletonStats count={4} /></div> : (
        <div className="stats">
          <Stat label="Not signed yet" value={counts.sent || 0} tone={counts.sent ? 'warn' : 'good'} note={counts.sent ? 'Sent and waiting for signatures' : 'Nothing waiting'} />
          <Stat label="Drafts" value={counts.draft || 0} note="Ready to check and send" />
          <Stat label="Signed" value={counts.completed || 0} tone="good" note="Signed copies saved to Documents" />
          <Stat label="Declined" value={counts.declined || 0} tone={counts.declined ? 'bad' : undefined} note={counts.declined ? 'Read why, then send a new version' : 'None declined'} />
        </div>
      )}

      {list && (waitingLong.length > 0 || expiring.length > 0 || declined.length > 0) && (
        <section className={`card ${d.attention}`} aria-labelledby="sign-attention">
          <h2 id="sign-attention"><Icon name="warn" size={16} /> Needs attention</h2>
          <ul className={d.attentionList}>
            {expiring.slice(0, 3).map((row) => <li key={`e${row.id}`}><span className={`${d.flag} ${d.flagBad}`}>Link ends {formatDate(row.expires_at)}</span><button type="button" className={d.linkButton} onClick={() => setOpenId(row.id)}>{row.title}</button></li>)}
            {waitingLong.filter((row) => !expiring.includes(row)).slice(0, 3).map((row) => <li key={`w${row.id}`}><span className={`${d.flag} ${d.flagWarn}`}>Unsigned since {formatDate(row.sent_at)}</span><button type="button" className={d.linkButton} onClick={() => setOpenId(row.id)}>{row.title}</button><span className="muted">send a reminder</span></li>)}
            {declined.slice(0, 3).map((row) => <li key={`d${row.id}`}><span className={`${d.flag} ${d.flagBad}`}>Declined</span><button type="button" className={d.linkButton} onClick={() => setOpenId(row.id)}>{row.title}</button></li>)}
          </ul>
        </section>
      )}

      <Segmented<'requests' | 'templates'> label="Section" value={tab} onChange={setTab}
        options={[{ value: 'requests', label: `Requests ${list ? list.length : ''}`.trim() }, { value: 'templates', label: `Templates ${templates ? templates.length : ''}`.trim() }]} />

      {tab === 'requests' ? (
        <>
          <div className={d.filterBar}>
            <Segmented<Show> label="Show requests" value={show} onChange={setShow}
              options={FILTERS.map((f) => ({ value: f.key, label: list ? `${f.label} ${countOf(f.key)}` : f.label }))} />
            <input type="search" aria-label="Search signing requests" placeholder="Search by title or signer" value={search} onChange={(e) => setSearch(e.target.value)} />
            <span className={d.filterCount} role="status" aria-live="polite">{list ? `${shown.length} ${shown.length === 1 ? 'request' : 'requests'} shown` : ''}</span>
          </div>
          {!list ? <div aria-busy="true"><SkeletonTable rows={4} columns={5} /></div> : list.length === 0 ? (
            <div className="card">
              <EmptyState icon="quote" title="Nothing sent for signing yet" line="Pick a file, an invoice, a quote or a contract, show people where to sign, and send it. You’ll see each signature come in."
                action={canEdit ? { label: 'New signing request', href: '/dashboard/docs/sign-builder' } : undefined}
                secondary={{ label: 'Go to Documents', href: '/dashboard/docs' }} />
            </div>
          ) : shown.length === 0 ? (
            <div className="card"><EmptyState compact icon="search" title="Nothing matches" line="Try another filter or search." action={{ label: 'Clear filters', onClick: () => { setShow('all'); setSearch(''); } }} /></div>
          ) : (
            <div className="card table-wrap">
              <table>
                <caption className="sr-only">Signing requests</caption>
                <thead><tr><th scope="col">Request</th><th scope="col">Signers</th><th scope="col" className={d.hideSm}>Status</th><th scope="col" className={d.hideSm}>Sent</th><th scope="col" className={d.hideSm}>Created</th></tr></thead>
                <tbody>
                  {shown.map((row) => {
                    const signed = row.signers.filter((s: any) => s.status === 'signed').length;
                    return (
                      <tr key={row.id} className={d.clickRow} onClick={() => setOpenId(row.id)}>
                        <td className="wrap">
                          <div className={d.nameCell}>
                            <span className={d.fileBadge} style={{ ['--tone' as any]: 'var(--danger)' }} aria-hidden="true"><DocsIcon name="sign" size={16} /></span>
                            <div className={d.nameStack}>
                              <button type="button" className={d.nameButton} onClick={(e) => { e.stopPropagation(); setOpenId(row.id); }}>{row.title}</button>
                              <span className={d.showSm}><Pill map={SIGN_STATUS} status={row.status} /></span>
                            </div>
                          </div>
                        </td>
                        <td>
                          <div className={d.signerDots}>
                            {row.signers.map((s: any) => <span key={s.id} aria-hidden="true" className={`${d.dot} ${d[`dot_${s.status}`] || ''}`} title={`${s.name}: ${SIGNER_STATUS[s.status]?.[1] || s.status}`} />)}
                            <span className="muted">{row.signers.length ? `${signed}/${row.signers.length} signed` : 'No signers'}</span>
                          </div>
                        </td>
                        <td className={d.hideSm}><Pill map={SIGN_STATUS} status={row.status} /></td>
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
      ) : !templates ? <div aria-busy="true"><SkeletonTable rows={3} columns={3} /></div> : templates.length === 0 ? (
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
                  <button type="button" aria-label={`Use template ${t.name}`} onClick={() => setUsing(t)}>Use</button>
                  <button type="button" className="danger" aria-label={`Delete template ${t.name}`} onClick={() => removeTemplate(t)}>Delete</button>
                </div>
              )}
            </div>
          ))}
        </div>
      )}

      <SignDrawer id={openId} onClose={closeRequest} onChanged={() => { load(); loadTemplates(); }} />

      {settings && <SignSettingsForm onClose={() => setSettings(false)} />}
      {using && <UseTemplate template={using} onClose={() => setUsing(null)} onSaved={(id) => { setTab('requests'); load(); setOpenId(id); }} />}
    </div>
  );
}

// ---------- One request ----------

function SignDrawer({ id, onClose, onChanged }: { id: string | null; onClose: () => void; onChanged: () => void }) {
  const [detail, setDetail] = useState<any>(null);
  const [loadError, setLoadError] = useState('');
  const [more, setMore] = useState<any>(null);
  const [confirmSend, setConfirmSend] = useState(false);
  const [cancelling, setCancelling] = useState(false);
  const [templating, setTemplating] = useState(false);
  const { busy, run } = useSubmit();

  const load = async (requestId = id) => {
    if (!requestId) return;
    try {
      const [found, extra] = await Promise.all([rpc('docs', 'sign_get', { p_request: requestId }), rpc('docs', 'sign_more', { p_request: requestId })]);
      setDetail(found);
      setMore(extra);
      setLoadError('');
    } catch (err: any) {
      setLoadError(err.message || 'That request didn’t load.');
    }
  };

  useEffect(() => {
    setDetail(null);
    setMore(null);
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
      const sent = await rpc<{ emailed: boolean }>('docs', 'sign_remind', { p_request: detail.id, p_signer: signer.id });
      if (sent.emailed) toast.success('Reminder emailed', { detail: `${signer.name} (${signer.email})` });
      else toast.info('No email was sent', { detail: `Copy the link and send it to ${signer.name} yourself.` });
      await load();
    } catch (err: any) {
      toast.error('No reminder', { detail: err.message });
    }
  });

  const download = () => run(async () => {
    try {
      await downloadSigned(detail.id);
    } catch (err: any) {
      toast.error('Not downloaded', { detail: err.message });
    }
    await load();
  });

  const open = !!id;
  const status = detail?.status;
  const signed = detail ? detail.signers.filter((s: any) => s.status === 'signed').length : 0;

  return (
    <>
      <Drawer open={open} title={detail?.title || 'Signing request'} subtitle={detail ? <Pill map={SIGN_STATUS} status={status} /> : undefined} onClose={onClose} width={560}
        footer={detail && (
          <div className={`${d.drawerFoot} ${d.page}`}>
            {status === 'draft' && <button className="primary" disabled={busy} onClick={() => setConfirmSend(true)}><DocsIcon name="send" size={15} /> Send for signing</button>}
            {status === 'draft' && <Link className="button" href={`/dashboard/docs/sign-builder?request=${detail.id}`}><DocsIcon name="pen" size={15} /> Edit</Link>}
            {status === 'completed' && detail.final_document_id && <button className="primary" disabled={busy} onClick={download}><DocsIcon name="download" size={15} /> Download signed copy</button>}
            {detail.source_path && <button onClick={() => openFile(detail.source_path).catch((err) => toast.error(err.message))}><Icon name="external" size={15} /> View PDF</button>}
            {detail.signers.length > 0 && <button onClick={() => setTemplating(true)}><DocsIcon name="layers" size={15} /> Save as a template</button>}
            {(status === 'draft' || status === 'sent') && <button className="danger" onClick={() => setCancelling(true)}>Cancel request</button>}
          </div>
        )}>
        {!detail ? (loadError ? <ErrorNotice title="That request didn’t load" message={loadError} onRetry={() => { load(); }} /> : <div aria-busy="true"><SkeletonText lines={6} /></div>) : (
          <div className={`stack ${d.page}`}>
            {detail.final_error && (
              <p className="error">The signed copy could not be made: {detail.final_error}{' '}
                {status === 'completed' && !detail.final_document_id && (
                  <button type="button" className="small" disabled={busy} onClick={() => run(async () => {
                    try {
                      await partnerPost('/api/docs/sign-finalize', { request: detail.id });
                      toast.success('Signed copy made', { detail: 'With its certificate of completion.' });
                      await changed();
                    } catch (err: any) { toast.error('Still not made', { detail: err.message }); }
                  })}>Try again</button>
                )}
              </p>
            )}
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
              {more?.record_label && <><dt>For</dt><dd>{more.record_label}</dd></>}
              {more && status !== 'completed' && <><dt>Reminders</dt><dd>{more.remind_days ? `Every ${more.remind_days} ${more.remind_days === 1 ? 'day' : 'days'}` : 'Off'}</dd></>}
              {more?.copies?.length > 0 && <><dt>Gets a copy</dt><dd>{more.copies.map((c: any) => c.name).join(', ')}</dd></>}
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
                          {status === 'sent' && s.token && ['ready', 'waiting'].includes(s.status) && (
                            <button type="button" aria-label={`Copy the signing link for ${s.name}`} title={s.status === 'waiting' ? 'They can open it now, but can sign only when it is their turn' : 'Send this link to them'}
                              onClick={() => { const url = `${window.location.origin}/sign/${s.token}`; navigator.clipboard.writeText(url).then(() => toast.success('Signing link copied', { detail: `Send it to ${s.name}${s.email ? ` (${s.email})` : ''}. ${detail.expires_at ? `It works until ${formatDate(detail.expires_at)}.` : 'It has no end date.'}` }), () => window.prompt('Copy this signing link', url)); }}>
                              Copy link
                            </button>
                          )}
                          {status === 'sent' && s.status === 'ready' && <button type="button" disabled={busy} aria-label={`Remind ${s.name}`} onClick={() => remind(s)}>Remind</button>}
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
                    <span className={`${d.timelineDot} ${d[`ev_${e.event}`] || ''}`} aria-hidden="true" />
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

      {templating && detail && <SaveTemplate request={detail} onClose={() => setTemplating(false)} onSaved={onChanged} />}
      {confirmSend && detail && (
        <Modal title="Send for signing?" onClose={() => setConfirmSend(false)}>
          <p>{detail.sequential ? `${detail.signers[0]?.name || 'The first signer'} signs first, then the others in order.` : 'Everyone can sign at once.'} After sending, the document and fields can’t change.</p>
          <div className="form-actions">
            <button className="primary" disabled={busy} aria-busy={busy} onClick={send}>{busy ? 'Sending…' : 'Send now'}</button>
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
          <button disabled={busy} aria-busy={busy} className="danger">{busy ? 'Cancelling…' : 'Cancel request'}</button>

          <button type="button" onClick={onClose}>Keep it</button>
        </div>
      </form>
    </Modal>
  );
}
