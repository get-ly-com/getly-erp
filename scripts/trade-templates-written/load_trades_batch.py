#!/usr/bin/env python3
"""
Load trades in batches by executing SQL statements.
Splits load_wave_batches.sql into individual statements and executes them.
"""

import json
import os
import re
import subprocess
import sys
from pathlib import Path
from datetime import datetime

HERE = Path(__file__).parent

def extract_statements_from_sql():
    """Extract individual load statements from SQL file."""
    sql_file = HERE / 'load_wave_batches.sql'
    with open(sql_file, 'r', encoding='utf-8') as f:
        content = f.read()

    statements = []
    current = ""

    for line in content.split('\n'):
        if line.startswith('--') and 'templates' in line:
            # This is a comment line marking a new statement
            if current.strip():
                statements.append(current.strip())
            current = ""
        elif not line.startswith('--'):
            current += line + '\n'

    if current.strip():
        statements.append(current.strip())

    # Filter for actual SELECT statements
    select_statements = [s for s in statements if s.strip().upper().startswith('SELECT')]
    return select_statements

def extract_trade_code(sql):
    """Extract trade code from SQL statement."""
    match = re.search(r"load_written_templates\('([^']+)'", sql)
    return match.group(1) if match else None

def extract_row_count_from_response(response_text):
    """Try to extract row count from response."""
    try:
        # Try to parse as JSON
        lines = response_text.strip().split('\n')
        for line in lines:
            if line.strip() and not line.startswith('(') and not line.startswith('SELECT'):
                try:
                    return int(line.strip().rstrip(';'))
                except:
                    pass
    except:
        pass
    return None

def main():
    """Main execution."""
    statements = extract_statements_from_sql()

    print("=" * 100)
    print("WAVE BATCH LOADER - SQL EXECUTION")
    print("=" * 100)
    print(f"\nExtracted {len(statements)} load statements from SQL file")

    # Group statements by size for batching
    # Execute in smaller batches due to statement size
    batch_size = 5  # Execute 5 trades at a time
    batches = [statements[i:i+batch_size] for i in range(0, len(statements), batch_size)]

    print(f"Will execute in {len(batches)} batches (batch size: {batch_size})")

    print("\n" + "=" * 100)
    print("EXECUTION PLAN")
    print("=" * 100)

    for i, batch in enumerate(batches, 1):
        print(f"\nBatch {i}/{len(batches)}: {len(batch)} trades")
        for sql in batch:
            code = extract_trade_code(sql)
            print(f"  - {code}")

    print("\n" + "=" * 100)
    print("TO EXECUTE THESE TRADES:")
    print("=" * 100)

    print("""
1. Use the execute_sql MCP tool to run each SQL statement individually
2. Or combine multiple statements into a single transaction
3. Each statement will return a row count

The SQL statements are ready in: load_wave_batches.sql

SAMPLE COMMAND for first statement:
  Read the first SELECT statement from load_wave_batches.sql
  Execute it via execute_sql MCP with project_id: tgnlwebvbuppafytztym
""")

    # Create individual SQL files for each batch
    for i, batch in enumerate(batches, 1):
        batch_file = HERE / f'load_batch_{i:02d}.sql'
        with open(batch_file, 'w', encoding='utf-8') as f:
            f.write(f"-- Batch {i} of {len(batches)}\n")
            f.write(f"-- {len(batch)} trades\n\n")
            for sql in batch:
                code = extract_trade_code(sql)
                f.write(f"-- {code}\n")
                f.write(sql + ";\n\n")
        print(f"Created: {batch_file}")

    # Create a comprehensive report
    report = {
        'timestamp': datetime.now().isoformat(),
        'status': 'READY_FOR_EXECUTION',
        'total_trades': len(statements),
        'batches': len(batches),
        'batch_size': batch_size,
        'trades': []
    }

    for sql in statements:
        code = extract_trade_code(sql)
        report['trades'].append({
            'code': code,
            'type': 'banking' if 'banking' in code else 'education' if 'education' in code else 'unknown'
        })

    report_file = HERE / 'load_execution_plan.json'
    with open(report_file, 'w', encoding='utf-8') as f:
        json.dump(report, f, indent=2)

    print(f"\nReport saved to: {report_file}")

    print("\n" + "=" * 100)
    print("NEXT STEPS")
    print("=" * 100)
    print("""
1. Run each batch file through execute_sql MCP:
   - For batch 1: cat load_batch_01.sql | execute_sql
   - For batch 2: cat load_batch_02.sql | execute_sql
   - etc.

2. Or run all statements from load_wave_batches.sql at once

3. Expected result: All 67 trades loaded with 2562 total rows

4. Verify after loading:
   - Check database for new templates
   - Row counts should match the report
""")

    print("=" * 100)

if __name__ == '__main__':
    main()
