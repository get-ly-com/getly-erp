import { ReactNode, useCallback, useEffect, useState } from 'react';
import ErrorNotice from '@/components/ErrorNotice';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';
import { EmailBlock, dateTimeText } from '@/lib/marketing';
import useSubmit from '@/lib/useSubmit';
import { CompareBars } from '@/components/ui/DataViz';
import Stat from '@/components/ui/Stat';
import m from '@/styles/marketing.module.css';
import { confirmDialog } from '@/components/ConfirmDialog';

// A/B test for one email campaign: version B (subject and/or content), a test group, and how the
// winner is picked. The database (marketing.ab_tick) starts the test and sends the winner to the rest.

type VariantStats = { people: number; sent: number; opened: number; clicked: number; open_rate: number; click_rate: number };
export type AbTest = {
  enabled: boolean; subject_b: string | null; preheader_b: string | null; blocks_b: EmailBlock[] | null;
  test_percent: number; wait_hours: number; metric: 'open' | 'click'; stage: 'ready' | 'waiting' | 'testing' | 'done';
  start_at: string | null; decide_at: string | null; decided_at: string | null; winner: 'a' | 'b' | null;
  test_size: number | null; rest_size: number | null; problem: string | null; campaign_status: string;
  stats: Record<string, VariantStats>; all: Record<string, VariantStats>;
};

type Props = {
  campaignId: string;
  subjectA: string;
  blocksA: EmailBlock[];
  canEdit: boolean;
  editor: (blocks: EmailBlock[], onChange: (blocks: EmailBlock[]) => void) => ReactNode;
  onState: (test: AbTest | null) => void;
  refreshKey?: number;
};

export default function AbTestCard({ campaignId, subjectA, blocksA, canEdit, editor, onState, refreshKey }: Props) {
  const [test, setTest] = useState<AbTest | null>(null);
  const [form, setForm] = useState({ enabled: false, subject_b: '', preheader_b: '', own_content: false, blocks_b: [] as EmailBlock[], test_percent: '20', wait_hours: '4', metric: 'open' });
  const [dirty, setDirty] = useState(false);
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();

  const take = (t: AbTest) => {
    setTest(t);
    onState(t);
    setForm({
      enabled: t.enabled, subject_b: t.subject_b || '', preheader_b: t.preheader_b || '', own_content: !!t.blocks_b,
      blocks_b: t.blocks_b || [], test_percent: String(t.test_percent), wait_hours: String(t.wait_hours), metric: t.metric
    });
    setDirty(false);
  };

  const load = useCallback(async () => {
    try { take(await rpc<AbTest>('marketing', 'ab_get', { p_campaign: campaignId })); setError(''); }
    catch (err: any) { setError(err.message); }
  }, [campaignId]);
  useEffect(() => { load(); }, [load, refreshKey]);

  // While the test runs, check now and then for the winner
  useEffect(() => {
    if (test?.stage !== 'testing' && test?.stage !== 'waiting') return;
    const timer = setInterval(load, 60000);
    return () => clearInterval(timer);
  }, [test?.stage, load]);

  if (error) return <section className="card"><h2 className={m.title}>A/B test</h2><ErrorNotice message={error} onRetry={load} /></section>;
  if (!test) return null;

  const set = (patch: Partial<typeof form>) => { setForm((f) => ({ ...f, ...patch })); setDirty(true); };
  const editable = canEdit && test.campaign_status === 'draft' && (test.stage === 'ready' || test.stage === 'waiting');

  const save = () => run(async () => {
    try {
      take(await rpc<AbTest>('marketing', 'ab_save', {
        p_campaign: campaignId,
        p_data: {
          enabled: form.enabled, subject_b: form.subject_b, preheader_b: form.preheader_b,
          blocks_b: form.own_content ? form.blocks_b : null,
          test_percent: Number(form.test_percent), wait_hours: Number(form.wait_hours), metric: form.metric
        }
      }));
      toast.success(form.enabled ? 'A/B test saved' : 'A/B test turned off');
    } catch (err: any) { toast.error('Couldn’t save the test', { detail: err.message }); }
  });

  const action = (name: 'unschedule' | 'decide_now') => run(async () => {
    if (name === 'decide_now' && !(await confirmDialog('Pick the winner now and send it to everyone else?'))) return;
    try {
      take(await rpc<AbTest>('marketing', 'ab_action', { p_campaign: campaignId, p_action: name }));
      toast.info(name === 'unschedule' ? 'Test taken back' : 'Winner picked', { detail: name === 'unschedule' ? 'The campaign is a draft again.' : 'It goes to everyone else within a few minutes.' });
    } catch (err: any) { toast.error('That didn’t work', { detail: err.message }); }
  });

  const rate = (s?: VariantStats) => (s ? (test.metric === 'click' ? s.click_rate : s.open_rate) : 0);
  const a = test.stats?.a;
  const b = test.stats?.b;
  const stageLine = test.stage === 'waiting' ? `Starts ${dateTimeText(test.start_at)} with ${test.test_percent}% of the audience`
    : test.stage === 'testing' ? `Testing on ${test.test_size} people. The winner goes to everyone else ${dateTimeText(test.decide_at)}.`
    : test.stage === 'done' && test.winner ? `Version ${test.winner.toUpperCase()} won on ${test.metric === 'click' ? 'clicks' : 'opens'} and went to ${test.rest_size || 0} more people.`
    : test.stage === 'done' ? 'Finished' : '';

  return (
    <section className="card">
      <h2 className={m.title}>A/B test <span className="muted small">Try two versions on a small group, then send the better one to the rest</span></h2>
      {test.problem && <p className="notice" role="alert">{test.problem}</p>}
      {stageLine && <p className="small" style={{ marginTop: 0 }}><strong>{stageLine}</strong></p>}

      {(test.stage === 'testing' || test.stage === 'done') && (a || b) && (
        <>
        <div className="stats" style={{ marginBottom: 12 }}>
          {(['a', 'b'] as const).map((v) => {
            const s = test.stats?.[v];
            return (
              <Stat key={v} label={`Version ${v.toUpperCase()}${test.winner === v ? ' (winner)' : ''}`} value={`${rate(s)}%`} tone={test.winner === v ? 'good' : undefined}
                note={`${test.metric === 'click' ? 'clicked' : 'opened'} · ${s?.sent || 0} sent, ${s?.opened || 0} opened, ${s?.clicked || 0} clicked`} />
            );
          })}
        </div>
        <CompareBars rows={(['a', 'b'] as const).map((v) => ({ label: `Version ${v.toUpperCase()}`, pct: Number(rate(test.stats?.[v])) || 0, tone: test.winner === v ? 'good' : 'accent' }))}
          note={test.stage === 'testing'
            ? ((a?.sent || 0) + (b?.sent || 0) < 100
              ? 'Fewer than 100 people so far, so the lead can still change. Wait for the timer rather than picking now.'
              : rate(a) === rate(b) ? 'Level so far. A tie keeps version A.' : `Version ${rate(a) > rate(b) ? 'A' : 'B'} is ahead on ${test.metric === 'click' ? 'clicks' : 'opens'}.`)
            : undefined} />
        </>
      )}

      <fieldset disabled={!editable || busy} className={m.fields}>
        <label className={m.check}><input type="checkbox" checked={form.enabled} onChange={(e) => set({ enabled: e.target.checked })} /> Test a second version of this email</label>
        {form.enabled && <>
          <label>Version B subject line
            <input value={form.subject_b} maxLength={200} placeholder={subjectA ? `Version A: ${subjectA}` : 'A different subject'} onChange={(e) => set({ subject_b: e.target.value })} />
            <span className={m.hint}>Leave empty to keep version A’s subject and only test the content.</span>
          </label>
          <label>Version B preview line<input value={form.preheader_b} maxLength={200} placeholder="Optional" onChange={(e) => set({ preheader_b: e.target.value })} /></label>
          <label className={m.check}>
            <input type="checkbox" checked={form.own_content} onChange={(e) => set({ own_content: e.target.checked, blocks_b: e.target.checked && !form.blocks_b.length ? blocksA.map((x) => ({ ...x })) : form.blocks_b })} />
            Version B has different content
          </label>
          {form.own_content && editor(form.blocks_b, (blocks_b) => set({ blocks_b }))}
          <div className={m.row}>
            <label className={m.grow}>Test group (% of the audience)
              <input type="number" inputMode="numeric" min={2} max={100} step={1} value={form.test_percent} onChange={(e) => set({ test_percent: e.target.value })} />
              <span className={m.hint}>Split half A, half B. 100% sends both versions to everyone, with no winner step.</span>
            </label>
            <label className={m.grow}>Pick the winner after (hours)
              <input type="number" inputMode="numeric" min={1} max={72} step={1} value={form.wait_hours} onChange={(e) => set({ wait_hours: e.target.value })} />
            </label>
            <label className={m.grow}>Winner is the one with more
              <select value={form.metric} onChange={(e) => set({ metric: e.target.value })}>
                <option value="open">Opens</option>
                <option value="click">Clicks</option>
              </select>
            </label>
          </div>
          <span className={m.hint}>Opens are counted by an image in the email, so some mail apps under-count them. Clicks are more reliable for small lists. A tie keeps version A.</span>
        </>}
      </fieldset>
      {editable && (dirty || test.stage === 'waiting') && (
        <div className="form-actions">
          {dirty && <button className="primary" onClick={save} disabled={busy} aria-busy={busy || undefined}>{busy ? 'Saving…' : 'Save test'}</button>}
          {test.stage === 'waiting' && <button onClick={() => action('unschedule')} disabled={busy}>Take back the test</button>}
        </div>
      )}
      {canEdit && test.stage === 'testing' && <div className="form-actions"><button onClick={() => action('decide_now')} disabled={busy}>Pick the winner now</button></div>}
      {form.enabled && editable && !dirty && test.stage === 'ready' && <p className="muted small">Use Schedule or send to start the test.</p>}
    </section>
  );
}
