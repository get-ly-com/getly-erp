import { rpc } from './db';
import type { Env } from './platformAdmin';
import { countryIn, envIn } from './platformAsk';
import { getSupabase } from './supabase';

// Instructions: a fixed list of things an admin can do to many companies at once. Words only fill in the form below;
// the database makes the preview, approves exactly that, and can undo it. Nothing here writes SQL.
const call = <T = any>(name: string, params: Record<string, unknown> = {}) => rpc<T>('public', name, params, false);

export type OpAction = 'trial_extend' | 'space_set' | 'feature_set';
export type OpForm = {
  action: OpAction; days: string; gb: string; feature: string; on: boolean;
  env: Env; country: string; trade: string; plan: string; name: string; all: boolean;
};
export type OpItem = { company: string; before: Record<string, any>; after: Record<string, any> | null; state: 'ready' | 'skipped' | 'done' | 'changed' | 'undone' | 'kept'; note: string | null };
export type Op = {
  id: string; action: OpAction; params: Record<string, any>; filter: Record<string, any>; words: string | null; picked_by: 'rules' | 'ai' | 'you';
  status: 'preview' | 'done' | 'undone' | 'dropped'; created_at: string; approved_at: string | null; undone_at: string | null; can_undo: boolean; items: OpItem[];
};
export type FeatureName = { key: string; title: string };

export const EMPTY_OP: OpForm = { action: 'trial_extend', days: '', gb: '', feature: '', on: true, env: 'live', country: '', trade: '', plan: '', name: '', all: false };
export const ACTION_LABEL: Record<OpAction, string> = { trial_extend: 'Make running trials longer', space_set: 'Set the file space limit', feature_set: 'Switch a feature on or off' };
export const MAX_WORDS = 500;

// ---------------------------------------------------------------- reading the words (no AI)
const FILLER = /\b(all|every|each|the|a|an|of|our|my|live|test|testing|demo|on|in|for|to|by|from|with|and|plan|free|paid|companies|company|customers?|clients?|businesses|business|firms?|please|now|based|are|who|which|that|trials?|running|current)\b/g;
const PLACES = /\b(united arab emirates|uae|emirates|dubai|abu dhabi|sharjah|saudi arabia|saudi|ksa|riyadh|jeddah|qatar|doha|kuwait|bahrain|oman|muscat|egypt|cairo|jordan|pakistan|karachi|lahore|india|mumbai|delhi|united kingdom|uk|britain|great britain|england|london|ireland|united states|us|usa|america|canada|germany|france|spain|italy|nigeria|kenya|singapore|malaysia|australia|new zealand|south africa)\b/g;

function actionIn(t: string, features: FeatureName[]): Partial<OpForm> | null {
  const size = t.match(/(?<![\d.])(\d+(?:\.\d+)?)\s?gb\b/);
  if (size) return { action: 'space_set', gb: size[1] };
  const time = t.match(/(?<![\d.])(\d+)[\s-]?(?:more |extra |additional )?(day|week)s?\b/);
  if (time && /\btrials?\b/.test(t) && !/\b(shorten|cut|reduce|end|stop|cancel)\b/.test(t)) return { action: 'trial_extend', days: String(Number(time[1]) * (time[2] === 'week' ? 7 : 1)) };
  const turn = t.match(/\b(?:switch|turn)\b.*?\b(on|off)\b/) || t.match(/\b(enable|disable)\b/);
  const found = turn && [...features].sort((a, b) => b.title.length - a.title.length).find((f) => t.includes(f.key.toLowerCase()) || t.includes(f.title.toLowerCase()));
  if (turn && found) return { action: 'feature_set', feature: found.key, on: turn[1] === 'on' || turn[1] === 'enable' };
  return null;
}

// Null when the words do not say what to do. Who it is for may still be missing; the form shows that.
export function readInstruction(words: string, features: FeatureName[]): OpForm | null {
  const text = words.replace(/\s+/g, ' ').replace(/(?<=\d),(?=\d{3}(?!\d))/g, '').trim();
  const t = text.toLowerCase();
  const act = actionIn(t, features);
  if (!act) return null;
  const quoted = text.match(/["“]([^"”]{2,80})["”]/) || text.match(/\b(?:called|named)\s+(.{2,80})$/i);
  const country = countryIn(text) || '';
  const plan = t.match(/\b(free|paid)\b/)?.[1] || '';
  // Who it is for comes after "for", or after "in all" or "to every", once the feature's own name is taken out
  const title = features.find((f) => f.key === act.feature)?.title.toLowerCase();
  const rest = title ? t.replace(title, ' ') : t;
  const at = rest.includes(' for ') ? rest.indexOf(' for ') : rest.search(/ (?:in|to|at) (?:all|every|the|our)\b/);
  const who = quoted || at < 0 ? '' : rest.slice(at);
  const trade = who.replace(/\d+(?:\.\d+)?\s?-?(?:more |extra |additional )?(gb|days?|weeks?)\b/g, ' ').replace(PLACES, ' ').replace(FILLER, ' ').replace(/[^a-z& -]/g, ' ').replace(/\s+/g, ' ').trim();
  const name = quoted ? quoted[1].trim() : '';
  return { ...EMPTY_OP, ...act, env: envIn(text) || 'live', country, plan, trade, name, all: /\b(all|every)\b/.test(t) && !country && !plan && !trade && !name };
}

// ---------------------------------------------------------------- the form
export function opProblems(f: OpForm): Record<string, string> | null {
  const e: Record<string, string> = {};
  if (f.action === 'trial_extend' && (!/^\d{1,2}$/.test(f.days.trim()) || Number(f.days) < 1 || Number(f.days) > 90)) e.days = 'Enter 1 to 90 days.';
  if (f.action === 'space_set' && !(/^\d{1,5}(\.\d{1,2})?$/.test(f.gb.trim()) && Number(f.gb) >= 0.1 && Number(f.gb) <= 10000)) e.gb = 'Enter a size from 0.1 to 10,000 GB.';
  if (f.action === 'feature_set' && !f.feature) e.feature = 'Choose a feature.';
  if (f.country && !/^[A-Z]{2}$/.test(f.country)) e.country = 'Use a two-letter code, like AE.';
  if (!f.country && !f.trade.trim() && !f.plan && !f.name.trim() && !f.all) e.who = 'Say which companies, or tick All companies.';
  return Object.keys(e).length ? e : null;
}

export const opParams = (f: OpForm): Record<string, unknown> => ({
  trial_extend: { days: Number(f.days) }, space_set: { gb: Number(f.gb) }, feature_set: { key: f.feature, on: f.on }
})[f.action];

export const opFilter = (f: OpForm): Record<string, unknown> => ({
  env: f.env, ...(f.country && { country: f.country }), ...(f.trade.trim() && { trade: f.trade.trim().toLowerCase() }), ...(f.plan && { plan: f.plan }), ...(f.name.trim() && { name: f.name.trim() }), ...(f.all && { all: true })
});

const COMPANIES = (n: number) => `${n} ${n === 1 ? 'company' : 'companies'}`;
export const readyCount = (op: Op) => op.items.filter((i) => i.state === 'ready').length;

// "Make running trials 7 days longer · AE · cleaning · live companies"
export function opTitle(op: Pick<Op, 'action' | 'params' | 'filter'>): string {
  const p = op.params;
  const f = op.filter;
  const what = op.action === 'trial_extend' ? `Make running trials ${p.days} ${p.days === 1 ? 'day' : 'days'} longer`
    : op.action === 'space_set' ? `Set file space to ${p.gb} GB` : `Switch ${p.key} ${p.on ? 'on' : 'off'}`;
  return [what, f.country, f.trade, f.plan && `${f.plan} plan`, f.name && `named “${f.name}”`, `${f.env === 'test' ? 'test' : 'live'} companies`].filter(Boolean).join(' · ');
}

const day = (iso: string) => new Date(iso).toLocaleDateString('en-GB', { day: 'numeric', month: 'short', year: 'numeric', timeZone: 'UTC' });
const latest = (state: Record<string, any>) => day(Object.values(state).map(String).sort().at(-1) as string);
export function stateText(action: OpAction, state: Record<string, any> | null): string {
  if (!state) return '';
  if (action === 'trial_extend') return Object.keys(state).length ? `ends ${latest(state)}` : 'no trial';
  if (action === 'space_set') return state.gb == null ? 'plan’s limit' : `${state.gb} GB`;
  return state.on == null ? 'general rule' : state.on ? 'on' : 'off';
}

export function resultLine(op: Op): string {
  const n = (s: OpItem['state']) => op.items.filter((i) => i.state === s).length;
  const left = n('changed') + n('kept');
  const main = op.status === 'undone' ? `Undone for ${COMPANIES(n('undone'))}` : `Done for ${COMPANIES(n('done'))}`;
  return left ? `${main}. ${COMPANIES(left)} had changed, so nothing was done there.` : `${main}.`;
}

export const operatorApi = {
  preview: (f: OpForm, words: string, pickedBy: Op['picked_by']) =>
    call<Op>('platform_op_preview', { p_action: f.action, p_params: opParams(f), p_filter: opFilter(f), p_words: words || null, p_picked_by: pickedBy }),
  approve: (op: Op) => call<Op>('platform_op_approve', { p_id: op.id, p_count: readyCount(op) }),
  undo: (id: string) => call<Op>('platform_op_undo', { p_id: id }),
  drop: (id: string) => call('platform_op_drop', { p_id: id }),
  recent: () => call<Op[]>('platform_ops'),
  // The optional helper: only fills in the form, and only when ErpJoy's own company has AI switched on
  readWithAi: async (words: string): Promise<{ form: OpForm | null; ai: 'on' | 'off' }> => {
    const { data } = await getSupabase().auth.getSession();
    const r = await fetch('/api/platform/operator', {
      method: 'POST', headers: { 'Content-Type': 'application/json', Authorization: `Bearer ${data.session?.access_token || ''}` }, body: JSON.stringify({ words })
    });
    const body = await r.json().catch(() => ({}));
    if (!r.ok) throw new Error(body.error || 'That did not work. Fill in the form instead.');
    return body;
  }
};

// A model's answer is only trusted as far as this form: unknown keys are dropped and every value is checked again
export function formFromAi(raw: unknown, features: FeatureName[]): OpForm | null {
  if (!raw || typeof raw !== 'object') return null;
  const r = raw as Record<string, unknown>;
  if (!Object.prototype.hasOwnProperty.call(ACTION_LABEL, String(r.action))) return null;
  const word = (v: unknown, max: number) => (typeof v === 'string' ? v.trim().slice(0, max) : '');
  const feature = word(r.feature, 60);
  return {
    ...EMPTY_OP, action: r.action as OpAction,
    days: Number.isInteger(r.days) ? String(r.days) : '', gb: typeof r.gb === 'number' ? String(r.gb) : '',
    feature: features.some((f) => f.key === feature) ? feature : '', on: r.on !== false,
    env: r.env === 'test' ? 'test' : 'live', country: /^[A-Z]{2}$/.test(word(r.country, 2)) ? word(r.country, 2) : '',
    trade: word(r.trade, 60).toLowerCase(), plan: r.plan === 'free' || r.plan === 'paid' ? r.plan : '', name: word(r.name, 80), all: false
  };
}
