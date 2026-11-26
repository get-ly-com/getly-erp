-- Cold Email Templates for all trades (auto-generated)
-- Do not edit by hand; regenerate from scripts/cold-email-templates.py

INSERT INTO marketing.cold_email_templates
  (trade_code, trade_name, industry_code, sequence_type, step_number, delay_days, subject_line, preview_text, body, cta_text, cta_url, personalization_tokens, pain_points)
VALUES
  ('accountant', 'Accountant', NULL, 'standard', 1, 0,
   '5 hours a month back: {trade} automation', 'Most {trade}s spend...', 'Hi {first_name},

Most {trade}s spend 15+ hours monthly on routine bookkeeping. We help save 5 hours while improving accuracy.

Would a 15-min conversation about your biggest time drain be useful?

{company}', 'Book a brief call', '', ARRAY['first_name','company_name','trade']::TEXT[], ARRAY['time_savings', 'accuracy', 'compliance']::TEXT[])
ON CONFLICT (trade_code, sequence_type, step_number) DO UPDATE SET
  subject_line = EXCLUDED.subject_line,
  preview_text = EXCLUDED.preview_text,
  body = EXCLUDED.body,
  cta_text = EXCLUDED.cta_text;
INSERT INTO marketing.cold_email_templates
  (trade_code, trade_name, industry_code, sequence_type, step_number, delay_days, subject_line, preview_text, body, cta_text, cta_url, personalization_tokens, pain_points)
VALUES
  ('accountant', 'Accountant', NULL, 'standard', 2, 2,
   'Why accuracy matters more than speed', 'Here''s what we see...', 'Hi {first_name},

Most costly mistakes in accounting come from rushed entry, not lack of knowledge.

Our clients cut their error rate by 60% in the first month, mostly because automation removes the rush.

Worth exploring?

{company}', 'See the approach', '', ARRAY['first_name','company_name','trade']::TEXT[], ARRAY['time_savings', 'accuracy', 'compliance']::TEXT[])
ON CONFLICT (trade_code, sequence_type, step_number) DO UPDATE SET
  subject_line = EXCLUDED.subject_line,
  preview_text = EXCLUDED.preview_text,
  body = EXCLUDED.body,
  cta_text = EXCLUDED.cta_text;
INSERT INTO marketing.cold_email_templates
  (trade_code, trade_name, industry_code, sequence_type, step_number, delay_days, subject_line, preview_text, body, cta_text, cta_url, personalization_tokens, pain_points)
VALUES
  ('accountant', 'Accountant', NULL, 'standard', 3, 5,
   'What {company_name} achieved this quarter', 'They reduced month-end close time...', 'Hi {first_name},

{company_name} (similar size to what you describe) reduced their month-end close from 3 days to 1 day, plus caught a $45k intercompany timing issue in the process.

They had the same pain points you mentioned. Happy to share what changed.

{company}', 'Tell me more', '', ARRAY['first_name','company_name','trade']::TEXT[], ARRAY['time_savings', 'accuracy', 'compliance']::TEXT[])
ON CONFLICT (trade_code, sequence_type, step_number) DO UPDATE SET
  subject_line = EXCLUDED.subject_line,
  preview_text = EXCLUDED.preview_text,
  body = EXCLUDED.body,
  cta_text = EXCLUDED.cta_text;
INSERT INTO marketing.cold_email_templates
  (trade_code, trade_name, industry_code, sequence_type, step_number, delay_days, subject_line, preview_text, body, cta_text, cta_url, personalization_tokens, pain_points)
VALUES
  ('accountant', 'Accountant', NULL, 'standard', 4, 10,
   'One thing: 30-day audit deadline approaching', 'If you''re prepping...', 'Hi {first_name},

If you''re prepping for end-of-month or an audit in the next 30 days, now is when these gaps tend to surface.

One call could save you 10 hours of scrambling. No obligation.

{company}', 'Calendar link →', '', ARRAY['first_name','company_name','trade']::TEXT[], ARRAY['time_savings', 'accuracy', 'compliance']::TEXT[])
ON CONFLICT (trade_code, sequence_type, step_number) DO UPDATE SET
  subject_line = EXCLUDED.subject_line,
  preview_text = EXCLUDED.preview_text,
  body = EXCLUDED.body,
  cta_text = EXCLUDED.cta_text;
INSERT INTO marketing.cold_email_templates
  (trade_code, trade_name, industry_code, sequence_type, step_number, delay_days, subject_line, preview_text, body, cta_text, cta_url, personalization_tokens, pain_points)
VALUES
  ('accountant', 'Accountant', NULL, 'standard', 5, 15,
   'Just checking in', 'No pressure, but...', 'Hi {first_name},

No pressure, but if the time-drain issue is still there, we''re here when you''re ready. Even a 15-min chat might spark an idea.

Reply here anytime.

{company}', 'Reply to this email', '', ARRAY['first_name','company_name','trade']::TEXT[], ARRAY['time_savings', 'accuracy', 'compliance']::TEXT[])
ON CONFLICT (trade_code, sequence_type, step_number) DO UPDATE SET
  subject_line = EXCLUDED.subject_line,
  preview_text = EXCLUDED.preview_text,
  body = EXCLUDED.body,
  cta_text = EXCLUDED.cta_text;
INSERT INTO marketing.cold_email_templates
  (trade_code, trade_name, industry_code, sequence_type, step_number, delay_days, subject_line, preview_text, body, cta_text, cta_url, personalization_tokens, pain_points)
VALUES
  ('bookkeeper', 'Bookkeeper', NULL, 'standard', 1, 0,
   'Automate 70% of your data entry?', 'Most bookkeepers tell us...', 'Hi {first_name},

Most bookkeepers tell us that 70% of their day is data entry that could be automated.

What if you could use that time for strategy instead?

Curious?

{company}', 'Show me how', '', ARRAY['first_name','company_name','trade']::TEXT[], ARRAY['time_savings', 'accuracy', 'client_reporting']::TEXT[])
ON CONFLICT (trade_code, sequence_type, step_number) DO UPDATE SET
  subject_line = EXCLUDED.subject_line,
  preview_text = EXCLUDED.preview_text,
  body = EXCLUDED.body,
  cta_text = EXCLUDED.cta_text;
INSERT INTO marketing.cold_email_templates
  (trade_code, trade_name, industry_code, sequence_type, step_number, delay_days, subject_line, preview_text, body, cta_text, cta_url, personalization_tokens, pain_points)
VALUES
  ('bookkeeper', 'Bookkeeper', NULL, 'standard', 2, 2,
   'The #1 reason clients switch bookkeepers', 'It''s not price...', 'Hi {first_name},

It''s not price. It''s responsiveness.

Clients leave when their bookkeeper is too swamped to answer questions quickly. With automation, you answer faster. Clients stay longer.

Makes sense?

{company}', 'Learn more', '', ARRAY['first_name','company_name','trade']::TEXT[], ARRAY['time_savings', 'accuracy', 'client_reporting']::TEXT[])
ON CONFLICT (trade_code, sequence_type, step_number) DO UPDATE SET
  subject_line = EXCLUDED.subject_line,
  preview_text = EXCLUDED.preview_text,
  body = EXCLUDED.body,
  cta_text = EXCLUDED.cta_text;
INSERT INTO marketing.cold_email_templates
  (trade_code, trade_name, industry_code, sequence_type, step_number, delay_days, subject_line, preview_text, body, cta_text, cta_url, personalization_tokens, pain_points)
VALUES
  ('bookkeeper', 'Bookkeeper', NULL, 'standard', 3, 5,
   'How {company_name} now replies to clients in 2 hours (not 2 days)', 'They automated...', 'Hi {first_name},

{company_name} automated their reconciliation. Result: they reply to client questions same-day instead of holding them 2 days.

Client satisfaction up 30%. Retention improved. Same team size.

Their secret?

{company}', 'Show me their story', '', ARRAY['first_name','company_name','trade']::TEXT[], ARRAY['time_savings', 'accuracy', 'client_reporting']::TEXT[])
ON CONFLICT (trade_code, sequence_type, step_number) DO UPDATE SET
  subject_line = EXCLUDED.subject_line,
  preview_text = EXCLUDED.preview_text,
  body = EXCLUDED.body,
  cta_text = EXCLUDED.cta_text;
INSERT INTO marketing.cold_email_templates
  (trade_code, trade_name, industry_code, sequence_type, step_number, delay_days, subject_line, preview_text, body, cta_text, cta_url, personalization_tokens, pain_points)
VALUES
  ('bookkeeper', 'Bookkeeper', NULL, 'standard', 4, 10,
   'Tax season is 60 days away', 'If you''re dreading the rush...', 'Hi {first_name},

Tax season is 60 days away. Most bookkeepers are already stressed about the crunch.

One change now could make it 50% less painful.

Worth a conversation?

{company}', 'Yes, let''s talk', '', ARRAY['first_name','company_name','trade']::TEXT[], ARRAY['time_savings', 'accuracy', 'client_reporting']::TEXT[])
ON CONFLICT (trade_code, sequence_type, step_number) DO UPDATE SET
  subject_line = EXCLUDED.subject_line,
  preview_text = EXCLUDED.preview_text,
  body = EXCLUDED.body,
  cta_text = EXCLUDED.cta_text;
INSERT INTO marketing.cold_email_templates
  (trade_code, trade_name, industry_code, sequence_type, step_number, delay_days, subject_line, preview_text, body, cta_text, cta_url, personalization_tokens, pain_points)
VALUES
  ('bookkeeper', 'Bookkeeper', NULL, 'standard', 5, 15,
   'Still here if you need us', 'No spam, just...', 'Hi {first_name},

No spam, just checking if the data entry problem is still a friction point for you.

If it is, we''re here. If not, no worries!

{company}', 'Reply here', '', ARRAY['first_name','company_name','trade']::TEXT[], ARRAY['time_savings', 'accuracy', 'client_reporting']::TEXT[])
ON CONFLICT (trade_code, sequence_type, step_number) DO UPDATE SET
  subject_line = EXCLUDED.subject_line,
  preview_text = EXCLUDED.preview_text,
  body = EXCLUDED.body,
  cta_text = EXCLUDED.cta_text;
INSERT INTO marketing.cold_email_templates
  (trade_code, trade_name, industry_code, sequence_type, step_number, delay_days, subject_line, preview_text, body, cta_text, cta_url, personalization_tokens, pain_points)
VALUES
  ('financial_advisor', 'Financial Advisor', NULL, 'standard', 1, 0,
   'Scale without hiring: {first_name}', 'Here''s what we see...', 'Hi {first_name},

Most financial advisors hit a growth ceiling at $20M AUM because they run out of time, not ideas.

We help scale to 2x AUM with the same team. Interested?

{company}', 'Tell me how', '', ARRAY['first_name','company_name','trade']::TEXT[], ARRAY['client_acquisition', 'retention', 'compliance']::TEXT[])
ON CONFLICT (trade_code, sequence_type, step_number) DO UPDATE SET
  subject_line = EXCLUDED.subject_line,
  preview_text = EXCLUDED.preview_text,
  body = EXCLUDED.body,
  cta_text = EXCLUDED.cta_text;
INSERT INTO marketing.cold_email_templates
  (trade_code, trade_name, industry_code, sequence_type, step_number, delay_days, subject_line, preview_text, body, cta_text, cta_url, personalization_tokens, pain_points)
VALUES
  ('financial_advisor', 'Financial Advisor', NULL, 'standard', 2, 2,
   'Why compliance doesn''t have to slow you down', 'You''re probably...', 'Hi {first_name},

You''re probably spending 3 hours weekly on compliance tasks that could be automated.

That''s 3 hours back for client meetings, which is where growth happens.

Value?

{company}', 'Absolutely', '', ARRAY['first_name','company_name','trade']::TEXT[], ARRAY['client_acquisition', 'retention', 'compliance']::TEXT[])
ON CONFLICT (trade_code, sequence_type, step_number) DO UPDATE SET
  subject_line = EXCLUDED.subject_line,
  preview_text = EXCLUDED.preview_text,
  body = EXCLUDED.body,
  cta_text = EXCLUDED.cta_text;
INSERT INTO marketing.cold_email_templates
  (trade_code, trade_name, industry_code, sequence_type, step_number, delay_days, subject_line, preview_text, body, cta_text, cta_url, personalization_tokens, pain_points)
VALUES
  ('financial_advisor', 'Financial Advisor', NULL, 'standard', 3, 5,
   'How advisors at {company_name} closed 2x more clients', 'They automated reviews...', 'Hi {first_name},

They automated annual reviews and freed up 4 hours per advisor per week. They used that time for 10 extra prospecting calls.

2x more clients in year one.

Their formula?

{company}', 'Show me', '', ARRAY['first_name','company_name','trade']::TEXT[], ARRAY['client_acquisition', 'retention', 'compliance']::TEXT[])
ON CONFLICT (trade_code, sequence_type, step_number) DO UPDATE SET
  subject_line = EXCLUDED.subject_line,
  preview_text = EXCLUDED.preview_text,
  body = EXCLUDED.body,
  cta_text = EXCLUDED.cta_text;
INSERT INTO marketing.cold_email_templates
  (trade_code, trade_name, industry_code, sequence_type, step_number, delay_days, subject_line, preview_text, body, cta_text, cta_url, personalization_tokens, pain_points)
VALUES
  ('financial_advisor', 'Financial Advisor', NULL, 'standard', 4, 10,
   'Year-end review season is here', 'If you''re doing...', 'Hi {first_name},

If you''re doing 50+ year-end reviews in the next 60 days, one tool could cut that time by 40%.

One conversation could save you 60 hours.

Worth it?

{company}', 'Calendar →', '', ARRAY['first_name','company_name','trade']::TEXT[], ARRAY['client_acquisition', 'retention', 'compliance']::TEXT[])
ON CONFLICT (trade_code, sequence_type, step_number) DO UPDATE SET
  subject_line = EXCLUDED.subject_line,
  preview_text = EXCLUDED.preview_text,
  body = EXCLUDED.body,
  cta_text = EXCLUDED.cta_text;
INSERT INTO marketing.cold_email_templates
  (trade_code, trade_name, industry_code, sequence_type, step_number, delay_days, subject_line, preview_text, body, cta_text, cta_url, personalization_tokens, pain_points)
VALUES
  ('financial_advisor', 'Financial Advisor', NULL, 'standard', 5, 15,
   'One last thought on client growth', 'If the AUM...', 'Hi {first_name},

If the AUM growth is still slower than you''d like, there''s usually one operational bottleneck. We''ve seen it 100+ times.

Might be worth exploring.

{company}', 'Reply to chat', '', ARRAY['first_name','company_name','trade']::TEXT[], ARRAY['client_acquisition', 'retention', 'compliance']::TEXT[])
ON CONFLICT (trade_code, sequence_type, step_number) DO UPDATE SET
  subject_line = EXCLUDED.subject_line,
  preview_text = EXCLUDED.preview_text,
  body = EXCLUDED.body,
  cta_text = EXCLUDED.cta_text;
INSERT INTO marketing.cold_email_templates
  (trade_code, trade_name, industry_code, sequence_type, step_number, delay_days, subject_line, preview_text, body, cta_text, cta_url, personalization_tokens, pain_points)
VALUES
  ('cpa', 'CPA', NULL, 'standard', 1, 0,
   'Save 8 hours per tax return', 'Here''s what we see...', 'Hi {first_name},

Most CPAs spend 8+ hours per complex return on data gathering and entry.

We help clients automate that down to 2 hours. Time gets redirected to strategy and upsells.

Sounds good?

{company}', 'Show me the breakdown', '', ARRAY['first_name','company_name','trade']::TEXT[], ARRAY['time_savings', 'compliance', 'client_retention']::TEXT[])
ON CONFLICT (trade_code, sequence_type, step_number) DO UPDATE SET
  subject_line = EXCLUDED.subject_line,
  preview_text = EXCLUDED.preview_text,
  body = EXCLUDED.body,
  cta_text = EXCLUDED.cta_text;
INSERT INTO marketing.cold_email_templates
  (trade_code, trade_name, industry_code, sequence_type, step_number, delay_days, subject_line, preview_text, body, cta_text, cta_url, personalization_tokens, pain_points)
VALUES
  ('cpa', 'CPA', NULL, 'standard', 2, 2,
   'Tax season without the panic', 'Tax season stress...', 'Hi {first_name},

Tax season stress comes from last-minute scrambling, not complexity.

Companies that prepare systems now report 30% less stress during tax season and catch more upsell opportunities.

Makes sense?

{company}', 'Tell me more', '', ARRAY['first_name','company_name','trade']::TEXT[], ARRAY['time_savings', 'compliance', 'client_retention']::TEXT[])
ON CONFLICT (trade_code, sequence_type, step_number) DO UPDATE SET
  subject_line = EXCLUDED.subject_line,
  preview_text = EXCLUDED.preview_text,
  body = EXCLUDED.body,
  cta_text = EXCLUDED.cta_text;
INSERT INTO marketing.cold_email_templates
  (trade_code, trade_name, industry_code, sequence_type, step_number, delay_days, subject_line, preview_text, body, cta_text, cta_url, personalization_tokens, pain_points)
VALUES
  ('cpa', 'CPA', NULL, 'standard', 3, 5,
   'What {company_name}''s team just achieved', 'They reduced client requests...', 'Hi {first_name},

{company_name}''s team reduced "where''s my return" client requests by 60% by automating status updates.

Same workload, happier clients, more time for revenue work.

They did this in one month.

{company}', 'How did they do it?', '', ARRAY['first_name','company_name','trade']::TEXT[], ARRAY['time_savings', 'compliance', 'client_retention']::TEXT[])
ON CONFLICT (trade_code, sequence_type, step_number) DO UPDATE SET
  subject_line = EXCLUDED.subject_line,
  preview_text = EXCLUDED.preview_text,
  body = EXCLUDED.body,
  cta_text = EXCLUDED.cta_text;
INSERT INTO marketing.cold_email_templates
  (trade_code, trade_name, industry_code, sequence_type, step_number, delay_days, subject_line, preview_text, body, cta_text, cta_url, personalization_tokens, pain_points)
VALUES
  ('cpa', 'CPA', NULL, 'standard', 4, 10,
   'Tax deadline: 45 days to prepare', 'If you haven''t...', 'Hi {first_name},

If you haven''t locked in your process for the season, now''s the time. Changes made now avoid crisis later.

One 20-minute conversation could prevent weeks of chaos.

Free?

{company}', 'Yes, let''s talk', '', ARRAY['first_name','company_name','trade']::TEXT[], ARRAY['time_savings', 'compliance', 'client_retention']::TEXT[])
ON CONFLICT (trade_code, sequence_type, step_number) DO UPDATE SET
  subject_line = EXCLUDED.subject_line,
  preview_text = EXCLUDED.preview_text,
  body = EXCLUDED.body,
  cta_text = EXCLUDED.cta_text;
INSERT INTO marketing.cold_email_templates
  (trade_code, trade_name, industry_code, sequence_type, step_number, delay_days, subject_line, preview_text, body, cta_text, cta_url, personalization_tokens, pain_points)
VALUES
  ('cpa', 'CPA', NULL, 'standard', 5, 15,
   'Still thinking about it?', 'No pressure...', 'Hi {first_name},

No pressure. Just wanted to circle back in case the return-prep bottleneck got worse (it usually does in Q4).

We''re here if that changes.

{company}', 'Get in touch', '', ARRAY['first_name','company_name','trade']::TEXT[], ARRAY['time_savings', 'compliance', 'client_retention']::TEXT[])
ON CONFLICT (trade_code, sequence_type, step_number) DO UPDATE SET
  subject_line = EXCLUDED.subject_line,
  preview_text = EXCLUDED.preview_text,
  body = EXCLUDED.body,
  cta_text = EXCLUDED.cta_text;
INSERT INTO marketing.cold_email_templates
  (trade_code, trade_name, industry_code, sequence_type, step_number, delay_days, subject_line, preview_text, body, cta_text, cta_url, personalization_tokens, pain_points)
VALUES
  ('tax_advisor', 'Tax Advisor', NULL, 'standard', 1, 0,
   'Quick idea for your {trade} business', 'Most {trade}s tell us...', 'Hi {first_name},

Most {trade}s tell us that their biggest bottleneck is {pain_point}.

We help businesses like yours solve this. Would a 15-min call be useful?

{company}', 'Tell me more', '', ARRAY['first_name','company_name','trade']::TEXT[], ARRAY['time_savings', 'cost_reduction', 'quality_improvement', 'client_satisfaction']::TEXT[])
ON CONFLICT (trade_code, sequence_type, step_number) DO UPDATE SET
  subject_line = EXCLUDED.subject_line,
  preview_text = EXCLUDED.preview_text,
  body = EXCLUDED.body,
  cta_text = EXCLUDED.cta_text;
INSERT INTO marketing.cold_email_templates
  (trade_code, trade_name, industry_code, sequence_type, step_number, delay_days, subject_line, preview_text, body, cta_text, cta_url, personalization_tokens, pain_points)
VALUES
  ('tax_advisor', 'Tax Advisor', NULL, 'standard', 2, 2,
   'Here''s the most common mistake', 'We see this...', 'Hi {first_name},

We see {trade}s underestimate how much time they spend on {pain_point}.

Usually it''s 3-5 hours a week they could get back. That''s 150+ hours a year.

Worth exploring?

{company}', 'Show me how', '', ARRAY['first_name','company_name','trade']::TEXT[], ARRAY['time_savings', 'cost_reduction', 'quality_improvement', 'client_satisfaction']::TEXT[])
ON CONFLICT (trade_code, sequence_type, step_number) DO UPDATE SET
  subject_line = EXCLUDED.subject_line,
  preview_text = EXCLUDED.preview_text,
  body = EXCLUDED.body,
  cta_text = EXCLUDED.cta_text;
INSERT INTO marketing.cold_email_templates
  (trade_code, trade_name, industry_code, sequence_type, step_number, delay_days, subject_line, preview_text, body, cta_text, cta_url, personalization_tokens, pain_points)
VALUES
  ('tax_advisor', 'Tax Advisor', NULL, 'standard', 3, 5,
   'How similar businesses approached this', 'Here''s what worked...', 'Hi {first_name},

Here''s what other {trade}s did to solve {pain_point}:

1. Automated the routine tasks
2. Freed up team time
3. Grew without hiring

Their results? 30-50% improvement in {pain_point}.

Interested?

{company}', 'Show me their story', '', ARRAY['first_name','company_name','trade']::TEXT[], ARRAY['time_savings', 'cost_reduction', 'quality_improvement', 'client_satisfaction']::TEXT[])
ON CONFLICT (trade_code, sequence_type, step_number) DO UPDATE SET
  subject_line = EXCLUDED.subject_line,
  preview_text = EXCLUDED.preview_text,
  body = EXCLUDED.body,
  cta_text = EXCLUDED.cta_text;
INSERT INTO marketing.cold_email_templates
  (trade_code, trade_name, industry_code, sequence_type, step_number, delay_days, subject_line, preview_text, body, cta_text, cta_url, personalization_tokens, pain_points)
VALUES
  ('tax_advisor', 'Tax Advisor', NULL, 'standard', 4, 10,
   'Last thought on this', 'If {pain_point} is still...', 'Hi {first_name},

If {pain_point} is still a problem, most {trade}s find that one conversation about their specific situation changes everything.

We''ve done this 1000+ times. Worth a conversation?

{company}', 'Calendar link →', '', ARRAY['first_name','company_name','trade']::TEXT[], ARRAY['time_savings', 'cost_reduction', 'quality_improvement', 'client_satisfaction']::TEXT[])
ON CONFLICT (trade_code, sequence_type, step_number) DO UPDATE SET
  subject_line = EXCLUDED.subject_line,
  preview_text = EXCLUDED.preview_text,
  body = EXCLUDED.body,
  cta_text = EXCLUDED.cta_text;
INSERT INTO marketing.cold_email_templates
  (trade_code, trade_name, industry_code, sequence_type, step_number, delay_days, subject_line, preview_text, body, cta_text, cta_url, personalization_tokens, pain_points)
VALUES
  ('tax_advisor', 'Tax Advisor', NULL, 'standard', 5, 15,
   'Still here', 'No spam...', 'Hi {first_name},

No spam, just checking if the {pain_point} issue is still top-of-mind.

If it is, we''re here. No pressure either way.

{company}', 'Reply here', '', ARRAY['first_name','company_name','trade']::TEXT[], ARRAY['time_savings', 'cost_reduction', 'quality_improvement', 'client_satisfaction']::TEXT[])
ON CONFLICT (trade_code, sequence_type, step_number) DO UPDATE SET
  subject_line = EXCLUDED.subject_line,
  preview_text = EXCLUDED.preview_text,
  body = EXCLUDED.body,
  cta_text = EXCLUDED.cta_text;
INSERT INTO marketing.cold_email_templates
  (trade_code, trade_name, industry_code, sequence_type, step_number, delay_days, subject_line, preview_text, body, cta_text, cta_url, personalization_tokens, pain_points)
VALUES
  ('auditor', 'Auditor', NULL, 'standard', 1, 0,
   'Quick idea for your {trade} business', 'Most {trade}s tell us...', 'Hi {first_name},

Most {trade}s tell us that their biggest bottleneck is {pain_point}.

We help businesses like yours solve this. Would a 15-min call be useful?

{company}', 'Tell me more', '', ARRAY['first_name','company_name','trade']::TEXT[], ARRAY['time_savings', 'cost_reduction', 'quality_improvement', 'client_satisfaction']::TEXT[])
ON CONFLICT (trade_code, sequence_type, step_number) DO UPDATE SET
  subject_line = EXCLUDED.subject_line,
  preview_text = EXCLUDED.preview_text,
  body = EXCLUDED.body,
  cta_text = EXCLUDED.cta_text;
INSERT INTO marketing.cold_email_templates
  (trade_code, trade_name, industry_code, sequence_type, step_number, delay_days, subject_line, preview_text, body, cta_text, cta_url, personalization_tokens, pain_points)
VALUES
  ('auditor', 'Auditor', NULL, 'standard', 2, 2,
   'Here''s the most common mistake', 'We see this...', 'Hi {first_name},

We see {trade}s underestimate how much time they spend on {pain_point}.

Usually it''s 3-5 hours a week they could get back. That''s 150+ hours a year.

Worth exploring?

{company}', 'Show me how', '', ARRAY['first_name','company_name','trade']::TEXT[], ARRAY['time_savings', 'cost_reduction', 'quality_improvement', 'client_satisfaction']::TEXT[])
ON CONFLICT (trade_code, sequence_type, step_number) DO UPDATE SET
  subject_line = EXCLUDED.subject_line,
  preview_text = EXCLUDED.preview_text,
  body = EXCLUDED.body,
  cta_text = EXCLUDED.cta_text;
INSERT INTO marketing.cold_email_templates
  (trade_code, trade_name, industry_code, sequence_type, step_number, delay_days, subject_line, preview_text, body, cta_text, cta_url, personalization_tokens, pain_points)
VALUES
  ('auditor', 'Auditor', NULL, 'standard', 3, 5,
   'How similar businesses approached this', 'Here''s what worked...', 'Hi {first_name},

Here''s what other {trade}s did to solve {pain_point}:

1. Automated the routine tasks
2. Freed up team time
3. Grew without hiring

Their results? 30-50% improvement in {pain_point}.

Interested?

{company}', 'Show me their story', '', ARRAY['first_name','company_name','trade']::TEXT[], ARRAY['time_savings', 'cost_reduction', 'quality_improvement', 'client_satisfaction']::TEXT[])
ON CONFLICT (trade_code, sequence_type, step_number) DO UPDATE SET
  subject_line = EXCLUDED.subject_line,
  preview_text = EXCLUDED.preview_text,
  body = EXCLUDED.body,
  cta_text = EXCLUDED.cta_text;
INSERT INTO marketing.cold_email_templates
  (trade_code, trade_name, industry_code, sequence_type, step_number, delay_days, subject_line, preview_text, body, cta_text, cta_url, personalization_tokens, pain_points)
VALUES
  ('auditor', 'Auditor', NULL, 'standard', 4, 10,
   'Last thought on this', 'If {pain_point} is still...', 'Hi {first_name},

If {pain_point} is still a problem, most {trade}s find that one conversation about their specific situation changes everything.

We''ve done this 1000+ times. Worth a conversation?

{company}', 'Calendar link →', '', ARRAY['first_name','company_name','trade']::TEXT[], ARRAY['time_savings', 'cost_reduction', 'quality_improvement', 'client_satisfaction']::TEXT[])
ON CONFLICT (trade_code, sequence_type, step_number) DO UPDATE SET
  subject_line = EXCLUDED.subject_line,
  preview_text = EXCLUDED.preview_text,
  body = EXCLUDED.body,
  cta_text = EXCLUDED.cta_text;
INSERT INTO marketing.cold_email_templates
  (trade_code, trade_name, industry_code, sequence_type, step_number, delay_days, subject_line, preview_text, body, cta_text, cta_url, personalization_tokens, pain_points)
VALUES
  ('auditor', 'Auditor', NULL, 'standard', 5, 15,
   'Still here', 'No spam...', 'Hi {first_name},

No spam, just checking if the {pain_point} issue is still top-of-mind.

If it is, we''re here. No pressure either way.

{company}', 'Reply here', '', ARRAY['first_name','company_name','trade']::TEXT[], ARRAY['time_savings', 'cost_reduction', 'quality_improvement', 'client_satisfaction']::TEXT[])
ON CONFLICT (trade_code, sequence_type, step_number) DO UPDATE SET
  subject_line = EXCLUDED.subject_line,
  preview_text = EXCLUDED.preview_text,
  body = EXCLUDED.body,
  cta_text = EXCLUDED.cta_text;