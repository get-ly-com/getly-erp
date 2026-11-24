#!/usr/bin/env python3
"""
Split large SQL batch into smaller sub-batches for MCP execution.
Each sub-batch is sized to fit within execute_sql parameter limits.
"""

import re
from pathlib import Path

HERE = Path(__file__).parent

def extract_load_statements(sql_content):
    """Extract individual load statements from SQL file."""
    statements = []

    # Split by comment lines that mark trade codes
    lines = sql_content.split('\n')
    current_comment = None
    current_statement = []

    for line in lines:
        if line.startswith('-- ') and not line.startswith('-- Batch') and not line.startswith('-- Size'):
            # This is a trade code comment
            if current_statement and current_comment:
                # Save previous statement
                full_stmt = '\n'.join(current_statement).strip()
                statements.append({
                    'code': current_comment,
                    'statement': full_stmt
                })
            current_comment = line[3:]  # Remove "-- "
            current_statement = []
        elif line.strip().startswith('SELECT core.load_written_templates'):
            # Start of SQL statement
            current_statement = [line]
        elif current_statement:
            # Continuation of SQL statement
            current_statement.append(line)
            # Check if statement ended (line ends with ;)
            if line.strip().endswith(';'):
                # Save this statement
                full_stmt = '\n'.join(current_statement).strip()
                statements.append({
                    'code': current_comment,
                    'statement': full_stmt
                })
                current_statement = []
                current_comment = None

    return statements

def create_sub_batches(statements, max_size_kb=400):
    """Create sub-batches that fit within size limit."""
    batches = []
    current_batch = []
    current_size = 0
    
    for stmt in statements:
        stmt_size = len(stmt['statement'].encode('utf-8'))
        
        # Check if adding this statement would exceed limit
        if current_size + stmt_size > max_size_kb * 1024 and current_batch:
            # Save current batch
            batches.append(current_batch)
            current_batch = []
            current_size = 0
        
        current_batch.append(stmt)
        current_size += stmt_size
    
    # Add final batch
    if current_batch:
        batches.append(current_batch)
    
    return batches

def main():
    batch_1_file = HERE / 'sql_load_batches' / 'batch_01.sql'
    
    with open(batch_1_file, 'r', encoding='utf-8') as f:
        content = f.read()
    
    print("Extracting statements from batch_01.sql...")
    statements = extract_load_statements(content)
    print(f"Found {len(statements)} statements\n")
    
    # Create sub-batches
    print("Creating sub-batches...")
    sub_batches = create_sub_batches(statements, max_size_kb=350)
    print(f"Created {len(sub_batches)} sub-batches\n")
    
    # Create sub-batch files
    sub_batch_dir = HERE / 'sql_sub_batches'
    sub_batch_dir.mkdir(exist_ok=True)
    
    total_trades = 0
    for batch_idx, batch in enumerate(sub_batches, 1):
        filename = sub_batch_dir / f"batch_1_sub_{batch_idx:02d}.sql"
        
        # Write sub-batch SQL file
        with open(filename, 'w', encoding='utf-8') as f:
            f.write(f"-- Batch 1 Sub-batch {batch_idx}\n")
            f.write(f"-- {len(batch)} trades\n\n")
            f.write("BEGIN TRANSACTION;\n\n")
            
            for stmt in batch:
                f.write(stmt['statement'] + "\n\n")
            
            f.write("COMMIT;\n")
        
        file_size = filename.stat().st_size / 1024
        total_trades += len(batch)
        
        print(f"[{batch_idx}] batch_1_sub_{batch_idx:02d}.sql")
        print(f"    Trades: {len(batch)}")
        print(f"    Size: {file_size:.0f} KB")
        print(f"    Trades: {', '.join(s['code'].split('.')[-1][:15] for s in batch[:3])}...")
        if len(batch) > 3:
            print(f"            ... and {len(batch) - 3} more")
        print()
    
    print(f"Total: {total_trades} trades across {len(sub_batches)} sub-batches")
    print(f"\nTo execute all sub-batches:")
    for i in range(1, len(sub_batches) + 1):
        print(f"  execute_sql(project_id, read_file('sql_sub_batches/batch_1_sub_{i:02d}.sql'))")
    
    return 0

if __name__ == '__main__':
    import sys
    sys.exit(main())
