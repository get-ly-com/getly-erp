import { rpc } from './db';

// Product help for Get-ly users and the public status page (supabase-migration-892). None of these take a company id:
// help articles and the status page are the same for everyone. The platform_* calls work only for platform admins.
const call = <T = any>(name: string, params: Record<string, unknown> = {}) => rpc<T>('public', name, params, false);

export type HelpCard = { slug: string; title: string; category: string; page_path: string | null; snippet: string };
export type HelpArticle = HelpCard & { body: string; updated_at: string; related: { slug: string; title: string }[] };
export type HelpSupport = { url: string; label: string; kind: 'link' | 'chat' } | null;
export type HelpForPage = {
  page: HelpCard[];
  categories: { category: string; articles: { slug: string; title: string }[] }[];
  support: HelpSupport;
};
export type AdminArticle = {
  id: string; slug: string; title: string; category: string; page_path: string | null; body: string;
  sort: number; published: boolean; updated_at: string;
};

export type StatusState = 'up' | 'down' | 'unknown';
export type StatusComponent = {
  key: string; name: string; what_we_check: string; state: StatusState;
  last_checked_at: string | null; last_latency_ms: number | null; last_detail: string | null;
  checks: number; up_checks: number;
  days: [string, number, number][]; // [UTC date, up checks, all checks]
};
export type IncidentUpdate = { id: string; status: string; body: string; at: string };
export type Incident = {
  id: string; title: string; impact: 'minor' | 'major' | 'critical' | 'maintenance';
  status: 'investigating' | 'identified' | 'monitoring' | 'resolved';
  components: string[]; started_at: string; resolved_at: string | null; updated_at: string; updates: IncidentUpdate[];
};
export type StatusPublic = {
  generated_at: string; measured_since: string | null; components: StatusComponent[];
  open_incidents: Incident[]; recent_incidents: Incident[];
};

export const helpApi = {
  forPage: (path: string) => call<HelpForPage>('help_for_page', { p_path: path }),
  search: (query: string) => call<HelpCard[]>('help_search', { p_query: query }),
  article: (slug: string) => call<HelpArticle>('help_article', { p_slug: slug }),

  adminList: () => call<{ articles: AdminArticle[]; settings: { support_url: string | null; support_label: string | null; chat_on: boolean; chat_company: string | null }; support: HelpSupport }>('platform_help_list'),
  adminSave: (a: Partial<AdminArticle>) => call<string>('platform_help_save', {
    p_id: a.id || null, p_slug: a.slug || '', p_title: a.title || '', p_category: a.category || '', p_page_path: a.page_path || null,
    p_body: a.body || '', p_sort: a.sort ?? 100, p_published: a.published ?? true
  }),
  adminDelete: (id: string) => call('platform_help_delete', { p_id: id }),
  adminSupport: (url: string, label: string) => call<HelpSupport>('platform_help_settings_save', { p_support_url: url || null, p_support_label: label || null })
};

export const statusApi = {
  // Callable without signing in
  public: () => call<StatusPublic>('status_public'),
  admin: () => call<{ components: { key: string; name: string }[]; incidents: Incident[]; last_check: string | null; cron: boolean }>('platform_status_admin'),
  saveIncident: (i: { id?: string | null; title: string; impact: string; components: string[]; status: string; message: string }) =>
    call<string>('platform_status_incident_save', {
      p_id: i.id || null, p_title: i.title, p_impact: i.impact, p_components: i.components, p_status: i.status, p_message: i.message || null
    }),
  deleteUpdate: (id: string) => call('platform_status_update_delete', { p_id: id }),
  deleteIncident: (id: string) => call('platform_status_incident_delete', { p_id: id })
};

export const INCIDENT_STATUS: Record<Incident['status'], string> = {
  investigating: 'Investigating', identified: 'Cause found', monitoring: 'Fix in place, watching', resolved: 'Resolved'
};
export const INCIDENT_IMPACT: Record<Incident['impact'], string> = {
  minor: 'Minor', major: 'Major', critical: 'Critical', maintenance: 'Planned maintenance'
};
