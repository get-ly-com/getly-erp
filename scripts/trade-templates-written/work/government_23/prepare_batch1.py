import os

base_dir = r"C:\Users\usman\Documents\multi-saas-production\scripts\trade-templates-written"
os.chdir(base_dir)

# Read all SQL load files in order
sql_files = sorted([f for f in os.listdir("work/government_23") if f.startswith("sql_load_") and f.endswith(".sql")])

# Read and return the first 3 SQL queries for execution
queries_to_execute = []
for sql_file in sql_files[:3]:
    with open(f"work/government_23/{sql_file}", "r", encoding="utf-8") as f:
        query = f.read()
    
    # Extract trade name from filename
    trade_name = sql_file.replace("sql_load_", "").replace(".sql", "").split("_", 1)[1]
    queries_to_execute.append({"file": sql_file, "trade": trade_name, "query_size": len(query)})

print("First 3 trades to load:")
for i, item in enumerate(queries_to_execute, 1):
    print(f"{i}. {item["trade"]}: {item["query_size"]} bytes")

# Save query list
import json
with open("work/government_23/batch_1_queries.json", "w", encoding="utf-8") as f:
    json.dump(queries_to_execute, f, indent=2)
