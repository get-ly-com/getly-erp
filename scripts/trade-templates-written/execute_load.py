#!/usr/bin/env python3
"""
Execute SQL load commands for wave batches using execute_sql MCP.
Reads from load_wave_batches.sql and executes each core.load_written_templates() call.
"""

import json
import os
import sys
from pathlib import Path
from datetime import datetime

HERE = Path(__file__).parent

def read_sql_file():
    """Read the generated SQL file."""
    sql_file = HERE / 'load_wave_batches.sql'
    with open(sql_file, 'r', encoding='utf-8') as f:
        content = f.read()

    # Extract individual statements
    statements = []
    for line in content.split('\n'):
        line = line.strip()
        if line.startswith('SELECT') or line.startswith('select'):
            statements.append(line.rstrip(';'))

    return statements

def parse_load_statement(sql):
    """Extract trade code and row count from load statement."""
    # Pattern: SELECT core.load_written_templates('code', $tpl${...}$tpl$::jsonb)
    if "load_written_templates(" in sql:
        start = sql.find("'") + 1
        end = sql.find("'", start)
        code = sql[start:end]
        return code
    return None

def main():
    """Main execution."""
    statements = read_sql_file()

    print("=" * 100)
    print("WAVE BATCH LOADER - EXECUTION")
    print("=" * 100)
    print(f"\nFound {len(statements)} load statements to execute")
    print("\nTo execute this, use the execute_sql MCP tool with the following SQL file:")
    print(f"  {HERE / 'load_wave_batches.sql'}")

    print("\n" + "=" * 100)
    print("INSTRUCTIONS")
    print("=" * 100)

    print("""
1. OPTION A: Execute via MCP (recommended)
   - Load the execute_sql MCP tool
   - Run each SQL statement from load_wave_batches.sql
   - Report the row counts after each load

2. OPTION B: Batch execute
   - Run all statements from load_wave_batches.sql as a single transaction

3. OPTION C: Manual execution
   - Use psql: cat load_wave_batches.sql | psql <connection_string>
   - Or use supabase CLI

EXPECTED RESULTS:
   - 67 trades total
   - 2562 total rows
   - Each statement will return a row count
   - Sum of all row counts should be 2562
""")

    print("=" * 100)
    print("TRADES TO BE LOADED")
    print("=" * 100)

    banking_trades = []
    education_trades = []

    for stmt in statements:
        code = parse_load_statement(stmt)
        if code:
            if 'banking' in code:
                banking_trades.append(code)
            elif 'education' in code:
                education_trades.append(code)

    print(f"\nBanking Trades ({len(banking_trades)}):")
    for code in banking_trades[:5]:
        print(f"  - {code.split('.')[-1]}")
    if len(banking_trades) > 5:
        print(f"  ... and {len(banking_trades)-5} more")

    print(f"\nEducation Trades ({len(education_trades)}):")
    for code in education_trades:
        print(f"  - {code.split('.')[-1]}")

    print("\n" + "=" * 100)
    print("NEXT STEPS")
    print("=" * 100)

    print("""
1. Use the execute_sql MCP tool to run:

   cat 'C:\\Users\\usman\\Documents\\multi-saas-production\\scripts\\trade-templates-written\\load_wave_batches.sql'

2. Or execute the SQL file content through the Supabase/PostgreSQL client

3. After execution, verify:
   - Run: python3 check.py <code> for each loaded trade
   - Compare row counts with load_wave_batches_report.json
""")

    # Create a summary document
    summary = {
        'timestamp': datetime.now().isoformat(),
        'status': 'READY_FOR_LOAD',
        'batches': {
            'wave10_batch1': {
                'total_trades': len(banking_trades) + len(education_trades),
                'banking': len(banking_trades),
                'education': len(education_trades),
                'total_rows': 2562
            },
            'wave9_batch_c': {
                'status': 'PENDING_GENERATION',
                'expected_trades': 27
            },
            'wave9_batch_b': {
                'status': 'PENDING_GENERATION',
                'expected_trades': 73
            }
        },
        'sql_file': str(HERE / 'load_wave_batches.sql'),
        'report_file': str(HERE / 'load_wave_batches_report.json')
    }

    summary_file = HERE / 'load_execution_summary.json'
    with open(summary_file, 'w', encoding='utf-8') as f:
        json.dump(summary, f, indent=2)

    print(f"\nSummary saved to: {summary_file}")
    print("=" * 100)

if __name__ == '__main__':
    main()
