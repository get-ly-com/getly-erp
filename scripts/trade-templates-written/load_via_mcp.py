#!/usr/bin/env python3
"""
Load templates via execute_sql MCP.
This script prepares SQL batches for execution via the execute_sql tool.
Since the tool call size is limited, this script breaks down the full batch
into smaller chunks (around 10-15 trades per batch) that can be executed
while still staying within size limits.
"""

import os
import json
from pathlib import Path

HERE = Path(__file__).parent
OUT_DIR = HERE / 'out'

def create_load_statements_by_batch(batch_size=15):
    """Create SQL load statements grouped by batch size."""
    json_files = sorted([f for f in os.listdir(OUT_DIR) if f.endswith('.json')])

    batches = []
    current_batch = []
    current_size = 0
    batch_num = 0

    for filename in json_files:
        code = filename.replace('.json', '')
        filepath = OUT_DIR / filename

        try:
            with open(filepath, 'r', encoding='utf-8') as f:
                json_data = json.load(f)

            # Build SQL statement
            json_str = json.dumps(json_data, separators=(',', ':'))
            json_escaped = json_str.replace("'", "''")
            sql_stmt = f"SELECT core.load_written_templates('{code}', '{json_escaped}'::jsonb);"

            stmt_size = len(sql_stmt)

            # Check if adding this would exceed ~1 MB
            if current_size + stmt_size > 1000000 and current_batch:
                # Save batch
                batch_num += 1
                batches.append({
                    'num': batch_num,
                    'statements': current_batch,
                    'size': current_size
                })
                current_batch = []
                current_size = 0

            current_batch.append({
                'code': code,
                'statement': sql_stmt,
                'row_count': len(json_data)
            })
            current_size += stmt_size

        except Exception as e:
            print(f"Error processing {filename}: {e}")
            continue

    # Add final batch
    if current_batch:
        batch_num += 1
        batches.append({
            'num': batch_num,
            'statements': current_batch,
            'size': current_size
        })

    return batches

def main():
    print("=" * 80)
    print("PREPARE SQL BATCHES FOR MCP EXECUTION")
    print("=" * 80 + "\n")

    batches = create_load_statements_by_batch()

    total_trades = sum(len(b['statements']) for b in batches)

    print(f"Total trades: {total_trades}")
    print(f"Number of batches: {len(batches)}\n")

    for batch in batches:
        print(f"Batch {batch['num']}:")
        print(f"  Trades: {len(batch['statements'])}")
        print(f"  Size: {batch['size'] / 1024:.0f} KB")
        print(f"  Trades:")
        for stmt in batch['statements'][:5]:
            code_short = stmt['code'].split('.')[-1][:20]
            print(f"    - {code_short} ({stmt['row_count']} rows)")
        if len(batch['statements']) > 5:
            print(f"    ... and {len(batch['statements']) - 5} more")
        print()

    # Create a combined SQL file for each batch
    sql_load_dir = HERE / 'sql_load_batches'
    sql_load_dir.mkdir(exist_ok=True)

    for batch in batches:
        batch_file = sql_load_dir / f"batch_{batch['num']:02d}.sql"
        with open(batch_file, 'w', encoding='utf-8') as f:
            f.write(f"-- Batch {batch['num']}\n")
            f.write(f"-- {len(batch['statements'])} trades\n")
            f.write(f"-- Size: {batch['size'] / 1024:.0f} KB\n\n")
            f.write("BEGIN TRANSACTION;\n\n")
            for stmt in batch['statements']:
                f.write(f"-- {stmt['code']}\n")
                f.write(stmt['statement'] + "\n\n")
            f.write("COMMIT;\n")

        print(f"[OK] Saved batch {batch['num']}: {batch_file.name}")

    print(f"\n[OK] All batches ready in {sql_load_dir}")
    print("\nEXECUTION INSTRUCTIONS:")
    print("-" * 80)
    for batch in batches:
        print(f"\nBatch {batch['num']} (execute in order):")
        print(f"  File: sql_load_batches/batch_{batch['num']:02d}.sql")
        print(f"  Trades: {len(batch['statements'])}")
        print(f"  Rows: {sum(s['row_count'] for s in batch['statements'])}")

    return 0

if __name__ == '__main__':
    import sys
    sys.exit(main())
