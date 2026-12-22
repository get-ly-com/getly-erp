import { FormEvent, useCallback, useEffect, useMemo, useRef, useState } from 'react';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { formatDate } from '@/lib/api';
import {
  AREA_LABEL, AskAnswer as Answer, AskCatalog, AskEntry, GapResult, MAX_QUESTION, Params, PickedBy,
  askApi, matchQuestion, starterQuestions, withEnv
} from '@/lib/platformAsk';
import type { Env } from '@/lib/platformAdmin';
import a from '@/styles/access.module.css';
import { Banner, Section, errorText } from '@/components/admin/AdminKit';
import AskAnswer from './AskAnswer';
import AskGaps from './AskGaps';

// Ask a question in plain words and get a read-only answer from a fixed list. Word rules pick the question first; if
// they cannot, the optional AI helper (only when ErpJoy's own company switched AI on) picks one; if neither can, the
// question is saved as unanswered and the screen says so. Nothing here changes business data or runs SQL from text.

type Result =
  | { type: 'answer'; answer: Answer; question: string | null }
  | { type: 'gap'; gap: GapResult; question: string; aiState: 'on' | 'off' | 'no_home' | 'failed' }
  | { type: 'needs_country'; entry: AskEntry; params: Params; question: string };

const AI_NOTE = {
  on: 'AI looked through the list too and found no match.',
  off: 'AI is off for ErpJoy\'s own company, so only the words you typed were matched.',
  no_home: 'AI is not set up for this page, so only the words you typed were matched.',
  failed: 'AI did not answer this time, so only the words you typed were matched.'
} as const;

export default function AskBox({ env }: { env: Env }) {
  const [catalog, setCatalog] = useState<AskCatalog | null>(null);
  const [error, setError] = useState('');
  const [question, setQuestion] = useState('');
  const [busy, setBusy] = useState(false);
  const [result, setResult] = useState<Result | null>(null);
  const [country, setCountry] = useState('');
  const [gapsKey, setGapsKey] = useState(0);
  const [browsing, setBrowsing] = useState(false);
  const seq = useRef(0);

  const loadCatalog = useCallback(() => {
    setError('');
    return askApi.catalog().then(setCatalog).catch((err) => setError(errorText(err)));
  }, []);
  useEffect(() => { loadCatalog(); }, [loadCatalog]);

  const run = useCallback(async (entry: AskEntry, params: Params, q: string | null, pickedBy: PickedBy) => {
    const answer = await askApi.run(entry.id, withEnv(entry, params, env), q, pickedBy);
    return { type: 'answer', answer, question: q } as Result;
  }, [env]);

  const ask = async (raw: string) => {
    const q = raw.replace(/\s+/g, ' ').trim().slice(0, MAX_QUESTION);
    if (!catalog || q.length < 2 || busy) return;
    const mine = ++seq.current;
    setBusy(true);
    setResult(null);
    try {
      const next = await answerFor(q, catalog, run);
      if (mine !== seq.current) return;
      setResult(next);
      if (next.type === 'gap') setGapsKey((k) => k + 1);
      loadCatalog();   // refresh the recent questions
    } catch (err) {
      if (mine === seq.current) toast.error(errorText(err));
    } finally {
      if (mine === seq.current) setBusy(false);
    }
  };

  const answerCountry = async (e: FormEvent) => {
    e.preventDefault();
    if (result?.type !== 'needs_country' || !/^[A-Za-z]{2}$/.test(country.trim())) return;
    setBusy(true);
    try {
      setResult(await run(result.entry, { ...result.params, country: country.trim().toUpperCase() }, result.question, 'rules'));
    } catch (err) {
      toast.error(errorText(err));
    } finally {
      setBusy(false);
    }
  };

  const choose = async (entry: AskEntry) => {
    setBusy(true);
    setResult(null);
    try {
      setResult(await run(entry, {}, null, 'you'));
    } catch (err) {
      toast.error(errorText(err));
    } finally {
      setBusy(false);
    }
  };

  const starters = useMemo(() => (catalog ? starterQuestions(catalog.entries) : []), [catalog]);

  if (error && !catalog) return <ErrorNotice message={error} onRetry={loadCatalog} title="This page could not load" />;
  if (!catalog) return <SkeletonTable rows={4} columns={3} />;

  return (
    <div className="stack">
      <ErrorNotice message={error} onRetry={loadCatalog} />
      <Section title="Ask about ErpJoy" line={`Answers come only from ErpJoy's own data, for ${env === 'live' ? 'live' : 'test'} companies unless you say otherwise. Asking never changes a company's data.`}>
        <form onSubmit={(e) => { e.preventDefault(); ask(question); }} className={a.row} style={{ gap: 8, flexWrap: 'wrap' }}>
          <input type="search" aria-label="Your question" placeholder="For example: what is our revenue?" maxLength={MAX_QUESTION}
            value={question} onChange={(e) => setQuestion(e.target.value)} style={{ flex: '1 1 320px' }} disabled={busy} />
          <button type="submit" disabled={busy || question.trim().length < 2}>{busy ? 'Answering…' : 'Ask'}</button>
          <button type="button" className="ghost" onClick={() => setBrowsing((b) => !b)} aria-expanded={browsing}>
            {browsing ? 'Hide the questions it knows' : 'Questions it knows'}
          </button>
        </form>
        {!result && !busy && starters.length > 0 && (
          <div className={a.row} style={{ gap: 6, flexWrap: 'wrap' }}>
            {starters.map((s) => (
              <button key={s} type="button" className="small ghost" onClick={() => { setQuestion(s); ask(s); }}>{s}</button>
            ))}
          </div>
        )}
      </Section>

      {browsing && <CatalogList entries={catalog.entries} onChoose={choose} busy={busy} />}

      {busy && <SkeletonTable rows={3} columns={3} />}
      {result?.type === 'answer' && <AskAnswer answer={result.answer} question={result.question} />}
      {result?.type === 'needs_country' && (
        <Section title={result.entry.label} line="This question needs a country.">
          <form onSubmit={answerCountry} className={a.row} style={{ gap: 8 }}>
            <input aria-label="Country code" placeholder="Two-letter code, like AE" maxLength={2} value={country}
              onChange={(e) => setCountry(e.target.value.replace(/[^A-Za-z]/g, ''))} style={{ width: 200 }} />
            <button type="submit" disabled={busy || country.length !== 2}>Answer</button>
          </form>
        </Section>
      )}
      {result?.type === 'gap' && (
        <Section title="No answer to that yet" line={`You asked: “${result.question}”`}>
          <p style={{ margin: 0 }}>This page does not know how to answer that. Your question is saved in the list below so it can be added.</p>
          <Banner>
            {result.gap.asks > 1 ? `Asked ${result.gap.asks} times so far. ` : ''}{AI_NOTE[result.aiState]} Nothing was guessed.
          </Banner>
        </Section>
      )}

      {catalog.recent.length > 0 && (
        <Section title="Your recent questions">
          <ul className="small" style={{ margin: 0, paddingLeft: 18 }}>
            {catalog.recent.map((r, i) => (
              <li key={`${r.at}-${i}`}>
                {r.question ? <button type="button" className="link" onClick={() => { setQuestion(r.question!); ask(r.question!); }}>{r.question}</button>
                  : <span>{catalog.entries.find((e) => e.id === r.catalog_id)?.label || 'Chosen from the list'}</span>}
                <span className="muted"> · {formatDate(r.at)}{r.answered ? '' : ' · no answer'}</span>
              </li>
            ))}
          </ul>
        </Section>
      )}

      <AskGaps refreshKey={gapsKey} />
    </div>
  );
}

// Rules first; AI only if they found nothing and it is switched on; otherwise the question is saved.
async function answerFor(q: string, catalog: AskCatalog, run: (e: AskEntry, p: Params, q: string | null, by: PickedBy) => Promise<Result>): Promise<Result> {
  const byId = new Map(catalog.entries.map((e) => [e.id, e]));
  const match = matchQuestion(q, catalog.entries, catalog.today);
  if (match && match.missing.length === 0) return run(byId.get(match.id)!, match.params, q, 'rules');

  let aiState: 'on' | 'off' | 'no_home' | 'failed' = 'off';
  let picked: { id: string; params: Params } | null = null;
  try {
    const pick = await askApi.aiPick(q);
    aiState = pick.ai;
    picked = pick.picked;
  } catch {
    aiState = 'failed';
  }
  const entry = picked && byId.get(picked.id);
  if (entry) return run(entry, picked.params, q, 'ai');
  if (match) return { type: 'needs_country', entry: byId.get(match.id)!, params: match.params, question: q };
  const gap = await askApi.gap(q, aiState === 'on' ? 'ai_declined' : 'no_match');
  return { type: 'gap', gap, question: q, aiState };
}

function CatalogList({ entries, onChoose, busy }: { entries: AskEntry[]; onChoose: (e: AskEntry) => void; busy: boolean }) {
  const areas = [...new Set(entries.map((e) => e.area))];
  if (!entries.length) return <EmptyState compact icon="inbox" title="No questions yet" line="The list of questions is empty." />;
  return (
    <Section title="Questions it knows" line="Pick one to get its answer, or type it your own way above.">
      {areas.map((area) => (
        <div key={area}>
          <h3 className="small" style={{ margin: '8px 0 4px' }}>{AREA_LABEL[area] || area}</h3>
          <ul className="small" style={{ margin: 0, paddingLeft: 18 }}>
            {entries.filter((e) => e.area === area).map((e) => (
              <li key={e.id}>
                <button type="button" className="link" disabled={busy} onClick={() => onChoose(e)}>{e.label}</button>
                <span className="muted"> · {e.description}</span>
              </li>
            ))}
          </ul>
        </div>
      ))}
    </Section>
  );
}
