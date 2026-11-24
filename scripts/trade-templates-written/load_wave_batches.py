#!/usr/bin/env python3
"""
Load specific wave batches:
- Wave 9 Batch C: government_23 (27 trades)
- Wave 9 Batch B: healthcare_13 (remaining)
- Wave 10 Batch 1: education_14 + banking_11

Verifies with check.py and reports final row counts and hashes.
"""

import json
import os
import subprocess
import sys
from pathlib import Path
from collections import defaultdict

# Fix encoding for Windows
if sys.stdout.encoding != 'utf-8':
    sys.stdout.reconfigure(encoding='utf-8')

HERE = Path(__file__).parent
OUT_DIR = HERE / 'out'

WAVE_BATCHES = {
    'wave9_batch_c': {
        'name': 'Wave 9 Batch C: Government',
        'prefix': 'government_23',
        'expected_count': 27,
    },
    'wave9_batch_b': {
        'name': 'Wave 9 Batch B: Healthcare',
        'prefix': 'healthcare_13',
        'expected_count': 73,  # approximate
    },
    'wave10_batch1': {
        'name': 'Wave 10 Batch 1: Education + Banking',
        'prefixes': ['education_14', 'banking_11'],
        'expected_count': 67,  # 12 education + 55 banking
    },
}

def get_trades_by_batch():
    """Get all trade codes from out/ directory, grouped by batch."""
    batches = defaultdict(list)

    for f in sorted(OUT_DIR.glob('*.json')):
        code = f.stem

        if code.startswith('government_23'):
            batches['wave9_batch_c'].append(code)
        elif code.startswith('healthcare_13'):
            batches['wave9_batch_b'].append(code)
        elif code.startswith('education_14'):
            batches['wave10_batch1'].append(code)
        elif code.startswith('banking_11'):
            batches['wave10_batch1'].append(code)

    return batches

def verify_trade(code):
    """Run check.py to verify a trade."""
    result = subprocess.run(
        ['python3', 'check.py', code],
        cwd=HERE,
        capture_output=True,
        text=True
    )
    return result.returncode == 0, result.stdout.strip(), result.stderr.strip()

def get_trade_hash(code):
    """Get hash of trade output file."""
    json_path = OUT_DIR / f'{code}.json'
    with open(json_path, 'rb') as f:
        content = f.read()
    # Simple hash
    return f"{hash(content) & 0xffffffff:08x}"

def get_row_count(code):
    """Count rows in a trade JSON file."""
    json_path = OUT_DIR / f'{code}.json'
    with open(json_path, 'r', encoding='utf-8') as f:
        templates = json.load(f)
    return len(templates) if isinstance(templates, list) else 1

def load_trade_sql(code):
    """Generate SQL to load a trade."""
    json_path = OUT_DIR / f'{code}.json'
    with open(json_path, 'r', encoding='utf-8') as f:
        templates = json.load(f)

    json_str = json.dumps(templates)
    sql = f"SELECT core.load_written_templates('{code}', $tpl${json_str}$tpl$::jsonb)"
    return sql, len(templates)

def load_batches():
    """Load specified wave batches."""
    batches = get_trades_by_batch()

    print("=" * 100)
    print("WAVE BATCH LOADER - STATUS AND AVAILABILITY")
    print("=" * 100)

    # First report what's available
    print("\nAVAILABLE TEMPLATES IN out/ DIRECTORY:\n")

    for batch_key, batch_info in WAVE_BATCHES.items():
        trades = batches.get(batch_key, [])
        name = batch_info['name']
        expected = batch_info.get('expected_count', 'unknown')

        status = "READY" if trades else "PENDING"
        print(f"  {status}: {name}")
        print(f"           Expected: {expected}, Available: {len(trades)}")
        if trades:
            print(f"           Trades: {', '.join([t.split('.')[-1] for t in trades[:3]])}")
            if len(trades) > 3:
                print(f"                   ... and {len(trades)-3} more")
        print()

    print("=" * 100)
    print("VERIFICATION PHASE")
    print("=" * 100)

    # Verify all available trades
    all_verified = []
    all_failed = []
    all_rows = 0
    all_hashes = {}

    total_trades = sum(len(trades) for trades in batches.values())
    print(f"\nFound {total_trades} total trade templates ready to load\n")

    for batch_key in WAVE_BATCHES.keys():
        trades = batches.get(batch_key, [])
        if not trades:
            continue

        print(f"{WAVE_BATCHES[batch_key]['name']}:")
        print("-" * 100)

        batch_verified = []
        batch_failed = []
        batch_rows = 0

        for i, code in enumerate(trades, 1):
            success, stdout, stderr = verify_trade(code)
            status = "OK" if success else "FAIL"
            rows = get_row_count(code)
            hash_val = get_trade_hash(code)

            print(f"  [{i}/{len(trades)}] {status} {code}: {rows} rows (hash: {hash_val})")

            if success:
                batch_verified.append(code)
                all_verified.append(code)
                all_rows += rows
                all_hashes[code] = hash_val
                batch_rows += rows
            else:
                batch_failed.append((code, stdout + "\n" + stderr))
                all_failed.append((code, stdout + "\n" + stderr))

        print(f"  Batch: {len(batch_verified)}/{len(trades)} verified, {batch_rows} total rows\n")

    print("=" * 100)
    print("VERIFICATION SUMMARY")
    print("=" * 100)
    print(f"Total verified: {len(all_verified)} trades")
    print(f"Total rows: {all_rows}")
    print(f"Failed verification: {len(all_failed)} trades")

    if all_failed:
        print("\nFAILED TRADES:")
        for code, msg in all_failed:
            print(f"\n  {code}:")
            for line in msg.split('\n')[:3]:  # First 3 lines of error
                print(f"    {line}")
            if len(msg.split('\n')) > 3:
                print(f"    ... ({len(msg.split('\n'))-3} more lines)")

    if not all_verified:
        print("\nNo trades to load. Exiting.")
        return

    print("\n" + "=" * 100)
    print("SQL GENERATION PHASE")
    print("=" * 100)

    # Generate SQL file
    sql_statements = []

    for code in all_verified:
        sql, count = load_trade_sql(code)
        sql_statements.append((code, sql, count))

    sql_file = HERE / 'load_wave_batches.sql'
    with open(sql_file, 'w', encoding='utf-8') as f:
        f.write("-- Load wave batches: Wave 9 Batch B/C + Wave 10 Batch 1\n")
        f.write("-- Generated by load_wave_batches.py\n\n")
        for code, sql, count in sql_statements:
            rows = all_hashes.get(code, 'unknown')
            f.write(f"-- {code} ({count} templates, hash: {rows})\n")
            f.write(sql + ";\n\n")

    print(f"\nGenerated SQL file: {sql_file}")
    print(f"Total statements: {len(sql_statements)}")
    print(f"Total templates: {sum(c for _, _, c in sql_statements)}")

    # Create a detailed report
    report = {
        'timestamp': '',
        'batches': {},
        'totals': {
            'trades': len(all_verified),
            'rows': all_rows,
            'failed': len(all_failed),
        },
        'verified_trades': []
    }

    for code in all_verified:
        report['verified_trades'].append({
            'code': code,
            'rows': get_row_count(code),
            'hash': all_hashes[code]
        })

    report_file = HERE / 'load_wave_batches_report.json'
    with open(report_file, 'w', encoding='utf-8') as f:
        json.dump(report, f, indent=2)

    print(f"Generated report file: {report_file}")

    # List which batches are ready vs pending
    print("\n" + "=" * 100)
    print("BATCH STATUS")
    print("=" * 100)

    for batch_key, batch_info in WAVE_BATCHES.items():
        trades = batches.get(batch_key, [])
        ready = len([t for t in trades if t in all_verified])
        print(f"{batch_info['name']}: {ready}/{len(trades)} ready")

    print("\n" + "=" * 100)
    print("NEXT STEPS")
    print("=" * 100)
    print(f"\n1. Execute the SQL file:")
    print(f"   cat {sql_file} | psql <connection_string>")
    print(f"\n2. Or execute via Supabase/CLI with SUPABASE_SERVICE_ROLE_KEY set")
    print(f"\n3. After loading, verify row counts match the report")

    print("\n" + "=" * 100)

if __name__ == '__main__':
    load_batches()
