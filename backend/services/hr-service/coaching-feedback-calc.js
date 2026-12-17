// Continuous feedback notes (hr.feedback_notes) and 1:1 coaching tools (hr.oo_series / hr.oo_meetings /
// hr.oo_actions / hr.oo_goal_links). Pure validation only, no model calls, no AI/ML scoring of free text.
// Deterministic rules, mirroring the check constraints already on the live tables so bad input is
// rejected with a plain message before it ever reaches the database.

const FEEDBACK_KINDS = ['praise', 'suggestion', 'request'];
const FEEDBACK_VISIBILITY = ['private', 'manager'];
const CADENCES = ['weekly', 'fortnightly', 'monthly'];
const MEETING_STATUSES = ['planned', 'held', 'cancelled'];
const AGENDA_TOPICS = ['wellbeing', 'priorities', 'blockers', 'growth', 'feedback', 'other'];

const DATE = /^\d{4}-\d{2}-\d{2}$/;

const trimmed = (value) => (typeof value === 'string' ? value.trim() : '');

const bodyText = (value, max, message) => {
  const text = trimmed(value);
  if (!text || text.length > max) throw new Error(message);
  return text;
};

const optionalText = (value, max) => {
  if (value === undefined || value === null || value === '') return null;
  const text = trimmed(value);
  return text ? text.slice(0, max) : null;
};

const date = (value, message) => {
  if (typeof value !== 'string' || !DATE.test(value)) throw new Error(message);
  return value;
};

// -------------------------------------------------------------- feedback notes

const validateFeedbackNote = (body) => {
  const toEmployeeId = body?.to_employee_id;
  if (typeof toEmployeeId !== 'string' || !toEmployeeId) throw new Error('Choose who the feedback is about');
  const kind = body?.kind;
  if (!FEEDBACK_KINDS.includes(kind)) throw new Error('Choose praise, suggestion or request');
  const visibility = body?.visibility === undefined ? 'private' : body.visibility;
  if (!FEEDBACK_VISIBILITY.includes(visibility)) throw new Error('Choose private or manager visibility');
  const text = bodyText(body?.body, 2000, 'Write a note between 1 and 2000 characters');
  const replyTo = body?.reply_to === undefined || body?.reply_to === null || body?.reply_to === '' ? null : body.reply_to;
  return { to_employee_id: toEmployeeId, kind, visibility, body: text, reply_to: replyTo };
};

// -------------------------------------------------------------- 1:1 series

const validateSeries = (body) => {
  const employeeId = body?.employee_id;
  if (typeof employeeId !== 'string' || !employeeId) throw new Error('Choose who this series is with');
  const cadence = body?.cadence === undefined ? 'fortnightly' : body.cadence;
  if (!CADENCES.includes(cadence)) throw new Error('Choose weekly, fortnightly or monthly');
  const nextOn = date(body?.next_on, 'Choose the next meeting date');
  return { employee_id: employeeId, cadence, next_on: nextOn };
};

const validateSeriesUpdate = (body) => {
  const data = {};
  if (body?.cadence !== undefined) {
    if (!CADENCES.includes(body.cadence)) throw new Error('Choose weekly, fortnightly or monthly');
    data.cadence = body.cadence;
  }
  if (body?.next_on !== undefined) data.next_on = date(body.next_on, 'Choose a valid next meeting date');
  if (body?.active !== undefined) data.active = Boolean(body.active);
  if (!Object.keys(data).length) throw new Error('Nothing to update');
  return data;
};

// -------------------------------------------------------------- meetings

const validateMeeting = (body) => {
  const meetOn = date(body?.meet_on, 'Choose a meeting date');
  return { meet_on: meetOn };
};

const validateMeetingUpdate = (body) => {
  const data = {};
  if (body?.status !== undefined) {
    if (!MEETING_STATUSES.includes(body.status)) throw new Error('Choose planned, held or cancelled');
    data.status = body.status;
  }
  if (body?.shared_notes !== undefined) data.shared_notes = optionalText(body.shared_notes, 5000);
  if (body?.mood !== undefined) {
    if (body.mood === null || body.mood === '') {
      data.mood = null;
    } else {
      const mood = Number(body.mood);
      if (!Number.isInteger(mood) || mood < 1 || mood > 5) throw new Error('Mood is a whole number from 1 to 5');
      data.mood = mood;
    }
  }
  if (data.status === 'held') data.held_at = new Date().toISOString();
  if (!Object.keys(data).length) throw new Error('Nothing to update');
  return data;
};

const validateAgendaItem = (body) => {
  const topic = body?.topic === undefined ? 'other' : body.topic;
  if (!AGENDA_TOPICS.includes(topic)) throw new Error('Choose a valid topic');
  const text = bodyText(body?.body, 2000, 'Write an agenda item between 1 and 2000 characters');
  return { topic, body: text };
};

// -------------------------------------------------------------- actions

const validateAction = (body) => {
  const title = bodyText(body?.title, 300, 'Give the action a title of up to 300 characters');
  const actionOwner = body?.action_owner;
  if (typeof actionOwner !== 'string' || !actionOwner) throw new Error('Choose who owns this action');
  const dueOn = body?.due_on === undefined || body?.due_on === null || body?.due_on === ''
    ? null
    : date(body.due_on, 'Choose a valid due date');
  return { title, action_owner: actionOwner, due_on: dueOn };
};

const validateActionUpdate = (body) => {
  const data = {};
  if (body?.title !== undefined) data.title = bodyText(body.title, 300, 'Give the action a title of up to 300 characters');
  if (body?.due_on !== undefined) {
    data.due_on = body.due_on === null || body.due_on === '' ? null : date(body.due_on, 'Choose a valid due date');
  }
  if (body?.done !== undefined) {
    const done = Boolean(body.done);
    data.done = done;
    data.done_at = done ? new Date().toISOString() : null;
  }
  if (!Object.keys(data).length) throw new Error('Nothing to update');
  return data;
};

module.exports = {
  FEEDBACK_KINDS,
  FEEDBACK_VISIBILITY,
  CADENCES,
  MEETING_STATUSES,
  AGENDA_TOPICS,
  validateFeedbackNote,
  validateSeries,
  validateSeriesUpdate,
  validateMeeting,
  validateMeetingUpdate,
  validateAgendaItem,
  validateAction,
  validateActionUpdate
};
