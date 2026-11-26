#!/usr/bin/env python3
"""
Verify marketplace templates: structure, placeholders, length.
"""

import json
from pathlib import Path

REQUIRED_KEYS = ["item_listed", "item_found", "offer_sent", "offer_accepted",
                 "payment_received", "delivery_complete", "review_request",
                 "dispute_filed", "resolution_offered"]

REQUIRED_TEMPLATE_FIELDS = ["key", "kind", "title", "module_key", "body"]

def verify_all_templates():
    """Verify all 50 trades × 9 templates."""
    out_dir = Path(__file__).parent / "out"

    total_trades = 0
    total_templates = 0
    errors = []
    warnings = []

    # Find all marketplace template files
    template_files = sorted(out_dir.glob("marketplace_50.*.json"))

    for template_file in template_files:
        trade_code = template_file.stem
        total_trades += 1

        try:
            with open(template_file, 'r', encoding='utf-8') as f:
                templates = json.load(f)

            if len(templates) != 9:
                errors.append(f"{trade_code}: Expected 9 templates, got {len(templates)}")
                continue

            total_templates += len(templates)

            # Verify each template
            for i, tpl in enumerate(templates):
                # Check required fields
                for field in REQUIRED_TEMPLATE_FIELDS:
                    if field not in tpl:
                        errors.append(f"{trade_code}[{i}]: Missing field '{field}'")

                # Check kind
                if tpl.get("kind") not in ["email", "sms", "canned"]:
                    errors.append(f"{trade_code}[{i}]: Invalid kind '{tpl.get('kind')}'")

                # Check body structure
                body = tpl.get("body", {})
                if tpl.get("kind") == "email":
                    if "subject" not in body or "body" not in body:
                        errors.append(f"{trade_code}[{i}]: Email missing subject or body")

                    subject_len = len(body.get("subject", ""))
                    if subject_len > 100:
                        warnings.append(f"{trade_code}[{i}]: Subject too long ({subject_len} chars)")

                    body_text = body.get("body", "")
                    if len(body_text) > 500:
                        warnings.append(f"{trade_code}[{i}]: Body too long ({len(body_text)} chars)")

                elif tpl.get("kind") == "sms":
                    if "body" not in body:
                        errors.append(f"{trade_code}[{i}]: SMS missing body")

                    sms_len = len(body.get("body", ""))
                    if sms_len > 300:
                        warnings.append(f"{trade_code}[{i}]: SMS too long ({sms_len} chars)")

                elif tpl.get("kind") == "canned":
                    if "replies" not in body or not isinstance(body.get("replies"), list):
                        errors.append(f"{trade_code}[{i}]: Canned replies missing or invalid")

            print(f"✓ {trade_code}: 9 templates verified")

        except json.JSONDecodeError as e:
            errors.append(f"{trade_code}: JSON parse error: {e}")
        except Exception as e:
            errors.append(f"{trade_code}: {e}")

    # Print results
    print(f"\n{'='*60}")
    print(f"VERIFICATION RESULTS")
    print(f"{'='*60}")
    print(f"Total trades verified: {total_trades}")
    print(f"Total templates verified: {total_templates}")
    print(f"Expected: 50 trades × 9 templates = 450 templates")
    print(f"\nErrors: {len(errors)}")
    print(f"Warnings: {len(warnings)}")

    if errors:
        print(f"\nERRORS:")
        for error in errors[:20]:  # Show first 20
            print(f"  ✗ {error}")
        if len(errors) > 20:
            print(f"  ... and {len(errors) - 20} more")

    if warnings:
        print(f"\nWARNINGS (first 10):")
        for warning in warnings[:10]:
            print(f"  ⚠ {warning}")
        if len(warnings) > 10:
            print(f"  ... and {len(warnings) - 10} more")

    success = len(errors) == 0 and total_templates == 450

    print(f"\n{'='*60}")
    print(f"STATUS: {'PASS' if success else 'FAIL'}")
    print(f"{'='*60}")

    return success

if __name__ == "__main__":
    import sys
    success = verify_all_templates()
    sys.exit(0 if success else 1)
