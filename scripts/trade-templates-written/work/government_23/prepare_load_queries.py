import json
import os

# Read all out files and prepare load queries
base_dir = r"C:\Users\usman\Documents\multi-saas-production\scripts\trade-templates-written"
os.chdir(base_dir)

trades_to_load = [
    "government_23.defense_security.military_logistics",
    "government_23.defense_security.defense_technology",
    "government_23.defense_security.defense_manufacturing",
    "government_23.defense_security.defense_procurement",
    "government_23.defense_security.military_administration",
    "government_23.defense_security.border_security",
    "government_23.defense_security.national_security",
    "government_23.defense_security.intelligence_services",
    "government_23.defense_security.aerospace_defense",
]

# Create a batch SQL file with all queries
sql_queries = []

for code in trades_to_load:
    out_path = f"out/{code}.json"
    with open(out_path, "r", encoding="utf-8") as f:
        json_content = f.read()
    
    # Build SQL query with dollar quotes
    query = f"select core.load_written_templates('\''{code}'\''', $tpl${json_content}$tpl$::jsonb);"
    sql_queries.append(query)

# Save all queries to a file
sql_batch = "\\n".join(sql_queries)
with open("work/government_23/load_defense_security.sql", "w", encoding="utf-8") as f:
    f.write(sql_batch)

print(f"Prepared {len(trades_to_load)} load queries for defense_security")
print("Ready to execute via SQL tool")
