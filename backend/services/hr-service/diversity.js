// Diversity analytics: pipeline representation by funnel stage, by a voluntary self-identified
// demographic category. Rows come from hr.diversity_source (6367), owners and admins only -- nobody
// else gets individual self-ID data through these routes, and the report itself never shows a group
// under 5 people (see diversity-calc.js). Recording self-ID answers goes through the existing
// hr.save_applicant_self_id function (migration 8101, already live), owner/admin only.
// Needs the service middleware to set req.tenantId and req.db (signed-in user's client), as hr-service does.
const calc = require('./diversity-calc');

const DATE = /^\d{4}-\d{2}-\d{2}$/;
const GENDER = ['woman', 'man', 'non_binary', 'self_described', 'prefer_not'];
const AGE_BAND = ['under_25', '25_34', '35_44', '45_54', '55_plus', 'prefer_not'];
const DISABILITY = ['yes', 'no', 'prefer_not'];

module.exports = function register(app, { sendError, UUID }) {
  const hr = (req) => req.db.schema('hr');
  const badRequest = (message) => Object.assign(new Error(message), { status: 400 });

  const uuid = (value, message) => {
    if (typeof value !== 'string' || !UUID.test(value)) throw badRequest(message);
    return value;
  };

  const optionalDate = (value, message) => {
    if (value === undefined || value === null || value === '') return null;
    if (typeof value !== 'string' || !DATE.test(value)) throw badRequest(message);
    return value;
  };

  const fromEnum = (value, options, message) => {
    if (value === undefined || value === null || value === '') return null;
    if (!options.includes(value)) throw badRequest(message);
    return value;
  };

  const ethnicGroup = (value) => {
    if (value === undefined || value === null || String(value).trim() === '') return null;
    const text = String(value).trim();
    if (text.length > 60) throw badRequest('Ethnic group must be 60 characters or fewer');
    return text;
  };

  const source = async (req, from, to) => {
    const { data, error } = await hr(req).rpc('diversity_source', { p_tenant: req.tenantId, p_from: from, p_to: to });
    if (error) throw error;
    return data || [];
  };

  // Funnel representation for one dimension, with small-group suppression and four-fifths flags.
  app.get('/diversity/report', async (req, res) => {
    try {
      const dimension = calc.DIMENSIONS.includes(req.query.dimension) ? req.query.dimension : 'gender';
      const from = optionalDate(req.query.from, 'Choose a valid "from" date');
      const to = optionalDate(req.query.to, 'Choose a valid "to" date');
      const rows = await source(req, from, to);
      res.json(calc.buildReport(rows, dimension, { minGroupSize: req.query.min_group_size }));
    } catch (error) {
      sendError(res, error);
    }
  });

  // Record one applicant's voluntary, self-described answers. Thin pass-through to
  // hr.save_applicant_self_id (8101), which is itself owner/admin only.
  app.post('/diversity/self-id', async (req, res) => {
    try {
      const body = req.body || {};
      const applicantId = uuid(body.applicant_id, 'Choose an applicant');
      const payload = {
        gender: fromEnum(body.gender, GENDER, `Gender must be one of: ${GENDER.join(', ')}`),
        age_band: fromEnum(body.age_band, AGE_BAND, `Age band must be one of: ${AGE_BAND.join(', ')}`),
        disability: fromEnum(body.disability, DISABILITY, `Disability must be one of: ${DISABILITY.join(', ')}`),
        ethnic_group: ethnicGroup(body.ethnic_group)
      };
      const { data, error } = await hr(req).rpc('save_applicant_self_id', {
        p_tenant: req.tenantId,
        p_applicant: applicantId,
        p_data: payload
      });
      if (error) throw error;
      res.status(201).json(data);
    } catch (error) {
      sendError(res, error);
    }
  });
};
