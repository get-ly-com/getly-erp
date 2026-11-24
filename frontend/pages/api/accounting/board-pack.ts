import type { NextApiRequest, NextApiResponse } from 'next';
import { RouteError, limitShared, sendError, shortHash, signedIn, subOf } from '@/lib/serverDb';
import { aiFor, textOf, type AiGate } from '@/lib/aiGate';
import { ruleCommentary, type Commentary } from '@/lib/boardPack';

// POST /api/accounting/board-pack { tenant, month: 'YYYY-MM', budget? } -> { id, source }
// One click: builds the month's numbers in the database (P&L, balance sheet, cash flow statement,
// 13-week forecast, budget vs actual, KPIs), has Claude write the variance and board commentary from
// those numbers only, and saves the snapshot. Without ANTHROPIC_API_KEY the built-in rule-based
// commentary is used instead, so the pack always generates.

export const config = { maxDuration: 60 };

const MONTH = /^\d{4}-(0[1-9]|1[0-2])$/;
const UUID = /^[0-9a-f-]{36}$/i;

async function rpc<T>(db: any, name: string, args: Record<string, unknown>): Promise<T> {
  const { data, error } = await db.schema('accounting').rpc(name, args);
  if (error) throw new RouteError(error.message || 'That didn’t work', /not found/i.test(error.message) ? 404 : error.code === '42501' ? 403 : 400);
  return data as T;
}

// Only the figures go to the model, trimmed to what commentary needs
function digest(d: any) {
  const lines = (xs: any[] = []) => xs.map((x) => `${x.code} ${x.name}: ${x.amount}`);
  return {
    company: d.company, currency: d.currency, month: d.month,
    kpis: d.kpis,
    pl_month: { revenue: lines(d.pl?.revenue), expenses: lines(d.pl?.expenses), net_income: d.pl?.net_income },
    pl_prior_month: { revenue: d.pl_prior?.total_revenue, expenses: d.pl_prior?.total_expenses, net_income: d.pl_prior?.net_income },
    balance_sheet: { total_assets: d.balance_sheet?.total_assets, total_liabilities: d.balance_sheet?.total_liabilities, total_equity: d.balance_sheet?.total_equity },
    cash_flow: { operating: d.cash_flow?.operating, investing: d.cash_flow?.investing, financing: d.cash_flow?.financing, opening: d.cash_flow?.opening_cash, closing: d.cash_flow?.closing_cash },
    forecast_13w: { opening: d.forecast?.opening_cash, lowest: d.forecast?.lowest, weeks: (d.forecast?.weeks || []).map((w: any) => [w.start, w.closing]) },
    budget_vs_actual: d.budget ? { accounts: d.budget.accounts, departments: d.budget.departments } : null
  };
}

const SYSTEM = [
  'You are the finance director of a small or medium company writing the commentary for the monthly board pack.',
  'Use ONLY the numbers given. Never invent figures, causes you cannot see, or events. Where a cause is not visible, say what to check.',
  'Positive budget variance is favourable (revenue above budget, costs below). Be plain, short and specific; amounts with the currency.',
  'Reply with ONLY this JSON: {"headline":"one sentence","summary":"3-4 sentences on the month","pl":"2-3 sentences","balance_sheet":"1-2 sentences",',
  '"cash":"2-3 sentences covering cash flow and the 13-week forecast low point","variances":[{"item":"account or department name","comment":"one sentence"}],',
  '"risks":["..."],"actions":["concrete next step"]}. variances: the up to 6 largest month variances by absolute size.'
].join(' ');

function parse(text: string): Commentary | null {
  const m = text.match(/\{[\s\S]*\}/);
  if (!m) return null;
  try {
    const j = JSON.parse(m[0]);
    const s = (v: unknown, n = 1200) => String(v ?? '').slice(0, n);
    const arr = (v: unknown) => (Array.isArray(v) ? v : []).slice(0, 8);
    return {
      headline: s(j.headline, 300), summary: s(j.summary), pl: s(j.pl), balance_sheet: s(j.balance_sheet), cash: s(j.cash),
      variances: arr(j.variances).map((v: any) => ({ item: s(v?.item, 120), comment: s(v?.comment, 400) })).filter((v) => v.item),
      risks: arr(j.risks).map((x) => s(x, 300)), actions: arr(j.actions).map((x) => s(x, 300))
    };
  } catch { return null; }
}

export default async function handler(req: NextApiRequest, res: NextApiResponse) {
  try {
    if (req.method !== 'POST') throw new RouteError('POST only', 405);
    const { token, tenant, db } = signedIn(req);
    await limitShared(`board-pack:${subOf(token) || shortHash(token)}`, 6, 60);
    const month = String(req.body?.month || '');
    if (!MONTH.test(month)) throw new RouteError('Choose a month');
    const budget = req.body?.budget && UUID.test(String(req.body.budget)) ? String(req.body.budget) : null;

    const data = await rpc<any>(db, 'board_pack_build', { p_tenant: tenant, p_month: `${month}-01`, p_budget: budget });

    let commentary: Commentary | null = null;
    let source: 'claude' | 'rules' = 'rules';
    // AI only when the company switched it on (Settings → AI); otherwise the rule-based commentary
    let ai: AiGate | null = null;
    try { ai = await aiFor(db, tenant, 'board_commentary'); } catch { ai = null; }
    if (ai) {
      try {
        const out = await ai.call({
          max_tokens: 1800, system: SYSTEM,
          messages: [{ role: 'user', content: JSON.stringify(digest(data)) }]
        });
        commentary = parse(textOf(out.content));
        if (commentary) source = 'claude';
      } catch (e: any) { console.error('Board pack commentary fell back:', e?.message || ''); }
    }
    if (!commentary) commentary = ruleCommentary(data);

    const id = await rpc<string>(db, 'save_board_pack', {
      p_tenant: tenant, p_month: `${month}-01`, p_budget: data.budget?.budget?.id || null,
      p_data: data, p_commentary: commentary, p_source: source
    });
    res.status(200).json({ id, source });
  } catch (err) {
    sendError(res, err);
  }
}
