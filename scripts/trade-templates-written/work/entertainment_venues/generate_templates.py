#!/usr/bin/env python3
"""Generate templates for multiple trades"""
import json
import os
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
BASE = os.path.dirname(os.path.dirname(HERE))

def load_input(code):
    """Load input JSON for a trade"""
    path = os.path.join(BASE, 'in', code + '.json')
    with open(path, encoding='utf-8') as f:
        return json.load(f)

def load_template(code):
    """Load output template for a trade"""
    path = os.path.join(BASE, 'out', code + '.json')
    try:
        with open(path, encoding='utf-8') as f:
            return json.load(f)
    except FileNotFoundError:
        return None

def adapt_template(src_template, in_data, business_name, greeting_text):
    """Adapt templates from one trade to another"""
    out = []

    # Map input keys
    in_map = {r['key']: r for r in in_data}

    for item in src_template:
        key = item['key']
        if key not in in_map:
            continue

        # Copy the structure
        new_item = {
            'module_key': item['module_key'],
            'kind': item['kind'],
            'key': item['key'],
            'title': item['title'],  # Will customize per trade
            'body': {}
        }

        # Copy and customize the body
        body = item.get('body', {})
        new_body = {}

        if 'subject' in body:
            new_body['subject'] = body['subject']
        if 'body' in body:
            new_body['body'] = body['body']
        if 'replies' in body:
            new_body['replies'] = body['replies']

        new_item['body'] = new_body
        out.append(new_item)

    return out

if __name__ == '__main__':
    if len(sys.argv) < 2:
        print("Usage: python generate_templates.py <target_code>")
        sys.exit(1)

    target_code = sys.argv[1]
    in_data = load_input(target_code)

    # Use bowling centers as base template
    base_code = 'hospitality_18.entertainment_recreation.bowling_centers'
    base_template = load_template(base_code)

    if not base_template:
        print(f"Cannot load base template {base_code}")
        sys.exit(1)

    adapted = adapt_template(base_template, in_data, "Cinema", "movie night")

    out_path = os.path.join(BASE, 'out', target_code + '.json')
    with open(out_path, 'w', encoding='utf-8') as f:
        json.dump(adapted, f, indent=1, ensure_ascii=False)

    print(f"Generated {target_code} with {len(adapted)} templates")
