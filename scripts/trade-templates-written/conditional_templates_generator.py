#!/usr/bin/env python3
"""
Conditional Template System Generator for 1,350 Trades
Generates 4 scenario templates per trade: Payment Failed, Invoice Unopened, Inactive Customer, Subscription Expiring
Trade-specific versions using industry context and terminology
"""

import json
import os
import re
from datetime import datetime
from pathlib import Path
from typing import Dict, List, Tuple

# Define trade-specific language patterns
TRADE_CONTEXT = {
    "banking": {
        "currency": "USD",
        "payment_term": "deposit",
        "document": "statement",
        "service": "banking service",
        "action": "review your account",
        "formal": True
    },
    "construction": {
        "currency": "USD",
        "payment_term": "invoice",
        "document": "quote",
        "service": "construction service",
        "action": "schedule your project",
        "formal": True
    },
    "healthcare": {
        "currency": "USD",
        "payment_term": "medical bill",
        "document": "prescription",
        "service": "healthcare",
        "action": "schedule your appointment",
        "formal": True
    },
    "hospitality": {
        "currency": "USD",
        "payment_term": "booking",
        "document": "reservation",
        "service": "hospitality service",
        "action": "make your reservation",
        "formal": False
    },
    "retail": {
        "currency": "USD",
        "payment_term": "order",
        "document": "receipt",
        "service": "product",
        "action": "complete your purchase",
        "formal": False
    },
    "software": {
        "currency": "USD",
        "payment_term": "subscription",
        "document": "invoice",
        "service": "software solution",
        "action": "access your dashboard",
        "formal": True
    },
    "default": {
        "currency": "USD",
        "payment_term": "payment",
        "document": "invoice",
        "service": "service",
        "action": "continue your business",
        "formal": True
    }
}

class ConditionalTemplateGenerator:
    """Generate conditional templates for all trades"""

    def __init__(self, output_dir: str):
        self.output_dir = Path(output_dir)
        self.routing_dir = self.output_dir / "routing_logic"
        self.templates_dir = self.output_dir / "conditional_templates"
        self.routing_dir.mkdir(parents=True, exist_ok=True)
        self.templates_dir.mkdir(parents=True, exist_ok=True)

    def parse_industries(self, industries_file: str) -> List[Dict]:
        """Parse industries.txt to extract all trades"""
        trades = []
        with open(industries_file, 'r') as f:
            content = f.read().strip()

        # Parse comma-separated trades
        trade_specs = content.split(',')
        for spec in trade_specs:
            if ':' in spec:
                code, count = spec.rsplit(':', 1)
                industry_code = code.split('.')[0]
                industry_name = industry_code.split('_')[0]
                trades.append({
                    'code': code,
                    'count': int(count),
                    'industry_code': industry_code,
                    'industry_name': industry_name
                })
        return trades

    def get_context(self, trade_code: str) -> Dict:
        """Get context for a specific trade"""
        industry = trade_code.split('_')[0].lower()
        context = TRADE_CONTEXT.get(industry, TRADE_CONTEXT['default']).copy()
        context['trade_code'] = trade_code
        context['industry'] = industry
        return context

    def generate_payment_failed_template(self, trade_code: str, context: Dict) -> Dict:
        """Generate payment failed → retry email template"""
        formal = "Dear" if context['formal'] else "Hi"
        payment_term = context['payment_term']
        document = context['document']

        return {
            "module_key": trade_code,
            "kind": "email",
            "key": "payment_failed_retry_new_card",
            "title": f"Payment Failed - {context['service'].title()} | Update Your Card",
            "body": {
                "subject": f"Payment Failed: Update Your Card for {{customer_name}}",
                "preview": f"We couldn't process your {payment_term}. Let's fix this.",
                "html": f"""<html>
<body>
<p>{formal} {{customer_name}},</p>

<p>We attempted to process your {payment_term} of <strong>{{amount}} {context['currency']}</strong> on <strong>{{date}}</strong>, but the transaction failed.</p>

<p><strong>Why This Happened:</strong></p>
<ul>
<li>Insufficient funds in your account</li>
<li>Card expired or blocked</li>
<li>Billing information mismatch</li>
</ul>

<p><strong>What You Need to Do:</strong></p>
<p>Update your payment method immediately to avoid service interruption:</p>

<p><a href="{{update_card_url}}" style="background: #007bff; color: white; padding: 12px 24px; text-decoration: none; border-radius: 4px; display: inline-block;">
Update Payment Card
</a></p>

<p>Or visit your account: <a href="{{dashboard_url}}">{{dashboard_url}}</a></p>

<p><strong>Your Service Status:</strong><br>
{{service_status}}</p>

<p>If you have questions, contact us at {{support_email}} or {{support_phone}}.</p>

<p>Best regards,<br>
The {context['service'].title()} Team</p>
</body>
</html>"""
            },
            "routing_conditions": {
                "trigger": "payment.failed",
                "filters": ["customer_active", "payment_pending"],
                "delay": "immediate",
                "max_retries": 3,
                "retry_delay_hours": 24
            }
        }

    def generate_invoice_unopened_template(self, trade_code: str, context: Dict) -> Dict:
        """Generate invoice unopened after 2 days → resend template"""
        formal = "Dear" if context['formal'] else "Hi"
        document = context['document']

        return {
            "module_key": trade_code,
            "kind": "email",
            "key": "invoice_unopened_resend",
            "title": f"{document.title()} Not Reviewed | Friendly Reminder",
            "body": {
                "subject": f"Reminder: Your {document.title()} ({{invoice_number}}) from {{company_name}}",
                "preview": f"We haven't heard from you about this {document}. Let's check in.",
                "html": f"""<html>
<body>
<p>{formal} {{customer_name}},</p>

<p>We sent you a {document.lower()} on <strong>{{sent_date}}</strong>, but we haven't seen it opened yet.</p>

<p><strong>{document.title()} Details:</strong></p>
<ul>
<li><strong>Number:</strong> {{invoice_number}}</li>
<li><strong>Amount Due:</strong> {{amount}} {context['currency']}</li>
<li><strong>Due Date:</strong> {{due_date}}</li>
<li><strong>Items/Services:</strong> {{line_items_count}} item(s)</li>
</ul>

<p><a href="{{view_invoice_url}}" style="background: #28a745; color: white; padding: 12px 24px; text-decoration: none; border-radius: 4px; display: inline-block;">
View {document.title()}
</a></p>

<p><strong>Payment Options:</strong></p>
<ul>
<li><a href="{{pay_online_url}}">Pay Online</a></li>
<li>Bank Transfer: {{bank_details}}</li>
<li>Call us: {{support_phone}}</li>
</ul>

<p>Questions about this {document}? Reply to this email or contact {{support_email}}.</p>

<p>Best regards,<br>
{context['service'].title()} Team</p>
</body>
</html>"""
            },
            "routing_conditions": {
                "trigger": "document.unopened",
                "filters": ["customer_sent_invoice", "not_opened_2_days"],
                "delay": "48 hours",
                "max_resends": 2,
                "resend_delay_hours": 24
            }
        }

    def generate_inactive_customer_template(self, trade_code: str, context: Dict) -> Dict:
        """Generate customer inactive 30 days → re-engagement template"""
        formal = "Dear" if context['formal'] else "Hi"
        action = context['action']
        service = context['service']

        return {
            "module_key": trade_code,
            "kind": "email",
            "key": "inactive_customer_reengagement",
            "title": "We Miss You | Special Offer Inside",
            "body": {
                "subject": f"{{customer_name}}, We Miss You! Special {{discount}}% Off for {{company_name}}",
                "preview": f"It's been 30 days. Here's a special offer to come back.",
                "html": f"""<html>
<body>
<p>{formal} {{customer_name}},</p>

<p>We noticed you haven't used our {service} in <strong>30 days</strong>. We'd love to see you back!</p>

<p><strong>What You've Missed:</strong></p>
<ul>
<li>{{new_features}}</li>
<li>{{improved_performance}}</li>
<li>{{customer_stories}}</li>
</ul>

<p><strong>Your Last Activity:</strong> {{last_activity_date}}</p>

<p><strong>Special Re-engagement Offer:</strong></p>
<p style="font-size: 20px; color: #d9534f; font-weight: bold;">
{{discount}}% OFF for 30 days
</p>
<p>Use code: <strong>COMEBACK{{discount}}</strong> at checkout</p>

<p><a href="{{reactivate_url}}" style="background: #d9534f; color: white; padding: 12px 24px; text-decoration: none; border-radius: 4px; display: inline-block;">
{{action_text}}
</a></p>

<p><strong>Having issues with {{service}}?</strong><br>
Our support team is here to help: {{support_email}} or {{support_phone}}</p>

<p><strong>What Changed Since You Left:</strong><br>
{{changelog_summary}}</p>

<p>See you soon,<br>
The {service.title()} Team</p>
</body>
</html>"""
            },
            "routing_conditions": {
                "trigger": "customer.inactive",
                "filters": ["customer_has_account", "inactive_30_days", "account_active"],
                "delay": "30 days",
                "max_campaigns": 1,
                "offer_valid_days": 30
            }
        }

    def generate_subscription_expiring_template(self, trade_code: str, context: Dict) -> Dict:
        """Generate subscription about to expire → renewal offer template"""
        formal = "Dear" if context['formal'] else "Hi"
        service = context['service']

        return {
            "module_key": trade_code,
            "kind": "email",
            "key": "subscription_expiring_renewal",
            "title": f"Your {service.title()} Subscription Expires Soon | Renew Now",
            "body": {
                "subject": f"{{customer_name}}, Your {{subscription_name}} Expires in {{days}} Days",
                "preview": f"Time to renew your {service} subscription.",
                "html": f"""<html>
<body>
<p>{formal} {{customer_name}},</p>

<p>Your {{subscription_name}} subscription is set to expire on <strong>{{expiration_date}}</strong> — just <strong>{{days}}</strong> days away.</p>

<p><strong>Current Subscription:</strong></p>
<ul>
<li><strong>Plan:</strong> {{plan_name}}</li>
<li><strong>Renewal Cost:</strong> {{renewal_amount}} {context['currency']}/{{billing_period}}</li>
<li><strong>Expires:</strong> {{expiration_date}}</li>
<li><strong>Included:</strong> {{features_list}}</li>
</ul>

<p><strong>What Happens if You Don't Renew:</strong></p>
<ul>
<li>Access to {{service}} will be suspended</li>
<li>Your data will be archived for {{archive_days}} days</li>
<li>All integrations will disconnect</li>
</ul>

<p><a href="{{renew_url}}" style="background: #5cb85c; color: white; padding: 12px 24px; text-decoration: none; border-radius: 4px; display: inline-block;">
Renew Now
</a></p>

<p><strong>Special Renewal Bonuses:</strong></p>
<ul>
<li>{{bonus_1}}</li>
<li>{{bonus_2}}</li>
<li>Renew for 2 years and save {{discount_2yr}}%</li>
</ul>

<p><strong>Upgrade Your Plan?</strong><br>
Check out our <a href="{{upgrade_url}}">premium plans</a> with enhanced features.</p>

<p>Need help? Contact our team: {{support_email}} or {{support_phone}}</p>

<p>Thank you for being a valued {{service}} customer,<br>
The {service.title()} Team</p>
</body>
</html>"""
            },
            "routing_conditions": {
                "trigger": "subscription.expiring_soon",
                "filters": ["subscription_active", "expiring_within_30_days"],
                "delay": "30 days before expiration",
                "follow_ups": 2,
                "followup_intervals": ["7 days before", "1 day before"],
                "auto_renew_enabled": True
            }
        }

    def generate_sms_variants(self, trade_code: str, context: Dict) -> List[Dict]:
        """Generate SMS variants for each scenario"""
        return [
            {
                "module_key": trade_code,
                "kind": "sms",
                "key": "payment_failed_retry_sms",
                "title": "Payment Failed - SMS Reminder",
                "body": f"{{customer_name}}, your {context['payment_term']} of {{amount}} {context['currency']} failed. Update card: {{short_url}} Reply STOP to opt out."
            },
            {
                "module_key": trade_code,
                "kind": "sms",
                "key": "invoice_unopened_sms",
                "title": "Invoice Unopened - SMS Reminder",
                "body": f"Hi {{customer_name}}, your {context['document']} {{invoice_number}} ({{amount}} {context['currency']}) is pending. View: {{short_url}}"
            },
            {
                "module_key": trade_code,
                "kind": "sms",
                "key": "inactive_reengagement_sms",
                "title": "Inactive Customer - SMS Re-engagement",
                "body": f"{{customer_name}}, we miss you! Get {{discount}}% off with code COMEBACK{{discount}}. {{short_url}}"
            },
            {
                "module_key": trade_code,
                "kind": "sms",
                "key": "subscription_expiring_sms",
                "title": "Subscription Expiring - SMS Reminder",
                "body": f"{{customer_name}}, your subscription expires {{days}} days! Renew now: {{short_url}}"
            }
        ]

    def generate_canned_response_templates(self, trade_code: str, context: Dict) -> List[Dict]:
        """Generate canned response templates for support"""
        return [
            {
                "module_key": trade_code,
                "kind": "canned",
                "key": "response_payment_failed",
                "title": "Payment Failed - Support Response",
                "body": f"""Thank you for contacting us. We understand your {context['payment_term']} didn't go through.

Possible reasons:
- Insufficient funds
- Card expired or blocked
- Billing info mismatch

Please {context['action']} and update your payment method. If the issue persists, we're here to help."""
            },
            {
                "module_key": trade_code,
                "kind": "canned",
                "key": "response_invoice_question",
                "title": "Invoice Question - Support Response",
                "body": f"""Thank you for reaching out about your {context['document']}.

Here's the breakdown:
- Invoice Number: {{invoice_number}}
- Amount: {{amount}}
- Due Date: {{due_date}}

You can pay online at {{payment_url}} or contact billing@company.com for details."""
            },
            {
                "module_key": trade_code,
                "kind": "canned",
                "key": "response_subscription_renewal",
                "title": "Subscription Renewal - Support Response",
                "body": f"""Thanks for your interest in renewing!

Your current plan includes:
{{features_list}}

To renew or upgrade, visit {{dashboard_url}} or reply with any questions."""
            }
        ]

    def generate_complete_template_set(self, trade_code: str, context: Dict) -> List[Dict]:
        """Generate all templates for a trade"""
        templates = []

        # Email templates
        templates.append(self.generate_payment_failed_template(trade_code, context))
        templates.append(self.generate_invoice_unopened_template(trade_code, context))
        templates.append(self.generate_inactive_customer_template(trade_code, context))
        templates.append(self.generate_subscription_expiring_template(trade_code, context))

        # SMS variants
        templates.extend(self.generate_sms_variants(trade_code, context))

        # Canned responses
        templates.extend(self.generate_canned_response_templates(trade_code, context))

        return templates

    def save_trade_templates(self, trade_code: str, templates: List[Dict]):
        """Save templates for a single trade"""
        filename = self.templates_dir / f"{trade_code}.json"
        filename.parent.mkdir(parents=True, exist_ok=True)

        with open(filename, 'w', encoding='utf-8') as f:
            json.dump(templates, f, indent=2, ensure_ascii=False)

    def generate_routing_matrix(self, trades: List[Dict]) -> Dict:
        """Generate IF/THEN routing matrix"""
        return {
            "version": "1.0.0",
            "generated": datetime.now().isoformat(),
            "total_trades": len(trades),
            "routing_scenarios": [
                {
                    "scenario": "Payment Failed",
                    "trigger": "payment.failed",
                    "if_conditions": [
                        "payment_method.status == 'declined'",
                        "customer.status == 'active'",
                        "subscription.active == true",
                        "payment.retry_count < 3"
                    ],
                    "then_actions": [
                        "SEND payment_failed_retry_new_card EMAIL",
                        "SET retry_schedule = [24h, 48h, 72h]",
                        "UPDATE customer.payment_status = 'retry_pending'",
                        "LOG payment_retry_event"
                    ],
                    "else_actions": [
                        "ESCALATE to billing_team",
                        "SUSPEND service access",
                        "SEND payment_suspension_notice EMAIL"
                    ]
                },
                {
                    "scenario": "Invoice Unopened",
                    "trigger": "document.unopened",
                    "if_conditions": [
                        "document.type == 'invoice'",
                        "document.opened == false",
                        "time.since_sent >= 48h",
                        "customer.email_enabled == true",
                        "resend_count < 2"
                    ],
                    "then_actions": [
                        "SEND invoice_unopened_resend EMAIL",
                        "SEND invoice_unopened_sms SMS",
                        "TRACK open_event",
                        "SET resend_schedule = [24h, 48h]"
                    ],
                    "else_actions": [
                        "MARK document as archived",
                        "ALLOW payment extension"
                    ]
                },
                {
                    "scenario": "Inactive Customer",
                    "trigger": "customer.inactive",
                    "if_conditions": [
                        "customer.last_activity <= 30 days ago",
                        "customer.status == 'active'",
                        "customer.account_balance == 0",
                        "reengagement_campaign_sent_this_month == false"
                    ],
                    "then_actions": [
                        "SEND inactive_customer_reengagement EMAIL",
                        "SEND inactive_reengagement_sms SMS",
                        "APPLY special_discount = {discount: 20, valid_days: 30}",
                        "TRACK reengagement_sent"
                    ],
                    "else_actions": [
                        "ADD to watchlist",
                        "SEND win_back_campaign_phase_2"
                    ]
                },
                {
                    "scenario": "Subscription Expiring",
                    "trigger": "subscription.expiring_soon",
                    "if_conditions": [
                        "subscription.status == 'active'",
                        "days_until_expiration <= 30",
                        "days_until_expiration > 0",
                        "renewal_reminder_sent == false"
                    ],
                    "then_actions": [
                        "SEND subscription_expiring_renewal EMAIL",
                        "SEND subscription_expiring_sms SMS (at 7 days)",
                        "SET followup_schedule = ['7_days_before', '1_day_before']",
                        "DISPLAY renewal_banner in dashboard"
                    ],
                    "else_actions": [
                        "SEND subscription_expired_notice EMAIL",
                        "SUSPEND service_access",
                        "ARCHIVE customer_data = {after_days: 30}"
                    ]
                }
            ],
            "template_routing": {
                "email": {
                    "payment_failed_retry_new_card": {
                        "condition": "payment.failed AND customer.active AND retries < 3",
                        "delay": "immediate",
                        "priority": "high"
                    },
                    "invoice_unopened_resend": {
                        "condition": "document.unopened AND time_since_sent >= 48h",
                        "delay": "48 hours after sent",
                        "priority": "medium"
                    },
                    "inactive_customer_reengagement": {
                        "condition": "customer.inactive >= 30 days AND no_campaigns_this_month",
                        "delay": "on day 30",
                        "priority": "medium"
                    },
                    "subscription_expiring_renewal": {
                        "condition": "subscription.expiring_soon AND days <= 30",
                        "delay": "30 days before expiration",
                        "priority": "high"
                    }
                },
                "sms": {
                    "payment_failed_retry_sms": {
                        "condition": "payment.failed AND customer.phone_enabled",
                        "delay": "2 hours after email",
                        "priority": "high"
                    },
                    "invoice_unopened_sms": {
                        "condition": "document.unopened AND time_since_sent >= 48h AND email_unopened",
                        "delay": "24 hours after first email",
                        "priority": "medium"
                    },
                    "inactive_reengagement_sms": {
                        "condition": "customer.inactive >= 30 days AND phone_enabled",
                        "delay": "same day as email",
                        "priority": "medium"
                    },
                    "subscription_expiring_sms": {
                        "condition": "subscription.expiring_soon AND days <= 7",
                        "delay": "7 days before expiration",
                        "priority": "high"
                    }
                },
                "canned": {
                    "response_payment_failed": {
                        "trigger": "customer_inquiry: payment",
                        "condition": "support_ticket AND topic:payment_issue",
                        "template_key": "payment_failed"
                    },
                    "response_invoice_question": {
                        "trigger": "customer_inquiry: billing",
                        "condition": "support_ticket AND topic:invoice_inquiry",
                        "template_key": "invoice_question"
                    },
                    "response_subscription_renewal": {
                        "trigger": "customer_inquiry: renewal",
                        "condition": "support_ticket AND topic:subscription_renewal",
                        "template_key": "subscription_renewal"
                    }
                }
            },
            "escalation_rules": {
                "payment_failed": {
                    "escalate_if": "retries >= 3",
                    "to": "collections_team",
                    "template": "payment_suspension_notice"
                },
                "invoice_unopened": {
                    "escalate_if": "resends >= 2 AND not_opened",
                    "to": "accounting_team",
                    "template": "invoice_overdue_notice"
                },
                "inactive_customer": {
                    "escalate_if": "inactive >= 60 days AND no_engagement",
                    "to": "retention_team",
                    "template": "win_back_campaign_phase_2"
                },
                "subscription_expiring": {
                    "escalate_if": "expired AND not_renewed",
                    "to": "renewal_team",
                    "template": "subscription_expired_notice"
                }
            }
        }

    def generate_routing_docs(self, routing_matrix: Dict):
        """Generate human-readable routing logic documentation"""
        doc = f"""# Conditional Template Routing System
Generated: {datetime.now().strftime('%Y-%m-%d %H:%M:%S')}
Total Trades: {routing_matrix['total_trades']}

## Overview

This routing system manages conditional template delivery across {routing_matrix['total_trades']} trades.
Four core scenarios trigger automated customer communications:

1. **Payment Failed** → Retry email with new card
2. **Invoice Unopened** → Resend reminder after 2 days
3. **Inactive Customer** → Re-engagement offer after 30 days
4. **Subscription Expiring** → Renewal offer within 30 days of expiration

## Routing Scenarios

"""

        for scenario in routing_matrix['routing_scenarios']:
            doc += f"""### {scenario['scenario']}

**Trigger:** `{scenario['trigger']}`

**IF Conditions:**
"""
            for condition in scenario['if_conditions']:
                doc += f"- `{condition}`\n"

            doc += "\n**THEN Actions:**\n"
            for action in scenario['then_actions']:
                doc += f"- {action}\n"

            doc += "\n**ELSE Actions (if conditions not met):**\n"
            for action in scenario['else_actions']:
                doc += f"- {action}\n"

            doc += "\n---\n\n"

        doc += """## Template Routing Details

### Email Templates

"""
        for key, config in routing_matrix['template_routing']['email'].items():
            doc += f"""**{key}**
- Condition: `{config['condition']}`
- Delay: {config['delay']}
- Priority: {config['priority']}

"""

        doc += """### SMS Templates

"""
        for key, config in routing_matrix['template_routing']['sms'].items():
            doc += f"""**{key}**
- Condition: `{config['condition']}`
- Delay: {config['delay']}
- Priority: {config['priority']}

"""

        doc += """## Escalation Rules

"""
        for scenario, rules in routing_matrix['escalation_rules'].items():
            doc += f"""**{scenario}**
- Escalate if: `{rules['escalate_if']}`
- Escalate to: {rules['to']}
- Template: {rules['template']}

"""

        return doc

    def generate_summary_report(self, trades: List[Dict], templates_created: int):
        """Generate summary report"""
        industries = {}
        for trade in trades:
            ind = trade['industry_name']
            if ind not in industries:
                industries[ind] = {'count': 0, 'trades': []}
            industries[ind]['count'] += 1
            industries[ind]['trades'].append(trade['code'])

        report = {
            "timestamp": datetime.now().isoformat(),
            "status": "GENERATION_COMPLETE",
            "summary": {
                "total_trades": len(trades),
                "templates_per_trade": 11,  # 4 email + 4 sms + 3 canned
                "total_templates_created": templates_created,
                "industries": len(industries),
                "scenarios": 4
            },
            "industry_breakdown": industries,
            "scenarios": [
                {
                    "name": "Payment Failed",
                    "templates_per_trade": 2,
                    "formats": ["email", "sms"]
                },
                {
                    "name": "Invoice Unopened",
                    "templates_per_trade": 3,
                    "formats": ["email", "sms", "canned"]
                },
                {
                    "name": "Inactive Customer",
                    "templates_per_trade": 3,
                    "formats": ["email", "sms", "canned"]
                },
                {
                    "name": "Subscription Expiring",
                    "templates_per_trade": 3,
                    "formats": ["email", "sms", "canned"]
                }
            ]
        }
        return report

    def run(self, industries_file: str):
        """Main execution"""
        print(f"[*] Parsing industries from {industries_file}...")
        trades = self.parse_industries(industries_file)
        print(f"[+] Found {len(trades)} trades")

        print(f"\n[*] Generating conditional templates for each trade...")
        templates_created = 0

        for i, trade in enumerate(trades):
            trade_code = trade['code']
            context = self.get_context(trade_code)
            templates = self.generate_complete_template_set(trade_code, context)
            self.save_trade_templates(trade_code, templates)
            templates_created += len(templates)

            if (i + 1) % 50 == 0:
                print(f"  [{i + 1}/{len(trades)}] Generated templates for {trade_code}")

        print(f"[+] Created {templates_created} total templates across {len(trades)} trades")

        print(f"\n[*] Generating routing logic documentation...")
        routing_matrix = self.generate_routing_matrix(trades)
        routing_docs = self.generate_routing_docs(routing_matrix)

        # Save routing matrix
        routing_file = self.routing_dir / "routing_matrix.json"
        with open(routing_file, 'w') as f:
            json.dump(routing_matrix, f, indent=2)

        # Save routing docs
        docs_file = self.routing_dir / "ROUTING_LOGIC_IF_THEN.md"
        with open(docs_file, 'w', encoding='utf-8') as f:
            f.write(routing_docs)

        print(f"[+] Routing matrix saved to {routing_file}")
        print(f"[+] Routing documentation saved to {docs_file}")

        # Generate summary report
        summary_report = self.generate_summary_report(trades, templates_created)
        summary_file = self.output_dir / "CONDITIONAL_TEMPLATES_SUMMARY.json"
        with open(summary_file, 'w') as f:
            json.dump(summary_report, f, indent=2)

        print(f"[+] Summary report saved to {summary_file}")

        return summary_report


def main():
    output_dir = "/c/Users/usman/Documents/multi-saas-production/scripts/trade-templates-written"

    # Try current directory first, then absolute path
    industries_file = "industries.txt"
    if not os.path.exists(industries_file):
        industries_file = f"{output_dir}/industries.txt"

    if not os.path.exists(industries_file):
        print(f"Error: industries.txt not found")
        return

    generator = ConditionalTemplateGenerator(output_dir)
    report = generator.run(industries_file)

    print(f"\n{'='*80}")
    print("CONDITIONAL TEMPLATE SYSTEM GENERATION COMPLETE")
    print(f"{'='*80}")
    print(f"Total Trades: {report['summary']['total_trades']}")
    print(f"Total Templates Created: {report['summary']['total_templates_created']}")
    print(f"Industries Covered: {report['summary']['industries']}")
    print(f"\nOutput Directory: {output_dir}")
    print(f"- Templates: {output_dir}/conditional_templates/")
    print(f"- Routing Logic: {output_dir}/routing_logic/")
    print(f"- Summary Report: {output_dir}/CONDITIONAL_TEMPLATES_SUMMARY.json")


if __name__ == "__main__":
    main()
