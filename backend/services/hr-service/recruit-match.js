// Recruiting routes: resume parsing, candidate match scores and video interview slots.
// Rules only, no model calls. Resume text is never logged or stored; parse returns only the extracted fields.
// Needs the service middleware to set req.tenantId and req.db (signed-in user's client), as hr-service does.
const calc = require('./recruit-match-calc');

const MAX_INTERVIEW_LIST = 200;

module.exports = function register(app, { sendError, UUID }) {
  const hr = (req) => req.db.schema('hr');
  const badRequest = (message) => Object.assign(new Error(message), { status: 400 });

  const uuid = (value, message) => {
    if (typeof value !== 'string' || !UUID.test(value)) throw badRequest(message);
    return value;
  };

  const optionalUuid = (value, message) => (value === '' || value === null || value === undefined ? null : uuid(value, message));

  const panelIds = (value) => {
    if (!Array.isArray(value) || value.length < 1 || value.length > calc.MAX_PANEL) {
      throw badRequest(`Choose at least one interviewer (up to ${calc.MAX_PANEL})`);
    }
    return [...new Set(value.map((item) => uuid(item, 'Choose interviewers from your team')))];
  };

  const instant = (value, message) => {
    const time = typeof value === 'string' ? Date.parse(value) : NaN;
    if (!Number.isFinite(time)) throw badRequest(message);
    return new Date(time).toISOString();
  };

  // Every interviewer must belong to this tenant
  const assertTeam = async (req, ids) => {
    const { data, error } = await hr(req).from('employees').select('id').eq('tenant_id', req.tenantId).in('id', ids);
    if (error) throw error;
    if ((data || []).length !== ids.length) throw badRequest('Choose interviewers from your team');
  };

  // Bookings that block the applicant (all of them) or any panel member (those they sit on)
  const bookedBetween = async (req, { applicantId, ids, windowStart, windowEnd }) => {
    const base = () => hr(req).from('recruit_interviews')
      .select('id, applicant_id, panel_ids, starts_at, ends_at')
      .eq('tenant_id', req.tenantId)
      .eq('status', 'booked')
      .lt('starts_at', windowEnd)
      .gt('ends_at', windowStart);
    const [forApplicant, forPanel] = await Promise.all([
      base().eq('applicant_id', applicantId),
      base().overlaps('panel_ids', ids)
    ]);
    if (forApplicant.error) throw forApplicant.error;
    if (forPanel.error) throw forPanel.error;
    const rows = [...(forApplicant.data || []), ...(forPanel.data || [])];
    const unique = [...new Map(rows.map((row) => [row.id, row])).values()];
    const block = (row) => ({ start: row.starts_at, end: row.ends_at });
    return {
      applicant: unique.filter((row) => row.applicant_id === applicantId).map(block),
      forMember: (member) => unique.filter((row) => row.panel_ids.includes(member)).map(block)
    };
  };

  // Pull out the fields from plain resume text. The text is not logged or returned.
  app.post('/recruit/parse-resume', (req, res) => {
    try {
      const { text, extra_skills: extraSkills } = req.body || {};
      res.json(calc.parseResume(text, { extraSkills }));
    } catch (error) {
      sendError(res, error);
    }
  });

  // Score 0-100 for one candidate against a requirement. Stateless: the caller sends both sides.
  app.post('/recruit/match', (req, res) => {
    try {
      const { candidate, requirement } = req.body || {};
      res.json(calc.scoreCandidate(candidate, requirement));
    } catch (error) {
      sendError(res, error);
    }
  });

  // Conflict-free slots every panel member is free for. The caller sends availability per interviewer.
  app.post('/recruit/interview-slots', async (req, res) => {
    try {
      const body = req.body || {};
      const applicantId = uuid(body.applicant_id, 'Choose an applicant');
      const ids = panelIds(body.panel_ids);
      const windowStart = instant(body.window_start, 'Choose a valid window start');
      const windowEnd = instant(body.window_end, 'Choose a valid window end');
      await assertTeam(req, ids);

      const booked = await bookedBetween(req, { applicantId, ids, windowStart, windowEnd });
      const availability = Array.isArray(body.availability) ? body.availability : [];
      const panel = ids.map((member) => ({
        id: member,
        availability: availability
          .filter((block) => block?.employee_id === member)
          .map((block) => ({ start: block.start, end: block.end })),
        busy: booked.forMember(member)
      }));

      const result = calc.proposeSlots({
        durationMinutes: body.duration_minutes,
        count: body.count ?? 5,
        windowStart,
        windowEnd,
        stepMinutes: body.step_minutes,
        minNoticeMinutes: body.min_notice_minutes,
        busy: booked.applicant,
        panel
      });
      res.json({ ...result, panel_ids: ids });
    } catch (error) {
      sendError(res, error);
    }
  });

  // Book a video interview. The meeting link is stored as given, never generated.
  app.post('/recruit/interviews', async (req, res) => {
    try {
      const body = req.body || {};
      const applicantId = uuid(body.applicant_id, 'Choose an applicant');
      const jobId = optionalUuid(body.job_id, 'Choose a job from your company');
      const ids = panelIds(body.panel_ids);
      const startsAt = instant(body.starts_at, 'Choose a start time');
      const endsAt = instant(body.ends_at, 'Choose an end time');
      const meetingLink = calc.validateMeetingLink(body.meeting_link);

      const { data, error } = await hr(req).rpc('recruit_book_interview', {
        p_tenant: req.tenantId,
        p_applicant: applicantId,
        p_job: jobId,
        p_panel: ids,
        p_starts: startsAt,
        p_ends: endsAt,
        p_link: meetingLink
      });
      if (error) throw error;
      res.status(201).json(data);
    } catch (error) {
      sendError(res, error);
    }
  });

  // Upcoming and past interviews for the company, or for one applicant
  app.get('/recruit/interviews', async (req, res) => {
    try {
      let query = hr(req).from('recruit_interviews')
        .select('*')
        .eq('tenant_id', req.tenantId)
        .order('starts_at', { ascending: true })
        .limit(MAX_INTERVIEW_LIST);
      if (req.query.applicant_id) {
        query = query.eq('applicant_id', uuid(req.query.applicant_id, 'Choose an applicant'));
      }
      const { data, error } = await query;
      if (error) throw error;
      res.json(data || []);
    } catch (error) {
      sendError(res, error);
    }
  });

  // Cancel a booking. Rows are kept so the history stays.
  app.post('/recruit/interviews/:id/cancel', async (req, res) => {
    try {
      const interviewId = uuid(req.params.id, 'Interview not found');
      const { data, error } = await hr(req).from('recruit_interviews')
        .update({ status: 'cancelled' })
        .eq('id', interviewId)
        .eq('tenant_id', req.tenantId)
        .select('*')
        .maybeSingle();
      if (error) throw error;
      if (!data) return res.status(404).json({ error: 'Interview not found' });
      res.json(data);
    } catch (error) {
      sendError(res, error);
    }
  });
};
