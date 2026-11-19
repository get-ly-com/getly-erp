import { useState } from 'react';
import AccountingNav from '@/components/AccountingNav';
import { PageHead } from '@/components/AccountingKit';
import AppShell from '@/components/AppShell';
import { copyText, publicLink, Tabs, useAccountingData, useAction } from '@/components/IndustryKit';
import { SkeletonTable } from '@/components/Skeleton';
import { formatDate, money, today } from '@/lib/api';
import { rpc } from '@/lib/db';

// Rating, quotes (by staff or online) and policyholders' own web page.
export default function InsuranceQuotes() {
  return <AppShell><QuotesApp /></AppShell>;
}

function QuotesApp() {
  const { data, error, reload } = useAccountingData<any>('ins_quotes_overview');
  const { busy, act } = useAction(reload);
  const [tab, setTab] = useState<'quotes' | 'rating' | 'portal'>('quotes');
  const [rating, setRating] = useState<any | null>(null);
  const [quote, setQuote] = useState<any | null>(null);

  if (!data) return <div className="stack"><AccountingNav />{error ? <p className="error">{error}</p> : <SkeletonTable rows={5} columns={6} />}</div>;
  const product = quote && data.products.find((p: any) => p.id === quote.product_id);

  const saveRating = () => act(() => rpc('accounting', 'save_ins_rating', { p_product: rating.id, p_data: {
    base_rate: rating.base_rate, min_premium: rating.min_premium, online: rating.online, description: rating.description,
    factors: rating.factors.map((f: any) => ({ question: f.question, options: f.options.filter((o: any) => o.label).map((o: any) => ({ label: o.label, factor: Number(o.factor) })) })) } }), 'Rating saved').then((r) => r && setRating(null));

  return (
    <div className="stack">
      <AccountingNav />
      <PageHead title="Rating and quotes" line="Set how each product is priced, quote customers in seconds, let people get a price online, and give policyholders their own page." />
      <Tabs value={tab} onChange={setTab} options={[['quotes', 'Quotes'], ['rating', 'Rating'], ['portal', 'Online quotes and policyholder pages']]} />

      {tab === 'quotes' && <>
        <button onClick={() => setQuote({ answers: {} })}>New quote</button>
        {quote && (
          <form className="card" onSubmit={(e) => { e.preventDefault(); act(() => rpc('accounting', 'ins_quote_create', { p_data: quote }), 'Quote made').then((r) => r && setQuote(null)); }}>
            <div className="form-grid">
              <label>Product<select required value={quote.product_id || ''} onChange={(e) => setQuote({ ...quote, product_id: e.target.value, answers: {} })}><option value="">Choose…</option>
                {data.products.filter((p: any) => p.active && Number(p.base_rate) > 0).map((p: any) => <option key={p.id} value={p.id}>{p.name}</option>)}</select></label>
              <label>Customer name<input required value={quote.name || ''} onChange={(e) => setQuote({ ...quote, name: e.target.value })} /></label>
              <label>Email<input type="email" value={quote.email || ''} onChange={(e) => setQuote({ ...quote, email: e.target.value })} /></label>
              <label>Phone<input value={quote.phone || ''} onChange={(e) => setQuote({ ...quote, phone: e.target.value })} /></label>
              <label>Amount to insure<input required type="number" min="1" value={quote.sum_insured || ''} onChange={(e) => setQuote({ ...quote, sum_insured: e.target.value })} /></label>
              {product?.factors.map((f: any) => (
                <label key={f.id}>{f.question}<select required value={quote.answers[f.id] || ''} onChange={(e) => setQuote({ ...quote, answers: { ...quote.answers, [f.id]: e.target.value } })}>
                  <option value="">Choose…</option>{f.options.map((o: any) => <option key={o.label} value={o.label}>{o.label}</option>)}</select></label>
              ))}
            </div>
            <div className="form-actions"><button type="button" onClick={() => setQuote(null)}>Cancel</button><button className="primary" disabled={busy}>Price it</button></div>
          </form>
        )}
        <div className="card table-wrap">
          <table><thead><tr><th>#</th><th>Customer</th><th>Product</th><th className="num">Insured</th><th className="num">Premium</th><th>Valid to</th><th>Status</th><th /></tr></thead>
            <tbody>{data.quotes.map((q: any) => (
              <tr key={q.id}><td>{q.number}</td><td>{q.name}<div className="muted small">{q.email} {q.source === 'online' ? '· online' : ''}</div></td><td>{q.product}</td>
                <td className="num">{money(q.sum_insured)}</td><td className="num">{money(q.premium)}<div className="muted small">{q.breakdown.factors.map((f: any) => `${f.answer} ×${f.factor}`).join(' · ')}</div></td>
                <td>{formatDate(q.valid_until)}</td><td>{q.status}</td>
                <td>{['quoted', 'accepted'].includes(q.status) && <span className="row" style={{ gap: 6 }}>
                  {data.is_manager && <button className="small" onClick={() => { const start = window.prompt('Cover starts (YYYY-MM-DD)', today()); if (!start) return; const n = window.prompt('Number of instalments', '1');
                    act(() => rpc('accounting', 'ins_quote_convert', { p_quote: q.id, p_start: start, p_instalments: Number(n || 1) }), 'Policy issued'); }}>Issue policy</button>}
                  <button className="small" onClick={() => act(() => rpc('accounting', 'ins_quote_decline', { p_quote: q.id }), 'Quote closed')}>Decline</button></span>}</td></tr>
            ))}</tbody></table>
          {data.quotes.length === 0 && <p className="muted">No quotes yet.</p>}
        </div>
      </>}

      {tab === 'rating' && <>
        {rating ? (
          <div className="card">
            <h2>{rating.name}</h2>
            <div className="form-grid">
              <label>Base rate per 1,000 insured per year<input type="number" step="0.0001" min="0" value={rating.base_rate} onChange={(e) => setRating({ ...rating, base_rate: e.target.value })} /></label>
              <label>Minimum premium<input type="number" step="0.01" min="0" value={rating.min_premium} onChange={(e) => setRating({ ...rating, min_premium: e.target.value })} /></label>
              <label className="row"><input type="checkbox" checked={rating.online} onChange={(e) => setRating({ ...rating, online: e.target.checked })} /> Offer on the online quote page</label>
              <label>What it covers (shown online)<input value={rating.description || ''} onChange={(e) => setRating({ ...rating, description: e.target.value })} /></label>
            </div>
            <h3>Rating questions</h3>
            <p className="muted small">Each answer multiplies the rate. 1 = no change, 1.25 = 25% more, 0.9 = 10% less.</p>
            {rating.factors.map((f: any, i: number) => (
              <div key={i} className="card">
                <label>Question<input value={f.question} onChange={(e) => { const x = [...rating.factors]; x[i] = { ...f, question: e.target.value }; setRating({ ...rating, factors: x }); }} /></label>
                {f.options.map((o: any, j: number) => (
                  <div key={j} className="form-grid">
                    <label>Answer<input value={o.label} onChange={(e) => { const x = [...rating.factors]; const os = [...f.options]; os[j] = { ...o, label: e.target.value }; x[i] = { ...f, options: os }; setRating({ ...rating, factors: x }); }} /></label>
                    <label>Factor<input type="number" step="0.01" value={o.factor} onChange={(e) => { const x = [...rating.factors]; const os = [...f.options]; os[j] = { ...o, factor: e.target.value }; x[i] = { ...f, options: os }; setRating({ ...rating, factors: x }); }} /></label>
                  </div>
                ))}
                <div className="row" style={{ gap: 6 }}>
                  <button type="button" className="small" onClick={() => { const x = [...rating.factors]; x[i] = { ...f, options: [...f.options, { label: '', factor: 1 }] }; setRating({ ...rating, factors: x }); }}>Add answer</button>
                  <button type="button" className="small" onClick={() => setRating({ ...rating, factors: rating.factors.filter((_: any, k: number) => k !== i) })}>Remove question</button>
                </div>
              </div>
            ))}
            <button type="button" onClick={() => setRating({ ...rating, factors: [...rating.factors, { question: '', options: [{ label: '', factor: 1 }] }] })}>Add question</button>
            <div className="form-actions"><button type="button" onClick={() => setRating(null)}>Cancel</button><button className="primary" disabled={busy} onClick={saveRating}>Save</button></div>
          </div>
        ) : (
          <div className="card table-wrap">
            <table><thead><tr><th>Product</th><th className="num">Base rate</th><th className="num">Minimum</th><th>Questions</th><th>Online</th><th /></tr></thead>
              <tbody>{data.products.map((p: any) => (
                <tr key={p.id}><td>{p.name}<div className="muted small">{p.line} · {p.term_months} months</div></td><td className="num">{Number(p.base_rate) || '—'}</td><td className="num">{money(p.min_premium)}</td>
                  <td>{p.factors.map((f: any) => f.question).join(', ') || '—'}</td><td>{p.online ? 'Yes' : 'No'}</td>
                  <td>{data.is_manager && <button className="small" onClick={() => setRating({ ...p, factors: p.factors.map((f: any) => ({ question: f.question, options: f.options })) })}>Set rating</button>}</td></tr>
              ))}</tbody></table>
            {data.products.length === 0 && <p className="muted">Add products on the Insurance page first.</p>}
          </div>
        )}
      </>}

      {tab === 'portal' && <>
        <div className="card">
          <h2>Online quote page</h2>
          {data.portal?.quote_token ? <p>Anyone with this link can price the products marked online and accept a quote: <button className="small" onClick={() => copyText(publicLink(`/quote/${data.portal.quote_token}`))}>Copy link</button></p>
            : <p className="muted">Not published.</p>}
          {data.is_manager && <button onClick={() => act(() => rpc('accounting', 'ins_portal_settings_save', { p_data: { publish: !data.portal?.quote_token } }), data.portal?.quote_token ? 'Page taken down' : 'Page published')}>
            {data.portal?.quote_token ? 'Take the page down' : 'Publish the quote page'}</button>}
        </div>
        <div className="card table-wrap">
          <h2>Policyholder pages</h2>
          <p className="muted small">Each policyholder can see their policies and instalments, pay online when card payments are on, and report a claim.</p>
          <table><thead><tr><th>Policyholder</th><th className="num">Policies</th><th /></tr></thead>
            <tbody>{data.holders.map((h: any) => (
              <tr key={h.contact_id}><td>{h.name}<div className="muted small">{h.email}</div></td><td className="num">{h.policies}</td>
                <td className="row" style={{ gap: 6 }}>{h.link && <button className="small" onClick={() => copyText(publicLink(`/policyholder/${h.link}`))}>Copy link</button>}
                  {data.is_manager && <button className="small" onClick={() => act(() => rpc('accounting', 'policyholder_link', { p_contact: h.contact_id, p_active: !h.link }), h.link ? 'Link turned off' : 'Page made')}>{h.link ? 'Turn off' : 'Make page'}</button>}</td></tr>
            ))}</tbody></table>
        </div>
        {data.web_claims.length > 0 && (
          <div className="card"><h2>Claims reported online</h2>
            {data.web_claims.map((k: any) => <div key={k.number} className="small">Claim {k.number} on policy {k.policy} · {formatDate(k.notified_on)} · {k.status} · {k.description}</div>)}</div>
        )}
      </>}
    </div>
  );
}
