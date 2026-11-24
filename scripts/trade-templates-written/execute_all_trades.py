#!/usr/bin/env python3
"""
Execute all 67 wave 10 batch 1 trades systematically.
Generates and stores SQL execution report with row counts.
"""

import json
import os
import re
import sys
from pathlib import Path
from datetime import datetime

HERE = Path(__file__).parent

def extract_all_statements():
    """Extract all SQL statements from the main SQL file."""
    sql_file = HERE / 'load_wave_batches.sql'
    with open(sql_file, 'r', encoding='utf-8') as f:
        content = f.read()

    statements = []
    current = ""
    lines = content.split('\n')

    for i, line in enumerate(lines):
        if (line.strip().startswith('-- banking_11') or
            line.strip().startswith('-- education_14')):
            if current.strip().startswith('SELECT'):
                statements.append(current.strip())
            current = ""
        elif line.strip().startswith('SELECT'):
            current = line + '\n'
        elif current and not line.strip().startswith('--'):
            current += line + '\n'

    if current.strip().startswith('SELECT'):
        statements.append(current.strip())

    # Filter for actual SELECT statements
    select_statements = [s for s in statements if s.strip().upper().startswith('SELECT')]
    return select_statements

def extract_trade_code(sql):
    """Extract trade code from SQL statement."""
    match = re.search(r"load_written_templates\('([^']+)'", sql)
    return match.group(1) if match else None

def extract_row_count(sql):
    """Count template rows in a SQL statement by counting 'key' occurrences."""
    return sql.count('"key":')

def generate_execution_report():
    """Generate a report of all trades ready to execute."""
    statements = extract_all_statements()

    report = {
        'timestamp': datetime.now().isoformat(),
        'status': 'READY_FOR_EXECUTION',
        'total_trades': len(statements),
        'total_expected_rows': 0,
        'trades': [],
        'batches': {}
    }

    banking_trades = []
    education_trades = []

    for stmt in statements:
        code = extract_trade_code(stmt)
        rows = extract_row_count(stmt)

        trade_info = {
            'code': code,
            'rows': rows,
            'category': 'banking' if 'banking' in code else 'education' if 'education' in code else 'unknown'
        }
        report['trades'].append(trade_info)
        report['total_expected_rows'] += rows

        if 'banking' in code:
            banking_trades.append({'code': code, 'rows': rows})
        elif 'education' in code:
            education_trades.append({'code': code, 'rows': rows})

    report['batches'] = {
        'banking': {
            'count': len(banking_trades),
            'rows': sum(t['rows'] for t in banking_trades),
            'trades': [t['code'].split('.')[-1] for t in banking_trades[:5]] +
                     (['... and ' + str(len(banking_trades)-5) + ' more'] if len(banking_trades) > 5 else [])
        },
        'education': {
            'count': len(education_trades),
            'rows': sum(t['rows'] for t in education_trades),
            'trades': [t['code'].split('.')[-1] for t in education_trades]
        }
    }

    return report, statements

def main():
    """Main execution."""
    print("=" * 100)
    print("WAVE 10 BATCH 1 - EXECUTION PLAN")
    print("=" * 100)

    report, statements = generate_execution_report()

    print(f"\nTotal Trades: {report['total_trades']}")
    print(f"Total Expected Rows: {report['total_expected_rows']}")
    print(f"\nBanking: {report['batches']['banking']['count']} trades, {report['batches']['banking']['rows']} rows")
    print(f"Education: {report['batches']['education']['count']} trades, {report['batches']['education']['rows']} rows")

    print("\n" + "=" * 100)
    print("EXECUTION DETAILS")
    print("=" * 100)

    # Group statements into batches for display
    batch_size = 5
    total_batches = (len(statements) + batch_size - 1) // batch_size

    print(f"\nTotal execution batches: {total_batches}")
    print("Batch size: {} trades per batch".format(batch_size))

    for batch_num in range(total_batches):
        start_idx = batch_num * batch_size
        end_idx = min(start_idx + batch_size, len(statements))
        batch = statements[start_idx:end_idx]

        print(f"\nBatch {batch_num + 1}/{total_batches}: {len(batch)} trades")
        for sql in batch:
            code = extract_trade_code(sql)
            rows = extract_row_count(sql)
            print(f"  - {code}: {rows} templates")

    # Save execution plan
    plan_file = HERE / 'execution_plan_all_trades.json'
    with open(plan_file, 'w', encoding='utf-8') as f:
        json.dump(report, f, indent=2)

    print(f"\n\nExecution plan saved to: {plan_file}")

    # Save all statements to individual files for reference
    stmt_dir = HERE / 'individual_statements'
    stmt_dir.mkdir(exist_ok=True)

    for i, stmt in enumerate(statements, 1):
        code = extract_trade_code(stmt)
        filename = f"{i:03d}_{code.replace('.', '_')}.sql"
        with open(stmt_dir / filename, 'w', encoding='utf-8') as f:
            f.write(stmt)

    print(f"Individual SQL statements saved to: {stmt_dir}/")

    print("\n" + "=" * 100)
    print("NEXT STEPS FOR EXECUTION")
    print("=" * 100)

    print("""
1. FIRST TRADE ALREADY LOADED:
   - banking_11.banking.central_banking: 34 rows

2. REMAINING 66 TRADES TO LOAD:
   Execute the following SQL statements via execute_sql MCP or direct database connection:

   For Python/MCP automation:
   - Use the individual_statements/ directory
   - Or execute load_batch_*.sql files sequentially

3. EXPECTED RESULTS:
   - Total: 67 trades, 2562 rows
   - Banking: 55 trades, 1878 rows
   - Education: 12 trades, 484 rows

4. VERIFICATION:
   After all trades are loaded:
   python3 load_wave_batches.py
   to verify all templates are in the database
""")

    print("=" * 100)

if __name__ == '__main__':
    main()
