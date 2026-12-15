// Training and development routes: competency framework and skills-gap reports, certification management with
// expiry and team compliance, and rule-based training suggestions. Rules only, no model calls.
// The maths lives in competency-certs-calc.js; tables come from migration 6280.
//
// Reuses learning.courses (the training catalogue) and learning.certificates (finished in-app courses count as proof
// for a certification type linked to that course). Both are only read here.
// Needs the service middleware to set req.tenantId and req.db (signed-in user's client), as hr-service does.
const calc = require('./competency-certs-calc');

const MAX_LIST = 1000;
const MAX_PEOPLE = 5000;
const MAX_ROWS = 20000;
const MAX_TAGS = 50;
const MAX_JOB_TITLES = 100;
const MAX_WITHIN_DAYS = 3650;
const METHODS = ['self', 'manager', 'test', 'certification', 'other'];

module.exports = function register(app, { sendError, UUID }) {
  const hr = (req) => req.db.schema('hr');
  const learning = (req) => req.db.schema('learning');
  const badRequest = (message) => Object.assign(new Error(message), { status: 400 });
  const notFound = (message) => Object.assign(new Error(message), { status: 404 });

  // ---------------------------------------------------------------- input helpers

  const pathId = (value, message) => {
    if (typeof value !== 'string' || !UUID.test(value)) throw notFound(message);
    return value;
  };

  const bodyId = (value, message) => {
    if (typeof value !== 'string' || !UUID.test(value)) throw badRequest(message);
    return value;
  };

  const optionalBodyId = (value, message) => (value === '' || value === null || value === undefined ? null : bodyId(value, message));

  const text = (value, { max, message, required = false }) => {
    if (value === undefined || value === null || (typeof value === 'string' && value.trim() === '')) {
      if (required) throw badRequest(message);
      return null;
    }
    if (typeof value !== 'string' || value.trim().length > max) throw badRequest(message);
    return value.trim();
  };

  const optionalDate = (value, message) => (value === undefined || value === null || value === '' ? null : calc.validateDate(value, message));

  const integerIn = (value, min, max, message) => {
    const number = typeof value === 'string' && value.trim() !== '' ? Number(value) : value;
    if (!Number.isInteger(number) || number < min || number > max) throw badRequest(message);
    return number;
  };

  const jobTitles = (value) => {
    if (value === undefined || value === null) return [];
    if (!Array.isArray(value) || value.length > MAX_JOB_TITLES) throw badRequest(`List up to ${MAX_JOB_TITLES} job titles`);
    const titles = value.map((item) => text(item, { max: 120, message: 'Keep each job title under 120 characters', required: true }));
    return [...new Map(titles.map((title) => [title.toLowerCase(), title])).values()];
  };

  const levelDescriptions = (value) => {
    if (value === undefined || value === null) return {};
    if (typeof value !== 'object' || Array.isArray(value)) throw badRequest('Describe levels 1 to 5');
    const out = {};
    Object.entries(value).forEach(([key, description]) => {
      if (!/^[1-5]$/.test(key)) throw badRequest('Describe levels 1 to 5');
      out[key] = text(description, { max: 300, message: 'Keep each level description under 300 characters' });
    });
    return out;
  };

  // Copy only the keys the caller sent, each through its own check
  const pick = (body, rules) => {
    const out = {};
    Object.entries(rules).forEach(([key, check]) => {
      if (Object.prototype.hasOwnProperty.call(body, key)) out[key] = check(body[key]);
    });
    if (!Object.keys(out).length) throw badRequest('Nothing to change');
    return out;
  };

  const asOf = (value) => (value ? calc.validateDate(value, 'Choose a real date') : calc.todayDate());

  // ---------------------------------------------------------------- query helpers

  const rows = async (query) => {
    const { data, error } = await query;
    if (error) throw error;
    return data || [];
  };

  const one = async (query, message) => {
    const { data, error } = await query.maybeSingle();
    if (error) throw error;
    if (!data) throw notFound(message);
    return data;
  };

  const assertInTenant = async (req, table, idValue, message, schema = hr) => {
    const { data, error } = await schema(req).from(table).select('id').eq('tenant_id', req.tenantId).eq('id', idValue).maybeSingle();
    if (error) throw error;
    if (!data) throw badRequest(message);
  };

  const create = async (req, res, table, record) => {
    const data = await one(hr(req).from(table).insert({ ...record, tenant_id: req.tenantId }).select('*'), 'Not saved');
    res.status(201).json(data);
  };

  const update = async (req, res, table, idValue, patch, message) => {
    const data = await one(hr(req).from(table)
      .update({ ...patch, updated_at: new Date().toISOString() })
      .eq('tenant_id', req.tenantId).eq('id', idValue).select('*'), message);
    res.json(data);
  };

  const remove = async (req, res, table, idValue, message) => {
    await one(hr(req).from(table).delete().eq('tenant_id', req.tenantId).eq('id', idValue).select('id'), message);
    res.status(204).end();
  };

  // Current staff (no end date, or ending today or later), optionally one team or one person
  const loadEmployees = async (req, { employeeId = null, departmentId = null, today }) => {
    let query = hr(req).from('employees')
      .select('id, first_name, last_name, job_title, department_id, end_date')
      .eq('tenant_id', req.tenantId)
      .or(`end_date.is.null,end_date.gte.${today}`)
      .order('last_name', { ascending: true })
      .limit(MAX_PEOPLE);
    if (employeeId) query = query.eq('id', employeeId);
    if (departmentId) query = query.eq('department_id', departmentId);
    return rows(query);
  };

  const scopeFrom = (query) => ({
    employeeId: query.employee_id ? bodyId(query.employee_id, 'Choose a person from your company') : null,
    departmentId: query.department_id ? bodyId(query.department_id, 'Choose a team from your company') : null
  });

  const ids = (list) => list.map((row) => row.id);

  const loadGapInputs = async (req, people) => {
    const [competencies, roleLevels, assessments] = await Promise.all([
      rows(hr(req).from('competencies').select('id, name').eq('tenant_id', req.tenantId).limit(MAX_LIST)),
      rows(hr(req).from('competency_role_levels').select('job_title, competency_id, required_level, is_critical')
        .eq('tenant_id', req.tenantId).limit(MAX_ROWS)),
      people.length
        ? rows(hr(req).from('competency_assessments').select('employee_id, competency_id, level, assessed_on, created_at')
          .eq('tenant_id', req.tenantId).in('employee_id', ids(people)).limit(MAX_ROWS))
        : []
    ]);
    return { competencies, roleLevels, assessments };
  };

  const loadCourses = async (req) => {
    const tags = await rows(hr(req).from('course_competencies').select('course_id, competency_id, target_level')
      .eq('tenant_id', req.tenantId).limit(MAX_ROWS));
    const courseIds = [...new Set(tags.map((tag) => tag.course_id))];
    if (!courseIds.length) return { courses: [], tags };
    const courses = await rows(learning(req).from('courses').select('id, title, status')
      .eq('tenant_id', req.tenantId).in('id', courseIds).neq('status', 'archived'));
    return { courses, tags };
  };

  // Certificates recorded here plus, for types linked to a course, certificates from finished in-app courses
  const loadCertInputs = async (req, people) => {
    const certTypes = await rows(hr(req).from('cert_types')
      .select('id, name, validity_months, renewal_lead_days, mandatory_job_titles, course_id')
      .eq('tenant_id', req.tenantId).limit(MAX_LIST));
    if (!people.length) return { certTypes, certs: [] };
    const recorded = await rows(hr(req).from('employee_certs')
      .select('id, employee_id, cert_type_id, issued_on, expires_on, evidence_url')
      .eq('tenant_id', req.tenantId).in('employee_id', ids(people)).limit(MAX_ROWS));
    const linked = certTypes.filter((type) => type.course_id);
    if (!linked.length) return { certTypes, certs: recorded };
    const fromCourses = await rows(learning(req).from('certificates')
      .select('id, employee_id, course_id, issued_on, expires_on')
      .eq('tenant_id', req.tenantId)
      .in('course_id', [...new Set(linked.map((type) => type.course_id))])
      .in('employee_id', ids(people)).limit(MAX_ROWS));
    const certs = recorded.concat(fromCourses.flatMap((cert) => linked
      .filter((type) => type.course_id === cert.course_id)
      .map((type) => ({ ...cert, cert_type_id: type.id, source: 'course' }))));
    return { certTypes, certs };
  };

  // ---------------------------------------------------------------- competencies: static paths first

  const competencyRecord = (body) => ({
    name: text(body.name, { max: 120, message: 'Name the competency (up to 120 characters)', required: true }),
    category: text(body.category, { max: 80, message: 'Keep the category under 80 characters' }),
    description: text(body.description, { max: 2000, message: 'Keep the description under 2000 characters' }),
    level_descriptions: levelDescriptions(body.level_descriptions)
  });

  app.get('/competencies', async (req, res) => {
    try {
      res.json(await rows(hr(req).from('competencies').select('*').eq('tenant_id', req.tenantId)
        .order('name', { ascending: true }).limit(MAX_LIST)));
    } catch (error) {
      sendError(res, error);
    }
  });

  app.post('/competencies', async (req, res) => {
    try {
      await create(req, res, 'competencies', competencyRecord(req.body || {}));
    } catch (error) {
      sendError(res, error);
    }
  });

  // Required levels per job title
  app.get('/competencies/role-levels', async (req, res) => {
    try {
      let query = hr(req).from('competency_role_levels').select('*, competency:competencies(id, name)')
        .eq('tenant_id', req.tenantId).order('job_title', { ascending: true }).limit(MAX_ROWS);
      const title = text(req.query.job_title, { max: 120, message: 'Keep the job title under 120 characters' });
      if (title) query = query.ilike('job_title', title.replace(/[%_\\]/g, '\\$&'));
      res.json(await rows(query));
    } catch (error) {
      sendError(res, error);
    }
  });

  app.post('/competencies/role-levels', async (req, res) => {
    try {
      const body = req.body || {};
      const competencyId = bodyId(body.competency_id, 'Choose a competency');
      await assertInTenant(req, 'competencies', competencyId, 'Choose a competency from your company');
      await create(req, res, 'competency_role_levels', {
        job_title: text(body.job_title, { max: 120, message: 'Enter the job title (up to 120 characters)', required: true }),
        competency_id: competencyId,
        required_level: calc.validateLevel(body.required_level, 'Required level goes from 1 to 5'),
        is_critical: body.is_critical === true
      });
    } catch (error) {
      sendError(res, error);
    }
  });

  app.patch('/competencies/role-levels/:id', async (req, res) => {
    try {
      const levelId = pathId(req.params.id, 'Requirement not found');
      const patch = pick(req.body || {}, {
        required_level: (value) => calc.validateLevel(value, 'Required level goes from 1 to 5'),
        is_critical: (value) => value === true
      });
      await update(req, res, 'competency_role_levels', levelId, patch, 'Requirement not found');
    } catch (error) {
      sendError(res, error);
    }
  });

  app.delete('/competencies/role-levels/:id', async (req, res) => {
    try {
      await remove(req, res, 'competency_role_levels', pathId(req.params.id, 'Requirement not found'), 'Requirement not found');
    } catch (error) {
      sendError(res, error);
    }
  });

  // Assessed levels (history kept; reports use the newest per competency)
  app.get('/competencies/assessments', async (req, res) => {
    try {
      let query = hr(req).from('competency_assessments').select('*, competency:competencies(id, name)')
        .eq('tenant_id', req.tenantId).order('assessed_on', { ascending: false }).limit(MAX_LIST);
      if (req.query.employee_id) query = query.eq('employee_id', bodyId(req.query.employee_id, 'Choose a person'));
      if (req.query.competency_id) query = query.eq('competency_id', bodyId(req.query.competency_id, 'Choose a competency'));
      res.json(await rows(query));
    } catch (error) {
      sendError(res, error);
    }
  });

  app.post('/competencies/assessments', async (req, res) => {
    try {
      const body = req.body || {};
      const employeeId = bodyId(body.employee_id, 'Choose a person');
      const competencyId = bodyId(body.competency_id, 'Choose a competency');
      const assessorId = optionalBodyId(body.assessor_employee_id, 'Choose an assessor from your team');
      const assessedOn = optionalDate(body.assessed_on, 'Choose a real assessment date') || calc.todayDate();
      if (calc.daysBetween(calc.todayDate(), assessedOn) > 0) throw badRequest('The assessment date cannot be in the future');
      const method = body.method === undefined ? 'manager' : body.method;
      if (!METHODS.includes(method)) throw badRequest(`Method is one of: ${METHODS.join(', ')}`);
      await Promise.all([
        assertInTenant(req, 'employees', employeeId, 'Choose a person from your company'),
        assertInTenant(req, 'competencies', competencyId, 'Choose a competency from your company'),
        assessorId ? assertInTenant(req, 'employees', assessorId, 'Choose an assessor from your company') : null
      ]);
      await create(req, res, 'competency_assessments', {
        employee_id: employeeId,
        competency_id: competencyId,
        level: calc.validateLevel(body.level, 'Assessed level goes from 1 to 5'),
        assessed_on: assessedOn,
        method,
        assessor_employee_id: assessorId,
        note: text(body.note, { max: 1000, message: 'Keep the note under 1000 characters' })
      });
    } catch (error) {
      sendError(res, error);
    }
  });

  app.delete('/competencies/assessments/:id', async (req, res) => {
    try {
      await remove(req, res, 'competency_assessments', pathId(req.params.id, 'Assessment not found'), 'Assessment not found');
    } catch (error) {
      sendError(res, error);
    }
  });

  // Skills gap: one person (employee_id), one team (department_id) or the whole company
  app.get('/competencies/gaps', async (req, res) => {
    try {
      const scope = scopeFrom(req.query);
      const people = await loadEmployees(req, { ...scope, today: calc.todayDate() });
      if (scope.employeeId && !people.length) throw notFound('Person not found');
      const inputs = await loadGapInputs(req, people);
      if (scope.employeeId) return res.json(calc.employeeGaps({ employee: people[0], ...inputs }));
      res.json({ department_id: scope.departmentId, ...calc.teamGaps({ employees: people, ...inputs }) });
    } catch (error) {
      sendError(res, error);
    }
  });

  // Which competencies a learning course builds
  app.get('/competencies/course-tags', async (req, res) => {
    try {
      let query = hr(req).from('course_competencies').select('*, competency:competencies(id, name)')
        .eq('tenant_id', req.tenantId).limit(MAX_ROWS);
      if (req.query.course_id) query = query.eq('course_id', bodyId(req.query.course_id, 'Choose a course'));
      res.json(await rows(query));
    } catch (error) {
      sendError(res, error);
    }
  });

  // Replace the full tag list of one course: { tags: [{ competency_id, target_level }] }
  app.put('/competencies/course-tags/:courseId', async (req, res) => {
    try {
      const courseId = pathId(req.params.courseId, 'Course not found');
      const list = (req.body || {}).tags;
      if (!Array.isArray(list) || list.length > MAX_TAGS) throw badRequest(`Send up to ${MAX_TAGS} competency tags`);
      const tags = [...new Map(list.map((tag) => [bodyId(tag?.competency_id, 'Choose a competency'), {
        tenant_id: req.tenantId,
        course_id: courseId,
        competency_id: tag.competency_id,
        target_level: calc.validateLevel(tag.target_level, 'Target level goes from 1 to 5')
      }])).values()];
      await one(learning(req).from('courses').select('id').eq('tenant_id', req.tenantId).eq('id', courseId), 'Course not found');
      if (tags.length) {
        const known = await rows(hr(req).from('competencies').select('id').eq('tenant_id', req.tenantId)
          .in('id', tags.map((tag) => tag.competency_id)));
        if (known.length !== tags.length) throw badRequest('Choose competencies from your company');
      }
      const { error: deleteError } = await hr(req).from('course_competencies').delete()
        .eq('tenant_id', req.tenantId).eq('course_id', courseId);
      if (deleteError) throw deleteError;
      const saved = tags.length ? await rows(hr(req).from('course_competencies').insert(tags).select('*')) : [];
      res.json(saved);
    } catch (error) {
      sendError(res, error);
    }
  });

  // ---------------------------------------------------------------- competencies: by id (after static paths)

  app.get('/competencies/:id', async (req, res) => {
    try {
      const competencyId = pathId(req.params.id, 'Competency not found');
      res.json(await one(hr(req).from('competencies').select('*').eq('tenant_id', req.tenantId).eq('id', competencyId),
        'Competency not found'));
    } catch (error) {
      sendError(res, error);
    }
  });

  app.patch('/competencies/:id', async (req, res) => {
    try {
      const competencyId = pathId(req.params.id, 'Competency not found');
      const patch = pick(req.body || {}, {
        name: (value) => text(value, { max: 120, message: 'Name the competency (up to 120 characters)', required: true }),
        category: (value) => text(value, { max: 80, message: 'Keep the category under 80 characters' }),
        description: (value) => text(value, { max: 2000, message: 'Keep the description under 2000 characters' }),
        level_descriptions: levelDescriptions
      });
      await update(req, res, 'competencies', competencyId, patch, 'Competency not found');
    } catch (error) {
      sendError(res, error);
    }
  });

  app.delete('/competencies/:id', async (req, res) => {
    try {
      await remove(req, res, 'competencies', pathId(req.params.id, 'Competency not found'), 'Competency not found');
    } catch (error) {
      sendError(res, error);
    }
  });

  // ---------------------------------------------------------------- certification types

  const certTypeRules = {
    name: (value) => text(value, { max: 160, message: 'Name the certification (up to 160 characters)', required: true }),
    issuer: (value) => text(value, { max: 160, message: 'Keep the issuer under 160 characters' }),
    validity_months: (value) => (value === null || value === '' ? null
      : integerIn(value, 1, 240, 'Validity is 1 to 240 months, or empty if it never expires')),
    renewal_lead_days: (value) => integerIn(value, 0, 365, 'Renewal reminder is 0 to 365 days before expiry'),
    mandatory_job_titles: jobTitles,
    course_id: (value) => optionalBodyId(value, 'Choose a course from your company'),
    description: (value) => text(value, { max: 2000, message: 'Keep the description under 2000 characters' })
  };

  const assertCourse = async (req, courseId) => {
    if (courseId) await assertInTenant(req, 'courses', courseId, 'Choose a course from your company', learning);
  };

  app.get('/certs/types', async (req, res) => {
    try {
      res.json(await rows(hr(req).from('cert_types').select('*').eq('tenant_id', req.tenantId)
        .order('name', { ascending: true }).limit(MAX_LIST)));
    } catch (error) {
      sendError(res, error);
    }
  });

  app.post('/certs/types', async (req, res) => {
    try {
      const body = req.body || {};
      const record = {
        name: certTypeRules.name(body.name),
        issuer: certTypeRules.issuer(body.issuer),
        validity_months: body.validity_months === undefined ? null : certTypeRules.validity_months(body.validity_months),
        renewal_lead_days: body.renewal_lead_days === undefined ? 30 : certTypeRules.renewal_lead_days(body.renewal_lead_days),
        mandatory_job_titles: certTypeRules.mandatory_job_titles(body.mandatory_job_titles),
        course_id: certTypeRules.course_id(body.course_id),
        description: certTypeRules.description(body.description)
      };
      await assertCourse(req, record.course_id);
      await create(req, res, 'cert_types', record);
    } catch (error) {
      sendError(res, error);
    }
  });

  // ---------------------------------------------------------------- employee certificates

  const evidence = (value) => calc.validateEvidenceUrl(value);

  app.get('/certs/employee-certs', async (req, res) => {
    try {
      let query = hr(req).from('employee_certs').select('*, cert_type:cert_types(id, name, validity_months, renewal_lead_days)')
        .eq('tenant_id', req.tenantId).order('issued_on', { ascending: false }).limit(MAX_LIST);
      if (req.query.employee_id) query = query.eq('employee_id', bodyId(req.query.employee_id, 'Choose a person'));
      if (req.query.cert_type_id) query = query.eq('cert_type_id', bodyId(req.query.cert_type_id, 'Choose a certification'));
      const today = calc.todayDate();
      const list = await rows(query);
      res.json(list.map((cert) => ({ ...cert, ...calc.certStatus(cert, cert.cert_type, today) })));
    } catch (error) {
      sendError(res, error);
    }
  });

  app.post('/certs/employee-certs', async (req, res) => {
    try {
      const body = req.body || {};
      const employeeId = bodyId(body.employee_id, 'Choose a person');
      const certTypeId = bodyId(body.cert_type_id, 'Choose a certification');
      const issuedOn = calc.validateDate(body.issued_on, 'Enter the date it was issued');
      const expiresOn = optionalDate(body.expires_on, 'Choose a real expiry date');
      if (expiresOn && calc.daysBetween(issuedOn, expiresOn) < 0) throw badRequest('The expiry date must be on or after the issue date');
      await Promise.all([
        assertInTenant(req, 'employees', employeeId, 'Choose a person from your company'),
        assertInTenant(req, 'cert_types', certTypeId, 'Choose a certification from your company')
      ]);
      await create(req, res, 'employee_certs', {
        employee_id: employeeId,
        cert_type_id: certTypeId,
        certificate_number: text(body.certificate_number, { max: 120, message: 'Keep the certificate number under 120 characters' }),
        issued_on: issuedOn,
        expires_on: expiresOn,
        evidence_url: evidence(body.evidence_url),
        notes: text(body.notes, { max: 1000, message: 'Keep notes under 1000 characters' })
      });
    } catch (error) {
      sendError(res, error);
    }
  });

  // Team compliance: mandatory certificates per person, rolled up per team (department)
  app.get('/certs/compliance', async (req, res) => {
    try {
      const scope = scopeFrom(req.query);
      const today = asOf(req.query.as_of);
      const people = await loadEmployees(req, { ...scope, today });
      if (scope.employeeId && !people.length) throw notFound('Person not found');
      const { certTypes, certs } = await loadCertInputs(req, people);
      res.json(calc.complianceReport({ employees: people, certTypes, certs, today }));
    } catch (error) {
      sendError(res, error);
    }
  });

  // Expired and expiring certificates; within_days widens the window past each type's renewal lead days
  app.get('/certs/expiring', async (req, res) => {
    try {
      const scope = scopeFrom(req.query);
      const today = asOf(req.query.as_of);
      const withinDays = req.query.within_days === undefined ? null
        : integerIn(req.query.within_days, 0, MAX_WITHIN_DAYS, `Look ahead 0 to ${MAX_WITHIN_DAYS} days`);
      const people = await loadEmployees(req, { ...scope, today });
      const { certTypes, certs } = await loadCertInputs(req, people);
      res.json(calc.expiringCertificates({ employees: people, certTypes, certs, today, withinDays }));
    } catch (error) {
      sendError(res, error);
    }
  });

  // ---------------------------------------------------------------- by id (after static paths)

  app.get('/certs/types/:id', async (req, res) => {
    try {
      const typeId = pathId(req.params.id, 'Certification not found');
      res.json(await one(hr(req).from('cert_types').select('*').eq('tenant_id', req.tenantId).eq('id', typeId),
        'Certification not found'));
    } catch (error) {
      sendError(res, error);
    }
  });

  app.patch('/certs/types/:id', async (req, res) => {
    try {
      const typeId = pathId(req.params.id, 'Certification not found');
      const patch = pick(req.body || {}, certTypeRules);
      await assertCourse(req, patch.course_id);
      await update(req, res, 'cert_types', typeId, patch, 'Certification not found');
    } catch (error) {
      sendError(res, error);
    }
  });

  app.delete('/certs/types/:id', async (req, res) => {
    try {
      await remove(req, res, 'cert_types', pathId(req.params.id, 'Certification not found'), 'Certification not found');
    } catch (error) {
      sendError(res, error);
    }
  });

  app.patch('/certs/employee-certs/:id', async (req, res) => {
    try {
      const certId = pathId(req.params.id, 'Certificate not found');
      const current = await one(hr(req).from('employee_certs').select('issued_on, expires_on')
        .eq('tenant_id', req.tenantId).eq('id', certId), 'Certificate not found');
      const patch = pick(req.body || {}, {
        certificate_number: (value) => text(value, { max: 120, message: 'Keep the certificate number under 120 characters' }),
        issued_on: (value) => calc.validateDate(value, 'Enter the date it was issued'),
        expires_on: (value) => optionalDate(value, 'Choose a real expiry date'),
        evidence_url: evidence,
        notes: (value) => text(value, { max: 1000, message: 'Keep notes under 1000 characters' })
      });
      const issuedOn = patch.issued_on || current.issued_on;
      const expiresOn = 'expires_on' in patch ? patch.expires_on : current.expires_on;
      if (expiresOn && calc.daysBetween(issuedOn, expiresOn) < 0) throw badRequest('The expiry date must be on or after the issue date');
      await update(req, res, 'employee_certs', certId, patch, 'Certificate not found');
    } catch (error) {
      sendError(res, error);
    }
  });

  app.delete('/certs/employee-certs/:id', async (req, res) => {
    try {
      await remove(req, res, 'employee_certs', pathId(req.params.id, 'Certificate not found'), 'Certificate not found');
    } catch (error) {
      sendError(res, error);
    }
  });

  // ---------------------------------------------------------------- training suggestions

  // One person: greedy course plan closing the biggest gaps first. A team or company: courses ranked by reach.
  app.get('/training/suggestions', async (req, res) => {
    try {
      const scope = scopeFrom(req.query);
      const limit = req.query.limit === undefined ? undefined : integerIn(req.query.limit, 1, 20, 'Limit is 1 to 20');
      const people = await loadEmployees(req, { ...scope, today: calc.todayDate() });
      if (scope.employeeId && !people.length) throw notFound('Person not found');
      const [inputs, catalogue] = await Promise.all([loadGapInputs(req, people), loadCourses(req)]);
      if (scope.employeeId) {
        const gaps = calc.employeeGaps({ employee: people[0], ...inputs });
        const plan = calc.suggestTraining({ gaps: gaps.gaps, courses: catalogue.courses, courseCompetencies: catalogue.tags, limit });
        return res.json({ employee_id: gaps.employee_id, gaps: gaps.gaps, ...plan });
      }
      const team = calc.teamGaps({ employees: people, ...inputs });
      res.json({
        department_id: scope.departmentId,
        competencies: team.competencies,
        suggestions: calc.suggestTeamTraining({ people: team.people, courses: catalogue.courses, courseCompetencies: catalogue.tags, limit })
      });
    } catch (error) {
      sendError(res, error);
    }
  });
};
