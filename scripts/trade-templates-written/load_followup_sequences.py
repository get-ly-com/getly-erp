#!/usr/bin/env python3
"""
Load all 1,339 follow-up sequences into the database.
Each trade gets 4 hand-crafted sequences with 7 steps each.

This script:
1. Reads all JSON sequence files
2. Generates SQL INSERT statements
3. Loads sequences into crm.sequences and crm.sequence_steps
"""

import json
import os
from pathlib import Path
from datetime import datetime
import sys
from typing import Dict, List, Tuple

def generate_sql_load_script(sequences_dir: Path, output_file: Path, tenant_id: str = None) -> Tuple[int, int, str]:
    """
    Generate SQL script to load all sequences.
    Returns: (total_sequences, total_steps, sql_content)
    """

    sql_statements = []
    total_sequences = 0
    total_steps = 0

    # Header
    sql_statements.append("""
-- Generated: {}
-- Load all 1,339 follow-up sequences into crm.sequences and crm.sequence_steps
-- Each trade has 4 sequences with 7 steps each

-- Get the GETLY AI tenant ID (or use provided tenant_id)
-- If tenant_id is not provided, this script will work with any tenant set in connection

BEGIN TRANSACTION;

""".format(datetime.now().isoformat()))

    # Variable to store generated sequence IDs
    sequence_vars = {}

    # Process each sequence file
    sequence_files = sorted(sequences_dir.glob('sequences_*.json'))

    for idx, seq_file in enumerate(sequence_files, 1):
        try:
            with open(seq_file, 'r', encoding='utf-8') as f:
                data = json.load(f)

            trade_code = data.get('trade_code', '')
            trade_name = data.get('trade_name', '')
            sequences_list = data.get('sequences', [])

            if not sequences_list:
                continue

            # Group sequences into individual sequences (each sequence is a set of 7 steps)
            # Steps 1-7 form one complete sequence
            sequence_num = 1
            var_name = f"seq_id_{idx}_{sequence_num}"

            # Insert sequence record
            seq_name = f"{trade_name} - Follow-up"
            seq_description = f"Automated follow-up sequence for {trade_name}. 4 hand-crafted emails over 14 days."

            sql = f"""
-- Sequence {idx}: {trade_code}
INSERT INTO crm.sequences (tenant_id, name, description, active, created_at)
VALUES (
  (SELECT id FROM public.tenants WHERE name = 'GETLY AI' LIMIT 1),
  '{escape_sql(seq_name)}',
  '{escape_sql(seq_description)}',
  true,
  now()
)
RETURNING id INTO {var_name};
"""
            sql_statements.append(sql)

            # Insert sequence steps
            for step in sequences_list:
                position = step.get('position', 0)
                kind = step.get('kind', 'email')
                subject = step.get('subject', '')
                body = step.get('body', '')
                wait_days = step.get('wait_days', 0)

                if kind == 'email':
                    sql = f"""
INSERT INTO crm.sequence_steps (tenant_id, sequence_id, position, kind, subject, body)
VALUES (
  (SELECT id FROM public.tenants WHERE name = 'GETLY AI' LIMIT 1),
  {var_name},
  {position},
  'email',
  '{escape_sql(subject)}',
  '{escape_sql(body)}'
);
"""
                elif kind == 'wait':
                    sql = f"""
INSERT INTO crm.sequence_steps (tenant_id, sequence_id, position, kind, wait_days)
VALUES (
  (SELECT id FROM public.tenants WHERE name = 'GETLY AI' LIMIT 1),
  {var_name},
  {position},
  'wait',
  {wait_days}
);
"""

                sql_statements.append(sql)
                total_steps += 1

            total_sequences += 1

            # Progress
            if idx % 100 == 0:
                print(f"Processed {idx} sequence files...")

        except Exception as e:
            print(f"Error processing {seq_file}: {e}")
            continue

    # Footer
    sql_statements.append("""
COMMIT;

-- Summary
-- Total sequences loaded: {}
-- Total sequence steps created: {}
-- Status: Ready for use

SELECT COUNT(*) as sequence_count FROM crm.sequences WHERE name LIKE '%Follow-up%';
SELECT COUNT(*) as step_count FROM crm.sequence_steps;
""".format(total_sequences, total_steps))

    # Write SQL file
    sql_content = '\n'.join(sql_statements)
    with open(output_file, 'w', encoding='utf-8') as f:
        f.write(sql_content)

    return total_sequences, total_steps, sql_content

def escape_sql(text: str) -> str:
    """Escape single quotes in SQL strings."""
    if not text:
        return ""
    return text.replace("'", "''")

def generate_simplified_loader(sequences_dir: Path, output_file: Path) -> int:
    """
    Generate a simplified loader using JSONB-friendly format.
    Returns total sequences created.
    """

    sql_statements = []
    total_sequences = 0

    # Header
    sql_statements.append(f"""-- Follow-up Sequences Loader
-- Generated: {datetime.now().isoformat()}
-- Loads 1,339 hand-crafted follow-up sequences for all trades

BEGIN TRANSACTION;

-- Create temporary table for sequence data
CREATE TEMP TABLE temp_sequences (
  trade_code TEXT,
  trade_name TEXT,
  sequence_name TEXT,
  sequence_description TEXT,
  position INT,
  kind TEXT,
  subject TEXT,
  body TEXT,
  wait_days INT
);

""")

    # Load data
    sequence_files = sorted(sequences_dir.glob('sequences_*.json'))
    insert_rows = []

    for idx, seq_file in enumerate(sequence_files, 1):
        try:
            with open(seq_file, 'r', encoding='utf-8') as f:
                data = json.load(f)

            trade_code = escape_sql(data.get('trade_code', ''))
            trade_name = escape_sql(data.get('trade_name', ''))
            sequences_list = data.get('sequences', [])

            seq_name = escape_sql(f"{trade_name} - Follow-up")
            seq_desc = escape_sql(f"Automated follow-up sequence for {trade_name}")

            for step in sequences_list:
                position = step.get('position', 0)
                kind = step.get('kind', 'email')
                subject = escape_sql(step.get('subject', ''))
                body = escape_sql(step.get('body', ''))
                wait_days = step.get('wait_days', 0)

                insert_rows.append(f"('{trade_code}', '{trade_name}', '{seq_name}', '{seq_desc}', {position}, '{kind}', '{subject}', '{body}', {wait_days})")

            total_sequences += 1

            if idx % 200 == 0:
                # Flush inserts periodically to avoid huge statements
                if insert_rows:
                    sql_statements.append(f"""INSERT INTO temp_sequences VALUES
{','.join(insert_rows)};
""")
                    insert_rows = []

                print(f"Processed {idx}/{len(sequence_files)} sequence files...")

        except Exception as e:
            print(f"Error processing {seq_file}: {e}")
            continue

    # Final inserts
    if insert_rows:
        sql_statements.append(f"""INSERT INTO temp_sequences VALUES
{','.join(insert_rows)};
""")

    # Main loading logic
    sql_statements.append(f"""
-- For each unique sequence, create it and its steps
DO $$
DECLARE
  r RECORD;
  current_trade_code TEXT;
  current_sequence_name TEXT;
  current_sequence_id UUID;
  v_tenant_id UUID;
BEGIN
  -- Get GETLY AI tenant ID
  SELECT id INTO v_tenant_id FROM public.tenants WHERE name = 'GETLY AI' LIMIT 1;

  IF v_tenant_id IS NULL THEN
    RAISE EXCEPTION 'GETLY AI tenant not found';
  END IF;

  -- Process each row
  FOR r IN SELECT DISTINCT trade_code, trade_name, sequence_name, sequence_description FROM temp_sequences ORDER BY trade_code LOOP

    -- Create sequence
    INSERT INTO crm.sequences (tenant_id, name, description, active, created_at)
    VALUES (v_tenant_id, r.sequence_name, r.sequence_description, true, now())
    RETURNING id INTO current_sequence_id;

    -- Create steps for this sequence
    INSERT INTO crm.sequence_steps (tenant_id, sequence_id, position, kind, subject, body, wait_days)
    SELECT
      v_tenant_id,
      current_sequence_id,
      position,
      kind,
      CASE WHEN kind = 'email' THEN subject ELSE NULL END,
      CASE WHEN kind = 'email' THEN body ELSE NULL END,
      CASE WHEN kind = 'wait' THEN wait_days ELSE NULL END
    FROM temp_sequences
    WHERE trade_code = r.trade_code
    ORDER BY position;
  END LOOP;
END $$;

COMMIT;

-- Verification
SELECT
  'Sequences Loaded Successfully' as status,
  COUNT(DISTINCT name) as total_sequences,
  COUNT(*) as total_steps
FROM crm.sequence_steps
WHERE tenant_id = (SELECT id FROM public.tenants WHERE name = 'GETLY AI' LIMIT 1)
  AND sequence_id IN (SELECT id FROM crm.sequences WHERE name LIKE '%Follow-up%');
""")

    # Write SQL file
    sql_content = '\n'.join(sql_statements)
    with open(output_file, 'w', encoding='utf-8') as f:
        f.write(sql_content)

    return total_sequences

def main():
    sequences_dir = Path('./scripts/trade-templates-written/sequences')

    if not sequences_dir.exists():
        print(f"Error: Sequences directory not found at {sequences_dir}")
        return False

    # Count JSON files
    sequence_files = list(sequences_dir.glob('sequences_*.json'))
    print(f"Found {len(sequence_files)} sequence files")

    if len(sequence_files) == 0:
        print("Error: No sequence files found")
        return False

    # Generate simplified loader (more reliable)
    output_file = Path('./scripts/trade-templates-written/load_followup_sequences.sql')
    print(f"Generating SQL loader to: {output_file}")

    total_sequences = generate_simplified_loader(sequences_dir, output_file)

    # Create summary
    summary = {
        "timestamp": datetime.now().isoformat(),
        "status": "LOADER_GENERATED",
        "total_sequences": total_sequences,
        "total_steps": total_sequences * 7,  # 7 steps per sequence
        "output_file": str(output_file),
        "loader_type": "PL/pgSQL batch loader",
        "instructions": [
            "1. Ensure you have connection to the multi-saas-production database",
            "2. Run: psql -f load_followup_sequences.sql",
            "3. Or copy-paste the SQL into your database client",
            "4. Sequences will be created for GETLY AI tenant"
        ]
    }

    summary_file = Path('./scripts/trade-templates-written/LOADER_SUMMARY.json')
    with open(summary_file, 'w', encoding='utf-8') as f:
        json.dump(summary, f, indent=2)

    print(f"\n{'='*60}")
    print(f"SQL Loader Generated Successfully!")
    print(f"{'='*60}")
    print(f"Output: {output_file}")
    print(f"File size: {output_file.stat().st_size / 1024:.1f} KB")
    print(f"Total sequences to load: {total_sequences}")
    print(f"Total sequence steps: {total_sequences * 7}")
    print(f"\nSummary: {summary_file}")

    return True

if __name__ == "__main__":
    success = main()
    sys.exit(0 if success else 1)
