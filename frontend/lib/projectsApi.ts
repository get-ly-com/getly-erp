import { getSupabase } from './supabase';

// /api/projects calls are answered straight from the database's projects functions, as the
// signed-in user. Every rule (membership, roles, who may approve or bill) is checked inside those
// functions, the same as when the gateway calls them, so nothing is looser this way.
// The same routes also exist in hr-service (backend/services/hr-service/projects.js).

const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const DATE = /^\d{4}-\d{2}-\d{2}$/;

class ProjectsError extends Error {
  status: number;

  constructor(message: string, status = 400) {
    super(message);
    this.status = status;
  }
}

const id = (value: unknown, label: string) => {
  if (typeof value !== 'string' || !UUID.test(value)) throw new ProjectsError(`${label} not found`, 404);
  return value;
};
const optionalId = (value: unknown, label: string) => (value === '' || value === null || value === undefined ? null : id(value, label));
const date = (value: unknown, message: string) => {
  if (typeof value !== 'string' || !DATE.test(value)) throw new ProjectsError(message);
  return value;
};
const optionalDate = (value: unknown, message: string) => (value === '' || value === null || value === undefined ? null : date(value, message));
const pick = (body: any, keys: string[]) => {
  const source = body && typeof body === 'object' ? body : {};
  return Object.fromEntries(keys.filter((key) => key in source).map((key) => [key, source[key]]));
};

const PROJECT_FIELDS = ['name', 'description', 'customer_id', 'company_id', 'deal_id', 'manager_id', 'status',
  'billing_type', 'start_date', 'end_date', 'fixed_price', 'hourly_rate', 'budget_hours', 'budget_amount', 'stages'];
const TASK_FIELDS = ['project_id', 'stage_id', 'milestone_id', 'title', 'description', 'assignees', 'start_date',
  'due_date', 'priority', 'tags', 'estimated_hours', 'checklist', 'blocked_by'];
const TIME_FIELDS = ['project_id', 'task_id', 'user_id', 'entry_date', 'hours', 'note', 'billable'];
const GROUPS = ['task', 'person', 'day', 'none'];

type Route = [string, RegExp, (m: string[], q: URLSearchParams, b: any) => [string, Record<string, unknown>]];

const ROUTES: Route[] = [
  ['GET', /^$/, () => ['list_projects', {}]],
  ['GET', /^\/summary$/, () => ['summary', {}]],
  ['GET', /^\/my-tasks$/, () => ['my_tasks', {}]],
  ['GET', /^\/people$/, () => ['people_list', {}]],
  ['GET', /^\/billing$/, () => ['billing_overview', {}]],
  ['GET', /^\/approvals$/, () => ['approvals', {}]],
  ['GET', /^\/timesheet$/, (m, q) => ['timesheet', { p_user: optionalId(q.get('user'), 'Person'), p_from: date(q.get('from'), 'Choose a week') }]],
  ['POST', /^\/time$/, (m, q, b) => ['log_time', { p_id: null, p_data: pick(b, TIME_FIELDS) }]],
  ['POST', /^\/time\/submit$/, (m, q, b) => ['submit_time', { p_from: date(b?.from, 'Choose a week'), p_to: date(b?.to, 'Choose a week') }]],
  ['POST', /^\/time\/decide$/, (m, q, b) => {
    if (!['approved', 'rejected', 'draft'].includes(b?.status)) throw new ProjectsError('Choose approve or send back');
    const entries = Array.isArray(b?.entries) ? b.entries.map((item: unknown) => id(item, 'Time entry')) : [];
    if (!entries.length) throw new ProjectsError('Choose some time first');
    return ['decide_time', { p_entries: entries, p_status: b.status, p_note: typeof b.note === 'string' ? b.note.slice(0, 1000) : null }];
  }],
  ['PUT', /^\/time\/([^/]+)$/, (m, q, b) => ['log_time', { p_id: id(m[1], 'Time entry'), p_data: pick(b, TIME_FIELDS) }]],
  ['DELETE', /^\/time\/([^/]+)$/, (m) => ['delete_time', { p_entry: id(m[1], 'Time entry') }]],
  ['POST', /^\/tasks$/, (m, q, b) => ['save_task', { p_id: null, p_data: pick(b, TASK_FIELDS) }]],
  ['GET', /^\/tasks\/([^/]+)$/, (m) => ['task_detail', { p_task: id(m[1], 'Task') }]],
  ['PUT', /^\/tasks\/([^/]+)$/, (m, q, b) => ['save_task', { p_id: id(m[1], 'Task'), p_data: pick(b, TASK_FIELDS) }]],
  ['DELETE', /^\/tasks\/([^/]+)$/, (m) => ['delete_task', { p_task: id(m[1], 'Task') }]],
  ['POST', /^\/tasks\/([^/]+)\/move$/, (m, q, b) => ['move_task', {
    p_task: id(m[1], 'Task'), p_stage: id(b?.stage_id, 'Stage'), p_index: Number.isInteger(b?.index) ? b.index : 0
  }]],
  ['POST', /^\/tasks\/([^/]+)\/comments$/, (m, q, b) => {
    const text = String(b?.body || '').trim();
    if (!text) throw new ProjectsError('Write a comment first');
    return ['add_comment', { p_task: id(m[1], 'Task'), p_body: text.slice(0, 5000) }];
  }],
  ['DELETE', /^\/comments\/([^/]+)$/, (m) => ['delete_comment', { p_comment: id(m[1], 'Comment') }]],
  ['POST', /^\/milestones\/([^/]+)\/invoice$/, (m, q, b) => ['invoice_milestone', {
    p_milestone: id(m[1], 'Milestone'), p_due_days: Number.isInteger(b?.due_days) ? b.due_days : 30
  }]],
  ['DELETE', /^\/milestones\/([^/]+)$/, (m) => ['delete_milestone', { p_milestone: id(m[1], 'Milestone') }]],
  ['POST', /^\/([^/]+)\/stages$/, (m, q, b) => ['save_stage', {
    p_project: id(m[1], 'Project'), p_id: null, p_name: String(b?.name || '').trim(), p_is_done: b?.is_done === true
  }]],
  ['POST', /^\/([^/]+)\/milestones$/, (m, q, b) => ['save_milestone', {
    p_project: id(m[1], 'Project'), p_id: null, p_data: pick(b, ['name', 'due_date', 'amount', 'reached'])
  }]],
  ['GET', /^\/([^/]+)\/unbilled$/, (m, q) => ['unbilled', {
    p_project: id(m[1], 'Project'), p_from: optionalDate(q.get('from'), 'Enter a valid start date'),
    p_to: optionalDate(q.get('to'), 'Enter a valid end date'), p_group: GROUPS.includes(q.get('group') || '') ? q.get('group') : 'task'
  }]],
  ['POST', /^\/([^/]+)\/invoice$/, (m, q, b) => ['invoice_time', {
    p_project: id(m[1], 'Project'), p_from: optionalDate(b?.from, 'Enter a valid start date'), p_to: optionalDate(b?.to, 'Enter a valid end date'),
    p_group: GROUPS.includes(b?.group) ? b.group : 'task', p_due_days: Number.isInteger(b?.due_days) ? b.due_days : 30
  }]],
  ['GET', /^\/([^/]+)\/profitability$/, (m) => ['profitability', { p_project: id(m[1], 'Project') }]],
  ['POST', /^$/, (m, q, b) => ['save_project', { p_id: null, p_data: pick(b, PROJECT_FIELDS) }]],
  ['GET', /^\/([^/]+)$/, (m) => ['project_detail', { p_project: id(m[1], 'Project') }]],
  ['PUT', /^\/([^/]+)$/, (m, q, b) => ['save_project', { p_id: id(m[1], 'Project'), p_data: pick(b, PROJECT_FIELDS) }]],
  ['DELETE', /^\/([^/]+)$/, (m) => ['delete_project', { p_project: id(m[1], 'Project') }]]
];

export const isProjectsPath = (path: string) => path === '/api/projects' || path.startsWith('/api/projects/') || path.startsWith('/api/projects?');

// The database's own messages are written for people; anything else gets a plain one
const friendly = (error: any) => {
  const code = error?.code || '';
  if (code === 'P0001') return new ProjectsError(error.message, 400);
  if (code === '42501') return new ProjectsError('You don’t have access to that', 403);
  if (code === '22P02') return new ProjectsError('Not found', 404);
  if (code === '23505') return new ProjectsError('That is already used', 409);
  if (code === '23503') return new ProjectsError('This is in use, so it can’t be deleted', 409);
  return new ProjectsError(error?.message || 'That didn’t work. Please try again.', 400);
};

export const projectsRequest = async (method: string, path: string, body: unknown, tenantId: string) => {
  const url = new URL(path, 'http://local');
  const rest = url.pathname.replace(/^\/api\/projects/, '').replace(/\/$/, '');
  for (const [verb, pattern, build] of ROUTES) {
    if (verb !== method) continue;
    const match = rest.match(pattern);
    if (!match) continue;
    const [name, params] = build(match, url.searchParams, body);
    const { data, error } = await getSupabase().schema('projects').rpc(name, { p_tenant: tenantId, ...params });
    if (error) throw friendly(error);
    return data ?? { success: true };
  }
  throw new ProjectsError('Not found', 404);
};
