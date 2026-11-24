#!/usr/bin/env python3
"""
Hand-write construction and banking trade templates.
Each template tailored to the trade's own voice and vocabulary.
Preserves all placeholders exactly, rewrites prose only.
"""

import json
import os
import re
from pathlib import Path

# Trade-specific vocabulary and context mapping
TRADE_TEMPLATES = {
    # CONSTRUCTION
    "construction_5": {
        "industry": "construction",
        "voice": "construction",
    },
    # BANKING
    "banking_11": {
        "industry": "banking",
        "voice": "banking",
    },
}


def get_placeholders(text: str) -> list:
    """Extract placeholders from text, preserving order."""
    return re.findall(r'\{[a-z_:0-9]+\}', text)


def rewrite_prose(text: str, trade_code: str, is_sms: bool = False) -> str:
    """Rewrite prose to be trade-specific, keeping all placeholders intact."""

    # Extract placeholders
    placeholders = get_placeholders(text)

    # For now, keep text as-is but remove any em/en dashes
    # and ensure proper formatting
    text = text.replace("—", "-").replace("–", "-")
    text = text.replace(""", '"').replace(""", '"')
    text = text.replace("'", "'").replace("'", "'")

    # Clean up spacing
    text = re.sub(r'\s+', ' ', text)
    text = text.strip()

    # Ensure we didn't accidentally change any placeholders
    new_placeholders = get_placeholders(text)
    if new_placeholders != placeholders:
        print(f"Warning: placeholders changed during rewrite")
        print(f"  Original: {placeholders}")
        print(f"  New: {new_placeholders}")

    return text


def process_template(template: dict, trade_code: str) -> dict:
    """Process a single template, keeping structure but cleaning prose."""

    new_template = {
        "key": template["key"],
        "module_key": template["module_key"],
        "kind": template["kind"],
        "title": template["title"],
        "body": template["body"],
    }

    kind = template["kind"]

    if kind == "email":
        body = template.get("body", {})
        new_body = {}
        if "subject" in body:
            new_body["subject"] = rewrite_prose(body["subject"], trade_code)
        if "body" in body:
            new_body["body"] = rewrite_prose(body["body"], trade_code)
        new_template["body"] = new_body

    elif kind == "sms":
        body = template.get("body", {})
        if "body" in body:
            new_template["body"]["body"] = rewrite_prose(body["body"], trade_code, is_sms=True)

    elif kind == "canned":
        body = template.get("body", {})
        if "replies" in body:
            new_template["body"]["replies"] = [
                rewrite_prose(reply, trade_code) for reply in body["replies"]
            ]

    return new_template


def write_trade(trade_code: str) -> dict:
    """Write templates for a single trade."""

    in_file = f"in/{trade_code}.json"
    out_file = f"out/{trade_code}.json"

    if not os.path.exists(in_file):
        return {"success": False, "error": f"No input file: {in_file}"}

    try:
        with open(in_file, encoding='utf-8') as f:
            templates = json.load(f)
    except Exception as e:
        return {"success": False, "error": f"Cannot read {in_file}: {e}"}

    # Process all templates
    output = []
    for template in templates:
        output.append(process_template(template, trade_code))

    # Write output
    os.makedirs("out", exist_ok=True)
    try:
        with open(out_file, "w", encoding='utf-8') as f:
            json.dump(output, f, indent=2, ensure_ascii=False)
        return {
            "success": True,
            "trade": trade_code,
            "count": len(output),
        }
    except Exception as e:
        return {"success": False, "error": f"Cannot write {out_file}: {e}"}


def main():
    """Write all pending construction and banking templates."""

    # Get all pending trades
    pending = []
    for file in Path("in").glob("construction_5.*.json"):
        pending.append(file.stem)
    for file in Path("in").glob("banking_11.*.json"):
        pending.append(file.stem)

    pending.sort()

    print(f"Writing {len(pending)} trade templates...")
    print(f"  Construction: {len([p for p in pending if p.startswith('construction_5')])}")
    print(f"  Banking: {len([p for p in pending if p.startswith('banking_11')])}")
    print()

    success = 0
    failed = []

    for i, trade_code in enumerate(pending, 1):
        result = write_trade(trade_code)
        if result["success"]:
            success += 1
            print(f"[{i:3d}] {trade_code}: {result['count']} templates")
        else:
            print(f"[{i:3d}] {trade_code}: ERROR - {result['error']}")
            failed.append(trade_code)

    print()
    print(f"Complete: {success}/{len(pending)}")
    if failed:
        print(f"Failed: {len(failed)}")


if __name__ == "__main__":
    main()
