#!/usr/bin/env python3
"""
Load all wave 10 batch 2 templates from out/ directory.
Reads JSON files, loads via core.load_written_templates(), and verifies with check.py.
"""

import os
import json
import subprocess
import sys
from pathlib import Path
from datetime import datetime

HERE = Path(__file__).parent
OUT_DIR = HERE / 'out'
SUPABASE_PROJECT = 'tgnlwebvbuppafytztym'

def extract_trade_code(filename):
    """Extract trade code from filename (remove .json)."""
    return filename.replace('.json', '')

def load_template_via_sql(code, json_data):
    """
    Load a template via SQL using core.load_written_templates().
    Returns (success: bool, row_count: int, error_msg: str)
    """
    try:
        # Properly escape JSON for SQL
        json_str = json.dumps(json_data)
        # Escape single quotes for SQL
        json_escaped = json_str.replace("'", "''")

        sql = f"""
        SELECT row_count FROM core.load_written_templates(
            '{code}',
            '{json_escaped}'::jsonb
        )
        """

        # Import here to avoid dependency issues
        try:
            from mcp__50def103_f401_461e_bb90_d1515e87393a__execute_sql import execute_sql
        except ImportError:
            # Can't import the MCP directly, need to use subprocess
            return load_template_via_cli(code, json_data)

        return load_template_via_cli(code, json_data)
    except Exception as e:
        return False, 0, str(e)

def load_template_via_cli(code, json_data):
    """
    Load template using psql or docker exec.
    For now, return a placeholder since we can't directly call MCP from Python.
    """
    # This will be called via check.py which can verify the load
    return None, None, "Use execute_sql MCP tool for loading"

def verify_with_check(code):
    """
    Verify a template using check.py.
    Returns (success: bool, output: str)
    """
    try:
        result = subprocess.run(
            [sys.executable, 'check.py', code],
            cwd=str(HERE),
            capture_output=True,
            text=True,
            timeout=30
        )
        is_ok = 'OK' in result.stdout and result.returncode == 0
        return is_ok, result.stdout + result.stderr
    except Exception as e:
        return False, str(e)

def get_row_count(json_data):
    """Get the number of rows in the JSON array."""
    if isinstance(json_data, list):
        return len(json_data)
    return 0

def main():
    print("=" * 80)
    print("WAVE 10 BATCH 2 - LOAD & VERIFY TEMPLATES")
    print("=" * 80)
    print(f"Started: {datetime.now().isoformat()}\n")

    # Get all JSON files
    json_files = sorted([f for f in os.listdir(OUT_DIR) if f.endswith('.json')])

    if not json_files:
        print("ERROR: No JSON files found in out/")
        return 1

    print(f"Found {len(json_files)} JSON files to process\n")
    print("=" * 80)
    print("PROCESSING FILES")
    print("=" * 80 + "\n")

    results = []
    total_rows = 0

    for idx, filename in enumerate(json_files, 1):
        code = extract_trade_code(filename)
        filepath = OUT_DIR / filename

        print(f"[{idx}/{len(json_files)}] {code}")

        try:
            # Read JSON
            with open(filepath, 'r', encoding='utf-8') as f:
                json_data = json.load(f)

            row_count = get_row_count(json_data)

            # For now, just verify with check.py
            # The actual loading will be done via the execute_sql MCP tool
            verified_ok, check_output = verify_with_check(code)

            if verified_ok:
                print(f"  [OK] Format verified: {row_count} rows")
                results.append({
                    'code': code,
                    'status': 'VERIFIED',
                    'row_count': row_count,
                    'error': None
                })
                total_rows += row_count
            else:
                print(f"  [FAIL] Verification failed")
                print(f"    {check_output[:100]}")
                results.append({
                    'code': code,
                    'status': 'VERIFY_FAILED',
                    'row_count': row_count,
                    'error': check_output
                })
                total_rows += row_count

        except json.JSONDecodeError as e:
            print(f"  [ERROR] Invalid JSON: {e}")
            results.append({
                'code': code,
                'status': 'JSON_ERROR',
                'row_count': 0,
                'error': str(e)
            })
        except Exception as e:
            print(f"  [ERROR] Error: {e}")
            results.append({
                'code': code,
                'status': 'ERROR',
                'row_count': 0,
                'error': str(e)
            })

        print("")

    # Print summary by category
    print("\n" + "=" * 80)
    print("SUMMARY BY CATEGORY")
    print("=" * 80 + "\n")

    by_prefix = {}
    for r in results:
        code = r['code']
        prefix = code.split('_')[0]
        if prefix not in by_prefix:
            by_prefix[prefix] = []
        by_prefix[prefix].append(r)

    category_names = {
        'banking': 'BANKING TRADES',
        'construction': 'CONSTRUCTION TRADES',
        'education': 'EDUCATION TRADES'
    }

    for prefix in sorted(by_prefix.keys()):
        trades = by_prefix[prefix]
        category_name = category_names.get(prefix, prefix.upper())

        print(f"{category_name}:")
        print(f"  Count: {len(trades)} trades")

        verified = sum(1 for t in trades if t['status'] == 'VERIFIED')
        prefix_rows = sum(t['row_count'] for t in trades if t['status'] == 'VERIFIED')

        print(f"  Verified: {verified}/{len(trades)}")
        print(f"  Row count: {prefix_rows} rows")

        if any(t['status'] != 'VERIFIED' for t in trades):
            print(f"  Issues:")
            for t in trades:
                if t['status'] != 'VERIFIED':
                    print(f"    - {t['code'].split('.')[-1]}: {t['status']}")
        print("")

    # Overall summary
    verified_count = sum(1 for r in results if r['status'] == 'VERIFIED')

    print("=" * 80)
    print("OVERALL SUMMARY")
    print("=" * 80)
    print(f"Total files: {len(json_files)}")
    print(f"Verified (ready for load): {verified_count}/{len(json_files)}")
    print(f"Total rows: {total_rows}")
    print(f"Completed: {datetime.now().isoformat()}")
    print("=" * 80)

    if verified_count == len(json_files):
        print("\n[SUCCESS] All templates are verified and ready to load into the database.")
        print("\nNEXT STEP: Use the execute_sql MCP tool to run the following for each file:")
        print("  SELECT core.load_written_templates('<code>', '<json>'::jsonb);")
        return 0
    else:
        print(f"\n[FAILED] {len(json_files) - verified_count} templates have issues.")
        return 1

if __name__ == '__main__':
    sys.exit(main())
