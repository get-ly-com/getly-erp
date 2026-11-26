#!/usr/bin/env python3
"""
Load all verified templates into the database using core.load_written_templates().
Batches SQL calls to avoid 2MB query limit.
"""

import os
import json
import sys
from pathlib import Path

HERE = Path(__file__).parent
OUT_DIR = HERE / 'out'
SUPABASE_PROJECT = 'tgnlwebvbuppafytztym'

def escape_json_for_sql(json_obj):
    """Escape JSON for SQL literal (single quotes)."""
    json_str = json.dumps(json_obj, separators=(',', ':'))
    return json_str.replace("'", "''")

def generate_sql_statements():
    """Generate SQL statements for all templates, batched."""
    json_files = sorted([f for f in os.listdir(OUT_DIR) if f.endswith('.json')])

    batch_num = 0
    current_batch = []
    current_size = 0
    batches = []

    for filename in json_files:
        code = filename.replace('.json', '')
        filepath = OUT_DIR / filename

        try:
            with open(filepath, 'r', encoding='utf-8') as f:
                json_data = json.load(f)

            escaped_json = escape_json_for_sql(json_data)
            sql_stmt = f"SELECT core.load_written_templates('{code}', '{escaped_json}'::jsonb);"
            stmt_size = len(sql_stmt)

            # Check if adding this statement would exceed 1.8MB limit
            if current_size + stmt_size > 1800000 and current_batch:
                # Save current batch
                batch_num += 1
                batches.append({
                    'batch_num': batch_num,
                    'size': current_size,
                    'statements': current_batch,
                    'count': len(current_batch)
                })
                current_batch = []
                current_size = 0

            current_batch.append({
                'code': code,
                'statement': sql_stmt
            })
            current_size += stmt_size

        except Exception as e:
            print(f"Error processing {filename}: {e}")
            continue

    # Add final batch
    if current_batch:
        batch_num += 1
        batches.append({
            'batch_num': batch_num,
            'size': current_size,
            'statements': current_batch,
            'count': len(current_batch)
        })

    return batches

def main():
    print("=" * 80)
    print("GENERATE DATABASE LOAD SCRIPT")
    print("=" * 80 + "\n")

    batches = generate_sql_statements()

    print(f"Generated {len(batches)} batch(es) for loading:\n")

    total_trades = 0
    for batch in batches:
        print(f"Batch {batch['batch_num']}:")
        print(f"  Trades: {batch['count']}")
        print(f"  Size: {batch['size'] / 1024:.1f} KB")
        print(f"  Trades: {', '.join(s['code'].split('_')[0] for s in batch['statements'])}")
        print()
        total_trades += batch['count']

    print(f"\nTotal trades to load: {total_trades}")
    print(f"Total batches: {len(batches)}")

    # Save individual batch SQL files
    for batch in batches:
        batch_file = HERE / f"load_batch_{batch['batch_num']:02d}.sql"
        with open(batch_file, 'w', encoding='utf-8') as f:
            f.write(f"-- Load Batch {batch['batch_num']}\n")
            f.write(f"-- {batch['count']} trades\n")
            f.write(f"-- Size: {batch['size'] / 1024:.1f} KB\n\n")
            f.write("BEGIN;\n\n")
            for stmt in batch['statements']:
                f.write(f"-- {stmt['code']}\n")
                f.write(stmt['statement'] + "\n\n")
            f.write("COMMIT;\n")
        print(f"[OK] Saved batch {batch['batch_num']}: {batch_file}")

    # Save a master SQL file
    master_file = HERE / "load_all_batches.sql"
    with open(master_file, 'w', encoding='utf-8') as f:
        f.write("-- Load All Batches Master Script\n")
        f.write(f"-- {len(batches)} batches, {total_trades} trades\n\n")
        for batch_num in range(1, len(batches) + 1):
            f.write(f"\\i load_batch_{batch_num:02d}.sql\n")
    print(f"[OK] Saved master script: {master_file}\n")

    print("=" * 80)
    print("NEXT STEPS")
    print("=" * 80)
    print(f"\n1. For each batch file load_batch_NN.sql:")
    print(f"   - Open in Supabase SQL Editor")
    print(f"   - Paste and execute")
    print(f"   - Verify no errors\n")
    print(f"2. Or use psql to load all at once:")
    print(f"   psql 'postgresql://...' < {master_file}\n")
    print(f"3. After loading, verify with:")
    print(f"   python check.py <trade_code>\n")

    return 0

if __name__ == '__main__':
    sys.exit(main())
