#!/usr/bin/env python3
"""Helper script to write and validate templates"""
import json
import sys
import os

HERE = os.path.dirname(os.path.abspath(__file__))
BASE = os.path.dirname(os.path.dirname(HERE))

def load_input(code):
    """Load input JSON for a trade"""
    path = os.path.join(BASE, 'in', code + '.json')
    with open(path, encoding='utf-8') as f:
        return json.load(f)

def show_template(item, indent=0):
    """Pretty print a template"""
    prefix = "  " * indent
    print(f"{prefix}{item['module_key']:10} {item['kind']:8} {item['key']:25} {item['title']}")
    body = item.get('body', {})
    if 'subject' in body:
        print(f"{prefix}  Subject: {body['subject'][:60]}...")
    if 'body' in body:
        lines = body['body'].split('\n')
        print(f"{prefix}  Body: {lines[0][:60]}...")
    if 'replies' in body:
        print(f"{prefix}  Replies: {len(body['replies'])} canned responses")

def main():
    if len(sys.argv) < 2:
        print("Usage: python write_templates.py <code>")
        sys.exit(1)

    code = sys.argv[1]
    templates = load_input(code)

    print(f"\n=== Templates for {code} ===\n")
    for i, item in enumerate(templates):
        print(f"[{i}] {item['module_key']} / {item['kind']} / {item['key']}")
        show_template(item, 1)
        print()

if __name__ == '__main__':
    main()
