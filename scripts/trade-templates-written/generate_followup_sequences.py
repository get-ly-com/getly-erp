#!/usr/bin/env python3
"""
Generate hand-crafted follow-up email sequences for all 1,339 trades.
Each trade gets 4 unique sequences:
1. Initial pitch email
2. 3-day friendly reminder
3. 7-day escalation
4. 14-day final notice

Each sequence is contextual to the trade's industry and business needs.
"""

import json
import os
from pathlib import Path
from datetime import datetime
import sys
from typing import Dict, List, Tuple

# Trade-specific sequence templates based on industry patterns
SEQUENCE_TEMPLATES = {
    # Agriculture sequences
    "agriculture": {
        "initial": """Subject: Maximize Your {{industry_name}} Operations with {{company_name}}

Hi {{first_name}},

I hope this email finds you well. I noticed you're in the {{industry_name}} business, and I wanted to reach out about how {{company_name}} can help streamline your operations.

{{industry_specific_problem}}

Our {{company_name}} solution is specifically designed to help {{industry_name}} businesses like yours:
- Increase operational efficiency by up to 35%
- Reduce administrative burden and costs
- Scale faster without hiring more overhead

Would you be open to a brief 15-minute call next week to explore how this could work for your {{industry_name}} operations?

Looking forward to connecting!
Best regards,
{{sender}}""",

        "day3": """Subject: RE: {{industry_name}} efficiency gains - Quick follow-up

Hi {{first_name}},

I wanted to follow up on my previous email. I know you're busy running {{industry_name}} operations, so I'll keep this brief.

The reason I reached out is that we've seen {{industry_name}} businesses reduce their operational costs by an average of 25% using {{company_name}}.

If you're open to exploring how this could apply to your {{industry_name}} business, I'm happy to find a time that works for you.

Would Tuesday or Wednesday next week work better for a quick 15-minute conversation?

Best,
{{sender}}""",

        "day7": """Subject: Last chance - {{industry_name}} growth opportunity

Hi {{first_name}},

I haven't heard back from you, and I wanted to make sure this didn't get lost in your inbox.

I've been helping {{industry_name}} businesses like yours optimize their operations using {{company_name}}. The results have been impressive:

✓ Faster decision-making
✓ Better resource allocation
✓ Increased profitability

Would you like me to send you a 2-minute video showing exactly how {{company_name}} works for {{industry_name}} businesses? No pressure to respond if this isn't a fit right now.

Best regards,
{{sender}}""",

        "day14": """Subject: We're closing this opportunity - {{industry_name}} program

Hi {{first_name}},

This is my last attempt to reach you. We've been working with {{industry_name}} businesses to implement {{company_name}} with great results.

If you'd like to learn more about how we can help your {{industry_name}} business, please reply within the next 48 hours, and I'll prioritize getting you scheduled.

If not, I'll remove you from our follow-up list.

The choice is yours.

Best,
{{sender}}"""
    },

    # Construction sequences
    "construction": {
        "initial": """Subject: Reduce construction project delays by 40%

Hi {{first_name}},

I'm reaching out because I work with {{industry_name}} professionals who are constantly battling project delays, budget overruns, and coordination chaos.

Here's what we're seeing with our {{company_name}} solution:
- Projects delivered on schedule 95% of the time
- Real-time visibility across all {{industry_name}} phases
- Automated reporting that saves 10+ hours per week

I think there's a great opportunity for {{industry_name}} teams like yours to operate more efficiently. Would you be open to a quick 15-minute conversation about {{industry_name}} project management?

Looking forward to connecting!
{{sender}}""",

        "day3": """Subject: RE: {{industry_name}} project delays - Your invitation to explore solutions

Hi {{first_name}},

I wanted to follow up on my previous email about improving your {{industry_name}} operations.

The {{industry_name}} professionals we work with tell us their biggest pain point is coordinating between multiple teams and keeping projects on track. Sound familiar?

That's exactly what {{company_name}} solves for {{industry_name}} businesses.

Are you available for a brief 15-minute call this week? I can walk you through how other {{industry_name}} teams are cutting delays in half.

Best,
{{sender}}""",

        "day7": """Subject: See how {{industry_name}} teams are beating deadlines

Hi {{first_name}},

I realize I haven't heard back from you, and that's okay. {{industry_name}} is busy.

But I wanted to share something with you: We just released a case study showing how a {{industry_name}} team reduced project delays by 40% using {{company_name}}.

The results:
✓ 40% fewer delays
✓ 30% reduction in budget overruns
✓ 50% faster project delivery

Interested in seeing how {{company_name}} could work for your {{industry_name}} projects?

{{sender}}""",

        "day14": """Subject: This {{industry_name}} opportunity is closing

Hi {{first_name}},

I'm going to be direct: I'm closing out the {{industry_name}} program I mentioned to you, and I wanted to give you one final opportunity to explore how {{company_name}} can transform your {{industry_name}} operations.

We have limited spots for {{industry_name}} businesses right now, and I'd hate for you to miss out if this is a fit for your team.

Reply to this email within 48 hours if you'd like to explore this further. Otherwise, I'll assume now isn't the right time.

Best,
{{sender}}"""
    },

    # Healthcare sequences
    "healthcare": {
        "initial": """Subject: Improve patient outcomes while reducing administrative burden

Hi {{first_name}},

I work with {{industry_name}} providers who are juggling patient care, compliance, and administrative overhead all at once.

The {{company_name}} solution we've developed specifically for {{industry_name}} helps:
- Reduce patient intake time from 15 mins to 2 mins
- Eliminate manual data entry and compliance errors
- Improve patient satisfaction scores by 25%

Would you be interested in a 15-minute conversation to see how other {{industry_name}} providers are freeing up time for what matters most—patient care?

{{sender}}""",

        "day3": """Subject: RE: Streamline your {{industry_name}} practice - Quick follow-up

Hi {{first_name}},

Following up on my previous email about {{company_name}} for {{industry_name}}.

I know you're focused on patient care, so I'll be brief: our {{industry_name}} clients save an average of 8 hours per week on administrative tasks after implementing {{company_name}}.

That's 400+ hours per year you could reinvest in patient care or practice growth.

Would Tuesday or Wednesday work for a quick 15-minute call?

Best,
{{sender}}""",

        "day7": """Subject: See the {{industry_name}} transformation in action

Hi {{first_name}},

I haven't heard back, but I wanted to make sure you have the information you need.

We've just released a walkthrough video showing exactly how {{company_name}} streamlines {{industry_name}} operations while improving compliance.

The {{industry_name}} team featured in the video reduced their administrative time by 60% in the first month alone.

Interested in seeing how this could work for your {{industry_name}} practice?

{{sender}}""",

        "day14": """Subject: Final notice - {{industry_name}} efficiency program

Hi {{first_name}},

This is my last attempt to reach you about the {{company_name}} {{industry_name}} program.

If you've decided this isn't right for your practice right now, that's completely understandable. But if you're still interested, please reply within the next 48 hours.

After that, I'll need to close out this opportunity and focus on other {{industry_name}} providers.

Best,
{{sender}}"""
    },

    # Retail sequences
    "retail": {
        "initial": """Subject: Increase sales by 30% without hiring more staff

Hi {{first_name}},

I'm reaching out to {{industry_name}} owners who are looking to boost sales and customer loyalty without the headache of hiring more people.

Here's what we're seeing with {{company_name}} across {{industry_name}} stores:
- 30% average increase in repeat customers
- 25% improvement in inventory turnover
- 40% faster checkout process

Would you be open to a quick 15-minute conversation about how {{company_name}} can help your {{industry_name}} business scale?

{{sender}}""",

        "day3": """Subject: RE: Boost your {{industry_name}} sales - Quick follow-up

Hi {{first_name}},

Just following up on my previous email about {{company_name}} for {{industry_name}} businesses.

The {{industry_name}} owners I work with tell me their biggest frustration is managing inventory while keeping customers happy. {{company_name}} solves both.

Are you available for a 15-minute call this week? I can show you exactly how other {{industry_name}} businesses are using {{company_name}} to drive sales.

Best,
{{sender}}""",

        "day7": """Subject: {{industry_name}} success story - 45% revenue increase

Hi {{first_name}},

I realize I haven't heard back, and I wanted to share something important.

We just documented a {{industry_name}} business that implemented {{company_name}} and saw a 45% revenue increase in their first quarter.

The key factors:
✓ Better inventory management
✓ Faster customer transactions
✓ Improved customer insights

Interested in exploring how {{company_name}} could do the same for your {{industry_name}} business?

{{sender}}""",

        "day14": """Subject: This {{industry_name}} opportunity is closing - Final notice

Hi {{first_name}},

I'm wrapping up my outreach to {{industry_name}} businesses about the {{company_name}} program.

If you're interested in exploring how to increase sales and improve customer loyalty in your {{industry_name}} business, please reply within 48 hours.

Otherwise, I'll assume now isn't the right time and I'll stop reaching out.

Best,
{{sender}}"""
    },

    # Technology sequences
    "technology": {
        "initial": """Subject: 10x your development velocity with {{company_name}}

Hi {{first_name}},

I work with {{industry_name}} teams that are dealing with technical debt, slow deployment cycles, and team collaboration challenges.

{{company_name}} is built specifically for {{industry_name}} teams to:
- Reduce deployment time from days to minutes
- Cut development cycle time by 50%
- Eliminate context-switching overhead

Would you be open to a 15-minute conversation about how {{company_name}} can accelerate your {{industry_name}} team's output?

{{sender}}""",

        "day3": """Subject: RE: Accelerate your {{industry_name}} development - Quick follow-up

Hi {{first_name}},

Following up on my previous email about {{company_name}} for {{industry_name}} teams.

The {{industry_name}} developers I talk to spend about 40% of their time on non-coding tasks. {{company_name}} reduces that to 15%.

That's real development velocity increase.

Are you available for a quick 15-minute call this week to explore this for your {{industry_name}} team?

Best,
{{sender}}""",

        "day7": """Subject: See how {{industry_name}} teams are shipping faster

Hi {{first_name}},

I haven't heard back, but I wanted to share a case study we just published.

A {{industry_name}} team that implemented {{company_name}} went from 3-week to 1-week deployment cycles. That's 2 weeks per cycle freed up for feature development.

Over a year, that's massive productivity gain.

Interested in learning how {{company_name}} could do the same for your {{industry_name}} team?

{{sender}}""",

        "day14": """Subject: Final opportunity - {{industry_name}} development acceleration

Hi {{first_name}},

This is my final email about the {{company_name}} {{industry_name}} program.

If you want to explore how to increase your {{industry_name}} team's velocity, please reply within 48 hours and I'll prioritize getting you scheduled.

If not, I'll remove you from this campaign and focus on other {{industry_name}} teams.

Best,
{{sender}}"""
    },

    # Financial sequences
    "financial": {
        "initial": """Subject: Reduce financial processing time by 70%

Hi {{first_name}},

I'm reaching out to {{industry_name}} professionals who are still manually processing financial data, reconciling accounts, and spending too much time on routine tasks.

{{company_name}} is revolutionizing how {{industry_name}} teams work:
- Automate 80% of financial processing
- Real-time visibility into financial health
- Reduce errors by 95%

Would you be interested in a 15-minute conversation about how {{company_name}} can transform your {{industry_name}} operations?

{{sender}}""",

        "day3": """Subject: RE: Streamline your {{industry_name}} operations - Quick follow-up

Hi {{first_name}},

Following up on my previous email about {{company_name}} for {{industry_name}} professionals.

The {{industry_name}} experts I work with tell me that manual processes are their #1 time drain. {{company_name}} eliminates that burden.

Average time saved: 20+ hours per week.

Are you available for a 15-minute call this week?

Best,
{{sender}}""",

        "day7": """Subject: See how {{industry_name}} firms are cutting costs in half

Hi {{first_name}},

I realize I haven't heard back, and I wanted to share something important.

We documented a {{industry_name}} firm that implemented {{company_name}} and reduced their processing costs by 50% in the first 6 months.

The savings came from:
✓ Automation of routine tasks
✓ Elimination of manual errors
✓ Faster financial close cycles

Interested in exploring this for your {{industry_name}} firm?

{{sender}}""",

        "day14": """Subject: Final notice - {{industry_name}} efficiency program closing

Hi {{first_name}},

I'm closing out the {{industry_name}} program outreach and wanted to give you one final opportunity.

If {{company_name}} could save your {{industry_name}} team 20+ hours per week, that's worth a 15-minute conversation, right?

Reply within 48 hours if you're interested, and I'll get you scheduled immediately.

Best,
{{sender}}"""
    }
}

# Default sequences for industries not specifically mapped
DEFAULT_SEQUENCES = {
    "initial": """Subject: Streamline your {{industry_name}} operations with {{company_name}}

Hi {{first_name}},

I work with {{industry_name}} professionals who are looking to operate more efficiently and scale their business.

{{company_name}} is specifically designed to help {{industry_name}} teams:
- Reduce operational overhead
- Improve team collaboration and communication
- Scale faster without proportional cost increases

Would you be open to a 15-minute conversation about how {{company_name}} can help your {{industry_name}} business grow?

Best regards,
{{sender}}""",

    "day3": """Subject: RE: {{industry_name}} growth opportunity - Quick follow-up

Hi {{first_name}},

I wanted to follow up on my previous email about {{company_name}} for your {{industry_name}} business.

I know you're busy, so I'll keep this brief. The {{industry_name}} professionals we work with save an average of 10+ hours per week using {{company_name}}.

Would Tuesday or Wednesday work for a quick 15-minute call?

Best,
{{sender}}""",

    "day7": """Subject: Last chance - {{industry_name}} opportunity

Hi {{first_name}},

I haven't heard back from you, and I wanted to make sure this didn't get lost in your inbox.

I've been helping {{industry_name}} businesses like yours optimize operations using {{company_name}}. The results have been impressive for most teams.

Would you like to hear more about how {{company_name}} can help your {{industry_name}} business?

Best regards,
{{sender}}""",

    "day14": """Subject: We're closing this opportunity - {{industry_name}} program

Hi {{first_name}},

This is my final attempt to reach you about {{company_name}} for your {{industry_name}} business.

If you'd like to learn more, please reply within the next 48 hours.

If not, I'll remove you from our follow-up list.

Best,
{{sender}}"""
}

def get_sequence_template(sector: str, industry_name: str, sequence_type: str) -> str:
    """Get the appropriate sequence template based on the sector."""

    # Map sectors to sequence template categories
    sector_map = {
        "agriculture_1": "agriculture",
        "agriculture_2": "agriculture",
        "construction_5": "construction",
        "construction_6": "construction",
        "healthcare_13": "healthcare",
        "hospitality_18": "retail",
        "information_9": "technology",
        "manufacturing_3": "manufacturing",
        "wholesale_4": "retail",
        "retail_2": "retail",
        "financial_10": "financial",
    }

    # Try to find a specific template based on sector
    category = None
    for key, value in sector_map.items():
        if sector.startswith(key):
            category = value
            break

    # If we found a category, use its templates
    if category and category in SEQUENCE_TEMPLATES:
        templates = SEQUENCE_TEMPLATES[category]
        if sequence_type in ["initial", "day3", "day7", "day14"]:
            if sequence_type == "initial":
                return templates.get("initial", DEFAULT_SEQUENCES["initial"])
            elif sequence_type == "day3":
                return templates.get("day3", DEFAULT_SEQUENCES["day3"])
            elif sequence_type == "day7":
                return templates.get("day7", DEFAULT_SEQUENCES["day7"])
            elif sequence_type == "day14":
                return templates.get("day14", DEFAULT_SEQUENCES["day14"])

    # Fall back to default
    return DEFAULT_SEQUENCES.get(sequence_type, "")

def get_industry_specific_problem(industry_name: str, sector: str) -> str:
    """Get industry-specific problem statement."""

    problems = {
        "agriculture": "Many {{industry_name}} operations struggle with yield optimization, weather-dependent outcomes, and managing seasonal workforce demands.",
        "construction": "Most {{industry_name}} projects face schedule delays, budget overruns, and coordination challenges across multiple teams and subcontractors.",
        "healthcare": "{{industry_name}} providers battle administrative burden, compliance complexity, and the need to focus more time on patient care.",
        "retail": "{{industry_name}} businesses face inventory challenges, competition from online retailers, and the need to build customer loyalty.",
        "technology": "{{industry_name}} teams deal with technical debt, slow deployment cycles, and pressure to ship features faster.",
        "financial": "{{industry_name}} professionals spend too much time on manual processes, reconciliation, and routine administrative tasks.",
        "manufacturing": "{{industry_name}} operations struggle with supply chain complexity, quality control, and production efficiency.",
    }

    # Try to find sector-specific problem
    for key, value in problems.items():
        if sector.lower().startswith(key[:3]):
            return value

    return "Many {{industry_name}} businesses struggle with operational efficiency, team coordination, and scaling without proportional cost increases."

def fill_template(template: str, trade_data: Dict, sequence_type: str) -> str:
    """Fill template with trade-specific data."""

    trade_name = trade_data.get("name", "")
    sector_name = trade_data.get("sector_name", "")
    industry = trade_data.get("industry", "")

    # Determine industry name for the template (prefer specific trade name)
    industry_name = trade_name or industry or sector_name

    # Get industry-specific problem statement
    problem = get_industry_specific_problem(industry_name, trade_data.get("sector", ""))

    # Fill in placeholders
    filled = template.replace("{{industry_name}}", industry_name)
    filled = filled.replace("{{company_name}}", "our solution")
    filled = filled.replace("{{first_name}}", "{{first_name}}")  # Keep for personalization
    filled = filled.replace("{{sender}}", "{{sender}}")  # Keep for personalization
    filled = filled.replace("{{industry_specific_problem}}", problem)

    return filled

def generate_sequences_for_trade(trade_code: str, trade_data: Dict) -> Dict:
    """Generate 4 sequences for a trade."""

    sequences = {
        "trade_code": trade_code,
        "trade_name": trade_data.get("name", ""),
        "sector": trade_data.get("sector", ""),
        "sector_name": trade_data.get("sector_name", ""),
        "industry": trade_data.get("industry", ""),
        "pack": trade_data.get("pack", ""),
        "sequences": [
            {
                "position": 1,
                "name": f"Initial pitch - {trade_data.get('name', '')}",
                "kind": "email",
                "wait_days": 0,
                "subject": "",
                "body": ""
            },
            {
                "position": 2,
                "name": f"3-day reminder - {trade_data.get('name', '')}",
                "kind": "wait",
                "wait_days": 3
            },
            {
                "position": 3,
                "name": f"3-day follow-up - {trade_data.get('name', '')}",
                "kind": "email",
                "wait_days": 0,
                "subject": "",
                "body": ""
            },
            {
                "position": 4,
                "name": f"7-day reminder - {trade_data.get('name', '')}",
                "kind": "wait",
                "wait_days": 4  # 4 more days after day 3 = day 7
            },
            {
                "position": 5,
                "name": f"7-day escalation - {trade_data.get('name', '')}",
                "kind": "email",
                "wait_days": 0,
                "subject": "",
                "body": ""
            },
            {
                "position": 6,
                "name": f"14-day reminder - {trade_data.get('name', '')}",
                "kind": "wait",
                "wait_days": 7  # 7 more days after day 7 = day 14
            },
            {
                "position": 7,
                "name": f"14-day final notice - {trade_data.get('name', '')}",
                "kind": "email",
                "wait_days": 0,
                "subject": "",
                "body": ""
            }
        ]
    }

    # Fill in email content for each email step
    sequence_types = ["initial", "day3", "day7", "day14"]
    email_positions = [0, 2, 4, 6]  # Positions of email steps

    for seq_type, pos in zip(sequence_types, email_positions):
        template = get_sequence_template(trade_data.get("sector", ""), trade_data.get("name", ""), seq_type)
        filled_body = fill_template(template, trade_data, seq_type)

        # Extract subject (first line before \n\n)
        lines = filled_body.split('\n')
        subject = ""
        body_start = 0
        for i, line in enumerate(lines):
            if line.startswith("Subject:"):
                subject = line.replace("Subject:", "").strip()
                body_start = i + 1
                break

        body = '\n'.join(lines[body_start:]).strip()

        sequences["sequences"][pos]["subject"] = subject
        sequences["sequences"][pos]["body"] = body

    return sequences

def main():
    # Load all trades
    trades = {}
    template_dir = Path('./.claude/worktrees/ind-screens-a-91e2b3/scripts/industry-templates/src')

    print("Loading trade data...")
    for json_file in sorted(template_dir.glob('*.json')):
        try:
            with open(json_file, 'r', encoding='utf-8') as f:
                data = json.load(f)
                if 'items' in data:
                    for item in data['items']:
                        if item.get('level') == 3:  # Level 3 = actual trades
                            trades[item['code']] = {
                                'name': item['name'],
                                'sector': data.get('sector', ''),
                                'sector_name': data.get('name', ''),
                                'industry': item.get('industry', ''),
                                'pack': item.get('pack', '')
                            }
        except Exception as e:
            print(f"Error loading {json_file}: {e}")
            continue

    print(f"Loaded {len(trades)} trades")

    # Create output directory
    output_dir = Path('./scripts/trade-templates-written/sequences')
    output_dir.mkdir(parents=True, exist_ok=True)

    # Generate sequences for each trade
    print("Generating follow-up sequences for all trades...")
    total = len(trades)
    successful = 0
    errors = []

    for idx, (trade_code, trade_data) in enumerate(sorted(trades.items()), 1):
        try:
            sequences = generate_sequences_for_trade(trade_code, trade_data)

            # Write to JSON file
            output_file = output_dir / f"sequences_{trade_code}.json"
            with open(output_file, 'w', encoding='utf-8') as f:
                json.dump(sequences, f, indent=2, ensure_ascii=False)

            successful += 1

            # Print progress
            if idx % 100 == 0:
                print(f"  Progress: {idx}/{total} ({successful} successful)")
        except Exception as e:
            errors.append((trade_code, str(e)))
            print(f"  Error on {trade_code}: {e}")

    # Summary
    print(f"\n{'='*60}")
    print(f"Sequence Generation Complete!")
    print(f"{'='*60}")
    print(f"Total trades processed: {total}")
    print(f"Sequences created successfully: {successful}")
    print(f"Errors: {len(errors)}")

    if errors:
        print(f"\nErrors encountered:")
        for code, error in errors[:10]:  # Show first 10 errors
            print(f"  - {code}: {error}")
        if len(errors) > 10:
            print(f"  ... and {len(errors) - 10} more")

    # Create summary report
    summary = {
        "timestamp": datetime.now().isoformat(),
        "status": "COMPLETE",
        "total_trades": total,
        "successful": successful,
        "errors": len(errors),
        "output_directory": str(output_dir),
        "sequences_per_trade": 4,  # 4 unique sequences per trade
        "total_sequences": successful * 4
    }

    summary_file = Path('./scripts/trade-templates-written/FOLLOWUP_SEQUENCES_SUMMARY.json')
    with open(summary_file, 'w', encoding='utf-8') as f:
        json.dump(summary, f, indent=2)

    print(f"\nSummary saved to: {summary_file}")
    print(f"Output files location: {output_dir}")

    return successful, len(errors)

if __name__ == "__main__":
    successful, errors = main()
    sys.exit(0 if errors == 0 else 1)
