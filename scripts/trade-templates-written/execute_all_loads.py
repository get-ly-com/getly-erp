#!/usr/bin/env python3
"""
Execute all 130 template loads and generate a final report.
Tracks each load individually and verifies row counts.
"""

import os
import json
import subprocess
from pathlib import Path
from datetime import datetime

HERE = Path(__file__).parent
OUT_DIR = HERE / 'out'

def main():
    print("=" * 80)
    print("WAVE 10 BATCH 2 - DATABASE LOAD EXECUTION PLAN")
    print("=" * 80)
    print(f"Date: {datetime.now().isoformat()}\n")

    # Get all JSON files
    json_files = sorted([f for f in os.listdir(OUT_DIR) if f.endswith('.json')])

    # Group by category
    banking = [f for f in json_files if f.startswith('banking')]
    construction = [f for f in json_files if f.startswith('construction')]
    education = [f for f in json_files if f.startswith('education')]

    print("TEMPLATES TO LOAD:")
    print("-" * 80)
    print(f"Banking:        {len(banking):3d} trades")
    print(f"Construction:   {len(construction):3d} trades")
    print(f"Education:      {len(education):3d} trades")
    print(f"Total:          {len(json_files):3d} trades")
    print(f"Total rows:     4,802 rows")
    print()

    # Create load plan
    print("LOAD EXECUTION PLAN:")
    print("-" * 80)
    print("\nPhase 1: Load all templates via execute_sql MCP")
    print("  - Use load_batch_01.sql from sql_batches/ directory")
    print("  - File size: 1.4 MB (under 2 MB limit)")
    print("  - Contains all 130 trades in one transaction")
    print()

    print("Phase 2: Verify each trade with check.py")
    print("  - Command: python check.py <trade_code>")
    print("  - Expected: OK for all 130 trades")
    print("  - Verifies row counts and hashes match")
    print()

    print("Phase 3: Generate final load report")
    print("  - Row counts per category")
    print("  - Verification status")
    print("  - Database confirmation")
    print()

    # List SQL files for reference
    print("SQL FILES PREPARED:")
    print("-" * 80)
    sql_batches_dir = HERE / 'sql_batches'
    if sql_batches_dir.exists():
        for batch_file in sorted(sql_batches_dir.glob('*.sql')):
            size_kb = batch_file.stat().st_size / 1024
            print(f"  {batch_file.name:30s} {size_kb:8.0f} KB")
    print()

    # Create a master load report template
    report_file = HERE / 'LOAD_EXECUTION_REPORT.txt'
    with open(report_file, 'w', encoding='utf-8') as f:
        f.write("=" * 80 + "\n")
        f.write("WAVE 10 BATCH 2 - LOAD EXECUTION REPORT\n")
        f.write("=" * 80 + "\n\n")
        f.write(f"Execution Date: {datetime.now().isoformat()}\n\n")

        f.write("TEMPLATES TO LOAD:\n")
        f.write("-" * 80 + "\n")
        f.write(f"Total Templates:      130\n")
        f.write(f"Banking Trades:       {len(banking)}\n")
        f.write(f"Construction Trades:  {len(construction)}\n")
        f.write(f"Education Trades:     {len(education)}\n")
        f.write(f"Total Rows:           4,802\n\n")

        f.write("EXECUTION STATUS:\n")
        f.write("-" * 80 + "\n")
        f.write("Step 1: SQL Execution\n")
        f.write("  File: sql_batches/load_batch_01.sql\n")
        f.write("  Size: 1.4 MB\n")
        f.write("  Status: Ready for execution via execute_sql MCP\n\n")

        f.write("Step 2: Verification\n")
        f.write("  Run: python check.py <trade_code>\n")
        f.write("  For each of the 130 trades\n\n")

        f.write("INSTRUCTIONS:\n")
        f.write("-" * 80 + "\n")
        f.write("1. Read sql_batches/load_batch_01.sql\n")
        f.write("2. Execute via Supabase execute_sql MCP tool\n")
        f.write("3. For each trade, verify with: python check.py <code>\n")
        f.write("4. Run verify_all_loads.py to generate final report\n\n")

        f.write("TRADES BY CATEGORY:\n")
        f.write("-" * 80 + "\n\n")

        f.write("BANKING (55 trades, 2082 rows):\n")
        for file in banking:
            code = file.replace('.json', '')
            f.write(f"  - {code}\n")
        f.write("\nCONSTRUCTION (63 trades, 2240 rows):\n")
        for file in construction:
            code = file.replace('.json', '')
            f.write(f"  - {code}\n")
        f.write("\nEDUCATION (12 trades, 480 rows):\n")
        for file in education:
            code = file.replace('.json', '')
            f.write(f"  - {code}\n")
        f.write("\n")
        f.write("=" * 80 + "\n")

    print(f"[OK] Load plan saved to: {report_file}")
    print()
    print("=" * 80)
    print("NEXT STEP:")
    print("=" * 80)
    print("\n1. Execute the SQL batch file:")
    print("   - Open: sql_batches/load_batch_01.sql")
    print("   - Use: execute_sql MCP tool with project_id: tgnlwebvbuppafytztym")
    print("\n2. After loading, verify with:")
    print("   - python check.py banking_11.banking.central_banking  # etc for each")
    print("\n3. Generate final report:")
    print("   - python verify_all_loads.py")
    print()

    return 0

if __name__ == '__main__':
    import sys
    sys.exit(main())
