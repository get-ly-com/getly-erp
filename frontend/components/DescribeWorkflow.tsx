// "Describe it" on the Workflows page (migration 1652). Plain English -> the existing workflow vocabulary,
// read back in plain English, saved as a draft (off). Switching on needs a test run (1637) and, for sensitive
// workflows, the owner's explicit approval. Rules by default; AI only if the company switched it on.
// Hidden until migration 1652 is applied.
import { useEffect, useState } from 'react';
import { toast } from '@/components/Toast';
import { confirmDialog } from '@/components/ConfirmDialog';
import { dateTime } from '@/components/IntegrationsNav';
import { currentTenantId, rpc } from '@/lib/db';
import { getSupabase } from '@/lib/supabase';
import useSubmit from '@/lib/useSubmit';
import { parseDescription, type ParseResult } from '@/lib/nlWorkflow';

type Record_ = {
  id: string; workflow_id: string | null; description: string; source: 'rules' | 'ai'; plain: string; sensitive: string[]; at: string; by: string | null;
  approvals: { email: string | null; at: string; version: number; sensitive_confirmed: boolean }[];
  workflow: string | null; is_active: boolean | null; latest_version: number | null; latest_tested: boolean | null;
};

const WARN = { margin: 0, padding: '8px 12px', borderRadius: 8, color: 'var(--warn)', background: 'var(--warn-soft)' };
const GOOD = { margin: 0, padding: '8px 12px', borderRadius: 8, color: 'var(--good)', background: 'var(--good-soft)' };

export async function describeAvailable(): Promise<boolean> {
  try { await rpc('core', 'workflow_nl_list', { p_workflow: '00000000-0000-0000-0000-000000000000' }); return true; } catch { return false; }
}

export default function DescribeWorkflow({ onSaved, onTest }: { onSaved: () => void; onTest: (workflowId: string, name: string) => void }) {
  const [text, setText] = useState('');
  const [result, setResult] = useState<(ParseResult & { source: 'rules' | 'ai' }) | null>(null);
  const [list, setList] = useState<Record_[]>([]);
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();

  const load = async () => { try { setList(await rpc<Record_[]>('core', 'workflow_nl_list')); } catch { /* hidden by parent */ } };
  useEffect(() => { load(); }, []);

  const readRules = () => { setError(''); setResult({ ...parseDescription(text), source: 'rules' }); };
  const readAi = () => run(async () => {
    setError('');
    try {
      const [{ data }, tenant] = await Promise.all([getSupabase().auth.getSession(), currentTenantId()]);
      const r = await fetch('/api/workflows/describe', {
        method: 'POST', headers: { 'Content-Type': 'application/json', Authorization: `Bearer ${data.session?.access_token || ''}` },
        body: JSON.stringify({ tenant, text })
      });
      const json = await r.json().catch(() => null);
      if (!r.ok) throw new Error(json?.error || 'That didn’t work. Please try again.');
      setResult({ ...json, source: 'ai' });
    } catch (e: any) { setError(e.message); }
  });

  const save = () => result?.complete && result.workflow && run(async () => {
    try {
      await rpc('core', 'workflow_nl_save_draft', { p_description: text, p_source: result.source, p_parsed: result.workflow, p_plain: result.plain, p_not_understood: result.notUnderstood });
      toast.success('Saved as a draft (off)', { detail: 'Run a test, then approve it to turn it on.' });
      setText(''); setResult(null); await load(); onSaved();
    } catch (e: any) { setError(e.message); }
  });

  const approve = (r: Record_) => run(async () => {
    const sensitive = r.sensitive.length > 0;
    if (!(await confirmDialog(`Approve and turn on “${r.workflow}”?`, {
      detail: sensitive ? `This one needs explicit approval by an owner: it ${r.sensitive.join(', ')}. It will run on every matching event from now on.` : 'It will run on every matching event from now on.',
      confirmLabel: 'Approve and turn on'
    }))) return;
    try { await rpc('core', 'workflow_nl_activate', { p_request: r.id, p_confirm_sensitive: sensitive }); toast.success('Approved and turned on'); await load(); onSaved(); }
    catch (e: any) { setError(e.message); }
  });

  return (
    <div className="card stack">
      <div><h2 style={{ margin: 0 }}>Describe it</h2>
        <p className="muted small" style={{ margin: 0 }}>Write what should happen, for example: “When an invoice is created and the amount is over 10,000, notify the owner and admins.” It is read by rules; anything it can’t do is listed, not guessed.</p></div>
      <textarea value={text} maxLength={1000} rows={3} onChange={(e) => { setText(e.target.value); setResult(null); }} aria-label="Describe the workflow" />
      <div className="row-actions">
        <button type="button" className="primary" disabled={!text.trim() || busy} onClick={readRules}>Read it</button>
        <button type="button" className="ghost" disabled={!text.trim() || busy} onClick={readAi} title="Only works if AI is switched on in Settings → AI">Read it with AI</button>
      </div>
      {error && <p className="error small" style={{ margin: 0 }}>{error}</p>}

      {result && (
        <div className="stack">
          {result.workflow && <p style={GOOD}><strong>Understood{result.source === 'ai' ? ' (AI, checked against the workflow rules)' : ''}:</strong> {result.plain}</p>}
          {result.notUnderstood.length > 0 && (
            <div style={WARN}><strong>Not understood</strong>, so nothing was guessed. Change the wording, or build it by hand with New workflow:
              <ul className="small" style={{ margin: '4px 0 0' }}>{result.notUnderstood.map((x, i) => <li key={i}>{x}</li>)}</ul></div>
          )}
          {result.sensitive.length > 0 && <p style={WARN}>Needs an owner’s explicit approval before it can be turned on: it {result.sensitive.join(', ')}.</p>}
          {result.complete && (
            <div className="row-actions">
              <button type="button" className="primary" disabled={busy} onClick={save}>This is right: save as draft</button>
              <button type="button" className="ghost" onClick={() => setResult(null)}>Change the description</button>
            </div>
          )}
        </div>
      )}

      {list.length > 0 && (
        <div className="table-wrap">
          <table>
            <thead><tr><th>Described</th><th>Became</th><th>Status</th><th /></tr></thead>
            <tbody>{list.slice(0, 20).map((r) => {
              const last = r.approvals[r.approvals.length - 1];
              return (
                <tr key={r.id}>
                  <td className="small">“{r.description}”<div className="muted">{r.by || 'Someone'} · {dateTime(r.at)} · {r.source === 'ai' ? 'AI' : 'rules'}</div></td>
                  <td className="small">{r.plain}</td>
                  <td className="small">{r.workflow_id == null ? 'Workflow deleted' : r.is_active ? 'On' : r.latest_tested ? 'Tested, waiting for approval' : 'Draft: needs a test run'}
                    {last && <div className="muted">Approved by {last.email || 'someone'} · {dateTime(last.at)} · version {last.version}</div>}
                    {r.sensitive.length > 0 && <div className="muted">Owner approval needed: {r.sensitive.join(', ')}</div>}</td>
                  <td className="num" style={{ whiteSpace: 'nowrap' }}>
                    {r.workflow_id && !r.is_active && <button type="button" className="ghost small" onClick={() => onTest(r.workflow_id!, r.workflow || '')}>Test run</button>}
                    {r.workflow_id && !r.is_active && <button type="button" className="ghost small" disabled={busy || !r.latest_tested} onClick={() => approve(r)}>Approve and turn on</button>}
                  </td>
                </tr>
              );
            })}</tbody>
          </table>
        </div>
      )}
    </div>
  );
}
