// Projects: plans, task boards, timesheets and billing for work done for customers.
// The gateway sends /api/projects here. Every rule (who can edit, budgets, approvals,
// invoicing) lives in the database functions in the projects schema; this file only
// checks the shape of what comes in and passes it on as the signed-in user.
const express = require('express');

const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const DATE = /^\d{4}-\d{2}-\d{2}$/;

module.exports = function projectsRouter({ sendError }) {
  const router = express.Router();

  const id = (value, label) => {
    if (!UUID.test(value || '')) throw new Error(`${label} not found`);
    return value;
  };
  const optionalId = (value, label) => (value === '' || value === null || value === undefined ? null : id(value, label));
  const date = (value, message) => {
    // A real calendar day, so 2026-02-31 gets the field's own message
    if (typeof value !== 'string' || !DATE.test(value)
      || String(new Date(`${value}T00:00:00Z`).toJSON()).slice(0, 10) !== value) throw new Error(message);
    return value;
  };
  const optionalDate = (value, message) => (value === '' || value === null || value === undefined ? null : date(value, message));
  const object = (value) => (value && typeof value === 'object' && !Array.isArray(value) ? value : {});
  const ids = (value, label) => (Array.isArray(value) ? value.map((item) => id(item, label)) : []);

  const call = async (req, name, params) => {
    const { data, error } = await req.db.schema('projects').rpc(name, { p_tenant: req.tenantId, ...params });
    if (error) throw error;
    return data ?? { success: true };
  };

  const rpc = (name, params = () => ({}), status = 200) => async (req, res) => {
    try {
      res.status(status).json(await call(req, name, params(req)));
    } catch (error) {
      sendError(res, error);
    }
  };

  // Only the fields the database reads are passed on, so nothing else rides along
  const pick = (body, keys) => {
    const source = object(body);
    return Object.fromEntries(keys.filter((key) => key in source).map((key) => [key, source[key]]));
  };

  const PROJECT_FIELDS = ['name', 'description', 'customer_id', 'company_id', 'deal_id', 'manager_id', 'status',
    'billing_type', 'start_date', 'end_date', 'fixed_price', 'hourly_rate', 'budget_hours', 'budget_amount', 'stages'];
  const TASK_FIELDS = ['project_id', 'stage_id', 'milestone_id', 'title', 'description', 'assignees', 'start_date',
    'due_date', 'priority', 'tags', 'estimated_hours', 'checklist', 'blocked_by', 'parent_id'];
  const TIME_FIELDS = ['project_id', 'task_id', 'user_id', 'entry_date', 'hours', 'note', 'billable'];
  const MILESTONE_FIELDS = ['name', 'due_date', 'amount', 'reached'];
  const GROUPS = ['task', 'person', 'day', 'none'];

  // Lists and the overview
  router.get('/', rpc('list_projects'));
  router.get('/summary', rpc('summary'));
  router.get('/my-tasks', rpc('my_tasks'));
  router.get('/inbox', rpc('my_inbox'));
  // Start/stop timer: one running per person; stopping logs the time as a draft entry (8650)
  router.get('/timer', rpc('my_timer'));
  router.post('/timer/start', rpc('start_timer', (req) => ({ p_task: id(object(req.body).task_id, 'Task') })));
  router.post('/timer/stop', rpc('stop_timer', (req) => ({ p_note: String(object(req.body).note || '').trim().slice(0, 1000) || null })));
  router.delete('/timer', rpc('discard_timer'));
  router.get('/people', rpc('people_list'));
  router.get('/billing', rpc('billing_overview'));
  router.get('/approvals', rpc('approvals'));

  // Timesheets: one person's week, starting on the given day
  router.get('/timesheet', rpc('timesheet', (req) => ({
    p_user: optionalId(req.query.user, 'Person'),
    p_from: date(req.query.from, 'Choose a week')
  })));
  router.post('/time', rpc('log_time', (req) => ({ p_id: null, p_data: pick(req.body, TIME_FIELDS) }), 201));
  router.put('/time/:id', rpc('log_time', (req) => ({ p_id: id(req.params.id, 'Time entry'), p_data: pick(req.body, TIME_FIELDS) })));
  router.delete('/time/:id', rpc('delete_time', (req) => ({ p_entry: id(req.params.id, 'Time entry') })));
  router.post('/time/submit', rpc('submit_time', (req) => ({
    p_from: date(object(req.body).from, 'Choose a week'),
    p_to: date(object(req.body).to, 'Choose a week')
  })));
  router.post('/time/decide', rpc('decide_time', (req) => {
    const body = object(req.body);
    if (!['approved', 'rejected', 'draft'].includes(body.status)) throw new Error('Choose approve or send back');
    const entries = ids(body.entries, 'Time entry');
    if (!entries.length) throw new Error('Choose some time first');
    return { p_entries: entries, p_status: body.status, p_note: typeof body.note === 'string' ? body.note.slice(0, 1000) : null };
  }));

  // Tasks
  router.post('/tasks', rpc('save_task', (req) => ({ p_id: null, p_data: pick(req.body, TASK_FIELDS) }), 201));
  router.get('/tasks/:id', rpc('task_detail', (req) => ({ p_task: id(req.params.id, 'Task') })));
  router.put('/tasks/:id', rpc('save_task', (req) => ({ p_id: id(req.params.id, 'Task'), p_data: pick(req.body, TASK_FIELDS) })));
  router.delete('/tasks/:id', rpc('delete_task', (req) => ({ p_task: id(req.params.id, 'Task') })));
  router.post('/tasks/:id/move', rpc('move_task', (req) => ({
    p_task: id(req.params.id, 'Task'),
    p_stage: id(object(req.body).stage_id, 'Stage'),
    p_index: Number.isInteger(object(req.body).index) ? object(req.body).index : 0
  })));
  router.post('/tasks/:id/comments', rpc('add_comment', (req) => {
    const body = String(object(req.body).body || '').trim();
    if (!body) throw new Error('Write a comment first');
    const mentions = Array.isArray(object(req.body).mentions) ? object(req.body).mentions.slice(0, 20).map((m) => id(m, 'Person')) : null;
    return { p_task: id(req.params.id, 'Task'), p_body: body.slice(0, 5000), p_mentions: mentions };
  }, 201));
  router.delete('/comments/:id', rpc('delete_comment', (req) => ({ p_comment: id(req.params.id, 'Comment') })));

  // ---- ClickUp-parity wave 1 (8700+): saved views, bulk and task operations ----
  const BULK_ACTIONS = ['move', 'assign', 'unassign', 'priority', 'due_date', 'add_tags', 'remove_tags', 'delete'];
  router.post('/tasks/bulk', rpc('bulk_update_tasks', (req) => {
    const body = object(req.body);
    const taskIds = ids(body.ids, 'Task');
    if (!taskIds.length) throw new Error('Choose some tasks first');
    if (taskIds.length > 200) throw new Error('Change up to 200 tasks at a time');
    if (!BULK_ACTIONS.includes(body.action)) throw new Error('Choose what to change');
    return { p_ids: taskIds, p_action: body.action, p_value: object(body.value) };
  }));
  router.post('/tasks/:id/duplicate', rpc('duplicate_task', (req) => ({ p_task: id(req.params.id, 'Task') }), 201));
  router.post('/tasks/:id/move-project', rpc('move_task_to_project', (req) => ({
    p_task: id(req.params.id, 'Task'), p_project: id(object(req.body).project_id, 'Project')
  })));
  router.post('/tasks/:id/convert', rpc('convert_task', (req) => {
    const body = object(req.body);
    if (!['task', 'subtask'].includes(body.to)) throw new Error('Choose task or subtask');
    return { p_task: id(req.params.id, 'Task'), p_to: body.to, p_parent: optionalId(body.parent_id, 'Parent task') };
  }));
  router.get('/views/:project', rpc('saved_views_list', (req) => ({ p_project: id(req.params.project, 'Project') })));
  router.post('/views/:project', rpc('saved_view_save', (req) => {
    const body = object(req.body);
    return {
      p_project: id(req.params.project, 'Project'), p_id: optionalId(body.id, 'View'),
      p_name: String(body.name || '').trim().slice(0, 60), p_config: object(body.config), p_shared: body.shared === true
    };
  }, 201));
  router.post('/views/:project/default', rpc('saved_view_default', (req) => ({
    p_project: id(req.params.project, 'Project'), p_view: optionalId(object(req.body).view_id, 'View')
  })));
  router.delete('/views/item/:id', rpc('saved_view_delete', (req) => ({ p_view: id(req.params.id, 'View') })));
  // Activity, watchers, reminders, comment extras, task templates (8710)
  router.get('/task-templates', rpc('task_templates_list'));
  router.post('/task-templates', rpc('task_template_save', (req) => ({
    p_task: id(object(req.body).task_id, 'Task'), p_name: String(object(req.body).name || '').trim().slice(0, 80)
  }), 201));
  router.delete('/task-templates/:id', rpc('task_template_delete', (req) => ({ p_template: id(req.params.id, 'Template') })));
  router.post('/task-templates/:id/create', rpc('task_from_template', (req) => ({
    p_template: id(req.params.id, 'Template'), p_project: id(object(req.body).project_id, 'Project'),
    p_stage: optionalId(object(req.body).stage_id, 'Stage')
  }), 201));
  router.get('/tasks/:id/extras', rpc('task_extras', (req) => ({ p_task: id(req.params.id, 'Task') })));
  router.post('/tasks/:id/watch', rpc('task_watch', (req) => ({ p_task: id(req.params.id, 'Task'), p_on: object(req.body).on !== false })));
  router.post('/tasks/:id/reminder', rpc('task_reminder_set', (req) => {
    const body = object(req.body);
    const days = body.days_before === null || body.days_before === undefined || body.days_before === '' ? null : Number(body.days_before);
    if (days !== null && !Number.isInteger(days)) throw new Error('Choose 0 to 30 days before');
    const at = body.remind_at ? new Date(body.remind_at) : null;
    if (at && Number.isNaN(at.getTime())) throw new Error('Choose a valid time');
    return { p_task: id(req.params.id, 'Task'), p_days: days, p_at: at ? at.toISOString() : null };
  }));
  router.get('/activity/:project', rpc('project_activity', (req) => ({
    p_project: id(req.params.project, 'Project'), p_limit: Math.min(Number.parseInt(req.query.limit, 10) || 50, 200)
  })));
  router.get('/since/:project', rpc('project_since', (req) => ({ p_project: id(req.params.project, 'Project'), p_mark: req.query.mark === '1' })));
  const commentBody = (value, message) => {
    const text = String(value || '').trim();
    if (!text) throw new Error(message);
    return text.slice(0, 5000);
  };
  router.post('/comments/:id/reply', rpc('comment_reply', (req) => ({
    p_parent: id(req.params.id, 'Comment'), p_body: commentBody(object(req.body).body, 'Write a reply first')
  }), 201));
  router.put('/comments/:id', rpc('comment_edit', (req) => ({
    p_comment: id(req.params.id, 'Comment'), p_body: commentBody(object(req.body).body, 'Write a comment first')
  })));
  router.post('/comments/:id/react', rpc('comment_react', (req) => ({ p_comment: id(req.params.id, 'Comment'), p_emoji: String(object(req.body).emoji || '') })));
  router.post('/comments/:id/assign', rpc('comment_assign', (req) => ({ p_comment: id(req.params.id, 'Comment'), p_user: optionalId(object(req.body).user_id, 'Person') })));
  router.post('/comments/:id/resolve', rpc('comment_resolve', (req) => ({ p_comment: id(req.params.id, 'Comment'), p_resolved: object(req.body).resolved !== false })));
  // ---- end wave 1 ----

  // Stages and milestones on a project
  router.post('/:id/stages', rpc('save_stage', (req) => ({
    p_project: id(req.params.id, 'Project'), p_id: null,
    p_name: String(object(req.body).name || '').trim(), p_is_done: object(req.body).is_done === true
  }), 201));
  router.post('/:id/milestones', rpc('save_milestone', (req) => ({
    p_project: id(req.params.id, 'Project'), p_id: null, p_data: pick(req.body, MILESTONE_FIELDS)
  }), 201));
  router.delete('/milestones/:id', rpc('delete_milestone', (req) => ({ p_milestone: id(req.params.id, 'Milestone') })));

  // Billing: turn approved, unbilled time (or a reached milestone) into a draft invoice
  const range = (req) => ({
    p_from: optionalDate(req.query.from ?? object(req.body).from, 'Enter a valid start date'),
    p_to: optionalDate(req.query.to ?? object(req.body).to, 'Enter a valid end date')
  });
  const group = (value) => (GROUPS.includes(value) ? value : 'task');
  router.get('/:id/unbilled', rpc('unbilled', (req) => ({ p_project: id(req.params.id, 'Project'), ...range(req), p_group: group(req.query.group) })));
  router.post('/:id/invoice', rpc('invoice_time', (req) => ({
    p_project: id(req.params.id, 'Project'), ...range(req), p_group: group(object(req.body).group),
    p_due_days: Number.isInteger(object(req.body).due_days) ? object(req.body).due_days : 30
  }), 201));
  router.post('/milestones/:id/invoice', rpc('invoice_milestone', (req) => ({
    p_milestone: id(req.params.id, 'Milestone'),
    p_due_days: Number.isInteger(object(req.body).due_days) ? object(req.body).due_days : 30
  }), 201));
  router.get('/:id/profitability', rpc('profitability', (req) => ({ p_project: id(req.params.id, 'Project') })));

  // Projects
  router.post('/', rpc('save_project', (req) => ({ p_id: null, p_data: pick(req.body, PROJECT_FIELDS) }), 201));
  router.get('/:id', rpc('project_detail', (req) => ({ p_project: id(req.params.id, 'Project') })));
  router.put('/:id', rpc('save_project', (req) => ({ p_id: id(req.params.id, 'Project'), p_data: pick(req.body, PROJECT_FIELDS) })));
  router.delete('/:id', rpc('delete_project', (req) => ({ p_project: id(req.params.id, 'Project') })));

  return router;
};
