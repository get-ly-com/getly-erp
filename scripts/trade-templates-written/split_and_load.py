#!/usr/bin/env python3
"""
Split the large SQL batch file into individual SQL statements for loading.
Each statement can be executed separately to avoid size limits.
"""

import os
import re
from pathlib import Path

HERE = Path(__file__).parent
BATCH_FILE = HERE / 'load_batch_01.sql'

def extract_statements():
    """Extract individual SQL statements from batch file."""
    with open(BATCH_FILE, 'r', encoding='utf-8') as f:
        content = f.read()

    # Remove BEGIN; and COMMIT;
    content = content.replace('BEGIN;\n', '').replace('\nCOMMIT;', '')

    # Split by statements (separated by empty lines with comments)
    statements = []
    current_comment = None
    current_sql = None

    lines = content.split('\n')
    for line in lines:
        if line.startswith('-- '):
            # This is a comment line with trade code
            if current_sql and current_comment:
                statements.append({
                    'comment': current_comment,
                    'sql': current_sql.strip()
                })
            current_comment = line.replace('-- ', '')
            current_sql = None
        elif line.strip().startswith('SELECT'):
            # This is the SQL statement
            current_sql = line.strip()
        elif current_sql and line.strip():
            # Continuation of SQL
            current_sql += ' ' + line.strip()

    # Add last statement
    if current_sql and current_comment:
        statements.append({
            'comment': current_comment,
            'sql': current_sql.strip()
        })

    return statements

def main():
    print("Extracting individual SQL statements...\n")

    statements = extract_statements()

    print(f"Found {len(statements)} individual SQL statements\n")
    print(f"Trade codes to load:")
    for stmt in statements[:10]:
        print(f"  - {stmt['comment']}")
    if len(statements) > 10:
        print(f"  ... and {len(statements) - 10} more")

    # Save individual SQL files for execution
    sql_dir = HERE / 'sql_statements'
    sql_dir.mkdir(exist_ok=True)

    for idx, stmt in enumerate(statements, 1):
        filename = sql_dir / f"{idx:03d}_{stmt['comment']}.sql"
        with open(filename, 'w', encoding='utf-8') as f:
            f.write(f"-- Load: {stmt['comment']}\n")
            # Remove trailing semicolon if present, then add one
            sql = stmt['sql'].rstrip(';')
            f.write(sql + ';\n')

        if idx <= 5 or idx % 20 == 0:
            print(f"[{idx:3d}/{len(statements)}] Saved {filename.name}")

    print(f"\n[OK] Saved {len(statements)} SQL files to {sql_dir}")
    print(f"\nTo load all templates:")
    print(f"  for file in sql_statements/*.sql; do")
    print(f"    psql 'postgresql://...' < $file")
    print(f"  done")

    return 0

if __name__ == '__main__':
    import sys
    sys.exit(main())
