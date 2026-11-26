// Framework reports (Consulting toolkit, migration 977): turns one framework's board into the pages a strategy firm
// would write about it: the answer, key insights, what it means, and the analysis laid out. Fixed rules on what the
// board holds (the company's own items first, the suggestions from the books when the board is empty). No AI.

export type FwItem = {
  id?: string; section: string; parent_id?: string | null; title: string; note?: string | null;
  score?: number | null; score2?: number | null; extra?: Record<string, any>; src: 'board' | 'books';
};
export type FwSection = { key: string; label: string };
export type FwData = {
  key: string; family: string; name: string; purpose: string; how: string; layout: string; sections: FwSection[];
  x_label: string | null; y_label: string | null; x_mid: number | null; y_mid: number | null; base: string;
  items: (Omit<FwItem, 'src'>)[]; suggestions: (Omit<FwItem, 'src' | 'id'> & { parent?: string; basis?: string })[];
};
export type FwAnalysis = {
  answer: string; insights: string[]; implications: string[];
  groups: { label: string; rows: { title: string; note?: string | null; value?: string; tag?: string; depth?: number }[] }[];
  source: 'board' | 'books' | 'none'; count: number;
};

const n = (v: any) => (v === null || v === undefined || v === '' ? null : Number(v));
const pct = (a: number, b: number) => (b ? Math.round((a / b) * 100) : 0);
const plural = (k: number, one: string, many = `${one}s`) => `${k} ${k === 1 ? one : many}`;
const vrio = (e: Record<string, any> = {}) => (!e.v ? 'Disadvantage' : !e.r ? 'Parity' : !e.i ? 'Short-term edge' : !e.o ? 'Edge not used' : 'Lasting edge');

// the board if it has anything, otherwise what the books suggest (with tree parents resolved by title)
export function boardOf(fw: FwData): FwItem[] {
  if (fw.items.length) return fw.items.map((i) => ({ ...i, src: 'board' as const }));
  const ids = new Map<string, string>();
  return fw.suggestions.map((s, i) => {
    const id = `s${i}`; ids.set(s.title, id);
    return { id, section: s.section, title: s.title, note: s.note, score: s.score, score2: s.score2, extra: s.extra, src: 'books' as const, parent_id: s.parent ? ids.get(s.parent) || null : null };
  });
}

export function analyse(fw: FwData, money: (v: number) => string): FwAnalysis {
  const items = boardOf(fw);
  const source = !items.length ? 'none' : items[0].src;
  const sec = (k: string) => items.filter((i) => i.section === k);
  const label = (k: string) => fw.sections.find((s) => s.key === k)?.label || k;
  const groupsBySection = () => fw.sections.map((s) => ({ label: s.label, rows: sec(s.key).map((i) => ({ title: i.title, note: i.note,
    value: n(i.score) !== null ? String(n(i.score)) + (n(i.score2) !== null ? ` / ${n(i.score2)}` : '') : undefined })) }));
  const out: FwAnalysis = { answer: '', insights: [], implications: [], groups: groupsBySection(), source, count: items.length };
  if (!items.length) {
    out.answer = `${fw.name} has nothing on it yet. It needs what you know about the business.`;
    out.implications = ['Open the board, add the first items, then come back to this report.'];
    out.groups = [];
    return out;
  }

  switch (fw.key) {
    case 'swot': {
      const [s, w, o, t] = ['s', 'w', 'o', 't'].map(sec);
      out.answer = w.length + t.length > s.length + o.length
        ? `The business is on the back foot: ${plural(w.length, 'weakness', 'weaknesses')} and ${plural(t.length, 'threat')} outweigh ${plural(s.length, 'strength')} and ${plural(o.length, 'opportunity', 'opportunities')}. Defend first, then grow.`
        : `The business has more going for it than against it: ${plural(s.length, 'strength')} and ${plural(o.length, 'opportunity', 'opportunities')} against ${plural(w.length, 'weakness', 'weaknesses')} and ${plural(t.length, 'threat')}. Press the advantage.`;
      // TOWS: pair the inside with the outside
      if (s[0] && o[0]) out.insights.push(`Use "${s[0].title}" to go after "${o[0].title}" (strength × opportunity).`);
      if (s[0] && t[0]) out.insights.push(`Lean on "${s[0].title}" to blunt "${t[0].title}" (strength × threat).`);
      if (w[0] && o[0]) out.insights.push(`Fix "${w[0].title}" so it does not cost you "${o[0].title}" (weakness × opportunity).`);
      if (w[0] && t[0]) out.insights.push(`"${w[0].title}" combined with "${t[0].title}" is the danger zone: act on it first (weakness × threat).`);
      if (!o.length) out.implications.push('No opportunities are written down. A SWOT without them only describes the present; add where the market is going.');
      if (!s.length) out.implications.push('No strengths are written down. Ask your best customers why they buy from you.');
      out.implications.push('Turn the pairs above into moves with an owner and a date; that is what makes a SWOT useful.');
      break;
    }
    case 'bcg':
    case 'ge_nine_box': {
      const placed = items.filter((i) => n(i.score) !== null && n(i.score2) !== null);
      const fresh = placed.filter((i) => i.extra?.new);
      const judged = placed.filter((i) => !i.extra?.new);
      if (fw.key === 'bcg') {
        const cls = (i: FwItem) => (n(i.score)! >= 0.5 ? (n(i.score2)! >= 10 ? 'Stars' : 'Cash cows') : (n(i.score2)! >= 10 ? 'Question marks' : 'Dogs'));
        const by: Record<string, FwItem[]> = { Stars: [], 'Cash cows': [], 'Question marks': [], Dogs: [] };
        judged.forEach((i) => by[cls(i)].push(i));
        out.answer = !judged.length ? `All ${placed.length} lines are too new to judge: there are no sales in the earlier six months to compare. Re-run this in six months.`
          : `${plural(by.Stars.length, 'star')}, ${plural(by['Cash cows'].length, 'cash cow')}, ${plural(by['Question marks'].length, 'question mark')} and ${plural(by.Dogs.length, 'dog')}.`
            + (by['Cash cows'].length === 0 ? ' Nothing is generating spare cash to fund the rest.' : '');
        Object.entries(by).forEach(([k, v]) => { if (v.length) out.insights.push(`${k}: ${v.map((i) => i.title).slice(0, 4).join(', ')}${v.length > 4 ? ` and ${v.length - 4} more` : ''}.`); });
        out.implications.push('Stars: keep investing. Cash cows: protect margin and use the cash. Question marks: back one or two, drop the rest. Dogs: fix, bundle or stop.');
        out.groups = Object.entries(by).map(([k, v]) => ({ label: k, rows: v.map((i) => ({ title: i.title, note: i.note, value: `share ${n(i.score)} · growth ${n(i.score2)}%` })) }));
      } else {
        const zone = (i: FwItem) => (n(i.score)! + n(i.score2)! >= 12 ? 'Invest and grow' : n(i.score)! + n(i.score2)! >= 8 ? 'Hold and be selective' : 'Harvest or exit');
        const by: Record<string, FwItem[]> = { 'Invest and grow': [], 'Hold and be selective': [], 'Harvest or exit': [] };
        placed.forEach((i) => by[zone(i)].push(i));
        out.answer = `${plural(by['Invest and grow'].length, 'line')} to invest in, ${by['Hold and be selective'].length} to hold and ${by['Harvest or exit'].length} to harvest or exit.`;
        Object.entries(by).forEach(([k, v]) => { if (v.length) out.insights.push(`${k}: ${v.map((i) => i.title).slice(0, 4).join(', ')}${v.length > 4 ? ` and ${v.length - 4} more` : ''}.`); });
        out.implications.push('Move money and attention from the harvest group to the invest group. Re-score each line when you learn more about its market.');
        out.groups = Object.entries(by).map(([k, v]) => ({ label: k, rows: v.map((i) => ({ title: i.title, note: i.note, value: `strength ${n(i.score)} · attractiveness ${n(i.score2)}` })) }));
      }
      if (fresh.length) out.implications.push(`${plural(fresh.length, 'line')} ${fresh.length === 1 ? 'is' : 'are'} too new to judge and sit on the middle line by design.`);
      out.implications.push('Share here is against your own biggest line, not the market: type your real relative market share on a line if you know it.');
      break;
    }
    case 'porter': {
      const scored = items.filter((i) => n(i.score) !== null).sort((a, b) => n(b.score)! - n(a.score)!);
      const avg = scored.length ? scored.reduce((x, i) => x + n(i.score)!, 0) / scored.length : 0;
      out.answer = scored.length ? `The strongest force is ${label(scored[0].section).toLowerCase()} (${n(scored[0].score)}/5). Overall pressure on your prices is ${avg >= 3.5 ? 'high' : avg >= 2.5 ? 'moderate' : 'low'}.` : 'The forces have not been scored yet.';
      scored.forEach((i) => out.insights.push(`${label(i.section)}: ${n(i.score)}/5. ${i.title}.`));
      const missing = fw.sections.filter((s) => !sec(s.key).length).map((s) => s.label);
      if (missing.length) out.implications.push(`Not assessed yet: ${missing.join(', ')}. Without them the picture is half-drawn.`);
      if (scored[0]?.section === 'buyers') out.implications.push('Customers hold the power: lock in the biggest ones on agreements and win more mid-sized customers.');
      if (scored[0]?.section === 'suppliers') out.implications.push('Suppliers hold the power: qualify a second source before you need one.');
      if (scored[0]?.section === 'rivalry') out.implications.push('Rivalry is fierce: compete on something other than price, or pick customers rivals do not serve.');
      break;
    }
    case 'pestel': {
      const empty = fw.sections.filter((s) => !sec(s.key).length);
      out.answer = `${plural(items.length, 'outside force')} recorded across ${fw.sections.length - empty.length} of 6 areas.`;
      fw.sections.forEach((s) => sec(s.key).slice(0, 2).forEach((i) => out.insights.push(`${s.label}: ${i.title}${i.note ? ` (${i.note})` : ''}.`)));
      if (empty.length) out.implications.push(`Blind spots: ${empty.map((s) => s.label).join(', ')}. Spend ten minutes on each.`);
      out.implications.push('For each force, note whether it raises your costs, cuts demand or opens a door, and by when.');
      break;
    }
    case 'seven_s': {
      const weak = items.filter((i) => n(i.score) !== null && n(i.score)! < 3);
      const empty = fw.sections.filter((s) => !sec(s.key).length);
      out.answer = weak.length ? `${plural(weak.length, 'element')} pull${weak.length === 1 ? 's' : ''} against the rest: ${weak.map((i) => label(i.section)).join(', ')}.`
        : `No element is rated as out of line${empty.length ? `, but ${empty.length} of 7 are not described yet` : ''}.`;
      items.slice(0, 5).forEach((i) => out.insights.push(`${label(i.section)}: ${i.title}.`));
      if (empty.length) out.implications.push(`Describe ${empty.map((s) => s.label).join(', ')}: the soft S's are usually where change stalls.`);
      out.implications.push('Change one S and check the other six still fit; that is the whole point of the model.');
      break;
    }
    case 'three_horizons': {
      const [h1, h2, h3] = ['h1', 'h2', 'h3'].map(sec);
      out.answer = !h3.length ? `${plural(h1.length, 'core line')} and ${plural(h2.length, 'growing line')}, but nothing in horizon 3: no bets on what comes next.`
        : `${h1.length} core, ${h2.length} growing and ${h3.length} future ${h3.length === 1 ? 'option' : 'options'}.`;
      [h1, h2, h3].forEach((h, k) => { if (h.length) out.insights.push(`Horizon ${k + 1}: ${h.map((i) => i.title).slice(0, 4).join(', ')}.`); });
      out.implications.push('A common split of time and money is about 70% core, 20% growth, 10% new options.');
      break;
    }
    case 'vrio': {
      const by = items.map((i) => ({ i, v: vrio(i.extra) }));
      const lasting = by.filter((x) => x.v === 'Lasting edge');
      out.answer = lasting.length ? `${plural(lasting.length, 'resource')} give${lasting.length === 1 ? 's' : ''} a lasting edge: ${lasting.map((x) => x.i.title).join(', ')}.` : `None of the ${items.length} resources passes all four tests yet.`;
      by.forEach((x) => out.insights.push(`${x.i.title}: ${x.v}.`));
      out.implications.push('Protect what is lasting; for "Edge not used", fix how you are organised to use it; for "Parity", stop treating it as a differentiator.');
      out.groups = [{ label: 'Resources', rows: by.map((x) => ({ title: x.i.title, note: x.i.note, tag: x.v })) }];
      break;
    }
    case 'value_chain': {
      const total = items.reduce((x, i) => x + (n(i.score) || 0), 0);
      const by = fw.sections.map((s) => ({ s, v: sec(s.key).reduce((x, i) => x + (n(i.score) || 0), 0) })).filter((x) => x.v > 0).sort((a, b) => b.v - a.v);
      out.answer = by.length ? `${by[0].s.label} takes the most money: ${pct(by[0].v, total)}% of the costs on the board (${money(by[0].v)}).` : `${plural(items.length, 'activity', 'activities')} listed, none costed yet.`;
      by.forEach((x) => out.insights.push(`${x.s.label}: ${money(x.v)} (${pct(x.v, total)}%).`));
      out.implications.push('Ask of the biggest activity: does the customer see and pay for this? If not, it is the first place to cut.');
      out.groups = by.map((x) => ({ label: `${x.s.label} · ${money(x.v)}`, rows: sec(x.s.key).map((i) => ({ title: i.title, note: i.note, value: n(i.score) !== null ? money(n(i.score)!) : undefined })) }));
      break;
    }
    case 'two_by_two': {
      const xm = Number(fw.x_mid ?? 0); const ym = Number(fw.y_mid ?? 0);
      const q = (i: FwItem) => (n(i.score)! >= xm ? (n(i.score2)! >= ym ? 'Act now' : 'Protect') : (n(i.score2)! >= ym ? 'Watch' : 'Fine'));
      const placed = items.filter((i) => n(i.score) !== null && n(i.score2) !== null);
      const by: Record<string, FwItem[]> = { 'Act now': [], Protect: [], Watch: [], Fine: [] };
      placed.forEach((i) => by[q(i)].push(i));
      out.answer = by['Act now'].length ? `${plural(by['Act now'].length, 'item')} need${by['Act now'].length === 1 ? 's' : ''} action now: ${by['Act now'].map((i) => i.title).join(', ')}.` : 'Nothing sits in the act-now corner.';
      Object.entries(by).forEach(([k, v]) => { if (v.length) out.insights.push(`${k}: ${v.map((i) => i.title).slice(0, 5).join(', ')}.`); });
      out.implications.push(`${fw.x_label} against ${fw.y_label}: talk to the act-now group this week; protect the big ones that pay on time.`);
      out.groups = Object.entries(by).map(([k, v]) => ({ label: k, rows: v.map((i) => ({ title: i.title, note: i.note, value: `${n(i.score)} · ${n(i.score2)}` })) }));
      break;
    }
    case 'balanced_scorecard': {
      const act = items.filter((i) => /\(act\)/.test(i.note || ''));
      const ok = items.filter((i) => /on track/.test(i.note || ''));
      out.answer = `${plural(ok.length, 'measure')} on track, ${act.length} need${act.length === 1 ? 's' : ''} action.`;
      act.forEach((i) => out.insights.push(`${label(i.section)} · ${i.title}: ${i.note}.`));
      const empty = fw.sections.filter((s) => !sec(s.key).length).map((s) => s.label);
      if (empty.length) out.implications.push(`No measures yet for ${empty.join(', ')}: a scorecard that only watches money misses what drives it.`);
      out.implications.push('Give each measure an owner and review all four views monthly.');
      break;
    }
    case 'raci': {
      const noA = items.filter((i) => !String(i.extra?.a || '').trim());
      const twoA = items.filter((i) => String(i.extra?.a || '').includes(','));
      const load: Record<string, number> = {};
      items.forEach((i) => String(i.extra?.a || '').split(',').map((x) => x.trim()).filter(Boolean).forEach((p) => { load[p] = (load[p] || 0) + 1; }));
      const top = Object.entries(load).sort((a, b) => b[1] - a[1])[0];
      out.answer = noA.length || twoA.length ? `${noA.length + twoA.length} of ${items.length} tasks break the one-accountable-person rule.` : `All ${items.length} tasks have exactly one accountable person.`;
      noA.forEach((i) => out.insights.push(`"${i.title}" has nobody accountable.`));
      twoA.forEach((i) => out.insights.push(`"${i.title}" has more than one accountable person.`));
      if (top) out.insights.push(`${top[0]} is accountable for ${plural(top[1], 'task')}${top[1] >= Math.max(3, items.length / 2) ? ': a bottleneck and a key-person risk' : ''}.`);
      out.implications.push('Exactly one A per task; spread the A\'s so no one person holds everything.');
      out.groups = [{ label: 'Tasks', rows: items.map((i) => ({ title: i.title, note: ['r', 'a', 'c', 'i'].map((k) => i.extra?.[k] ? `${k.toUpperCase()}: ${i.extra[k]}` : '').filter(Boolean).join(' · ') || null })) }];
      break;
    }
    case 'decision_tree': {
      const kids = (id?: string) => items.filter((i) => i.parent_id === id);
      const ev = (i: FwItem): number => { const c = kids(i.id); if (!c.length) return n(i.score) || 0; const ch = c.filter((x) => n(x.score2) !== null);
        return ch.length ? ch.reduce((s, x) => s + (n(x.score2)! / 100) * ev(x), 0) : Math.max(...c.map(ev)); };
      const roots = items.filter((i) => !i.parent_id);
      roots.forEach((r) => {
        const opts = kids(r.id).map((o) => ({ o, v: ev(o) })).sort((a, b) => b.v - a.v);
        if (opts.length) {
          out.answer = out.answer || `For "${r.title}", the best choice on expected value is "${opts[0].o.title}" (${money(opts[0].v)}).`;
          opts.forEach((x) => out.insights.push(`${x.o.title}: expected ${money(x.v)}.`));
        }
      });
      if (!out.answer) out.answer = 'The decision has no options with payoffs yet.';
      out.implications.push('Expected value ignores how much risk you can bear: if the worst branch would sink the business, weigh it more.');
      break;
    }
    case 'pareto': {
      const cust = sec('customers'); const prod = sec('products');
      const inC = cust.filter((i) => i.extra?.top80); const inP = prod.filter((i) => i.extra?.top80);
      const verb = (k: number) => (k === 1 ? 'brings' : 'bring');
      out.answer = cust.length ? `${plural(inC.length, 'customer')} ${verb(inC.length)} 80% of your sales${prod.length ? `, and ${plural(inP.length, 'product line')} ${verb(inP.length)} 80% of line sales` : ''}.` : 'No sales to rank yet.';
      inC.slice(0, 5).forEach((i) => out.insights.push(`${i.title}: ${n(i.score)}% of sales.`));
      if (inC.length && inC.length <= 3) out.implications.push('So few customers carry the business that losing one would hurt badly: give each a named owner and a renewal date.');
      out.implications.push('Protect the vital few first; then ask whether the long tail is worth what it costs to serve.');
      out.groups = [{ label: 'Customers', rows: cust.map((i) => ({ title: i.title, value: `${n(i.score)}% · running ${n(i.score2)}%`, tag: i.extra?.top80 ? 'Top 80%' : undefined })) },
                    { label: 'Product lines', rows: prod.map((i) => ({ title: i.title, value: `${n(i.score)}% · running ${n(i.score2)}%`, tag: i.extra?.top80 ? 'Top 80%' : undefined })) }];
      break;
    }
    case 'break_even': {
      const res = sec('result'); const be = res.find((i) => /^Break-even/.test(i.title)); const now = res.find((i) => /^Sales now/.test(i.title));
      out.answer = be && now ? `${be.title}. ${now.title}: ${now.note}` : res[0] ? `${res[0].title}. ${res[0].note || ''}` : 'Costs and sales are not in the books yet.';
      const fixed = sec('fixed').reduce((x, i) => x + (n(i.score) || 0), 0); const vari = sec('variable').reduce((x, i) => x + (n(i.score) || 0), 0);
      out.insights.push(`Fixed costs about ${money(fixed)} a month; costs that move with sales about ${money(vari)} a month.`);
      sec('fixed').slice(0, 3).forEach((i) => out.insights.push(`Biggest fixed cost: ${i.title}, ${money(n(i.score) || 0)} a month.`));
      out.implications.push('Two ways to break even sooner: cut fixed costs, or raise the margin on each sale. More volume only helps if each sale makes money.');
      out.implications.push('Costs are split by account name; move any account that is in the wrong column on the board.');
      break;
    }
    case 'ccc': {
      const cyc = sec('cycle')[0];
      out.answer = cyc ? `Cash is tied up for ${cyc.title} between paying out and getting paid.` : 'Not enough data to work out the cycle yet.';
      ['dso', 'dio', 'dpo'].forEach((k) => sec(k).forEach((i) => out.insights.push(`${label(k)}: ${i.title}. ${i.note || ''}`)));
      if (cyc?.note) out.implications.push(cyc.note);
      out.implications.push('Shorten it three ways: get paid sooner, hold less stock, or agree longer supplier terms without paying late.');
      break;
    }
    case 'clv': {
      const val = sec('value')[0];
      out.answer = val ? `${val.title}.` : 'Not enough invoices to work out lifetime value yet.';
      sec('inputs').forEach((i) => out.insights.push(`${i.title}${i.note ? ` (${i.note})` : ''}.`));
      if (val?.note) out.implications.push(val.note);
      out.implications.push('The quickest way to raise it is the repeat rate: follow up every first order within two weeks.');
      break;
    }
    case 'scenarios': {
      const loss = (k: string) => sec(k).find((i) => /^(Profit|Loss)/.test(i.title));
      const w = loss('worst'); const b = loss('base'); const bb = loss('best');
      const lc = (t?: string) => (t ? t.charAt(0).toLowerCase() + t.slice(1) : 'n/a');
      out.answer = b ? `Base case: ${lc(b.title)}. Worst case (sales −20%): ${lc(w?.title)}. Best case (sales +30%): ${lc(bb?.title)}.` : 'Not enough data for scenarios yet.';
      [w, b, bb].forEach((i) => { if (i?.note) out.insights.push(`${label(i.section)}: ${i.note}`); });
      if (bb && /^Loss/.test(bb.title)) out.implications.push('Even 30% more sales does not reach profit: growth alone will not fix this; costs or prices must change.');
      out.implications.push('Decide now what you would cut if the worst case arrives, so you can act in days, not months.');
      break;
    }
    case 'zbb': {
      const sum = (k: string) => sec(k).reduce((x, i) => x + (n(i.score) || 0), 0);
      out.answer = sum('question') + sum('cut') === 0
        ? `All ${plural(items.length, 'cost')} reviewed (${money(sum('keep'))} a year) look core by name; nothing is flagged to question or cut. Challenge the three biggest anyway.`
        : `${money(sum('question'))} a year to question and ${money(sum('cut'))} to cut, out of ${money(sum('keep') + sum('question') + sum('cut'))} of costs reviewed.`;
      [...sec('cut'), ...sec('question')].slice(0, 5).forEach((i) => out.insights.push(`${label(i.section).split(':')[0]}: ${i.title}, ${money(n(i.score) || 0)} a year.`));
      out.implications.push('For each cost to question, ask: if we started today, would we pay for this? If not, stop it.');
      break;
    }
    case 'rfm': {
      const c = (k: string) => sec(k).length;
      out.answer = `${plural(c('champions'), 'champion')}, ${c('loyal')} loyal, ${c('new')} new, ${c('at_risk')} at risk and ${c('lost')} lost.`;
      sec('at_risk').slice(0, 3).forEach((i) => out.insights.push(`At risk: ${i.title} (${i.note}).`));
      sec('champions').slice(0, 3).forEach((i) => out.insights.push(`Champion: ${i.title}.`));
      out.implications.push('Champions: ask for referrals. New: a follow-up within two weeks. At risk: call this week. Lost: one win-back offer, then let go.');
      break;
    }
    case 'abc_xyz': {
      const a = sec('a'); const z = items.filter((i) => i.extra?.xyz === 'Z');
      out.answer = `${plural(a.length, 'item')} make 80% of item sales; ${z.length} sell erratically.`;
      a.slice(0, 5).forEach((i) => out.insights.push(`A: ${i.title} (${i.note}).`));
      out.implications.push('A items: never run out; count often. C items: order less, stock less. Erratic (Z) items: order to demand, not to forecast.');
      break;
    }
    case 'fmea': {
      const rows = items.map((i) => ({ i, rpn: (n(i.score) || 0) * (n(i.score2) || 0) * (Number(i.extra?.d) || 0) })).sort((x, y) => y.rpn - x.rpn);
      out.answer = rows[0] ? `The biggest risk is "${rows[0].i.title}" with a risk priority of ${rows[0].rpn}.` : 'No failure modes yet.';
      rows.forEach((r) => out.insights.push(`${r.i.title}: severity ${n(r.i.score)} × occurrence ${n(r.i.score2)} × detection ${r.i.extra?.d ?? '?'} = ${r.rpn}.`));
      out.implications.push('Work top-down: anything above 200 needs an action and an owner now; lower detection scores by adding a check.');
      out.groups = [{ label: 'Failure modes by risk priority', rows: rows.map((r) => ({ title: r.i.title, note: r.i.note, value: `RPN ${r.rpn}` })) }];
      break;
    }
    case 'risk_heatmap':
    case 'stakeholders': {
      const xm = Number(fw.x_mid ?? 0); const ym = Number(fw.y_mid ?? 0);
      const placed = items.filter((i) => n(i.score) !== null && n(i.score2) !== null);
      const hot = placed.filter((i) => n(i.score)! >= xm && n(i.score2)! >= ym);
      const names = fw.key === 'risk_heatmap' ? ['Act now', 'Rare but severe', 'Frequent, smaller', 'Accept'] : ['Manage closely', 'Keep satisfied', 'Keep informed', 'Watch'];
      const q = (i: FwItem) => (n(i.score)! >= xm ? (n(i.score2)! >= ym ? names[0] : names[2]) : (n(i.score2)! >= ym ? names[1] : names[3]));
      const by: Record<string, FwItem[]> = Object.fromEntries(names.map((k) => [k, [] as FwItem[]]));
      placed.forEach((i) => by[q(i)].push(i));
      out.answer = fw.key === 'risk_heatmap'
        ? (hot.length ? `${plural(hot.length, 'risk')} sit${hot.length === 1 ? 's' : ''} in the act-now corner: ${hot.map((i) => i.title).join(', ')}.` : 'No risk is both likely and severe right now.')
        : `${plural(hot.length, 'stakeholder')} to manage closely: ${hot.map((i) => i.title).slice(0, 4).join(', ') || 'none yet'}.`;
      Object.entries(by).forEach(([k, v]) => { if (v.length) out.insights.push(`${k}: ${v.map((i) => i.title).slice(0, 5).join(', ')}.`); });
      out.implications.push(fw.key === 'risk_heatmap' ? 'Give every act-now risk an owner and a mitigation date; review the map monthly.' : 'Meet the manage-closely group regularly; a short monthly update keeps the others on side.');
      out.groups = Object.entries(by).map(([k, v]) => ({ label: k, rows: v.map((i) => ({ title: i.title, note: i.note, value: `${n(i.score)} · ${n(i.score2)}` })) }));
      break;
    }
    case 'ansoff': {
      const sum = (k: string) => sec(k).reduce((x, i) => x + (n(i.score) || 0), 0);
      const total = fw.sections.reduce((x, s) => x + sum(s.key), 0);
      const early = items.find((i) => /Too early to split/.test(i.title));
      out.answer = early ? 'Too early to tell where growth comes from: the sales history is under 6 months, so everything counts as new.'
        : `Growth over 6 months: ${fw.sections.map((s) => `${s.label.split(':')[0]} ${total ? Math.round((sum(s.key) / total) * 100) : 0}%`).join(', ')}.`;
      fw.sections.forEach((s) => sec(s.key).filter((i) => i !== early).forEach((i) => out.insights.push(`${s.label.split(':')[0]}: ${i.title}. ${i.note || ''}`)));
      out.implications.push('Penetration is cheapest and safest; diversification is the riskiest. Most growth should come from the left column before the right.');
      break;
    }
    case 'mece':
    case 'kpi_tree':
    case 'issue_tree':
    case 'pyramid':
    case 'okr':
    case 'dupont':
    case 'rca': {
      const kids = (id?: string | null) => items.filter((i) => (i.parent_id || null) === (id || null));
      const roots = items.filter((i) => !i.parent_id || !items.some((p) => p.id === i.parent_id));
      const leaves = items.filter((i) => !items.some((c) => c.parent_id === i.id));
      const rows: FwAnalysis['groups'][0]['rows'] = [];
      const walk = (i: FwItem, depth: number) => { rows.push({ title: i.title, note: i.note, depth, value: n(i.score) !== null ? money(n(i.score)!) : undefined }); kids(i.id).forEach((c) => walk(c, depth + 1)); };
      roots.forEach((r) => walk(r, 0));
      out.groups = [{ label: fw.name, rows }];
      if (fw.key === 'mece' || fw.key === 'kpi_tree') {
        const r = roots[0]; const parts = r ? kids(r.id).filter((c) => n(c.score) !== null && !c.extra?.op) : [];
        const sum = parts.reduce((x, c) => x + n(c.score)! * (c.extra?.sign === -1 ? -1 : 1), 0);
        const ok = r && n(r.score) !== null && Math.abs(sum - n(r.score)!) <= Math.max(1, Math.abs(n(r.score)!) * 0.005);
        out.answer = r ? `${r.title} breaks into ${plural(kids(r.id).length, 'part')}${parts.length ? (ok ? ' that add up exactly' : `; ${money(n(r.score)! - sum)} is unexplained`) : ''}.` : 'Nothing to break down yet.';
        const big = [...parts].sort((a, b) => Math.abs(n(b.score)!) - Math.abs(n(a.score)!))[0];
        if (big && r && n(r.score)) out.insights.push(`Biggest part: ${big.title} at ${pct(Math.abs(n(big.score)!), Math.abs(n(r.score)!))}% of ${r.title.toLowerCase()}.`);
        out.implications.push(ok === false ? 'Parts that do not add up mean something is missing or counted twice: find it before deciding.' : 'Work on the biggest part first; small parts rarely move the total.');
      } else if (fw.key === 'okr') {
        out.answer = `${plural(roots.length, 'objective')} with ${plural(leaves.filter((l) => l.parent_id).length, 'key result')}.`;
        roots.forEach((r) => out.insights.push(`${r.title}: ${kids(r.id).map((k) => k.title).join('; ') || 'no key results yet'}.`));
        out.implications.push('Three to five key results per objective, each a number with a date; review them every week.');
      } else if (fw.key === 'dupont') {
        out.answer = roots[0] ? `${roots[0].title}.` : 'Not enough ledger history for DuPont yet.';
        if (roots[0]) kids(roots[0].id).forEach((k) => out.insights.push(`${k.title}: ${k.note || ''}`));
        out.implications.push('Return on equity rises with a better margin, assets that work harder, or more borrowing; only the first two are safe.');
      } else if (fw.key === 'rca') {
        out.answer = `${plural(roots.length, 'problem')} traced to ${plural(leaves.length, 'cause')} at the bottom of the chain.`;
        leaves.slice(0, 6).forEach((l) => out.insights.push(`Root cause to fix: ${l.title}.`));
        out.implications.push('Stop asking why when you reach something you can change this month; that is the root cause to act on.');
      } else if (fw.key === 'pyramid') {
        const top = roots[0];
        const placeholder = !top || /write the one-sentence answer/i.test(top.note || '') || (top.src === 'books' && top.title === 'Our recommendation');
        out.answer = placeholder ? 'The recommendation at the top has not been written yet; the reasons under it are ready.' : `${top.title}${top.note ? `: ${top.note}` : ''}`;
        if (top) kids(top.id).forEach((c) => out.insights.push(`Because ${c.title.charAt(0).toLowerCase()}${c.title.slice(1)}${c.note ? `: ${c.note}` : ''}.`));
        out.implications.push('Lead with the answer, three reasons, facts under each; cut anything that does not support the top line.');
      } else {
        out.answer = roots[0] ? `"${roots[0].title}" splits into ${plural(leaves.length, 'question')} to answer.` : 'No question at the top yet.';
        leaves.slice(0, 6).forEach((l) => out.insights.push(`To test: ${l.title}${l.note ? ` (${l.note})` : ''}.`));
        out.implications.push('Answer the leaves with data, cross off the branches that do not matter, and the answer to the top question follows.');
      }
      break;
    }
    case 'scqa': {
      const g = (k: string) => sec(k)[0]?.title;
      out.answer = g('a') || 'The answer has not been written yet: that is the part only you can add.';
      ['s', 'c', 'q', 'a'].forEach((k) => { if (g(k)) out.insights.push(`${label(k)}: ${g(k)}.`); });
      out.implications.push('Open every board update or bank conversation with these four lines.');
      break;
    }
    case 'star': {
      out.answer = `${plural(sec('s').length, 'story', 'stories')} written up.`;
      sec('r').forEach((i) => out.insights.push(`Result: ${i.title}.`));
      out.implications.push('Use these when you hire, train or pitch: what happened, what you did, what changed.');
      break;
    }
    case 'generic_strategies': {
      const warn = items.find((i) => /priced in the middle/i.test(i.title));
      const prompt = (i: FwItem) => /^Add competitors/i.test(i.title);
      const filled = fw.sections.filter((x) => sec(x.key).some((i) => !prompt(i) && i !== warn));
      out.answer = warn ? 'Stuck in the middle: your prices are close to the middle of the market, so you are neither the cheapest nor clearly better. Choose one.'
        : filled.length === 1 ? `Your position points to ${filled[0].label.toLowerCase()}.`
        : filled.length > 1 ? `Signals point several ways (${filled.map((x) => x.label.toLowerCase()).join(', ')}): pick the one you can defend and drop the rest.`
        : 'No position yet: add competitors and their prices to see where you sit.';
      items.filter((i) => !prompt(i)).forEach((i) => out.insights.push(`${label(i.section)}: ${i.title}${i.note ? `. ${i.note}` : ''}`));
      if (items.some(prompt)) out.implications.push('No competitor prices are recorded yet, so this is based only on how many customers you serve. Add competitors in the Strategy card of the CEO view.');
      out.implications.push('Cost leaders need the lowest costs, not just low prices. Differentiators need a reason customers can see and will pay for. A niche needs you to know those customers better than anyone.');
      break;
    }
    case 'blue_ocean': {
      const c = (k: string) => sec(k).length;
      out.answer = !c('create') ? `${c('eliminate') + c('reduce')} things to drop or reduce and ${c('raise')} to raise, but nothing new to create yet: that is where the open market is.`
        : `${c('eliminate')} to eliminate, ${c('reduce')} to reduce, ${c('raise')} to raise and ${c('create')} to create.`;
      fw.sections.forEach((x) => sec(x.key).slice(0, 2).forEach((i) => out.insights.push(`${x.label}: ${i.title}.`)));
      out.implications.push('The test of a blue ocean move: lower cost and higher value at the same time. If a change only adds cost, it belongs in raise, not create.');
      break;
    }
    case 'bmc': {
      const empty = fw.sections.filter((x) => !sec(x.key).length);
      const seg = sec('segments'); const rev = sec('revenue'); const cost = sec('costs');
      out.answer = empty.length ? `${fw.sections.length - empty.length} of 9 blocks filled from the books; ${empty.map((x) => x.label.toLowerCase()).join(', ')} need your words.` : 'All 9 blocks are filled in.';
      if (seg[0]) out.insights.push(`Biggest customer: ${seg[0].title}${seg[0].note ? ` (${seg[0].note})` : ''}.`);
      if (rev[0]) out.insights.push(`Biggest revenue stream: ${rev[0].title}${rev[0].note ? ` (${rev[0].note})` : ''}.`);
      if (cost[0]) out.insights.push(`Biggest cost: ${cost[0].title}${cost[0].note ? ` (${cost[0].note})` : ''}.`);
      if (!sec('value').length) out.implications.push('The value proposition is empty: write in one sentence why your best customers choose you. Every other block should support it.');
      out.implications.push('Read across: do your channels and relationships suit the segments, and does the revenue cover the cost structure?');
      break;
    }
    case 'vpc': {
      const pains = sec('pains'); const rel = sec('relievers'); const gains = sec('gains'); const cre = sec('creators');
      out.answer = !items.length ? 'Not filled in yet.'
        : pains.length > rel.length ? `${plural(pains.length - rel.length, 'customer pain')} ${pains.length - rel.length === 1 ? 'has' : 'have'} no pain reliever: a gap in the offer.`
        : `${plural(pains.length, 'pain')} matched by ${plural(rel.length, 'reliever')}; ${plural(gains.length, 'gain')} against ${plural(cre.length, 'gain creator')}.`;
      sec('jobs').slice(0, 3).forEach((i) => out.insights.push(`Customer job: ${i.title}.`));
      pains.slice(0, 3).forEach((i) => out.insights.push(`Pain: ${i.title}.`));
      out.implications.push('Fit means every important pain has a reliever and every important gain a creator. Remove products that answer no job.');
      break;
    }
    case 'fishbone': {
      const prob = items.find((i) => /^Problem:/.test(i.title));
      const causes = items.filter((i) => i !== prob);
      const by = fw.sections.map((x) => ({ x, k: causes.filter((i) => i.section === x.key).length })).sort((a, b) => b.k - a.k);
      out.answer = prob ? `${prob.title.replace(/^Problem:\s*/, '')}: ${plural(causes.length, 'possible cause')}, most under ${by[0]?.k ? by[0].x.label.toLowerCase() : 'no heading yet'}.` : `${plural(causes.length, 'cause')} listed; write the problem at the head first.`;
      causes.slice(0, 6).forEach((i) => out.insights.push(`${label(i.section)}: ${i.title}.`));
      const empty = fw.sections.filter((x) => !causes.some((i) => i.section === x.key));
      if (empty.length) out.implications.push(`Nothing yet under ${empty.map((x) => x.label.toLowerCase()).join(', ')}: check them before deciding the cause.`);
      out.implications.push('Vote on the two or three likeliest causes, test each with a number, then move them into a 5 whys or DMAIC.');
      break;
    }
    case 'lean_wastes': {
      const costed = items.filter((i) => n(i.score));
      const total = costed.reduce((x, i) => x + (n(i.score) || 0), 0);
      const top = [...costed].sort((a, b) => (n(b.score) || 0) - (n(a.score) || 0))[0];
      out.answer = costed.length ? `${money(total)} of waste found in the books${top ? `, most of it ${label(top.section).toLowerCase()} (${money(n(top.score) || 0)})` : ''}.` : `${plural(items.length, 'waste')} noted; none costed yet.`;
      items.forEach((i) => out.insights.push(`${label(i.section)}: ${i.title}${n(i.score) ? ` (${money(n(i.score)!)})` : ''}.`));
      const empty = fw.sections.filter((x) => !sec(x.key).length);
      if (empty.length) out.implications.push(`Walk the floor for the ones the books cannot see: ${empty.map((x) => x.label.toLowerCase()).join(', ')}.`);
      out.implications.push('Remove the biggest waste first, then make the fix the standard way of working.');
      break;
    }
    case 'pdca': {
      const g = (k: string) => sec(k)[0];
      out.answer = g('plan') ? `Current loop: ${g('plan')!.title}.${g('check') ? ` Check: ${g('check')!.title}.` : ''}` : 'No improvement loop started yet.';
      ['plan', 'do', 'check', 'act'].forEach((k) => sec(k).forEach((i) => out.insights.push(`${label(k)}: ${i.title}${i.note ? ` (${i.note})` : ''}.`)));
      const missing = ['plan', 'do', 'check', 'act'].filter((k) => !sec(k).length).map(label);
      if (missing.length) out.implications.push(`Missing: ${missing.join(', ')}. A loop without a check is just activity.`);
      out.implications.push('Keep loops small enough to finish in a few weeks, then start the next one.');
      break;
    }
    case 'toc': {
      const c = sec('identify')[0];
      out.answer = c ? `${c.title.replace(/^Constraint:\s*/, 'The constraint is ')}. Everything else waits until it moves.` : 'No constraint identified yet.';
      ['exploit', 'subordinate', 'elevate'].forEach((k) => sec(k).forEach((i) => out.insights.push(`${label(k)}: ${i.title}.`)));
      out.implications.push('Improving anything that is not the constraint does not help the whole business. Once it moves, find the next one.');
      break;
    }
    case 'kano': {
      const c = (k: string) => sec(k).length;
      out.answer = !items.length ? 'Not filled in yet: ask customers how they would feel with and without each feature.'
        : `${plural(c('must'), 'must-have')}, ${c('performance')} performance and ${plural(c('delighters'), 'delighter')}; ${c('indifferent')} nobody cares about.`;
      sec('must').forEach((i) => out.insights.push(`Must-have: ${i.title}.`));
      sec('delighters').forEach((i) => out.insights.push(`Delighter: ${i.title}.`));
      if (c('indifferent')) out.implications.push(`Stop spending on the ${plural(c('indifferent'), 'feature')} nobody values.`);
      out.implications.push('Must-haves first (missing one loses the sale), then performance features, then a delighter or two. Today\'s delighters become tomorrow\'s must-haves.');
      break;
    }
    case 'journey': {
      const pay = sec('pay')[0]; const rep = sec('repeat')[0]; const q = sec('quote')[0];
      const worst = pay && n(pay.score)! > 30 ? 'payment' : rep && n(rep.score)! < 40 ? 'repeat purchase' : q && n(q.score)! < 30 ? 'quote' : null;
      out.answer = worst ? `The weakest step is ${worst}.` + (worst === 'payment' && pay ? ` ${pay.title}.` : worst === 'repeat purchase' && rep ? ` ${rep.title}.` : q ? ` ${q.title}.` : '')
        : items.length ? 'No step stands out as broken in the books.' : 'Not enough data yet.';
      fw.sections.forEach((x) => sec(x.key).forEach((i) => out.insights.push(`${x.label}: ${i.title}${i.note ? `. ${i.note}` : ''}`)));
      const empty = fw.sections.filter((x) => !sec(x.key).length);
      if (empty.length) out.implications.push(`The books cannot see ${empty.map((x) => x.label.toLowerCase()).join(', ')}: ask five customers how those steps felt.`);
      out.implications.push('Fix the step where most customers wait or drop off; a smoother middle is worth more than a better start.');
      break;
    }
    case 'kotter': {
      const done = fw.sections.filter((x) => sec(x.key).length);
      const next = fw.sections.find((x) => !sec(x.key).length);
      out.answer = `${done.length} of 8 steps under way${next ? `; next: ${next.label.replace(/^\d+\.\s*/, '').toLowerCase()}` : ''}.`;
      const urg = sec('urgency')[0]; if (urg) out.insights.push(`Urgency: ${urg.title}`);
      done.filter((x) => x.key !== 'urgency').forEach((x) => out.insights.push(`${x.label}: ${sec(x.key)[0].title}.`));
      out.implications.push('Do not skip steps: most changes fail because urgency was low (step 1), the vision was never communicated (step 4), or nothing anchored it (step 8).');
      break;
    }
    case 'dmaic':
    case 'dmadv':
    case 'sipoc':
    case 'influence_model':
    default: {
      const empty = fw.sections.filter((s) => !sec(s.key).length);
      out.answer = empty.length ? `${fw.sections.length - empty.length} of ${fw.sections.length} parts filled in; ${empty.map((s) => s.label).join(', ')} still to do.` : `All ${fw.sections.length} parts are filled in.`;
      fw.sections.forEach((s) => sec(s.key).slice(0, 2).forEach((i) => out.insights.push(`${s.label}: ${i.title}.`)));
      if (fw.key === 'dmaic' && empty.length) out.implications.push(`The next step is ${empty[0].label.toLowerCase()}: do not jump to improve before the measure and analyse steps are done.`);
      else if (fw.key === 'influence_model' && empty.length) out.implications.push(`Change sticks when all four levers move together; ${empty.map((s) => s.label.toLowerCase()).join(' and ')} ${empty.length === 1 ? 'is' : 'are'} missing.`);
      else if (fw.key === 'sipoc') out.implications.push('Check each supplier and input against what the customer actually values; drop the rest.');
      else out.implications.push('Finish the empty parts, then review the board with the people who do the work.');
    }
  }
  if (!out.insights.length) items.slice(0, 5).forEach((i) => out.insights.push(`${i.title}${i.note ? `: ${i.note}` : ''}.`));
  return out;
}

// do this framework's name and a recommendation's framework list point at the same thing?
export const sameFramework = (catalogName: string, recName: string) => {
  const a = catalogName.toLowerCase(); const b = recName.toLowerCase();
  return a === b || a.startsWith(b) || b.startsWith(a);
};
