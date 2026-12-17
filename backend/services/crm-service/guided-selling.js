// Guided selling: a short, tenant-defined sequence of multiple-choice questions that walks a
// rep (or a self-serve customer) to a recommended set of quote line items.
//
// Scope note (wave 14, build/g14-guided-selling). The gap register listed this as open because
// crm.quote_rules_eval only does cross-sell/requires/excludes suggestions on an existing quote --
// there was no question-flow/wizard that *arrives at* a quote configuration. A closer look at the
// live database found the question-flow schema and most of its CRUD already live and
// completely unwired:
//   - crm.guide_questions / crm.guide_rules (tables), both RLS-enabled with only SELECT policies
//   - crm.guide_get / crm.guide_question_save / crm.guide_question_delete / crm.guide_rule_save /
//     crm.guide_rule_delete / crm.guide_recommend (SECURITY DEFINER functions; owner/admin-only
//     writes enforced inside crm._guide_member) -- zero rows, zero callers anywhere in this repo.
// This file is the first caller. It reuses every one of those functions as-is (no new table, no
// new DB function -- see migration 6432 for the one thing that really was missing: a read policy
// on crm.product_rules, without which no app-layer code could ever read it).
//
// What crm.guide_recommend does NOT do, and what this file adds on top in plain, deterministic
// JS (guided-selling-calc.js): it scores items by the answers given so far, but never checks
// crm.product_rules, so two mutually-exclusive items could both come back "recommended". The
// /guided-selling/walk route below runs guide_recommend's output back through product_rules
// (requires/excludes/min_qty/max_qty/bundle_with) before calling a recommendation final, so the
// quote-rules-eval/product_rules machinery used on an existing quote and the guidance that
// proposes one in the first place now agree on what counts as a valid combination.
//
// Deterministic only -- no AI/ML. Every route runs as the signed-in user (req.db), so
// crm.guide_questions/guide_rules RLS plus crm._guide_member's own role check decide who can
// read or write what; CRUD stays owner/admin-only purely because the database functions already
// enforce that, not because of anything checked here.
const { questionFields, ruleFields, walkAnswers } = require('./guided-selling-fields');
const { nextQuestion, buildRecommendation } = require('./guided-selling-calc');

const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const httpError = (status, message) => Object.assign(new Error(message), { status });

module.exports = function register(app, { sendError }) {
  const crm = (req) => req.db.schema('crm');

  const route = (handler) => async (req, res) => {
    try {
      await handler(req, res);
    } catch (error) {
      sendError(res, error);
    }
  };

  const callGuide = (name, params) => route(async (req, res) => {
    const { data, error } = await crm(req).rpc(name, { p_tenant: req.tenantId, ...params(req) });
    if (error) throw error;
    res.json(data ?? { success: true });
  });

  const requireId = (req, param, label) => {
    const id = req.params[param];
    if (!UUID.test(id)) throw httpError(404, `${label} not found`);
    return id;
  };

  // The tenant's current guide: every question with its answers and (for an owner/admin) the
  // rules behind each answer, plus can_edit and a capped catalog list for building rules in the UI.
  app.get('/guided-selling', callGuide('guide_get', () => ({})));

  // Define or edit one question. body: { id?, question, answers: string[2..12], position? }
  app.post('/guided-selling/questions', route(async (req, res) => {
    const fields = questionFields(req.body || {});
    const { data, error } = await crm(req).rpc('guide_question_save', { p_tenant: req.tenantId, ...fields });
    if (error) throw error;
    res.status(201).json({ id: data });
  }));

  app.delete('/guided-selling/questions/:id', route(async (req, res) => {
    const id = requireId(req, 'id', 'Question');
    const { error } = await crm(req).rpc('guide_question_delete', { p_tenant: req.tenantId, p_id: id });
    if (error) throw error;
    res.json({ success: true });
  }));

  // Attach a scoring rule to one of a question's answers. body: { question_id, answer, item_id,
  // points: -100..100 (never 0), reason }. Upserts on (question_id, answer, item_id), same as
  // the database function itself.
  app.post('/guided-selling/rules', route(async (req, res) => {
    const fields = ruleFields(req.body || {});
    const { data, error } = await crm(req).rpc('guide_rule_save', { p_tenant: req.tenantId, ...fields });
    if (error) throw error;
    res.status(201).json({ id: data });
  }));

  app.delete('/guided-selling/rules/:id', route(async (req, res) => {
    const id = requireId(req, 'id', 'Rule');
    const { error } = await crm(req).rpc('guide_rule_delete', { p_tenant: req.tenantId, p_id: id });
    if (error) throw error;
    res.json({ success: true });
  }));

  // Walks the flow one step at a time. body: { answers?: { [questionId]: chosenAnswer } }.
  // Returns either the next unanswered question, or -- once every question has an answer -- a
  // recommendation already checked against crm.product_rules, so the line items it proposes are
  // never an invalid combination (a required item missing, two excluded items together, etc).
  app.post('/guided-selling/walk', route(async (req, res) => {
    const answers = walkAnswers((req.body || {}).answers);

    const { data: guide, error: guideError } = await crm(req).rpc('guide_get', { p_tenant: req.tenantId });
    if (guideError) throw guideError;

    const next = nextQuestion(guide?.questions || [], answers);
    if (next) {
      res.json({ done: false, answered: Object.keys(answers).length, next_question: { id: next.id, question: next.question, answers: next.answers } });
      return;
    }

    if (!Object.keys(answers).length) {
      res.json({ done: false, answered: 0, next_question: null }); // no questions defined yet
      return;
    }

    const { data: recommendation, error: recError } = await crm(req).rpc('guide_recommend', { p_tenant: req.tenantId, p_answers: answers });
    if (recError) throw recError;

    const { data: productRules, error: rulesError } = await crm(req)
      .from('product_rules')
      .select('item_id, kind, other_item_id, qty, message')
      .eq('tenant_id', req.tenantId);
    if (rulesError) throw rulesError;

    const validated = buildRecommendation(recommendation?.items || [], productRules || [], guide?.items || []);
    res.json({ done: true, answered: recommendation?.answered ?? Object.keys(answers).length, ...validated });
  }));
};
