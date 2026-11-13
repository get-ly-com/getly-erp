import Head from 'next/head';
import { useRouter } from 'next/router';
import { FormEvent, useEffect, useState } from 'react';
import { formatDate } from '@/lib/api';
import { getSupabase } from '@/lib/supabase';
import useSubmit from '@/lib/useSubmit';

// Public page a supplier opens from a private link to share its carbon figures. No account needed:
// the link is the key, and it only shows this one request. The answer goes to the buyer's
// Governance > Carbon > Supplier emissions page and replaces their spend-based estimate.

type Survey = {
  company: string; supplier: string; period_from: string; period_to: string; message: string | null; status: string; open: boolean;
  review_note: string | null;
  answer: { scope1_t: number | null; scope2_t: number | null; scope3_t: number | null; method: string | null; share_pct: number | null;
    evidence_url: string | null; evidence_note: string | null; respondent: string | null; submitted_at: string } | null;
};

const METHODS: [string, string][] = [
  ['supplier_specific', 'Measured from our own records (meters, fuel, invoices)'],
  ['hybrid', 'Partly measured, partly estimated'],
  ['average_data', 'Industry averages for the products we sell'],
  ['spend_based', 'Estimated from spend'],
  ['other', 'Other']
];

const call = async (name: string, args: Record<string, unknown>) => {
  const { data, error } = await getSupabase().rpc(name, args);
  if (error) throw new Error(error.message || 'That didn’t work. Please try again.');
  return data;
};

const str = (v: unknown) => (v === null || v === undefined ? '' : String(v));

export default function EmissionsSurvey() {
  const router = useRouter();
  const token = typeof router.query.token === 'string' ? router.query.token : '';
  const [survey, setSurvey] = useState<Survey | null>(null);
  const [error, setError] = useState('');
  const [sent, setSent] = useState(false);
  const [form, setForm] = useState({ scope1_t: '', scope2_t: '', scope3_t: '', share_pct: '', method: '', evidence_url: '', evidence_note: '', respondent: '' });
  const { busy, run } = useSubmit();
  const set = (key: string, value: string) => setForm((f) => ({ ...f, [key]: value }));

  useEffect(() => {
    if (!token) return;
    call('emissions_survey', { p_token: token })
      .then((data: Survey) => {
        setSurvey(data);
        const a = data.answer;
        if (a) setForm({ scope1_t: str(a.scope1_t), scope2_t: str(a.scope2_t), scope3_t: str(a.scope3_t), share_pct: str(a.share_pct), method: str(a.method),
          evidence_url: str(a.evidence_url), evidence_note: str(a.evidence_note), respondent: str(a.respondent) });
      })
      .catch((err) => setError(err.message));
  }, [token]);

  const submit = (event: FormEvent) => {
    event.preventDefault();
    run(async () => {
      try {
        setError('');
        await call('emissions_survey_submit', { p_token: token, p_data: form });
        setSent(true);
      } catch (err: any) { setError(err.message); }
    });
  };

  const total = (Number(form.scope1_t) || 0) + (Number(form.scope2_t) || 0) + (Number(form.scope3_t) || 0);
  const share = Number(form.share_pct) || 100;

  return (
    <div className="auth" style={{ maxWidth: 640 }}>
      <Head><title>Carbon figures{survey ? ` for ${survey.company}` : ''}</title><meta name="robots" content="noindex" /></Head>
      {!survey && !error && <p className="muted">Loading…</p>}
      {!survey && error && <><h1>Link not working</h1><p className="error">{error}</p></>}
      {survey && sent && (
        <>
          <h1>Thank you</h1>
          <p>Your figures have gone to {survey.company}. You can open this link again to change them until they are accepted.</p>
        </>
      )}
      {survey && !sent && (
        <>
          <h1>Carbon figures for {survey.company}</h1>
          <p className="muted">
            {survey.company} asks {survey.supplier} for its greenhouse gas emissions from {formatDate(survey.period_from)} to {formatDate(survey.period_to)},
            in tonnes of CO2 equivalent (tCO2e). Your real figures replace a rough estimate they would otherwise make from what they spent with you.
          </p>
          {survey.message && <blockquote style={{ whiteSpace: 'pre-wrap', margin: '8px 0', paddingLeft: 12, borderLeft: '3px solid var(--border, #ddd)' }}>{survey.message}</blockquote>}
          {survey.status === 'rejected' && survey.review_note && <p className="notice">They asked for a change: {survey.review_note}</p>}
          {survey.status === 'accepted' && <p className="notice">Your answer has been accepted. Thank you.</p>}

          {survey.open ? (
            <form onSubmit={submit}>
              <label>Scope 1, tCO2e <span className="muted small">(fuel you burn: vehicles, boilers, machines)</span>
                <input type="number" min="0" step="any" inputMode="decimal" value={form.scope1_t} onChange={(e) => set('scope1_t', e.target.value)} />
              </label>
              <label>Scope 2, tCO2e <span className="muted small">(electricity, heat and steam you buy)</span>
                <input type="number" min="0" step="any" inputMode="decimal" value={form.scope2_t} onChange={(e) => set('scope2_t', e.target.value)} />
              </label>
              <label>Scope 3, tCO2e <span className="muted small">(optional: what you buy, transport, and the rest)</span>
                <input type="number" min="0" step="any" inputMode="decimal" value={form.scope3_t} onChange={(e) => set('scope3_t', e.target.value)} />
              </label>
              <label>Share that relates to {survey.company}, % <span className="muted small">(leave empty if the figures above are already only for them; otherwise, for example, their share of your sales)</span>
                <input type="number" min="0.0001" max="100" step="any" inputMode="decimal" value={form.share_pct} onChange={(e) => set('share_pct', e.target.value)} />
              </label>
              <label>How you worked them out
                <select required value={form.method} onChange={(e) => set('method', e.target.value)}>
                  <option value="">Choose one</option>
                  {METHODS.map(([value, label]) => <option key={value} value={value}>{label}</option>)}
                </select>
              </label>
              <label>Link to evidence <span className="muted small">(optional: a report, CDP response or certificate)</span>
                <input type="url" maxLength={500} placeholder="https://" value={form.evidence_url} onChange={(e) => set('evidence_url', e.target.value)} />
              </label>
              <label>Notes <span className="muted small">(optional: what is included, the standard you followed)</span>
                <textarea rows={3} maxLength={2000} value={form.evidence_note} onChange={(e) => set('evidence_note', e.target.value)} />
              </label>
              <label>Your name
                <input maxLength={160} value={form.respondent} onChange={(e) => set('respondent', e.target.value)} />
              </label>
              {total > 0 && <p className="muted small">{survey.company} will count {(total * share / 100).toLocaleString('en-US', { maximumFractionDigits: 3 })} tCO2e for this period.</p>}
              {error && <p className="error">{error}</p>}
              <button className="primary" disabled={busy}>{survey.answer ? 'Send changes' : 'Send figures'}</button>
            </form>
          ) : survey.status !== 'accepted' && <p className="muted">This request is closed.</p>}
        </>
      )}
    </div>
  );
}
