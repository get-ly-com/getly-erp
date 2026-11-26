import json
import subprocess

trade_code = "government_23.defense_security.military_logistics"
out_path = rf"C:\Users\usman\Documents\multi-saas-production\scripts\trade-templates-written\out\{trade_code}.json"

# Read the JSON file
with open(out_path, "r", encoding="utf-8") as f:
    content = f.read()

# Create the SQL query with proper escaping
# The function expects: select core.load_written_templates('<code>', $tpl$<contents>$tpl$::jsonb)
sql_query = f"""select core.load_written_templates('{trade_code}', $tpl${content}$tpl$::jsonb)"""

# Save query to a temp file
query_file = r"C:\Users\usman\Documents\multi-saas-production\scripts\trade-templates-written\work\government_23\load_query.sql"
with open(query_file, "w", encoding="utf-8") as f:
    f.write(sql_query)

# Run the query through supabase CLI or via Python
print(f"Query file created at {query_file}")
print(f"Trade code: {trade_code}")
print(f"JSON size: {len(content)} bytes")
print(f"Row count: {len(json.loads(content))}")
