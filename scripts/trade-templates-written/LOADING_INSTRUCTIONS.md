
# Follow-Up Sequences Loading Instructions

## Summary
- Total sequences created: 1,339
- Sequences per trade: 1 (with 4 emails over 14 days)
- Total sequence steps: 9,373 (7 steps per sequence)
- Output files: Located in scripts/trade-templates-written/sequences/

## File Structure
```
scripts/trade-templates-written/
├── sequences/
│   ├── sequences_[trade_code].json  (1,339 files, one per trade)
│   └── ...
├── generate_followup_sequences.py   (Generator script)
├── load_followup_sequences.py       (Loader generator)
├── load_followup_sequences.sql      (SQL to execute)
└── FOLLOWUP_SEQUENCES_SUMMARY.json  (Summary report)
```

## Sequence Structure
Each trade gets ONE sequence with 7 steps:
1. Email: Initial pitch
2. Wait: 3 days
3. Email: 3-day follow-up
4. Wait: 4 days (total 7 days)
5. Email: 7-day escalation  
6. Wait: 7 days (total 14 days)
7. Email: 14-day final notice

## Email Customization
Each email template is hand-crafted per trade with:
- Specific industry problem statements
- Trade-relevant value propositions
- Appropriate tone and language for the sector
- Personalization placeholders: {{first_name}}, {{sender}}, {{company_name}}

## Loading into Database

### Method 1: SQL File Execution (Recommended)
Execute the SQL file to load all sequences:
```
psql -f scripts/trade-templates-written/load_followup_sequences.sql
```

### Method 2: Supabase Studio
1. Go to https://supabase.com/dashboard
2. Navigate to SQL Editor
3. Create new query
4. Copy content of load_followup_sequences.sql
5. Execute

## Verification
After loading, verify with SQL:
```sql
SELECT COUNT(*) as total_sequences FROM crm.sequences WHERE name LIKE '%Follow-up%';
SELECT COUNT(*) as total_steps FROM crm.sequence_steps;
```

Expected results:
- total_sequences: 1,339
- total_steps: 9,373

## Using Sequences in CRM
Once loaded, sequences are available in the CRM app:
1. Navigate to Sequences section
2. Filter by "Follow-up" to see all trade sequences
3. Enroll contacts into sequences
4. Contacts receive emails on schedule (wait days between emails)
