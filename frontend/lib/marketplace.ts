import { rpc } from './db';

// Marketplace (migrations 3140, 3141): packages and agents made by the platform team or by approved outside publishers.
// Every version goes through the platform review against a fixed checklist; companies see a compatibility check, what an
// item may do and its licence, then install, update or uninstall. Licences and publisher statements are figures only:
// platform charging is off, nothing is charged or paid out.
const admin = <T = any>(name: string, params: Record<string, unknown> = {}) => rpc<T>('public', name, params, false);

export type Kind = 'package' | 'agent';
export type CheckResult = 'pass' | 'warn' | 'fail';
export type Licence = { kind: 'free' | 'per_month' | 'one_off'; price: number | null; currency: string | null; trial_days: number };
export type ChecklistItem = { key: string; label: string; result: CheckResult; message: string | null; by?: 'database' | 'reviewer' };
export type ManualItem = { key: string; label: string };
export type Review = { id: string; decision: 'approved' | 'rejected'; note: string | null; checklist: ChecklistItem[]; reviewed_at: string; reviewer: string };
export type MarketVersion = {
  id: string; item_code: string; version: number; status: 'draft' | 'in_review' | 'published' | 'withdrawn'; changelog: string;
  needs: string[]; contents: any; checksum: string; created_at: string; submitted_at: string | null; published_at: string | null;
  withdrawn_reason: string | null; review: Review | null; installs: number; licence: Licence; licence_text: string; permissions: string[];
  auto_checks?: ChecklistItem[]; manual_items?: ManualItem[];
};
export type MarketItem = {
  code: string; kind: Kind; name: string; summary: string | null; status: 'active' | 'withdrawn'; updated_at: string;
  installed: number; versions: MarketVersion[]; first_party: boolean; publisher: { id: string; name: string; status: PublisherStatus } | null;
};
export type AdminOverview = { manual_items: ManualItem[]; items: MarketItem[] };

export type CatalogItem = {
  code: string; kind: Kind; name: string; summary: string | null; version: number | null; changelog: string | null; needs: string[] | null;
  published_at: string | null; contents: { name: string; fields?: number; job?: string }[] | null; installed_version: number | null;
  publisher: string | null; licence: Licence | null; licence_text: string | null; permissions: string[] | null;
  licence_now: { text: string; trial_ends_at: string; in_trial: boolean } | null;
  history: { action: 'install' | 'update' | 'uninstall'; from: number | null; to: number | null; at: string; changes: number }[] | null;
};
export type Catalog = { can_manage: boolean; items: CatalogItem[] };
export type PlanLine = { code: string; name: string; op: 'add' | 'update' | 'keep'; detail: string };
export type Assessment = {
  code: string; kind: Kind; name: string; version: number; changelog: string; installed_version: number | null;
  action: 'install' | 'update' | 'none'; ok: boolean; checks: { key: string; result: CheckResult; message: string }[]; plan: PlanLine[];
  review: { id: string; reviewed_at: string; decision: string; passed: number; items: number } | null;
  publisher: string | null; first_party: boolean; licence: Licence; licence_text: string; permissions: string[];
  needs_consent: boolean; consent_key: string | null;
};

export type PublisherStatus = 'applied' | 'approved' | 'rejected' | 'suspended';
export type Terms = { version: number; body: string; published_at: string };
export type StatementLine = { licence_id: string; company: string; item: string; item_code: string; version: number; kind: 'per_month' | 'one_off';
  price: number; currency: string; billable_days: number | null; amount: number; usage: { records?: number; runs?: number } };
export type Statement = { id: string; month: string; share_pct: number; status: 'draft' | 'final'; built_at: string; finalised_at: string | null;
  totals: { currency: string; gross: number; platform: number; publisher: number }[]; lines: StatementLine[]; charged: false };
export type PubVersion = { id: string; version: number; status: MarketVersion['status']; changelog: string; licence: Licence; licence_text: string;
  permissions: string[]; created_at: string; submitted_at: string | null; published_at: string | null; withdrawn_reason: string | null;
  review: { decision: 'approved' | 'rejected'; note: string | null; reviewed_at: string; failed: string[] } | null };
export type PubItem = { code: string; kind: Kind; name: string; summary: string | null; status: string; installed: number; versions: PubVersion[] };
export type PubStatus = {
  terms: Terms | null; terms_current: boolean;
  publisher: { id: string; name: string; status: PublisherStatus; terms_version: number; terms_accepted_at: string; share_pct: number | null; note: string | null; decided_at: string | null } | null;
  items: PubItem[]; sources: { packages: { ref: string; name: string }[]; agents: { ref: string; name: string }[] }; statements: Statement[];
};
export type AdminPublisher = { id: string; name: string; company: string; tenant_id: string; status: PublisherStatus; terms_version: number; terms_current: boolean;
  terms_accepted_at: string; share_pct: number | null; note: string | null; decided_at: string | null; created_at: string; items: number; open_licences: number; statements: Statement[] };
export type PublishersOverview = { terms: Terms | null; charging_live: boolean; publishers: AdminPublisher[] };

export const marketAdmin = {
  overview: () => admin<AdminOverview>('market_admin_overview'),
  saveItem: (code: string, kind: Kind | null, name: string, summary: string) =>
    admin('market_item_save', { p_code: code, p_kind: kind, p_name: name, p_summary: summary || null }),
  source: (tenant: string, kind: Kind, ref: string) => admin<any>('market_source', { p_tenant: tenant, p_kind: kind, p_ref: ref }),
  saveDraft: (code: string, contents: any, changelog: string) =>
    admin<MarketVersion>('market_draft_save', { p_code: code, p_contents: contents, p_changelog: changelog }),
  submit: (version: string) => admin<MarketVersion>('market_submit', { p_version: version }),
  reviewStart: (version: string) => admin<MarketVersion>('market_review_start', { p_version: version }),
  saveReview: (version: string, manual: Record<string, { result: 'pass' | 'fail'; note?: string }>, decision: 'approved' | 'rejected', note: string) =>
    admin<MarketVersion>('market_review_save', { p_version: version, p_manual: manual, p_decision: decision, p_note: note || null }),
  publish: (version: string) => admin<MarketVersion>('market_publish', { p_version: version }),
  withdraw: (version: string, reason: string) => admin<MarketVersion>('market_withdraw', { p_version: version, p_reason: reason }),
  publishers: () => admin<PublishersOverview>('market_publishers_overview'),
  publishTerms: (body: string) => admin<{ version: number }>('market_terms_publish', { p_body: body }),
  decide: (id: string, status: 'approved' | 'rejected' | 'suspended', sharePct: number | null, note: string) =>
    admin('market_publisher_decide', { p_id: id, p_status: status, p_share_pct: sharePct, p_note: note || null }),
  buildStatement: (publisher: string, month: string) => admin<Statement>('market_statement_build', { p_publisher: publisher, p_month: month }),
  finaliseStatement: (id: string) => admin<Statement>('market_statement_finalise', { p_id: id })
};

export const marketCompany = {
  catalog: () => rpc<Catalog>('core', 'market_catalog'),
  check: (code: string) => rpc<Assessment>('core', 'market_check', { p_code: code }),
  install: (code: string, accept: string | null) =>
    rpc<{ code: string; action: string; version: number; changes: number; review_id: string }>('core', 'market_install', accept ? { p_code: code, p_accept: accept } : { p_code: code }),
  uninstall: (code: string) => rpc<{ code: string; deleted: number; archived: number; retired: boolean }>('core', 'market_uninstall', { p_code: code })
};

export const marketPublisher = {
  status: () => rpc<PubStatus>('core', 'market_pub_status'),
  apply: (name: string, termsVersion: number) => rpc('core', 'market_pub_apply', { p_name: name, p_terms_version: termsVersion }),
  saveItem: (code: string, kind: Kind | null, name: string, summary: string) =>
    rpc('core', 'market_pub_item_save', { p_code: code, p_kind: kind, p_name: name, p_summary: summary || null }),
  saveDraft: (code: string, ref: string, changelog: string, licence: Partial<Licence>) =>
    rpc<{ id: string; version: number; licence_text: string; permissions: string[]; auto_checks: ChecklistItem[] }>('core', 'market_pub_draft_save',
      { p_code: code, p_ref: ref, p_changelog: changelog, p_licence: licence }),
  submit: (version: string) => rpc('core', 'market_pub_submit', { p_version: version }),
  withdraw: (version: string, reason: string) => rpc('core', 'market_pub_withdraw', { p_version: version, p_reason: reason })
};

export const PUBLISHER_STATUS: Record<PublisherStatus, string> = { applied: 'Applied', approved: 'Approved', rejected: 'Not approved', suspended: 'Suspended' };

export const money = (n: number, currency: string) => `${currency} ${Number(n).toLocaleString('en', { minimumFractionDigits: 2, maximumFractionDigits: 2 })}`;

export const STATUS_LABEL: Record<MarketVersion['status'], string> = {
  draft: 'Draft', in_review: 'In review', published: 'Published', withdrawn: 'Withdrawn'
};
