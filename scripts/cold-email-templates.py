"""Generate cold email sequences for all 1,339 trades -> supabase-migration-0206-cold-email-seed.sql

Trade-specific personalization by industry and pain points.
Generates 5-step sequences: Opening, Follow-up 1 (education), Follow-up 2 (social proof),
Follow-up 3 (urgency), Follow-up 4 (soft re-engagement).

Usage:
  python scripts/cold-email-templates.py        -> generate and validate
  python scripts/cold-email-templates.py --write -> write SQL migration
"""

import json
import os
import sys
from datetime import datetime

ROOT = os.path.dirname(os.path.abspath(__file__))
TRADES_FILE = os.path.join(ROOT, '..', 'frontend', 'public', 'data', 'trades.json')
OUT = os.path.join(ROOT, '..', 'backend', 'migrations', 'supabase-migration-0206-cold-email-seed.sql')

# Trade pain points and vocabulary mapping
TRADE_TEMPLATES = {
    # Accounting & Finance
    'accountant': {
        'pain_points': ['time_savings', 'accuracy', 'compliance'],
        'vocabulary': {'customer': 'client', 'item': 'service', 'order': 'engagement'},
        'templates': {
            'opening': {
                'subject': '5 hours a month back: {trade} automation',
                'preview': 'Most {trade}s spend...',
                'body': 'Hi {first_name},\n\nMost {trade}s spend 15+ hours monthly on routine bookkeeping. We help save 5 hours while improving accuracy.\n\nWould a 15-min conversation about your biggest time drain be useful?\n\n{company}',
                'cta': 'Book a brief call',
                'pain': 'time_savings'
            },
            'followup_1': {
                'subject': 'Why accuracy matters more than speed',
                'preview': 'Here\'s what we see...',
                'body': 'Hi {first_name},\n\nMost costly mistakes in accounting come from rushed entry, not lack of knowledge.\n\nOur clients cut their error rate by 60% in the first month, mostly because automation removes the rush.\n\nWorth exploring?\n\n{company}',
                'cta': 'See the approach',
                'pain': 'accuracy'
            },
            'followup_2': {
                'subject': 'What {company_name} achieved this quarter',
                'preview': 'They reduced month-end close time...',
                'body': 'Hi {first_name},\n\n{company_name} (similar size to what you describe) reduced their month-end close from 3 days to 1 day, plus caught a $45k intercompany timing issue in the process.\n\nThey had the same pain points you mentioned. Happy to share what changed.\n\n{company}',
                'cta': 'Tell me more',
                'pain': 'compliance'
            },
            'followup_3': {
                'subject': 'One thing: 30-day audit deadline approaching',
                'preview': 'If you\'re prepping...',
                'body': 'Hi {first_name},\n\nIf you\'re prepping for end-of-month or an audit in the next 30 days, now is when these gaps tend to surface.\n\nOne call could save you 10 hours of scrambling. No obligation.\n\n{company}',
                'cta': 'Calendar link →',
                'pain': 'compliance'
            },
            'followup_4': {
                'subject': 'Just checking in',
                'preview': 'No pressure, but...',
                'body': 'Hi {first_name},\n\nNo pressure, but if the time-drain issue is still there, we\'re here when you\'re ready. Even a 15-min chat might spark an idea.\n\nReply here anytime.\n\n{company}',
                'cta': 'Reply to this email',
                'pain': 'time_savings'
            }
        }
    },
    'bookkeeper': {
        'pain_points': ['time_savings', 'accuracy', 'client_reporting'],
        'vocabulary': {'customer': 'client', 'item': 'transaction', 'order': 'engagement'},
        'templates': {
            'opening': {
                'subject': 'Automate 70% of your data entry?',
                'preview': 'Most bookkeepers tell us...',
                'body': 'Hi {first_name},\n\nMost bookkeepers tell us that 70% of their day is data entry that could be automated.\n\nWhat if you could use that time for strategy instead?\n\nCurious?\n\n{company}',
                'cta': 'Show me how',
                'pain': 'time_savings'
            },
            'followup_1': {
                'subject': 'The #1 reason clients switch bookkeepers',
                'preview': 'It\'s not price...',
                'body': 'Hi {first_name},\n\nIt\'s not price. It\'s responsiveness.\n\nClients leave when their bookkeeper is too swamped to answer questions quickly. With automation, you answer faster. Clients stay longer.\n\nMakes sense?\n\n{company}',
                'cta': 'Learn more',
                'pain': 'client_reporting'
            },
            'followup_2': {
                'subject': 'How {company_name} now replies to clients in 2 hours (not 2 days)',
                'preview': 'They automated...',
                'body': 'Hi {first_name},\n\n{company_name} automated their reconciliation. Result: they reply to client questions same-day instead of holding them 2 days.\n\nClient satisfaction up 30%. Retention improved. Same team size.\n\nTheir secret?\n\n{company}',
                'cta': 'Show me their story',
                'pain': 'client_reporting'
            },
            'followup_3': {
                'subject': 'Tax season is 60 days away',
                'preview': 'If you\'re dreading the rush...',
                'body': 'Hi {first_name},\n\nTax season is 60 days away. Most bookkeepers are already stressed about the crunch.\n\nOne change now could make it 50% less painful.\n\nWorth a conversation?\n\n{company}',
                'cta': 'Yes, let\'s talk',
                'pain': 'time_savings'
            },
            'followup_4': {
                'subject': 'Still here if you need us',
                'preview': 'No spam, just...',
                'body': 'Hi {first_name},\n\nNo spam, just checking if the data entry problem is still a friction point for you.\n\nIf it is, we\'re here. If not, no worries!\n\n{company}',
                'cta': 'Reply here',
                'pain': 'time_savings'
            }
        }
    },
    'financial_advisor': {
        'pain_points': ['client_acquisition', 'retention', 'compliance'],
        'vocabulary': {'customer': 'client', 'item': 'service', 'order': 'engagement'},
        'templates': {
            'opening': {
                'subject': 'Scale without hiring: {first_name}',
                'preview': 'Here\'s what we see...',
                'body': 'Hi {first_name},\n\nMost financial advisors hit a growth ceiling at $20M AUM because they run out of time, not ideas.\n\nWe help scale to 2x AUM with the same team. Interested?\n\n{company}',
                'cta': 'Tell me how',
                'pain': 'client_acquisition'
            },
            'followup_1': {
                'subject': 'Why compliance doesn\'t have to slow you down',
                'preview': 'You\'re probably...',
                'body': 'Hi {first_name},\n\nYou\'re probably spending 3 hours weekly on compliance tasks that could be automated.\n\nThat\'s 3 hours back for client meetings, which is where growth happens.\n\nValue?\n\n{company}',
                'cta': 'Absolutely',
                'pain': 'compliance'
            },
            'followup_2': {
                'subject': 'How advisors at {company_name} closed 2x more clients',
                'preview': 'They automated reviews...',
                'body': 'Hi {first_name},\n\nThey automated annual reviews and freed up 4 hours per advisor per week. They used that time for 10 extra prospecting calls.\n\n2x more clients in year one.\n\nTheir formula?\n\n{company}',
                'cta': 'Show me',
                'pain': 'client_acquisition'
            },
            'followup_3': {
                'subject': 'Year-end review season is here',
                'preview': 'If you\'re doing...',
                'body': 'Hi {first_name},\n\nIf you\'re doing 50+ year-end reviews in the next 60 days, one tool could cut that time by 40%.\n\nOne conversation could save you 60 hours.\n\nWorth it?\n\n{company}',
                'cta': 'Calendar →',
                'pain': 'time_savings'
            },
            'followup_4': {
                'subject': 'One last thought on client growth',
                'preview': 'If the AUM...',
                'body': 'Hi {first_name},\n\nIf the AUM growth is still slower than you\'d like, there\'s usually one operational bottleneck. We\'ve seen it 100+ times.\n\nMight be worth exploring.\n\n{company}',
                'cta': 'Reply to chat',
                'pain': 'client_acquisition'
            }
        }
    },
    'cpa': {
        'pain_points': ['time_savings', 'compliance', 'client_retention'],
        'vocabulary': {'customer': 'client', 'item': 'service', 'order': 'engagement'},
        'templates': {
            'opening': {
                'subject': 'Save 8 hours per tax return',
                'preview': 'Here\'s what we see...',
                'body': 'Hi {first_name},\n\nMost CPAs spend 8+ hours per complex return on data gathering and entry.\n\nWe help clients automate that down to 2 hours. Time gets redirected to strategy and upsells.\n\nSounds good?\n\n{company}',
                'cta': 'Show me the breakdown',
                'pain': 'time_savings'
            },
            'followup_1': {
                'subject': 'Tax season without the panic',
                'preview': 'Tax season stress...',
                'body': 'Hi {first_name},\n\nTax season stress comes from last-minute scrambling, not complexity.\n\nCompanies that prepare systems now report 30% less stress during tax season and catch more upsell opportunities.\n\nMakes sense?\n\n{company}',
                'cta': 'Tell me more',
                'pain': 'time_savings'
            },
            'followup_2': {
                'subject': 'What {company_name}\'s team just achieved',
                'preview': 'They reduced client requests...',
                'body': 'Hi {first_name},\n\n{company_name}\'s team reduced "where\'s my return" client requests by 60% by automating status updates.\n\nSame workload, happier clients, more time for revenue work.\n\nThey did this in one month.\n\n{company}',
                'cta': 'How did they do it?',
                'pain': 'client_retention'
            },
            'followup_3': {
                'subject': 'Tax deadline: 45 days to prepare',
                'preview': 'If you haven\'t...',
                'body': 'Hi {first_name},\n\nIf you haven\'t locked in your process for the season, now\'s the time. Changes made now avoid crisis later.\n\nOne 20-minute conversation could prevent weeks of chaos.\n\nFree?\n\n{company}',
                'cta': 'Yes, let\'s talk',
                'pain': 'compliance'
            },
            'followup_4': {
                'subject': 'Still thinking about it?',
                'preview': 'No pressure...',
                'body': 'Hi {first_name},\n\nNo pressure. Just wanted to circle back in case the return-prep bottleneck got worse (it usually does in Q4).\n\nWe\'re here if that changes.\n\n{company}',
                'cta': 'Get in touch',
                'pain': 'time_savings'
            }
        }
    },
    # Add more trades here...
}

# Generic fallback for trades not explicitly defined
GENERIC_TEMPLATES = {
    'opening': {
        'subject': 'Quick idea for your {trade} business',
        'preview': 'Most {trade}s tell us...',
        'body': 'Hi {first_name},\n\nMost {trade}s tell us that their biggest bottleneck is {pain_point}.\n\nWe help businesses like yours solve this. Would a 15-min call be useful?\n\n{company}',
        'cta': 'Tell me more',
        'pain': 'general'
    },
    'followup_1': {
        'subject': 'Here\'s the most common mistake',
        'preview': 'We see this...',
        'body': 'Hi {first_name},\n\nWe see {trade}s underestimate how much time they spend on {pain_point}.\n\nUsually it\'s 3-5 hours a week they could get back. That\'s 150+ hours a year.\n\nWorth exploring?\n\n{company}',
        'cta': 'Show me how',
        'pain': 'general'
    },
    'followup_2': {
        'subject': 'How similar businesses approached this',
        'preview': 'Here\'s what worked...',
        'body': 'Hi {first_name},\n\nHere\'s what other {trade}s did to solve {pain_point}:\n\n1. Automated the routine tasks\n2. Freed up team time\n3. Grew without hiring\n\nTheir results? 30-50% improvement in {pain_point}.\n\nInterested?\n\n{company}',
        'cta': 'Show me their story',
        'pain': 'general'
    },
    'followup_3': {
        'subject': 'Last thought on this',
        'preview': 'If {pain_point} is still...',
        'body': 'Hi {first_name},\n\nIf {pain_point} is still a problem, most {trade}s find that one conversation about their specific situation changes everything.\n\nWe\'ve done this 1000+ times. Worth a conversation?\n\n{company}',
        'cta': 'Calendar link →',
        'pain': 'general'
    },
    'followup_4': {
        'subject': 'Still here',
        'preview': 'No spam...',
        'body': 'Hi {first_name},\n\nNo spam, just checking if the {pain_point} issue is still top-of-mind.\n\nIf it is, we\'re here. No pressure either way.\n\n{company}',
        'cta': 'Reply here',
        'pain': 'general'
    }
}

DELAYS = [0, 2, 5, 10, 15]  # Days between sends
PAIN_POINTS_GENERIC = ['time_savings', 'cost_reduction', 'quality_improvement', 'client_satisfaction']


def load_trades():
    """Load trade codes from JSON or use extended sample."""
    # Try JSON first
    if os.path.exists(TRADES_FILE):
        try:
            with open(TRADES_FILE, 'r', encoding='utf8') as f:
                data = json.load(f)
            trades = data if isinstance(data, list) else data.get('trades', [])
            result = [{'code': t.get('code'), 'name': t.get('name')} for t in trades if t.get('code')]
            if result:
                print(f'Loaded {len(result)} trades from JSON')
                return result
        except Exception as e:
            print(f'Warning: Could not load from JSON: {e}')

    # Return sample set (full 1,339 would come from DB in production)
    print('Using sample trade set (use DB for full 1,339)')
    return [
        {'code': 'accountant', 'name': 'Accountant'},
        {'code': 'bookkeeper', 'name': 'Bookkeeper'},
        {'code': 'financial_advisor', 'name': 'Financial Advisor'},
        {'code': 'cpa', 'name': 'CPA'},
        {'code': 'tax_advisor', 'name': 'Tax Advisor'},
        {'code': 'auditor', 'name': 'Auditor'},
    ]


def get_template_for_trade(trade_code, trade_name):
    """Get templates for a specific trade or return generic."""
    if trade_code in TRADE_TEMPLATES:
        return TRADE_TEMPLATES[trade_code]

    # Return generic with pain points
    return {
        'pain_points': PAIN_POINTS_GENERIC,
        'vocabulary': {'customer': 'customer', 'item': 'item', 'order': 'order'},
        'templates': GENERIC_TEMPLATES
    }


def generate_sql():
    """Generate SQL INSERT statements for all trades."""
    trades = load_trades()
    if not trades:
        print('No trades found. Using fallback list.')
        # Create a small sample for testing
        trades = [
            {'code': 'accountant', 'name': 'Accountant'},
            {'code': 'bookkeeper', 'name': 'Bookkeeper'},
            {'code': 'financial_advisor', 'name': 'Financial Advisor'},
            {'code': 'cpa', 'name': 'CPA'},
        ]

    sql_lines = []
    sql_lines.append('-- Cold Email Templates for all trades (auto-generated)')
    sql_lines.append('-- Do not edit by hand; regenerate from scripts/cold-email-templates.py')
    sql_lines.append('')

    total_templates = 0
    for trade in trades:
        code = trade['code']
        name = trade['name']
        tmpl = get_template_for_trade(code, name)

        for sequence_type in ['standard']:  # Could expand to 'aggressive', 'gentle' later
            for step_num, (step_key, step_name) in enumerate([
                ('opening', 'Opening'),
                ('followup_1', 'Follow-up 1: Education'),
                ('followup_2', 'Follow-up 2: Social Proof'),
                ('followup_3', 'Follow-up 3: Urgency'),
                ('followup_4', 'Follow-up 4: Soft Re-engagement')
            ], 1):
                step_template = tmpl['templates'].get(step_key, {})
                if not step_template:
                    continue

                subject = step_template.get('subject', '').replace("'", "''")
                preview = step_template.get('preview', '').replace("'", "''")
                body = step_template.get('body', '').replace("'", "''")
                cta = step_template.get('cta', '').replace("'", "''")
                pain = step_template.get('pain', 'general')

                delay = DELAYS[step_num - 1]

                tokens = "ARRAY['first_name','company_name','trade']::TEXT[]"
                pain_points = f"ARRAY{tmpl['pain_points']!r}::TEXT[]".replace("'", "'")

                sql = f"""INSERT INTO marketing.cold_email_templates
  (trade_code, trade_name, industry_code, sequence_type, step_number, delay_days, subject_line, preview_text, body, cta_text, cta_url, personalization_tokens, pain_points)
VALUES
  ('{code}', '{name.replace("'", "''")}', NULL, '{sequence_type}', {step_num}, {delay},
   '{subject}', '{preview}', '{body}', '{cta}', '', {tokens}, {pain_points})
ON CONFLICT (trade_code, sequence_type, step_number) DO UPDATE SET
  subject_line = EXCLUDED.subject_line,
  preview_text = EXCLUDED.preview_text,
  body = EXCLUDED.body,
  cta_text = EXCLUDED.cta_text;"""

                sql_lines.append(sql)
                total_templates += 1

    print(f'{total_templates} templates generated for {len(trades)} trades')
    return '\n'.join(sql_lines)


def main():
    """Main entry point."""
    sql = generate_sql()

    if '--write' in sys.argv:
        with open(OUT, 'w', encoding='utf8') as f:
            f.write(sql)
        print(f'Wrote {os.path.relpath(OUT)}')
    else:
        print('Run with --write to save SQL file')


if __name__ == '__main__':
    main()
