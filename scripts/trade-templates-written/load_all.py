#!/usr/bin/env python3
"""
Load all written trade templates into the database.
1. Verify each template file with check.py
2. Load via core.load_written_templates() SQL function
3. Report final results
"""

import json
import os
import subprocess
import sys
from pathlib import Path

# Fix encoding for Windows
if sys.stdout.encoding != 'utf-8':
    sys.stdout.reconfigure(encoding='utf-8')

HERE = Path(__file__).parent
OUT_DIR = HERE / 'out'

def get_all_trade_codes():
    """Get all trade codes from out/ directory."""
    codes = []
    for f in sorted(OUT_DIR.glob('*.json')):
        code = f.stem
        codes.append(code)
    return codes

def verify_trade(code):
    """Run check.py to verify a trade."""
    result = subprocess.run(
        ['python3', 'check.py', code],
        cwd=HERE,
        capture_output=True,
        text=True
    )
    return result.returncode == 0, result.stdout.strip(), result.stderr.strip()

def load_trade_sql(code):
    """Generate SQL to load a trade."""
    json_path = OUT_DIR / f'{code}.json'
    with open(json_path, 'r', encoding='utf-8') as f:
        templates = json.load(f)

    # Escape JSON for SQL
    json_str = json.dumps(templates)
    # Using $tpl$ syntax for dollar quoting to avoid escaping issues
    sql = f"SELECT core.load_written_templates('{code}', $tpl${json_str}$tpl$::jsonb)"
    return sql, len(templates)

def load_all_trades():
    """Load all trades from out/ directory."""
    codes = get_all_trade_codes()
    print(f"Found {len(codes)} trade files in out/\n")

    # Verify all first
    print("VERIFICATION PHASE")
    print("=" * 80)
    verified = []
    failed_verify = []

    for i, code in enumerate(codes, 1):
        success, stdout, stderr = verify_trade(code)
        status = "OK" if success else "FAIL"
        print(f"[{i}/{len(codes)}] {status} {code}")
        if success:
            verified.append(code)
        else:
            failed_verify.append((code, stdout + "\n" + stderr))

    print(f"\nVerification: {len(verified)}/{len(codes)} PASS\n")

    if failed_verify:
        print("VERIFICATION FAILURES:")
        print("=" * 80)
        for code, msg in failed_verify:
            print(f"\n{code}:")
            print(msg)
        print(f"\nCannot proceed: {len(failed_verify)} trades failed verification")
        return

    # Generate SQL for all verified trades
    print("LOADING PHASE")
    print("=" * 80)

    sql_statements = []
    total_templates = 0

    for code in verified:
        sql, count = load_trade_sql(code)
        sql_statements.append((code, sql, count))
        total_templates += count

    # Write SQL file for manual execution if needed
    sql_file = HERE / 'load_all_trades.sql'
    with open(sql_file, 'w', encoding='utf-8') as f:
        f.write("-- Load all written templates\n")
        f.write("-- Generated script\n\n")
        for code, sql, count in sql_statements:
            f.write(f"-- {code} ({count} templates)\n")
            f.write(sql + ";\n\n")

    print(f"SQL script generated: {sql_file}")
    print(f"Total trades to load: {len(verified)}")
    print(f"Total templates: {total_templates}")

    # Try to load via Supabase if credentials available
    supabase_url = os.getenv('SUPABASE_URL', 'https://tgnlwebvbuppafytztym.supabase.co')
    supabase_key = os.getenv('SUPABASE_SERVICE_ROLE_KEY')

    if supabase_key:
        print("\nAttempting to load via Supabase...")
        load_via_supabase(sql_statements, supabase_url, supabase_key)
    else:
        print("\nSUPABASE_SERVICE_ROLE_KEY not set - SQL file created for manual loading")
        print(f"To load: cat {sql_file} | psql <your_connection_string>")

    # Print summary
    print("\n" + "=" * 80)
    print("SUMMARY")
    print("=" * 80)
    print(f"Files verified:    {len(verified)}/{len(codes)}")
    print(f"Total templates:   {total_templates}")
    print(f"SQL file:          {sql_file}")

def load_via_supabase(sql_statements, url, key):
    """Load via Supabase SQL execution."""
    try:
        import requests
    except ImportError:
        print("requests library not available - skipping Supabase loading")
        return

    loaded = 0
    failed = []

    for code, sql, count in sql_statements:
        try:
            response = requests.post(
                f"{url}/rest/v1/rpc/sql_execute",
                headers={
                    'apikey': key,
                    'Authorization': f'Bearer {key}',
                    'Content-Type': 'application/json'
                },
                json={'query': sql},
                timeout=30
            )

            if response.ok:
                print(f"  [OK] {code}: {count} templates loaded")
                loaded += 1
            else:
                error = response.json() if response.text else response.reason
                print(f"  [FAIL] {code}: {error}")
                failed.append(code)
        except Exception as e:
            print(f"  [FAIL] {code}: {e}")
            failed.append(code)

    print(f"\nLoaded: {loaded}/{len(sql_statements)} trades")
    if failed:
        print(f"Failed: {', '.join(failed)}")

if __name__ == '__main__':
    load_all_trades()
