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
    'due_date', 'priority', 'tags', 'estimated_hours', 'checklist', 'blocked_by', 'parent_id', 'points'];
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

  // ===== WAVE 2 (ClickUp parity): sprints (8730). Self-contained block; fixed paths must stay above /:id =====
  const SPRINT_FIELDS = ['name', 'goal', 'start_date', 'end_date'];
  router.get('/sprint-board/:project', rpc('sprint_board', (req) => ({ p_project: id(req.params.project, 'Project') })));
  router.get('/sprint-insights/:project', rpc('sprint_insights', (req) => ({ p_project: id(req.params.project, 'Project') })));
  router.post('/sprints', rpc('save_sprint', (req) => ({
    p_project: id(object(req.body).project_id, 'Project'), p_id: null, p_data: pick(req.body, SPRINT_FIELDS)
  }), 201));
  router.put('/sprints/:id', rpc('save_sprint', (req) => ({
    p_project: id(object(req.body).project_id, 'Project'), p_id: id(req.params.id, 'Sprint'), p_data: pick(req.body, SPRINT_FIELDS)
  })));
  router.delete('/sprints/:id', rpc('delete_sprint', (req) => ({ p_sprint: id(req.params.id, 'Sprint') })));
  router.post('/sprints/assign', rpc('assign_sprint', (req) => ({
    p_tasks: ids(object(req.body).tasks, 'Task'), p_sprint: optionalId(object(req.body).sprint_id, 'Sprint')
  })));
  router.post('/sprints/:id/start', rpc('start_sprint', (req) => ({ p_sprint: id(req.params.id, 'Sprint') })));
  router.post('/sprints/:id/complete', rpc('complete_sprint', (req) => ({
    p_sprint: id(req.params.id, 'Sprint'), p_next: optionalId(object(req.body).next_sprint_id, 'Sprint')
  })));
  router.get('/sprints/:id/burndown', rpc('sprint_burndown', (req) => ({ p_sprint: id(req.params.id, 'Sprint') })));
  // ----- Goals / OKRs (8740) -----
  const GOAL_FIELDS = ['name', 'description', 'owner_id', 'project_id', 'start_date', 'due_date', 'target_type', 'start_value', 'target_value', 'current_value'];
  const KEY_FIELDS = ['name', 'kind', 'ref_id', 'erp_source', 'start_value', 'target_value', 'current_value'];
  router.get('/goals', rpc('goals_list', (req) => ({ p_project: optionalId(req.query.project, 'Project') })));
  router.get('/goals/widget', rpc('goals_widget', (req) => ({ p_project: optionalId(req.query.project, 'Project') })));
  router.post('/goals', rpc('save_goal', (req) => ({ p_id: null, p_data: pick(req.body, GOAL_FIELDS) }), 201));
  router.put('/goals/:id', rpc('save_goal', (req) => ({ p_id: id(req.params.id, 'Goal'), p_data: pick(req.body, GOAL_FIELDS) })));
  router.delete('/goals/:id', rpc('delete_goal', (req) => ({ p_goal: id(req.params.id, 'Goal') })));
  router.get('/goals/:id/history', rpc('goal_history', (req) => ({ p_goal: id(req.params.id, 'Goal') })));
  router.post('/goals/:id/keys', rpc('save_goal_key', (req) => ({ p_goal: id(req.params.id, 'Goal'), p_id: null, p_data: pick(req.body, KEY_FIELDS) }), 201));
  router.put('/goals/:id/keys/:key', rpc('save_goal_key', (req) => ({ p_goal: id(req.params.id, 'Goal'), p_id: id(req.params.key, 'Key result'), p_data: pick(req.body, KEY_FIELDS) })));
  router.delete('/goal-keys/:id', rpc('delete_goal_key', (req) => ({ p_key: id(req.params.id, 'Key result') })));
  router.post('/goals/:id/check-in', rpc('check_in_goal', (req) => {
    const body = object(req.body);
    const value = body.value === '' || body.value === null || body.value === undefined ? null : Number(body.value);
    if (value !== null && !Number.isFinite(value)) throw new Error('Enter a number');
    return { p_goal: id(req.params.id, 'Goal'), p_key: optionalId(body.key_id, 'Key result'), p_value: value,
      p_note: typeof body.note === 'string' ? body.note.slice(0, 2000) : null };
  }));
  // ----- Forms to tasks (8750). The public page talks to public.project_form_* directly, like the shared project page -----
  const FORM_FIELDS = ['name', 'description', 'mode', 'enabled', 'stage_id', 'assignee_id', 'alert_people', 'ask_priority', 'ask_due', 'fields', 'new_link'];
  router.get('/forms/project/:project', rpc('forms_list', (req) => ({ p_project: id(req.params.project, 'Project') })));
  router.post('/forms/project/:project', rpc('save_form', (req) => ({ p_project: id(req.params.project, 'Project'), p_id: null, p_data: pick(req.body, FORM_FIELDS) }), 201));
  router.put('/forms/project/:project/:form', rpc('save_form', (req) => ({ p_project: id(req.params.project, 'Project'), p_id: id(req.params.form, 'Form'), p_data: pick(req.body, FORM_FIELDS) })));
  router.delete('/forms/:form', rpc('delete_form', (req) => ({ p_form: id(req.params.form, 'Form') })));
  router.get('/forms/:form/log', rpc('form_log', (req) => ({ p_form: id(req.params.form, 'Form') })));
  router.post('/forms/:form/submit', rpc('submit_form', (req) => ({ p_form: id(req.params.form, 'Form'), p_data: object(req.body) }), 201));
  // ----- Task relationships and merge (8760) -----
  router.get('/tasks/:id/relations', rpc('task_relations_of', (req) => ({ p_task: id(req.params.id, 'Task') })));
  router.post('/tasks/:id/relations', rpc('add_task_relation', (req) => ({
    p_task: id(req.params.id, 'Task'), p_other: id(object(req.body).other_id, 'Task'), p_kind: String(object(req.body).kind || '')
  }), 201));
  router.delete('/relations/:id', rpc('remove_task_relation', (req) => ({ p_relation: id(req.params.id, 'Link') })));
  router.post('/tasks/merge', rpc('merge_tasks', (req) => ({ p_keep: id(object(req.body).keep_id, 'Task'), p_dup: id(object(req.body).duplicate_id, 'Task') })));
  // ----- Folders (8770) -----
  router.get('/folders', rpc('folders_list'));
  router.post('/folders', rpc('save_folder', (req) => ({ p_id: null, p_data: pick(req.body, ['name', 'parent_id']) }), 201));
  router.put('/folders/:id', rpc('save_folder', (req) => ({ p_id: id(req.params.id, 'Folder'), p_data: pick(req.body, ['name', 'parent_id']) })));
  router.delete('/folders/:id', rpc('delete_folder', (req) => ({ p_folder: id(req.params.id, 'Folder') })));
  router.post('/:id/folder', rpc('move_project_to_folder', (req) => ({ p_project: id(req.params.id, 'Project'), p_folder: optionalId(object(req.body).folder_id, 'Folder') })));
  // ===== END WAVE 2 =====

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
