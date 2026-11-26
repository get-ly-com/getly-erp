#!/usr/bin/env python3
"""
Create batched SQL files for loading templates.
Groups statements into batches that stay under 1.8 MB limit.
"""

import os
from pathlib import Path

HERE = Path(__file__).parent
SQL_DIR = HERE / 'sql_statements'
BATCH_SIZE = 10  # statements per batch

def main():
    # Get all SQL files
    sql_files = sorted([f for f in os.listdir(SQL_DIR) if f.endswith('.sql')])

    print(f"Found {len(sql_files)} SQL statement files\n")

    # Create batched files
    batches_dir = HERE / 'sql_batches'
    batches_dir.mkdir(exist_ok=True)

    batch_num = 0
    batch_statements = []
    batch_size = 0

    for sql_file in sql_files:
        filepath = SQL_DIR / sql_file
        with open(filepath, 'r', encoding='utf-8') as f:
            content = f.read()

        file_size = len(content)

        # Check if this statement would exceed batch limit
        if batch_size + file_size > 1800000 and batch_statements:
            # Save current batch
            batch_num += 1
            save_batch(batch_num, batch_statements, batches_dir)
            batch_statements = []
            batch_size = 0

        batch_statements.append({
            'name': sql_file.replace('.sql', ''),
            'content': content
        })
        batch_size += file_size

    # Save final batch
    if batch_statements:
        batch_num += 1
        save_batch(batch_num, batch_statements, batches_dir)

    print(f"\n[OK] Created {batch_num} batches in {batches_dir}\n")
    print("Load order:")
    for i in range(1, batch_num + 1):
        print(f"  load_batch_{i:02d}.sql")

def save_batch(batch_num, statements, output_dir):
    """Save a batch of SQL statements to a file."""
    batch_file = output_dir / f"load_batch_{batch_num:02d}.sql"

    with open(batch_file, 'w', encoding='utf-8') as f:
        f.write(f"-- Batch {batch_num}\n")
        f.write(f"-- {len(statements)} trades\n\n")
        f.write("BEGIN TRANSACTION;\n\n")

        for stmt in statements:
            f.write(f"-- {stmt['name']}\n")
            # Strip comment lines from individual SQL files
            lines = stmt['content'].split('\n')
            sql_lines = [l for l in lines if not l.startswith('--') and l.strip()]
            f.write('\n'.join(sql_lines))
            f.write('\n\n')

        f.write("COMMIT;\n")

    # Print info
    size_kb = sum(len(s['content']) for s in statements) / 1024
    print(f"[{batch_num:2d}] load_batch_{batch_num:02d}.sql: {len(statements)} trades, {size_kb:.0f} KB")

if __name__ == '__main__':
    main()
