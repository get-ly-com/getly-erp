import { rpc } from '@/lib/db';
import { ALL_PRODUCTS } from '@/lib/nav';
import type { LiveWords, Word } from '@/lib/words/live';

export type Draft = { area: string; source: string; words: string | null; at: string; by: string | null };
export type Version = {
  number: number;
  changes: number;
  total: number;
  note: string | null;
  at: string;
  by: string | null;
};
export type EditorData = {
  can_edit: boolean;
  can_publish: boolean;
  owner: boolean;
  edit_roles: string[];
  publish_roles: string[];
  live: LiveWords;
  mark: string;
  drafts: Draft[];
  versions: Version[];
};
export type Change = { area: string; source: string; words: string | null };
/** One phrase and the modules that show it. No modules: shown all over the app. */
export type Phrase = { text: string; areas: string[] };
export type Catalogue = { areas: string[]; phrases: Phrase[] };

export const call = <T = any>(name: string, args: Record<string, unknown> = {}) =>
  rpc<T>('core', `words_${name}`, args);

export const loadCatalogue = async (): Promise<Catalogue> => {
  const response = await fetch('/words/catalogue.json');
  if (!response.ok) throw new Error('The list of phrases didn’t load. Please try again.');
  const raw: { areas: string[]; phrases: [string, ...number[]][] } = await response.json();
  return {
    areas: raw.areas,
    phrases: raw.phrases.map(([text, ...areas]) => ({ text, areas: areas.map((n) => raw.areas[n]) })),
  };
};

export const keyOf = (area: string, source: string) => `${area}\n${source}`;

const SPECIAL: Record<string, string> = {
  setup: 'Setup',
  people: 'People',
  design: 'Design',
  approve: 'Approvals',
  'workforce-ai': 'AI workforce',
  health: 'Health',
  video: 'Video',
  api: 'API',
};
export const areaName = (area: string) =>
  area === ''
    ? 'Everywhere'
    : ALL_PRODUCTS.find((p) => !p.alias && p.path === `/dashboard/${area}`)?.name ||
      SPECIAL[area] ||
      area.charAt(0).toUpperCase() + area.slice(1).replace(/-/g, ' ');

/** What the company would see if the drafts were published */
export const withDrafts = (live: Word[], drafts: Draft[]): Word[] => {
  const all = new Map(live.map((word) => [keyOf(word[0], word[1]), word]));
  for (const { area, source, words } of drafts) {
    if (words === null) all.delete(keyOf(area, source));
    else all.set(keyOf(area, source), [area, source, words]);
  }
  return [...all.values()];
};

export const when = (value: string) =>
  new Date(value).toLocaleString(undefined, { dateStyle: 'medium', timeStyle: 'short' });
export const many = (n: number, one: string, more = `${one}s`) => `${n.toLocaleString()} ${n === 1 ? one : more}`;
